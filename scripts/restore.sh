#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# != 2 || ! -d $1 || ! $2 =~ ^(--check|--db|--webui)$ ]]; then
    echo "Использование: $0 backups/КАТАЛОГ --check|--db|--webui" >&2
    exit 2
fi
backup=$1
(cd "$backup" && sha256sum -c SHA256SUMS)

pg() {
    docker compose exec -T postgres "$@"
}

restore_db() {
    pg pg_restore -U litellm --exit-on-error --no-owner --no-acl \
        -d "$1" < "$backup/litellm.dump"
    pg psql -U litellm -d "$1" -v ON_ERROR_STOP=1 \
        -c 'SELECT count(*) AS keys FROM "LiteLLM_VerificationToken";'
}

stage_db() {
    # Удаляем исключительно созданную здесь временную базу.
    staged="restore_check_$(date +%s)_$$"
    pg createdb -U litellm "$staged"
    trap 'pg dropdb -U litellm "$staged"' EXIT
    restore_db "$staged"
}

case $2 in
    --check)
        stage_db
        docker compose run --rm --no-deps -T --entrypoint python open-webui -c '
import sqlite3, sys, tarfile, tempfile
with tempfile.TemporaryDirectory() as path:
    with tarfile.open(fileobj=sys.stdin.buffer, mode="r|gz") as archive:
        archive.extractall(path, filter="data")
    db = sqlite3.connect(f"file:{path}/webui.db?mode=ro", uri=True)
    if db.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
        sys.exit("Проверка SQLite не прошла")
    print("Open WebUI SQLite OK")
' < "$backup/webui.tar.gz"
        ;;
    --db)
        # При удалении БД оставляем контейнер PostgreSQL и роль litellm.
        # Сначала восстанавливаем во временную БД, существующую не заменяем.
        if [[ $(pg psql -U litellm -d postgres -Atc "SELECT 1 FROM pg_database WHERE datname='litellm'") == 1 ]]; then
            echo "База litellm уже существует. Для проверки используйте --check." >&2
            exit 1
        fi
        stage_db
        docker compose stop litellm
        pg psql -U litellm -d postgres -v ON_ERROR_STOP=1 \
            -c "ALTER DATABASE $staged RENAME TO litellm;"
        trap - EXIT
        docker compose up -d --wait litellm
        ;;
    --webui)
        if docker compose ps --status running --services | grep -qx open-webui; then
            echo "Для восстановления нужен остановленный Open WebUI с пустым томом." >&2
            exit 1
        fi
        docker compose run --rm --no-deps -T --entrypoint sh open-webui -ec '
            cd /app/backend/data
            if [ -n "$(ls -A)" ]; then
                echo "Нужен пустой том данных Open WebUI, существующие файлы сохранены." >&2
                exit 1
            fi
            tar -xzf -
        ' < "$backup/webui.tar.gz"
        docker compose up -d --wait open-webui
        ;;
esac
