"""Инструменты Markdown для Open WebUI. Подключаются через register_tools(server, docs).

Для нового инструмента добавь функцию с @server.tool внутри register_tools.
Аннотации задают параметры для модели, а docstring описывает назначение.
"""

from mcp.server import MCPServer
from mcp.types import ToolAnnotations

from .documents import MarkdownFolder


READ_ONLY = ToolAnnotations(readOnlyHint=True, destructiveHint=False, openWorldHint=False)


def register_tools(server: MCPServer, docs: MarkdownFolder) -> None:
    """Регистрирует операции с общим каталогом, не передавая клиенту путь и токен."""

    @server.tool(annotations=READ_ONLY)
    def search_documents(query: str) -> list[dict[str, str]]:
        """Найди Markdown по словам query. Верни имена файлов (id), заголовки и фрагменты."""
        return docs.search(query)

    @server.tool(annotations=READ_ONLY)
    def get_document(document_id: str) -> str:
        """Прочитай один документ целиком. document_id — точное имя файла с .md из поля id."""
        return docs.get(document_id)
