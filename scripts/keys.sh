#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

usage() {
    echo "Использование: $0 init | create КОМАНДА RPM | revoke КОМАНДА" >&2
    exit 2
}

# Управляющий API вызываем из самого контейнера. Секреты не попадают в argv.
manage() {
    docker compose exec -T litellm python -c "$(cat scripts/keys.py)" "$@"
}

create() {
    local team=$1 rpm=$2 file=".secrets/$1.key" key
    [[ $team =~ ^[a-z][a-z0-9-]{0,40}$ && $team != open-webui ]] || usage
    [[ $rpm =~ ^[1-9][0-9]{0,6}$ ]] || usage
    if [[ -e $file ]]; then
        echo "Ключ уже существует в $file" >&2
        return 1
    fi
    key=$(manage create "$team" "$rpm" </dev/null)
    [[ $key == sk-* ]] || return 1
    printf '%s\n' "$key" > "$file"
    echo "$team — $rpm запросов в минуту. Ключ в $file"
}

mkdir -p .secrets
case ${1:-} in
    init)
        # При повторной установке не выдаём заново отозванные ключи.
        sed -n 's/^WEBUI_API_KEY=//p' .env | manage webui
        for team in team-a team-b; do
            [[ ! -e .secrets/$team.key && ! -e .secrets/$team.revoked ]] || continue
            if [[ $team == team-a ]]; then create "$team" 5; else create "$team" 20; fi
        done
        ;;
    create)
        [[ $# == 3 ]] || usage
        create "$2" "$3"
        ;;
    revoke)
        [[ $# == 2 && $2 =~ ^[a-z][a-z0-9-]{0,40}$ ]] || usage
        manage revoke < ".secrets/$2.key"
        mv ".secrets/$2.key" ".secrets/$2.revoked"
        echo "Ключ $2 отозван"
        ;;
    *) usage ;;
esac
