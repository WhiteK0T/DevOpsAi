#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/postgres.sh

docker compose up -d --wait --wait-timeout 240 postgres
exists=$(db_exists)
if [[ $exists == f ]] && compgen -G '.secrets/*.key' >/dev/null; then
    echo "База отсутствует, но ключи уже есть. Сначала восстановите бэкап через scripts/restore.sh с флагом --db." >&2
    exit 1
fi
ensure_role
if [[ $exists == f ]]; then
    pg createdb --owner=litellm litellm
fi
