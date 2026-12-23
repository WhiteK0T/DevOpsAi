"""Проверяет вызовы MCP во временных чатах Open WebUI с моделью qwen2.5:0.5b.

Из корня проекта выполни docker compose exec -T open-webui python - < mcp/tests/chat.py.
Для репетиции защиты после добавления list_documents замени python - на python - list.
Используются семь исходных заметок из data. Пароли и документы в лог не выводятся.
"""

import asyncio
import json
import os
import sys
from uuid import uuid4

import aiohttp
import socketio

URL = "http://127.0.0.1:8080"
MODEL = "qwen2.5:0.5b"


async def ask(http, token, prompt, tool_ids):
    """Отправляет запрос как клиент чата и получает результат через Socket.IO без записи в историю."""
    socket = socketio.AsyncClient(reconnection=False)
    message_id = str(uuid4())
    result = asyncio.get_running_loop().create_future()

    @socket.on("events")
    async def on_event(event):
        """Берёт финальные события только нашего запроса."""
        if event.get("message_id") != message_id or result.done():
            return
        payload = event["data"]
        if payload["type"] == "chat:completion":
            data = payload["data"]
            if data.get("error"):
                result.set_exception(RuntimeError("Open WebUI вернул ошибку генерации."))
            elif data.get("done"):
                result.set_result(data["output"])

    await socket.connect(URL, auth={"token": token}, socketio_path="/ws/socket.io", transports=["websocket"])
    try:
        session_id = socket.get_sid()
        body = {
            "id": message_id,
            "chat_id": f"temporary:{session_id}:{uuid4()}",
            "session_id": session_id,
            "model": MODEL,
            "stream": True,
            "messages": [{"role": "user", "content": prompt}],
            "tool_ids": tool_ids,
            "params": {"function_calling": "native", "temperature": 0, "max_tokens": 120},
        }
        async with http.post("/api/chat/completions", json=body, headers={"Authorization": f"Bearer {token}"}) as reply:
            reply.raise_for_status()
        return await asyncio.wait_for(result, timeout=120)
    finally:
        await socket.disconnect()


def tool_output(items, name, arguments):
    """Сопоставляет вызов и ответ по call_id. Текст ответа модели доказательством не считается."""
    calls = {
        item["call_id"] for item in items
        if item["type"] == "function_call" and item["name"] == f"docs_{name}"
        and item.get("tool_type") == "mcp" and item["status"] == "completed"
        and json.loads(item["arguments"]) == arguments
    }
    for item in items:
        if item["type"] == "function_call_output" and item["call_id"] in calls:
            return "\n".join(part.get("text", "") for part in item["output"])
    raise AssertionError(f"Модель не вызвала {name} с нужными параметрами. Проверьте «Документы» и модель.")


async def main():
    """Входит в WebUI и проверяет штатные операции или новый инструмент на защите."""
    async with aiohttp.ClientSession(URL, timeout=aiohttp.ClientTimeout(total=60)) as http:
        login = {"email": os.environ["WEBUI_ADMIN_EMAIL"], "password": os.environ["WEBUI_ADMIN_PASSWORD"]}
        async with http.post("/api/v1/auths/signin", json=login) as reply:
            reply.raise_for_status()
            token = (await reply.json())["token"]

        # Как в новом чате WebUI, берём инструменты из настроек выбранной модели.
        async with http.get("/api/models", headers={"Authorization": f"Bearer {token}"}) as reply:
            reply.raise_for_status()
            catalog = (await reply.json())["data"]
        model = next(item for item in catalog if item["id"] == MODEL)
        defaults = model["info"]["meta"].get("toolIds", [])
        assert defaults.count("server:mcp:docs") == 1, "Проверьте инструменты модели в Open WebUI."
        # Ограничиваем проверку нашим сервером, даже если администратор подключил другие.
        tool_ids = [item for item in defaults if item == "server:mcp:docs"]

        if sys.argv[1:] == ["list"]:
            prompt = "Вызови docs_list_documents без аргументов и верни список файлов."
            items = await ask(http, token, prompt, tool_ids)
            names = tool_output(items, "list_documents", {})
            assert "SSH-Агент.md" in names and "SSH-Ключи.md" in names
            print("OK  docs_list_documents вернул имена документов.")
            return

        prompt = 'Call docs_search_documents exactly once with query "ssh-agent". Then return only the filenames.'
        search = await ask(http, token, prompt, tool_ids)
        hits = tool_output(search, "search_documents", {"query": "ssh-agent"})
        assert "SSH-Агент.md" in hits and "SSH-Ключи.md" in hits
        print("OK  docs_search_documents нашёл SSH-Агент.md и SSH-Ключи.md.")

        prompt = "Call docs_get_document exactly once with document_id SSH-Агент.md. Return just the title of this document."
        read = await ask(http, token, prompt, tool_ids)
        text = tool_output(read, "get_document", {"document_id": "SSH-Агент.md"})
        assert "# SSH-агент" in text and "ssh-add" in text
        print("OK  docs_get_document вернул текст SSH-Агент.md.")


if __name__ == "__main__":
    asyncio.run(main())
