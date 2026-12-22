#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

usage() {
    echo "Использование: $0 init | create | revoke КОМАНДА" >&2
    exit 2
}

# Управляющий API вызываем из самого контейнера. Секреты не попадают в argv.
manage() {
    docker compose exec -T litellm python -c "$(cat scripts/keys.py)" "$@"
}

issue_key() {
    local team=$1 file=".secrets/$1.key" key
    if [[ -e $file ]]; then
        echo "Ключ уже существует в $file" >&2
        return 1
    fi
    key=$(manage "$2" "$team")
    [[ -n $key ]] || return 0  # Выдача отменена.
    [[ $key == sk-* && $key != *[[:space:]]* ]] || return 1
    (set -o noclobber; printf '%s\n' "$key" > "$file")
    echo "Ключ команды $team сохранён в $file"
}

mkdir -p .secrets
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
    revoke)
        [[ $# == 2 && $2 =~ ^[a-z][a-z0-9-]{0,40}$ ]] || usage
        manage revoke < ".secrets/$2.key"
        mv ".secrets/$2.key" ".secrets/$2.revoked"
        echo "Ключ $2 отозван"
        ;;
    *) usage ;;
esac
