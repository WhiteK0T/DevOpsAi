#!/usr/bin/env bash
# Управляет виртуальными ключами LiteLLM и проверяет доступ через HTTPS.
# Запускайте из корня проекта при работающем стенде.
#   ./scripts/keys.sh init           — подготовить ключи Open WebUI, team-a и team-b
#   ./scripts/keys.sh create         — ввести имя команды и выбрать ограничения в диалоге
#   ./scripts/keys.sh check team-a   — проверить ключ из .secrets, в том числе после отзыва
#   ./scripts/keys.sh check          — ввести ключ из админки без отображения на экране
#   ./scripts/keys.sh revoke team-a  — отозвать ключ и переименовать файл в team-a.revoked

set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

# При ошибке в аргументах выводит подсказку в stderr и завершает скрипт с кодом 2.
usage() {
    echo "Использование: $0 init | create | check [КОМАНДА] | revoke КОМАНДА" >&2
    exit 2
}

# Запускает keys.py с указанной операцией внутри контейнера LiteLLM.
# Мастер-ключ берётся из окружения контейнера. Ключи для регистрации и отзыва идут через stdin.
manage() {
    docker compose exec -T litellm python -c "$(cat scripts/keys.py)" "$@"
}

# Принимает имя команды и режим init или create. Записывает новый ключ
# в отдельный файл с правами 600. При отмене выдачи файл не создаётся.
issue_key() {
    local team=$1 file=".secrets/$1.key" key
    if [[ -e $file ]]; then
        echo "Ключ уже существует в $file" >&2
        return 1
    fi
    mkdir -p .secrets
    key=$(manage "$2" "$team")
    [[ -n $key ]] || return 0  # Выдача отменена.
    [[ $key == sk-* && $key != *[[:space:]]* ]] || return 1
    (set -o noclobber; printf '%s\n' "$key" > "$file")
    echo "Ключ команды $team сохранён в $file"
}

# Берёт ключ команды из .key или .revoked, а без аргументов читает его из stdin.
# Отправляет один запрос модели через Nginx и возвращает успех только при HTTP 200.
check_key() {
    local key file host port ip cert_dir response status
    if [[ $# -eq 0 ]]; then
        # Ключ из админки вводится без отображения и не попадает в историю команд.
        IFS= read -rs -p 'Вставьте виртуальный ключ LiteLLM и нажмите Enter ' key || true
        if [[ -t 0 ]]; then echo; fi
    elif [[ $# -eq 1 && $1 =~ ^[a-z][a-z0-9-]{0,40}$ ]]; then
        file=".secrets/$1.key"
        if [[ ! -f $file ]]; then file=".secrets/$1.revoked"; fi
        if [[ ! -f $file ]]; then
            echo "Нет ключа для $1. Для ручного ввода запустите $0 check без имени команды." >&2
            exit 2
        fi
        key=$(<"$file")
    else
        usage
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
}

case ${1:-} in
    init)
        [[ $# == 1 ]] || usage
        # При повторной установке не выдаём заново отозванные ключи.
        sed -n 's/^WEBUI_API_KEY=//p' .env | manage webui
        for team in team-a team-b; do
            [[ ! -e .secrets/$team.key && ! -e .secrets/$team.revoked ]] || continue
            issue_key "$team" init </dev/null
        done
        ;;
    create)
        [[ $# == 1 ]] || usage
        while true; do
            printf 'Название команды: ' >&2
            read -r team || exit 1
            [[ $team =~ ^[a-z][a-z0-9-]{0,40}$ && $team != open-webui ]] && break
            echo "Начните с латинской буквы a–z. Допустимы a–z, цифры и дефис, до 41 символа. open-webui зарезервировано." >&2
        done
        issue_key "$team" create
        ;;
    check)
        shift
        check_key "$@"
        ;;
    revoke)
        [[ $# == 2 && $2 =~ ^[a-z][a-z0-9-]{0,40}$ ]] || usage
        manage revoke < ".secrets/$2.key"
        mv ".secrets/$2.key" ".secrets/$2.revoked"
        echo "Ключ $2 отозван"
        ;;
    *) usage ;;
esac
