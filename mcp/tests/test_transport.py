"""Проверка настоящего HTTP-сервера и клиента SDK. Из mcp выполни python -m pytest."""

import asyncio
import socket

import httpx2
import pytest
import uvicorn
from mcp import Client
from mcp.client.streamable_http import streamable_http_client

from app.server import create_app

AUTH = {"Authorization": "Bearer test-token"}


@pytest.fixture
def anyio_backend():
    """Запускает Uvicorn в цикле asyncio."""
    return "asyncio"


@pytest.fixture
async def endpoint(tmp_path):
    """Занимает свободный локальный порт до запуска Uvicorn и освобождает его после теста."""
    (tmp_path / "Агент.md").write_text("# SSH\nТест")
    app = create_app(tmp_path, "test-token")
    server = uvicorn.Server(uvicorn.Config(app, log_level="error"))
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
        task = asyncio.create_task(server.serve(sockets=[sock]))
        try:
            async with asyncio.timeout(5):
                while not server.started:
                    if task.done():
                        await task
                        pytest.fail("Ошибка запуска HTTP-сервера")
                    await asyncio.sleep(0.01)
            yield f"http://127.0.0.1:{port}"
        finally:
            server.should_exit = True
            await task


def test_empty_token(tmp_path):
    """Отказ при запуске сервера без токена."""
    with pytest.raises(ValueError):
        create_app(tmp_path, "  ")


@pytest.mark.anyio
async def test_auth(endpoint):
    """HTTP отвергает обращения без Bearer и запросы с чужим Origin."""
    async with httpx2.AsyncClient(base_url=endpoint, trust_env=False) as http:
        for header in ("", "Bearer invalid", "Basic test-token"):
            response = await http.post("/mcp", headers={"Authorization": header})
            assert response.status_code == 401
            assert response.headers["WWW-Authenticate"] == "Bearer"
        assert (await http.get("/health")).status_code == 401
        assert (await http.get("/health", headers=AUTH)).status_code == 200
        response = await http.post("/mcp", json={}, headers={**AUTH, "Origin": "https://other.invalid"})
        assert response.status_code == 403


@pytest.mark.anyio
async def test_mcp_client(endpoint):
    """Клиент обнаруживает два инструмента, ищет, читает по id и получает ошибку на обход пути."""
    async with httpx2.AsyncClient(headers=AUTH, trust_env=False) as http:
        transport = streamable_http_client(endpoint + "/mcp", http_client=http)
        async with Client(transport) as client:
            tools = (await client.list_tools()).tools
            assert {tool.name for tool in tools} == {"search_documents", "get_document"}
            assert all(tool.annotations.read_only_hint for tool in tools)
            result = await client.call_tool("search_documents", {"query": "ssh"})
            assert not result.is_error
            document_id = result.structured_content["result"][0]["id"]
            assert document_id == "Агент.md"
            read = await client.call_tool("get_document", {"document_id": document_id})
            assert not read.is_error and read.content[0].text == "# SSH\nТест"
            denied = await client.call_tool("get_document", {"document_id": "../outside.md"})
            assert denied.is_error
