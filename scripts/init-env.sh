#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

if [[ ! -e .env ]]; then
    cp .env.example .env
fi
chmod 600 .env

generate() {
    local name=$1 prefix=${2:-} secret
    if grep -qx "$name=" .env; then
        secret=$(openssl rand -hex 32)
        sed -i -f - .env <<< "s/^$name=$/$name=$prefix$secret/"
    fi
}

# В старых установках был один пароль для сервера и приложения.
if ! grep -q '^POSTGRES_ADMIN_PASSWORD=' .env; then
    printf '\nPOSTGRES_ADMIN_PASSWORD=\n' >> .env
fi
generate POSTGRES_ADMIN_PASSWORD
generate POSTGRES_PASSWORD
generate LITELLM_MASTER_KEY sk-
generate LITELLM_SALT_KEY sk-
generate WEBUI_SECRET_KEY
generate WEBUI_ADMIN_PASSWORD
generate WEBUI_API_KEY sk-
docker compose config --quiet
