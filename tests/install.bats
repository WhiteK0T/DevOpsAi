#!/usr/bin/env bats
# Проверяет режимы install.sh, повторный запуск и защиту существующих данных.
# Docker заменён тестовой командой. Сертификаты создаёт локальный OpenSSL.
# Запуск из корня проекта с установленным Bats.
#   bats tests/install.bats
#   bats tests                 — запустить все тесты

# Перед каждым тестом копирует скрипты в новый временный каталог и подменяет
# docker через PATH, чтобы тест не обращался к рабочим контейнерам и секретам.
setup() {
    local root="$BATS_TEST_DIRNAME/.."
    cd "$BATS_TEST_TMPDIR" || return 1
    cp "$root/install.sh" "$root/.env.example" .
    mkdir scripts
    cp "$root"/scripts/*.{sh,py} scripts/
    mkdir bin
    export PATH="$PWD/bin:$PATH"
    cat > bin/docker <<'MOCK'
#!/usr/bin/env bash
# Имитирует команды Docker, которые вызывает установщик. Файлы в текущем
# каталоге позволяют тесту проверить, какие этапы установки выполнялись.
case "$*" in
    "compose version") [[ -z ${NO_COMPOSE:-} ]] ;;
    info) [[ -z ${NO_DAEMON:-} ]] ;;
    "compose config --quiet") ;;
    "compose run --rm --no-deps --service-ports --entrypoint certbot certbot certonly "*)
        # Имитируем каталоги Certbot без обращения к Let's Encrypt.
        host=${!#}
        [[ $host == chat.example.test ]] || exit 99
        cd .letsencrypt || exit 1
        mkdir -p "live/$host" "archive/$host" renewal
        touch "renewal/$host.conf"
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
            -subj "/CN=$host" -addext "subjectAltName=DNS:$host" \
            -keyout "archive/$host/privkey1.pem" -out "archive/$host/fullchain1.pem" || exit 1
        ln -s "../../archive/$host/privkey1.pem" "live/$host/privkey.pem"
        ln -s "../../archive/$host/fullchain1.pem" "live/$host/fullchain.pem" ;;
    "compose up -d --wait --wait-timeout 240 postgres") touch postgres-started ;;
    "compose up -d --wait"*) touch services-started ;;
    "compose exec "*'SELECT EXISTS (SELECT FROM pg_database'*)
        if [[ -n ${DB_MISSING:-} ]]; then echo f; else echo t; fi ;;
    "compose exec "*'FROM pg_roles'*) echo t ;;
    "compose exec "*'createdb --owner=litellm litellm') touch database-created ;;
    "compose exec -T ollama ollama show "*) [[ -z ${NO_MODEL:-} ]] ;;
    "compose exec -T ollama ollama pull "*) touch model-pulled ;;
    "compose exec -T litellm python -c "*' webui') cat >/dev/null ;;
    "compose exec -T litellm python -c "*' init team-'*) echo "sk-test-${!#}" ;;
    "compose exec -T nginx nginx -t") touch nginx-tested ;;
    *) exit 99 ;;
esac
MOCK
    chmod +x bin/docker
}

@test "Без Docker установщик останавливается и не создаёт .env" {
    mkdir no-docker
    ln -s "$(command -v bash)" no-docker/bash
    ln -s "$(command -v dirname)" no-docker/dirname
    run env PATH="$PWD/no-docker" ./install.sh
    [ "$status" -eq 1 ]
    [[ "$output" == *"Docker не найден"* ]]
    [ ! -e .env ]
}

@test "Неверные флаги не запускают установку" {
    run ./install.sh --unknown
    [ "$status" -eq 2 ]
    run ./install.sh --init-env --prepare
    [ "$status" -eq 2 ]
    [ ! -e .env ]
}

@test "--init-env готовит секреты для восстановления без TLS и контейнеров" {
    run ./install.sh --init-env
    [ "$status" -eq 0 ]
    grep -Eq '^POSTGRES_PASSWORD=[0-9a-f]{64}$' .env
    [ ! -e certs ]
    [ ! -e postgres-started ]
    [ ! -e services-started ]
    [ ! -e .secrets ]
}

@test "--prepare настраивает TLS и БД, остальные сервисы запускаются вручную" {
    DB_MISSING=1 run ./install.sh --prepare
    [ "$status" -eq 0 ]
    [ -s certs/fullchain.pem ]
    [ -e postgres-started ]
    [ -e database-created ]
    [ ! -e services-started ]
    [ ! -e .secrets ]
}

@test "Остановка до создания .env, если нет плагина Compose" {
    NO_COMPOSE=1 run ./install.sh
    [ "$status" -ne 0 ]
    [[ "$output" == *"docker compose"* ]]
    [ ! -e .env ]
}

@test "Недоступный Docker не приводит к созданию секретов" {
    NO_DAEMON=1 run ./install.sh
    [ "$status" -ne 0 ]
    [[ "$output" == *"демон"* ]]
    [ ! -e .env ]
}

@test "Повторный запуск сохраняет секреты и TLS-сертификат" {
    run ./install.sh
    [ "$status" -eq 0 ]
    [ "$(stat -c %a .env)" = 600 ]
    [ "$(stat -c %a certs/privkey.pem)" = 600 ]
    grep -Eq '^WEBUI_API_KEY=sk-[0-9a-f]{64}$' .env
    [ -s .secrets/team-a.key ]
    [ -s .secrets/team-b.key ]
    [ "$(stat -c %a .secrets/team-a.key)" = 600 ]
    [ -e nginx-tested ]
    [ ! -e model-pulled ]
    sha256sum .env certs/*.pem .secrets/*.key > previous
    run ./install.sh
    [ "$status" -eq 0 ]
    sha256sum --check previous
}

@test "В старом .env сохраняется пароль приложения и добавляется администратор" {
    sed -e '/^POSTGRES_ADMIN_PASSWORD=/d' -e 's/^POSTGRES_PASSWORD=.*/POSTGRES_PASSWORD=old-value/' .env.example > .env
    run ./install.sh
    [ "$status" -eq 0 ]
    grep -qx POSTGRES_PASSWORD=old-value .env
    grep -Eq '^POSTGRES_ADMIN_PASSWORD=[0-9a-f]{64}$' .env
    [[ "$output" != *"old-value"* ]]
}

