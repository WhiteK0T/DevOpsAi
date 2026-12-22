#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

mkdir -p backups
dest="backups/$(date -u +%Y%m%dT%H%M%SZ)"
tmp="$dest.partial"
mkdir "$tmp"

# pg_dump не сохраняет роли кластера. Берём только атрибуты роли приложения.
docker compose exec -T postgres psql -XqAt -v ON_ERROR_STOP=1 -U postgres -d postgres \
    > "$tmp/role.sql" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS %s CONNECTION LIMIT %s%s;',
    rolname, CASE WHEN rolinherit THEN 'INHERIT' ELSE 'NOINHERIT' END, rolconnlimit,
    CASE WHEN rolvaliduntil IS NULL THEN '' ELSE format(' VALID UNTIL %L', rolvaliduntil) END)
FROM pg_roles
WHERE rolname = 'litellm' AND rolcanlogin
    AND NOT (rolsuper OR rolcreatedb OR rolcreaterole OR rolreplication OR rolbypassrls);
SQL
if [[ ! -s $tmp/role.sql ]]; then
    echo "Роль litellm отсутствует или имеет неожиданные привилегии." >&2
    exit 1
fi
docker compose exec -T postgres pg_dump -U litellm -Fc litellm > "$tmp/litellm.dump"

# Пока архивируем SQLite и файлы, останавливаем только чат.
restart_webui=false
resume() {
    if $restart_webui; then
        docker compose start --wait --wait-timeout 240 open-webui
    fi
}
trap resume EXIT
if docker compose ps --status running --services | grep -qx open-webui; then
    restart_webui=true
    docker compose stop open-webui
fi
docker compose run --rm --no-deps -T --entrypoint tar open-webui \
    -C /app/backend/data -czf - . > "$tmp/webui.tar.gz"
resume
trap - EXIT

(cd "$tmp" && sha256sum role.sql litellm.dump webui.tar.gz > SHA256SUMS)
mv -T "$tmp" "$dest"
echo "Резервная копия сохранена в $dest"
