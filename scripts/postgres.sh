#!/usr/bin/env bash
# Общие функции для работы с PostgreSQL при установке и восстановлении LiteLLM.
# install.sh и scripts/restore.sh подключают этот файл из корня проекта.
#   source scripts/postgres.sh
#   db_exists
# При самостоятельном запуске файл только определяет функции.

# Выполняет команду PostgreSQL в тестовом контейнере, на хосте для внешней БД
# или в сервисе postgres по умолчанию. На хосте параметры подключения задаёт libpq.
pg() {
    if [[ -n ${check_container:-} ]]; then
        docker exec -i -e PGUSER=postgres -e APP_DB_PASSWORD "$check_container" "$@"
    elif [[ ${external_db:-false} == true ]]; then
        PGUSER=${PGUSER:-postgres} "$@"
    else
        docker compose exec -T -e PGUSER=postgres -e APP_DB_PASSWORD postgres "$@"
    fi
}

# Запускает psql от администратора в базе postgres и останавливается при ошибке SQL.
# Вывод без заголовков позволяет использовать результат запроса в условиях Bash.
admin_sql() {
    pg psql -X -qAt -v ON_ERROR_STOP=1 -d postgres "$@"
}

# Печатает t, если в выбранном кластере есть база litellm, иначе f.
db_exists() {
    admin_sql -c "SELECT EXISTS (SELECT FROM pg_database WHERE datname = 'litellm')"
}

# Проверяет права существующей роли litellm или создаёт её по файлу role.sql
# из первого аргумента. Без файла использует стандартные права приложения.
# Для новой роли берёт POSTGRES_PASSWORD сначала из окружения, затем из .env.
ensure_role() {
    local role_file=${1:-} state
    state=$(admin_sql -c "SELECT rolcanlogin AND NOT (rolsuper OR rolcreatedb OR rolcreaterole
        OR rolreplication OR rolbypassrls) FROM pg_roles WHERE rolname = 'litellm'")
    if [[ $state == t ]]; then
        echo "Роль litellm уже существует. Пароль и права сохранены."
        return
    elif [[ -n $state ]]; then
        echo "Проверьте роль litellm. Нужна роль LOGIN без административных прав." >&2
        exit 1
    fi

    APP_DB_PASSWORD=${POSTGRES_PASSWORD:-}
    if [[ -z $APP_DB_PASSWORD && -f .env ]]; then
        APP_DB_PASSWORD=$(sed -n 's/^POSTGRES_PASSWORD=//p' .env)
    fi
    : "${APP_DB_PASSWORD:?Задайте POSTGRES_PASSWORD в окружении или .env}"
    export APP_DB_PASSWORD
    {
        if [[ -n $role_file ]]; then
            cat "$role_file"
        else
            # Новая установка или архив, созданный до добавления роли в бэкап.
            echo 'CREATE ROLE litellm LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE;'
        fi
        # psql читает пароль из окружения и подставляет его как строковый литерал SQL.
        cat <<'SQL'
\getenv app_password APP_DB_PASSWORD
ALTER ROLE litellm PASSWORD :'app_password';
SQL
    } | admin_sql --single-transaction -f -
    unset APP_DB_PASSWORD
}
