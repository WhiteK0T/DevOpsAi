#!/usr/bin/env bash
# Проверяет резервную копию или восстанавливает выбранную часть стенда.
# Из корня проекта укажите каталог копии и один режим.
#   ./scripts/restore.sh backups/20261222T120000Z --check        — проверить PostgreSQL и SQLite
#   ./scripts/restore.sh backups/20261222T120000Z --db           — восстановить базу в Compose
#   ./scripts/restore.sh backups/20261222T120000Z --external-db  — восстановить через утилиты хоста
#   ./scripts/restore.sh backups/20261222T120000Z --webui        — распаковать данные чата
#
# Для --db и --external-db база litellm должна отсутствовать. Для создания роли
# задайте POSTGRES_PASSWORD в окружении или .env. Для внешнего сервера укажите
# параметры подключения администратора через libpq, например PGHOST и PGUSER.
# Для --webui нужны остановленный чат, пустой том и исходный WEBUI_SECRET_KEY.

set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# != 2 || ! -d $1 || ! $2 =~ ^(--check|--db|--external-db|--webui)$ ]]; then
    echo "Использование: $0 backups/КАТАЛОГ --check|--db|--external-db|--webui" >&2
    exit 2
fi
backup=$1
source scripts/postgres.sh
check_container=
external_db=false
role_file=

# Для отдельного PostgreSQL архив чата не нужен. В старых копиях нет role.sql.
files=()
if [[ $2 != --webui ]]; then
    files+=(litellm.dump)
    if [[ -f $backup/role.sql ]] || grep -q '  role\.sql$' "$backup/SHA256SUMS"; then
        files+=(role.sql)
        role_file="$backup/role.sql"
    fi
fi
if [[ $2 == --webui || $2 == --check ]]; then
    files+=(webui.tar.gz)
fi
(
    cd "$backup"
    for file in "${files[@]}"; do
        awk -v file="$file" '$2 == file' SHA256SUMS | sha256sum -c -
    done
)

# Создаёт базу с именем из первого аргумента, загружает дамп одной транзакцией
# и проверяет, что роль litellm может прочитать таблицу ключей.
restore_db() {
    ensure_role "$role_file"
    pg createdb --template=template0 --encoding=UTF8 --owner=litellm "$1"
    if [[ -z $check_container ]]; then
        trap 'pg dropdb "$staged"' EXIT
    fi
    pg pg_restore --exit-on-error --single-transaction -d "$1" < "$backup/litellm.dump"
    pg psql -X -d "$1" -v ON_ERROR_STOP=1 \
        -c 'SET ROLE litellm; SELECT count(*) AS keys FROM "LiteLLM_VerificationToken";'
}

case $2 in
    --check)
        # Отдельный кластер без сети, рабочих томов, роли и базы litellm.
        image=$(docker compose config --images postgres)
        admin_password=$(openssl rand -hex 32)
        check_container=$(POSTGRES_PASSWORD="$admin_password" docker run -d --rm \
            --network none -e POSTGRES_PASSWORD -e POSTGRES_INITDB_ARGS=--auth-host=scram-sha-256 "$image")
        trap 'docker stop "$check_container" >/dev/null' EXIT
        for ((attempt=1; ; attempt++)); do
            if pg pg_isready -q -h 127.0.0.1 -d postgres; then break; fi
            if (( attempt == 60 )); then echo "PostgreSQL не запустился" >&2; exit 1; fi
            sleep 1
        done
        test_password=$(openssl rand -hex 32)
        POSTGRES_PASSWORD="$test_password" restore_db litellm
        PGPASSWORD="$test_password" docker exec -e PGPASSWORD "$check_container" \
            psql -X -w -h 127.0.0.1 -U litellm -d litellm -v ON_ERROR_STOP=1 \
            -c 'SELECT current_user, current_database();'
        # Проверяем SQLite в отдельном временном каталоге внутри контейнера Open WebUI.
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
    --db|--external-db)
        if [[ $2 == --external-db ]]; then
            external_db=true
        else
            docker compose up -d --wait --wait-timeout 240 postgres
        fi
        exists=$(db_exists)
        if [[ $exists != f ]]; then
            echo "База litellm уже существует. Данные не изменены." >&2
            exit 1
        fi
        # Даём базе рабочее имя только после проверки. При ошибке до переименования
        # обработчик EXIT удалит временную базу.
        staged="litellm_restore_$(date +%s)_$$"
        restore_db "$staged"
        if ! $external_db; then docker compose stop litellm; fi
        admin_sql -c "ALTER DATABASE $staged RENAME TO litellm;"
        trap - EXIT
        if ! $external_db; then docker compose up -d --wait --wait-timeout 240 litellm; fi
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