@test "Чужой сертификат не заменяется при несовпадении имени хоста" {
    run ./install.sh
    [ "$status" -eq 0 ]
    sha256sum certs/*.pem > previous
    sed -i 's/^PUBLIC_HOST=.*/PUBLIC_HOST=another.invalid/' .env
    run ./install.sh
    [ "$status" -eq 1 ]
    [[ "$output" == *"не соответствует"* ]]
    sha256sum --check previous
}

@test "Certbot подключает архив и профиль продления, повторный запуск сохраняет сертификат" {
    sed -e 's/^PUBLIC_HOST=.*/PUBLIC_HOST=chat.example.test/' \
        -e 's/^TLS_MODE=.*/TLS_MODE=letsencrypt/' \
        -e 's/^ACME_EMAIL=.*/ACME_EMAIL=ops@example.test/' .env.example > .env
    mkdir .letsencrypt
    run ./install.sh --prepare
    [ "$status" -eq 0 ]
    grep -Fxq 'CERT_DIR=./.letsencrypt/live/chat.example.test' .env
    grep -Fxq 'CERT_ARCHIVE=./.letsencrypt/archive/chat.example.test' .env
    grep -Fxq 'COMPOSE_PROFILES=certbot' .env
    sha256sum .letsencrypt/live/chat.example.test/*.pem > previous
    run ./install.sh --prepare
    [ "$status" -eq 0 ]
    [[ "$output" == *"каждые 12 часов"* ]]
    sha256sum --check previous
}

@test "Неполная пара сертификата и ключа сохраняется" {
    mkdir certs
    echo incomplete > certs/privkey.pem
    run ./install.sh
    [ "$status" -eq 1 ]
    [[ "$output" == *"оба файла"* ]]
    grep -qx incomplete certs/privkey.pem
    [ ! -e certs/fullchain.pem ]
}

@test "Сохранившийся ключ блокирует создание новой пустой базы" {
    mkdir .secrets
    echo test-only > .secrets/team-a.key
    DB_MISSING=1 run ./install.sh
    [ "$status" -eq 1 ]
    [[ "$output" == *"restore.sh"* ]]
    [ ! -e database-created ]
}

@test "Некорректный адрес не попадает в сертификат" {
    sed 's|^PUBLIC_HOST=.*|PUBLIC_HOST=https://example.com:8443|' .env.example > .env
    run ./install.sh
    [ "$status" -eq 1 ]
    [[ "$output" == *"PUBLIC_HOST"* ]]
    [ ! -d certs ]
}

@test "Отозванный ключ не выпускается заново, отсутствующая модель загружается" {
    mkdir .secrets
    echo test-only > .secrets/team-a.revoked
    NO_MODEL=1 run ./install.sh
    [ "$status" -eq 0 ]
    [ -e model-pulled ]
    [ ! -e .secrets/team-a.key ]
    [ -s .secrets/team-b.key ]
    grep -qx test-only .secrets/team-a.revoked
}
