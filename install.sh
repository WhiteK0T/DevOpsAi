#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

scripts/docker.sh
scripts/init-env.sh
scripts/tls.sh

scripts/init-db.sh
docker compose up -d --wait --wait-timeout 240 litellm
if ! docker compose exec -T ollama ollama show qwen2.5:0.5b >/dev/null 2>&1; then
    docker compose exec -T ollama ollama pull qwen2.5:0.5b
fi
scripts/keys.sh init
docker compose up -d --wait --wait-timeout 240
docker compose exec -T nginx nginx -t

host=$(sed -n 's/^PUBLIC_HOST=//p' .env)
port=$(sed -n 's/^HTTPS_PORT=//p' .env)
echo "Чат доступен по адресу https://$host:$port/"
echo "Администратор указан в .env, ключи команд находятся в .secrets/."
