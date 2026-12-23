#!/usr/bin/env bash
# Проверяет работающий стенд через HTTPS. Нужны curl, jq и активные ключи обеих команд.
# Из корня проекта запустите базовую проверку или добавьте один из флагов.
#   ./scripts/test.sh           — проверить чат, закрытые маршруты и ответы модели
#   ./scripts/test.sh --login   — дополнительно войти в Open WebUI и отправить сообщение
#   ./scripts/test.sh --limits  — дополнительно проверить лимиты в 5 и 20 запросов в минуту
# Тесты расходуют лимиты. Перед --limits подождите минуту без запросов от обеих команд.

set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

if [[ $# -gt 1 || ( $# -eq 1 && $1 != --login && $1 != --limits ) ]]; then
    echo "Использование: $0 [--login|--limits]" >&2
    exit 2
fi

host=$(sed -n 's/^PUBLIC_HOST=//p' .env)
port=$(sed -n 's/^HTTPS_PORT=//p' .env)
ip=$(sed -n 's/^LISTEN_IP=//p' .env)
cert_dir=$(sed -n 's/^CERT_DIR=//p' .env)
if [[ $ip == 0.0.0.0 ]]; then ip=127.0.0.1; fi
base="https://$host:$port"
tmp=$(mktemp -d)
body="$tmp/body"
trap 'rm -f "$body" "$body.login"; rmdir "$tmp"' EXIT

# Принимает ожидаемый HTTP-код, путь, ключ (или пустую строку) и параметры curl.
# Сохраняет тело ответа в файл для проверки через jq и прерывает тест при неверном коде.
check() {
    local expected=$1 path=$2 key=${3:-} status
    shift 3
    local headers="Content-Type: application/json"
    if [[ -n $key ]]; then
        headers+=$'\n'"Authorization: Bearer $key"
    fi
    status=$(curl --silent --show-error --max-time 120 --noproxy '*' \
        --cacert "$cert_dir/fullchain.pem" --resolve "$host:$port:$ip" \
        --header @- --output "$body" --write-out '%{http_code}' \
        "$@" "$base$path" <<< "$headers")
    if [[ $status != "$expected" ]]; then
        echo "$path — ожидался HTTP $expected, получен $status" >&2
        exit 1
    fi
    echo "$path — HTTP $status"
}

check 200 / ''
# На доменном VPS проверяем редирект без ключей и исключение для проверки HTTP-01.
# curl не следует за редиректом, чтобы можно было сверить код и полный адрес.
files=$(sed -n 's/^COMPOSE_FILE=//p' .env)
if [[ :$files: == *:compose.domain.yaml:* ]]; then
    address="http://$host"
    options=(--silent --show-error --noproxy '*' --max-time 10 --resolve "$host:80:$ip" --output /dev/null)
    path='/check/path?one=1&two=2'
    result=$(curl "${options[@]}" -w '%{http_code} %{redirect_url}' "$address$path")
    [[ $result == "308 https://$host$path" ]] || { echo "Неожиданный HTTP-редирект $result" >&2; exit 1; }
    status=$(curl "${options[@]}" -w '%{http_code}' "$address/.well-known/acme-challenge/test-missing")
    [[ $status == 404 ]] || { echo "Для отсутствующего токена HTTP-01 получен HTTP $status" >&2; exit 1; }
    echo "HTTP → HTTPS — 308, неизвестный токен ACME — 404"
fi
for path in /ui /key/generate /team/list /health /docs /openapi.json; do
    check 404 "$path" ''
done
check 401 /v1/models ''
prompt='{"model":"qwen2.5:0.5b","messages":[{"role":"user","content":"Say hello!"}],"stream":false,"max_tokens":12}'
for team in team-a team-b; do
    echo "$team"
    key=$(<".secrets/$team.key")
    check 200 /v1/models "$key"
    jq -e 'any(.data[]; .id == "qwen2.5:0.5b")' "$body" >/dev/null
    check 200 /v1/chat/completions "$key" --data-binary "$prompt"
    jq -e '.choices[0].message.content | length > 0' "$body" >/dev/null
    if [[ ${1:-} == --limits ]]; then
        if [[ $team == team-a ]]; then limit=5; else limit=20; fi
        short=$(jq -c '.max_tokens=1' <<< "$prompt")
        # Первый запрос к модели уже выполнен при проверке содержимого ответа.
        for ((i=2; i<=limit; i++)); do
            check 200 /v1/chat/completions "$key" --data-binary "$short"
        done
        check 429 /v1/chat/completions "$key" --data-binary "$short"
    fi
done

# Проверяем весь путь через Open WebUI с исходным паролем администратора.
if [[ ${1:-} == --login ]]; then
    docker compose config --format json | jq -c '.services["open-webui"].environment |
        {email: .WEBUI_ADMIN_EMAIL, password: .WEBUI_ADMIN_PASSWORD}' > "$body.login"
    check 200 /api/v1/auths/signin '' --data-binary "@$body.login"
    token=$(jq -er '.token' "$body")
    check 200 /api/chat/completions "$token" --data-binary "$prompt"
    jq -e '.choices[0].message.content | length > 0' "$body" >/dev/null
fi
echo "Проверки пройдены"
