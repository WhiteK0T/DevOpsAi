#!/usr/bin/env bash
# Общие функции установки и восстановления. В кластере Compose локальный
# сокет доступен администратору внутри контейнера. Для внешнего сервера — libpq.
pg() {
    if [[ -n ${check_container:-} ]]; then
        docker exec -i -e PGUSER=postgres -e APP_DB_PASSWORD "$check_container" "$@"
    elif [[ ${external_db:-false} == true ]]; then
        PGUSER=${PGUSER:-postgres} "$@"
    else
        docker compose exec -T -e PGUSER=postgres -e APP_DB_PASSWORD postgres "$@"
    fi
}

admin_sql() {
    pg psql -X -qAt -v ON_ERROR_STOP=1 -d postgres "$@"
}

db_exists() {
    admin_sql -c "SELECT EXISTS (SELECT FROM pg_database WHERE datname = 'litellm')"
}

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
        cat <<'SQL'
\getenv app_password APP_DB_PASSWORD
ALTER ROLE litellm PASSWORD :'app_password';
SQL
    } | admin_sql --single-transaction -f -
    unset APP_DB_PASSWORD
}
