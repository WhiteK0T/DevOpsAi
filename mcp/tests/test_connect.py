"""Проверки автонастройки без Open WebUI. Запуск из mcp через python -m pytest."""

from copy import deepcopy
from unittest.mock import Mock
from urllib.error import HTTPError

import pytest

from connect import MODEL_ID, TOOL_ID, URL, bind_model, merge_connection


def test_merge():
    """Повторная установка сохраняет другие серверы и заданные вручную права."""
    other = {"type": "openapi", "url": "http://other", "info": {"id": "other"}}
    connections = [deepcopy(other)]
    assert merge_connection(connections, "first")
    assert connections[1]["info"]["name"] == "Документы"
    assert connections[1]["config"]["access_grants"] == [
        {"principal_type": "user", "principal_id": "*", "permission": "read"}
    ]
    connections[1]["config"]["access_grants"][0]["principal_id"] = "team-user"
    snapshot = deepcopy(connections)
    assert not merge_connection(connections, "first")
    assert connections == snapshot
    assert merge_connection(connections, "second")
    assert connections == [other, {**snapshot[1], "key": "second"}]


@pytest.mark.parametrize("entry", [{"info": {"id": "docs"}}, {"url": URL + "/"}])
def test_conflict(entry):
    """Чужое подключение с тем же адресом или ID не получает наш токен."""
    connections = [deepcopy(entry)]
    with pytest.raises(ValueError):
        merge_connection(connections, "key")
    assert connections == [entry]


@pytest.mark.parametrize("old, expected", [("Markdown", "Документы"), ("Вики", "Вики")])
def test_rename(old, expected):
    """Миграция переименовывает только исходную запись, оставляя ID и пользовательские имена."""
    entries = []
    merge_connection(entries, "existing")
    entries[0]["info"]["name"] = old
    before = deepcopy(entries)
    assert merge_connection(entries, "existing") == (old != expected)
    before[0]["info"]["name"] = expected
    assert entries == before
    assert not merge_connection(entries, "existing")


def test_model_update(monkeypatch):
    """Сохраняет параметры, название и другие инструменты, не запрашивая изменения прав."""
    model = {
        "id": MODEL_ID, "name": "Локальная модель", "params": {"temperature": 0.1},
        "base_model_id": None, "is_active": True,
        "meta": {"toolIds": ["other"], "capabilities": {"vision": False}},
        "write_access": True, "access_grants": [{"principal_id": "one"}],
    }
    catalog = {"data": [{"id": MODEL_ID}]}
    saved = deepcopy(model)
    saved["meta"]["toolIds"].append(TOOL_ID)
    api = Mock(side_effect=[catalog, model, saved, catalog, saved])
    monkeypatch.setattr("connect.request", api)
    bind_model("token")
    form = {k: v for k, v in saved.items() if k not in ("write_access", "access_grants")}
    api.assert_called_with("/api/v1/models/model/update", form, "token")
    bind_model("token")
    assert api.call_count == 5  # При повторном запуске достаточно двух GET.


def test_model_create(monkeypatch):
    """Если настроек ещё нет, сохраняет их под ID базовой модели с унаследованными инструментами."""
    base = {"id": MODEL_ID, "name": "Qwen", "info": {"meta": {"toolIds": ["other"]}}}
    missing = HTTPError("url", 404, "Not Found", {}, None)
    form = {"id": MODEL_ID, "name": "Qwen", "meta": {"toolIds": ["other", TOOL_ID]}, "params": {}}
    api = Mock(side_effect=[{"data": [base]}, missing, form])
    monkeypatch.setattr("connect.request", api)
    bind_model("token")
    api.assert_called_with("/api/v1/models/create", form, "token")


def test_model_permissions(monkeypatch):
    """Отказ в доступе не должен приводить к созданию модели с новыми правами."""
    denied = HTTPError("url", 403, "Forbidden", {}, None)
    api = Mock(side_effect=[{"data": [{"id": MODEL_ID}]}, denied])
    monkeypatch.setattr("connect.request", api)
    with pytest.raises(HTTPError):
        bind_model("token")
    assert api.call_count == 2
