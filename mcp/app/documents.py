"""Поиск и чтение Markdown из одного каталога без обращения к сети.

Создай MarkdownFolder(Path("data")), вызови search("ssh-agent") и передай
поле id из результата в get(). Файлы читаются заново при каждом запросе.
"""

import os
import re
import stat
from pathlib import Path


class MarkdownFolder:
    """Доступ только к обычным файлам .md в корне выбранного каталога."""

    def __init__(self, root: Path):
        """Проверяет доступ к каталогу до запуска HTTP-сервера."""
        self.root = root.resolve(strict=True)
        if not self.root.is_dir() or not os.access(self.root, os.R_OK | os.X_OK):
            raise ValueError("Нет доступа к каталогу Markdown. Проверьте MCP_DATA_DIR и права.")

    def names(self) -> list[str]:
        """Возвращает имена документов в стабильном порядке, исключая ссылки и подкаталоги."""
        with os.scandir(self.root) as entries:
            return sorted(
                (entry.name for entry in entries
                 if self._valid_name(entry.name) and entry.is_file(follow_symlinks=False)),
                key=str.casefold,
            )

    @staticmethod
    def _valid_name(name: str) -> bool:
        """Принимает только имя файла без разделителей пути, скрытых имён и нулевых байтов."""
        return (
            name.lower().endswith(".md")
            and not name.startswith(".")
            and not any(char in name for char in ("/", "\\", "\0"))
        )

    def get(self, document_id: str) -> str:
        """Читает Markdown в UTF-8. O_NOFOLLOW запрещает пройти по подменённой ссылке."""
        if not self._valid_name(document_id):
            raise ValueError("Укажите имя .md из результатов поиска.")
        try:
            fd = os.open(self.root / document_id, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
            try:
                # Проверяем уже открытый дескриптор, чтобы подмена файла не обошла проверку.
                if not stat.S_ISREG(os.fstat(fd).st_mode):
                    raise ValueError("Это не обычный файл Markdown.")
                with open(fd, encoding="utf-8-sig", closefd=False) as file:
                    return file.read()
            finally:
                os.close(fd)
        except (OSError, UnicodeError):
            raise ValueError("Документ не найден или недоступен в UTF-8.") from None

    def search(self, query: str) -> list[dict[str, str]]:
        """Ищет все слова без учёта регистра. Совпадения в заголовке показываются первыми."""
        words = query.casefold().split()
        if not words:
            raise ValueError("Введите слова для поиска.")
        hits = []
        for name in self.names():
            try:
                content = self.get(name)
            except ValueError:
                # Повреждённый или удалённый документ не мешает поиску по остальным.
                continue
            # В заметках Obsidian перед первым заголовком часто идут метаданные YAML.
            body = re.sub(r"\A---[ \t]*\n.*?\n---[ \t]*\n", "", content, count=1, flags=re.S)
            heading = re.search(r"^#\s+(.+)$", body, re.M)
            title = heading[1].strip() if heading else Path(name).stem
            text = " ".join(body.split())
            indexed = f"{name} {text}".casefold()
            if not all(word in indexed for word in words):
                continue
            offset = max(0, text.casefold().find(words[0]) - 60)
            hits.append({"id": name, "title": title, "snippet": text[offset:offset + 200]})
        return sorted(hits, key=lambda hit: -sum(w in hit["title"].casefold() for w in words))
