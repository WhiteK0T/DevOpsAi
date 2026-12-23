"""Проверки поиска и доступа к каталогу. Запуск из mcp через python -m pytest."""

import os

import pytest

from app.documents import MarkdownFolder


def test_search_and_read(tmp_path):
    """Проверяет все слова, регистр, заголовок, порядок и чтение файла с метаданными."""
    note = "---\ntags: secretlabel\n---\n# Работа с SSH\n\nДобавление ключа"
    (tmp_path / "Про ключ.MD").write_text(note, encoding="utf-8-sig")
    (tmp_path / "Другой.md").write_text("Для SSH нужен ключ")
    docs = MarkdownFolder(tmp_path)
    hits = docs.search("  ssh  КЛЮЧ ")
    assert [hit["id"] for hit in hits] == ["Про ключ.MD", "Другой.md"]
    assert hits[0]["title"] == "Работа с SSH"
    assert hits[1]["title"] == "Другой"
    assert hits[0]["snippet"] == "# Работа с SSH Добавление ключа"
    assert docs.get(hits[0]["id"]) == note
    assert docs.search("secretlabel") == []
    assert docs.search("ключ xyz") == []
    with pytest.raises(ValueError):
        docs.search(" \t ")


def test_changes_without_restart(tmp_path):
    """Поиск по имени учитывает добавление, перезапись и удаление заметок."""
    docs = MarkdownFolder(tmp_path)
    path = tmp_path / "Заметка.md"
    path.write_text("A" * 400 + "искомое")
    assert len(docs.search("заметка")[0]["snippet"]) == 200
    assert "искомое" in docs.search("искомое")[0]["snippet"]
    path.write_text("Обновлено")
    assert docs.get(path.name) == "Обновлено"
    path.unlink()
    assert docs.names() == []
    with pytest.raises(ValueError):
        docs.get(path.name)


def test_only_regular_markdown(tmp_path):
    """Исключает ссылки, спецфайлы, подкаталоги, скрытые файлы и выход за пределы корня."""
    root = tmp_path / "docs"
    root.mkdir()
    outside = tmp_path / "outside.md"
    outside.write_text("Секрет")
    (root / "link.md").symlink_to(outside)
    (root / ".hidden.md").write_text("Секрет")
    (root / "notes.txt").write_text("Секрет")
    (root / "folder.md").mkdir()
    (root / "folder.md" / "note.md").write_text("Секрет")
    os.mkfifo(root / "pipe.md")
    docs = MarkdownFolder(root)
    assert docs.names() == []
    assert docs.search("Секрет") == []
    for name in ("../outside.md", str(outside), "link.md", "notes.txt", ".hidden.md",
                 "folder.md", "folder.md/note.md", r"..\outside.md", "a\0.md", "pipe.md"):
        with pytest.raises(ValueError) as error:
            docs.get(name)
        assert str(tmp_path) not in str(error.value)


def test_invalid_utf8(tmp_path):
    """Один нечитаемый файл не ломает поиск в остальных документах."""
    (tmp_path / "broken.md").write_bytes(b"\xff")
    (tmp_path / "ok.md").write_text("Документ")
    docs = MarkdownFolder(tmp_path)
    assert [hit["id"] for hit in docs.search("Документ")] == ["ok.md"]
    with pytest.raises(ValueError):
        docs.get("broken.md")
