#!/usr/bin/env bash
set -euo pipefail

if ! command -v docker >/dev/null; then
    echo "Docker не найден. Установите Docker с плагином Compose и повторите запуск." >&2
    exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
    echo "Недоступна команда docker compose. Проверьте установку плагина Compose." >&2
    exit 1
fi

if ! docker info >/dev/null 2>&1; then
    echo "Нет подключения к Docker. Проверьте запуск демона и права доступа." >&2
    exit 1
fi

echo "Docker и Docker Compose доступны."
