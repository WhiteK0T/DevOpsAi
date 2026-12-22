#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -eq 0 ]]; then
    # Ключ из админки вводится без отображения и не попадает в историю команд.
    IFS= read -rs -p 'Вставьте виртуальный ключ LiteLLM и нажмите Enter ' key || true
    if [[ -t 0 ]]; then echo; fi
elif [[ $# -eq 1 && $1 =~ ^[a-z][a-z0-9-]{0,40}$ ]]; then
    file=".secrets/$1.key"
    if [[ ! -f $file ]]; then file=".secrets/$1.revoked"; fi
    if [[ ! -f $file ]]; then
        echo "Нет ключа для $1. Для ручного ввода запустите $0 без аргументов." >&2
        exit 2
    fi
    key=$(<"$file")
else
    echo "Использование: $0 [КОМАНДА]" >&2
    exit 2
fi

if [[ -z $key || $key == *[[:space:]]* ]]; then
    echo "Укажите только ключ, без пробелов и префикса Bearer." >&2
    exit 2
fi

host=$(sed -n 's/^PUBLIC_HOST=//p' .env)
port=$(sed -n 's/^HTTPS_PORT=//p' .env)
ip=$(sed -n 's/^LISTEN_IP=//p' .env)
cert_dir=$(sed -n 's/^CERT_DIR=//p' .env)
if [[ $ip == 0.0.0.0 ]]; then ip=127.0.0.1; fi

# Один запрос к модели учитывается в лимите RPM. Заголовок с ключом идёт через stdin.
response=$(curl --silent --show-error --max-time 120 --noproxy '*' \
    --cacert "$cert_dir/fullchain.pem" --resolve "$host:$port:$ip" \
    --write-out '\n%{http_code}' \
    --header @- --header 'Content-Type: application/json' \
    --data '{"model":"qwen2.5:0.5b","messages":[{"role":"user","content":"Hi"}],"max_tokens":1}' \
    "https://$host:$port/v1/chat/completions" <<< "Authorization: Bearer $key")
status=${response##*$'\n'}

case $status in
    200) echo "HTTP 200 — запрос выполнен" ;;
    401) echo "HTTP 401 — ключ отклонён" ;;
    422)
        if jq -e '.error.type == "budget_exceeded"' <<< "${response%$'\n'*}" >/dev/null 2>&1; then
            echo "HTTP 422 — бюджет исчерпан"
        else
            echo "HTTP 422 — ошибка запроса"
        fi
        ;;
    429) echo "HTTP 429 — превышен лимит запросов или токенов" ;;
    *)   echo "HTTP $status — ошибка запроса" ;;
esac
[[ $status == 200 ]]
