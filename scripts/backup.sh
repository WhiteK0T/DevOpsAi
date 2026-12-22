#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

mkdir -p backups
dest="backups/$(date -u +%Y%m%dT%H%M%SZ)"
tmp="$dest.partial"
mkdir "$tmp"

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

(cd "$tmp" && sha256sum litellm.dump webui.tar.gz > SHA256SUMS)
mv -T "$tmp" "$dest"
echo "Резервная копия сохранена в $dest"
