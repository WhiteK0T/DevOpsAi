"""Подключает «Документы» к Open WebUI и включает их в новых чатах с Qwen.

Установщик запускает этот файл внутри open-webui и передаёт MCP_TOKEN через
окружение. Для ручной настройки задай MCP_AUTO_CONNECT=false в .env.
"""

import json
import os
import sys
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import Request, urlopen


URL = "http://mcp:8000/mcp"
SERVER_ID = "docs"
SERVER_NAME = "Документы"
TOOL_ID = f"server:mcp:{SERVER_ID}"
MODEL_ID = "qwen2.5:0.5b"
CONNECTORS = "/api/v1/configs/connectors"


def request(path, body=None, token=None):
    """Выполняет GET или POST к локальному Open WebUI без вывода секретов в лог."""
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    data = json.dumps(body).encode() if body is not None else None
    with urlopen(Request("http://127.0.0.1:8080" + path, data, headers), timeout=30) as response:
        return json.load(response)


def merge_connection(connections, key):
    """Обновляет токен и прежнее штатное имя, сохраняя ручные настройки и права."""
    if not key.strip():
        raise ValueError("MCP_TOKEN пуст.")
    for entry in connections:
        same_id = (entry.get("info") or {}).get("id") == SERVER_ID
        same_url = entry.get("url", "").rstrip("/") == URL
        if not (same_id or same_url):
            continue
        if not (same_id and same_url and entry.get("type") == "mcp" and entry.get("auth_type") == "bearer"):
            raise ValueError("ID docs или адрес MCP уже занят. Проверьте подключения в админке.")
        rename = entry["info"].get("name") == "Markdown"
        changed = rename or entry.get("key") != key
        if rename:
            entry["info"]["name"] = SERVER_NAME
        entry["key"] = key
        return changed

    connections.append({
        "type": "mcp",
        "url": URL,
        "path": "",
        "auth_type": "bearer",
        "key": key,
        "info": {"id": SERVER_ID, "name": SERVER_NAME, "description": "Поиск и чтение документов"},
        "config": {
            "enable": True,
            "access_grants": [{"principal_type": "user", "principal_id": "*", "permission": "read"}],
        },
    })
    return True


def bind_model(token):
    """Добавляет подключение к инструментам Qwen без изменения прав и других моделей."""
    catalog = request("/api/models", token=token)["data"]
    base = next((model for model in catalog if model["id"] == MODEL_ID), None)
    if not base:
        raise ValueError(f"Модель {MODEL_ID} недоступна в Open WebUI.")
    defaults = ((base.get("info") or {}).get("meta") or {}).get("toolIds") or []
    path = "/api/v1/models/model?" + urlencode({"id": MODEL_ID})
    try:
        model = request(path, token=token)
    except HTTPError as error:
        if error.code != 404:
            raise
        # На чистом стенде LiteLLM уже отдаёт модель, а записи настроек в WebUI ещё нет.
        model = {"id": MODEL_ID, "name": base["name"], "meta": {}, "params": {}}
        endpoint = "/api/v1/models/create"
    else:
        if not model["write_access"]:
            raise ValueError(f"Нет прав на изменение настроек {MODEL_ID}.")
        endpoint = "/api/v1/models/model/update"

    tools = model["meta"].get("toolIds")
    if tools is None:
        tools = defaults
    if TOOL_ID in tools:
        return
    model["meta"]["toolIds"] = [*tools, TOOL_ID]
    fields = ("id", "name", "base_model_id", "params", "meta", "is_active")
    saved = request(endpoint, {key: model[key] for key in fields if key in model}, token)
    if not saved or saved["meta"].get("toolIds") != model["meta"]["toolIds"]:
        raise ValueError(f"Open WebUI не сохранил инструменты {MODEL_ID}.")


def main():
    """Входит как администратор, сохраняет изменения и проверяет обнаружение инструментов."""
    token = request("/api/v1/auths/signin", {
        "email": os.environ["WEBUI_ADMIN_EMAIL"],
        "password": os.environ["WEBUI_ADMIN_PASSWORD"],
    })["token"]
    config = request(CONNECTORS, token=token)
    if merge_connection(config["TOOL_SERVER_CONNECTIONS"], os.environ["MCP_TOKEN"]):
        request(CONNECTORS, config, token)
    tools = request(f"/api/v1/tools/id/{TOOL_ID}/specs", token=token)
    names = {tool["name"] for tool in tools["specs"]}
    if not {"search_documents", "get_document"} <= names:
        raise ValueError("Open WebUI не видит оба инструмента подключения «Документы».")
    bind_model(token)
    print(f"MCP включён для {MODEL_ID} — " + ", ".join(sorted(names)))


if __name__ == "__main__":
    try:
        main()
    except HTTPError as error:
        sys.exit(f"Open WebUI вернул HTTP {error.code} при подключении MCP. См. mcp/README.md.")
    except (URLError, TimeoutError, ValueError, KeyError) as error:
        sys.exit(f"Проверьте настройку MCP в Open WebUI. {error}")
