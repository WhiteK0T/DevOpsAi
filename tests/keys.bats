#!/usr/bin/env bats
# Проверяет команду keys.sh check с действующими, отозванными и ограниченными ключами.
# Вместо сетевых запросов тестовая версия curl возвращает заранее заданные ответы.
# Запуск из корня проекта с установленными Bats и jq.
#   bats tests/keys.bats
#   bats tests              — запустить все тесты

# Готовит для каждого теста отдельный каталог с копией keys.sh, примером .env
# и подменой curl, которая позволяет проверить запрос без обращения к сети.
setup() {
    local root="$BATS_TEST_DIRNAME/.."
    cd "$BATS_TEST_TMPDIR" || return 1
    mkdir scripts bin .secrets
    cp "$root/scripts/keys.sh" scripts/
    cp "$root/.env.example" .env
    export PATH="$PWD/bin:$PATH"
    cat > bin/curl <<'MOCK'
#!/usr/bin/env bash
# Вызывается из keys.sh check и выбирает HTTP-ответ по тестовому ключу из stdin.
touch requested
# Ключ передаётся только в заголовке через stdin.
[[ "$*" != *"sk-test"* && "$*" == *"--header @-"* ]] || exit 98
[[ "$*" == *"https://localhost:8443/v1/chat/completions"* ]] || exit 98
read -r header
case "$header" in
    'Authorization: Bearer sk-test-active') printf '{}\n200' ;;
    'Authorization: Bearer sk-test-revoked') printf '{}\n401' ;;
    'Authorization: Bearer sk-test-limited') printf '{}\n429' ;;
    'Authorization: Bearer sk-test-budget') printf '{"error":{"type":"budget_exceeded"}}\n422' ;;
    *) exit 99 ;;
esac
MOCK
    chmod +x bin/curl
}

@test "check предпочитает действующий ключ ранее отозванному" {
    echo sk-test-active > .secrets/team-a.key
    echo sk-test-revoked > .secrets/team-a.revoked
    run ./scripts/keys.sh check team-a
    [ "$status" -eq 0 ]
    [[ "$output" == "HTTP 200"* ]]
    [[ "$output" != *"sk-test"* ]]
}

@test "check читает отозванный ключ и возвращает ошибку для HTTP 401" {
    echo sk-test-revoked > .secrets/team-a.revoked
    run ./scripts/keys.sh check team-a
    [ "$status" -eq 1 ]
    [[ "$output" == "HTTP 401"* ]]
}

@test "check без имени принимает ключ из stdin, не выводит и не сохраняет его" {
    run ./scripts/keys.sh check <<< sk-test-active
    [ "$status" -eq 0 ]
    [[ "$output" == "HTTP 200"* ]]
    [[ "$output" != *"sk-test"* ]]
    [ -z "$(ls -A .secrets)" ]
}

@test "check различает исчерпанный бюджет и ограничение частоты запросов" {
    run ./scripts/keys.sh check <<< sk-test-budget
    [ "$status" -eq 1 ]
    [[ "$output" == "HTTP 422 — бюджет исчерпан" ]]
    run ./scripts/keys.sh check <<< sk-test-limited
    [ "$status" -eq 1 ]
    [[ "$output" == "HTTP 429"* ]]
}

@test "check отклоняет неверный ввод без запроса к модели" {
    run ./scripts/keys.sh check unknown
    [ "$status" -eq 2 ]
    run ./scripts/keys.sh check ../team-a
    [ "$status" -eq 2 ]
    run ./scripts/keys.sh check <<< 'Bearer sk-test-active'
    [ "$status" -eq 2 ]
    run ./scripts/keys.sh check < /dev/null
    [ "$status" -eq 2 ]
    [ ! -e requested ]
}
