#!/usr/bin/env bats
# Проверяет режимы install.sh, повторный запуск и защиту существующих данных.
# Docker и скачивание с GitHub имитируются локально. Сертификаты создаёт OpenSSL.
# Запуск из корня проекта с установленным Bats.
#   bats tests/install.bats
#   bats tests                 — запустить все тесты

# Перед каждым тестом копирует скрипты в новый временный каталог и подменяет
# docker через PATH, чтобы тест не обращался к рабочим контейнерам и секретам.
setup() {
    local root="$BATS_TEST_DIRNAME/.."
    cd "$BATS_TEST_TMPDIR" || return 1
    cp "$root"/{install.sh,.env.example,compose.yaml,compose.domain.yaml,compose.low-memory.yaml} .
    # Не используем реальные сертификаты и конфигурацию Certbot машины с тестами.
    sed -i "s|/etc/letsencrypt|$PWD/system/letsencrypt|g" install.sh
    sed -i "s|/proc/meminfo|$PWD/meminfo|g" install.sh
    echo 'SwapTotal: 0 kB' > meminfo
    cp -R "$root/nginx" "$root/litellm" .
    mkdir -p mcp/app data
    cp "$root"/mcp/{Dockerfile,requirements.txt,connect.py} mcp/
    cp "$root"/mcp/app/*.py mcp/app/
    echo '# Заметка' > data/test.md
    mkdir scripts
    cp "$root"/scripts/*.{sh,py} scripts/
    mkdir bin
    export PATH="$PWD/bin:$PATH"
    cat > bin/curl <<'MOCK'
#!/usr/bin/env bash
# Возвращает архив из временного каталога теста. Любой другой URL — ошибка.
[[ ${!#} == https://codeload.github.com/WhiteK0T/DevOpsAi/tar.gz/refs/heads/main ]] || exit 99
touch "$BATS_TEST_TMPDIR/downloaded"
[[ -z ${NO_DOWNLOAD:-} ]] || exit 22
while (( $# )); do
    if [[ $1 == --output ]]; then
        cp "$BATS_TEST_TMPDIR/main.tar.gz" "$2"
        exit $?
    fi
    shift
done
exit 99
MOCK
    cat > bin/docker <<'MOCK'
#!/usr/bin/env bash
# Имитирует команды Docker, которые вызывает установщик. Файлы в текущем
# каталоге позволяют тесту проверить, какие этапы установки выполнялись.
case "$*" in
    "compose version") [[ -z ${NO_COMPOSE:-} ]] ;;
    info) [[ -z ${NO_DAEMON:-} ]] ;;
    "image inspect devopsai-ollama-cpu:0.40.25") [[ -z ${NO_CPU_IMAGE:-} ]] ;;
    "compose config --quiet") ;;
    "compose up -d --no-deps --wait --wait-timeout 60 nginx")
        [[ $NGINX_SITE == bootstrap.conf && -d .letsencrypt/webroot ]] || exit 99
        touch http-started ;;
    "compose stop nginx") touch http-stopped ;;
    "compose port certbot 80") [[ -n ${OLD_CERTBOT:-} ]] && echo 0.0.0.0:80 ;;
    "compose stop certbot") touch old-certbot-stopped ;;
    "compose run --rm --no-deps --entrypoint certbot certbot certonly --webroot --webroot-path /var/www/certbot "*)
        [[ -e http-started && ! -e http-stopped ]] || exit 99
        [[ -z ${ACME_FAILED:-} ]] || exit 1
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
    "compose exec -T -e MCP_TOKEN open-webui python -")
        [[ -n ${MCP_TOKEN:-} ]] && grep -q 'def merge_connection' && touch mcp-connected ;;
    *) exit 99 ;;
esac
MOCK
    chmod +x bin/docker bin/curl
}

# Собирает локальный аналог архива GitHub и оставляет рядом с точкой запуска
# только один файл. Установщик должен получить все остальные файлы из архива.
standalone() {
    tar -czf main.tar.gz --transform='s|^|DevOpsAi-main/|' \
        install.sh compose.yaml compose.domain.yaml compose.low-memory.yaml .env.example nginx litellm scripts mcp data
    mkdir launch
    cp install.sh launch/install-devopsai.sh
    cd launch || return 1
}

@test "Один файл скачивает проект в ./DevOpsAi, режим 1 запускает локальный стенд" {
    standalone
    run bash install-devopsai.sh <<< $'\n1'
    [ "$status" -eq 0 ]
    [ "$(stat -c %a DevOpsAi)" = 700 ]
    [ "$(stat -c %a DevOpsAi/litellm/config.yaml)" = 644 ]
    [ -x DevOpsAi/scripts/keys.sh ]
    [ -s DevOpsAi/data/test.md ]
    [ -e DevOpsAi/mcp-connected ]
    [ -e DevOpsAi/nginx-tested ]
    grep -Fxq 'COMPOSE_FILE=compose.yaml' DevOpsAi/.env
    [ ! -e DevOpsAi/http-started ]
    grep -Fxq 'LISTEN_IP=127.0.0.1' DevOpsAi/.env
    grep -Fxq 'HTTPS_PORT=8443' DevOpsAi/.env
    [ ! -e .env ]
    [ -z "$(find . -name '.devopsai.*')" ]
}

@test "--download-only работает без Docker и сохраняет пробелы в выбранном пути" {
    standalone
    NO_DAEMON=1 run bash install-devopsai.sh --download-only <<< 'folder/my service'
    [ "$status" -eq 0 ]
    [ -s 'folder/my service/compose.yaml' ]
    [ ! -e 'folder/my service/.env' ]
    [ ! -e 'folder/my service/certs' ]
    [ ! -e 'folder/my service/postgres-started' ]
}

@test "Распаковка сохраняет права существующего пустого каталога" {
    standalone
    for mode in 700 750; do
        mkdir -m "$mode" "private-$mode"
        run bash install-devopsai.sh --download-only <<< "private-$mode"
        [ "$status" -eq 0 ]
        [ "$(stat -c %a "private-$mode")" = "$mode" ]
    done
}

@test "Готовый проект запускается повторно без загрузки и без меню" {
    standalone
    mkdir existing
    run bash install-devopsai.sh <<< $'existing\n1'
    [ "$status" -eq 0 ]
    echo '# локальная правка' >> existing/litellm/config.yaml
    sha256sum existing/.env existing/litellm/config.yaml existing/.secrets/*.key > previous
    NO_DOWNLOAD=1 run bash install-devopsai.sh <<< existing
    [ "$status" -eq 0 ]
    [[ "$output" != *"Выберите режим"* ]]
    sha256sum --check previous
}

@test "Установщик сохраняет посторонний каталог и его скрытые файлы" {
    standalone
    mkdir existing
    echo existing > existing/.env
    run bash install-devopsai.sh <<< existing
    [ "$status" -ne 0 ]
    grep -Fxq existing existing/.env
    [ ! -e "$BATS_TEST_TMPDIR/downloaded" ]
}

@test "Ошибка загрузки и испорченный архив не оставляют частично установленный проект" {
    standalone
    NO_DOWNLOAD=1 run bash install-devopsai.sh --download-only <<< ''
    [ "$status" -ne 0 ]
    [ ! -e DevOpsAi ]
    echo broken > ../main.tar.gz
    run bash install-devopsai.sh --download-only <<< ''
    [ "$status" -ne 0 ]
    [ ! -e DevOpsAi ]
    [ -z "$(find . -name '.devopsai.*')" ]
}

@test "Архив с чужими секретами не используется" {
    echo test-only > .env
    standalone
    tar -czf ../main.tar.gz --transform='s|^|DevOpsAi-main/|' -C .. \
        install.sh compose.yaml compose.domain.yaml compose.low-memory.yaml .env.example .env nginx litellm scripts mcp data
    run bash install-devopsai.sh --download-only <<< ''
    [ "$status" -ne 0 ]
    [[ "$output" == *"локальные настройки"* ]]
    [ ! -e DevOpsAi ]
}

@test "Если утилит нет, скрипт печатает команду для Ubuntu и останавливается" {
    ln -s "$(command -v bash)" bin/bash
    run env PATH="$PWD/bin" ./install.sh
    [ "$status" -eq 1 ]
    [[ "$output" == *"sudo apt-get install -y tar gzip openssl jq"* ]]
    [ ! -e .env ]
}

@test "Режим 2 создаёт сертификат для IP и открывает порт 443" {
    run ./install.sh <<< $'2\n203.0.113.10'
    [ "$status" -eq 0 ]
    grep -Fxq LISTEN_IP=0.0.0.0 .env
    grep -Fxq HTTPS_PORT=443 .env
    grep -Fxq TLS_MODE=selfsigned .env
    grep -Fxq 'COMPOSE_FILE=compose.yaml' .env
    [ ! -e http-started ]
    openssl x509 -in certs/fullchain.pem -noout -checkip 203.0.113.10 | grep -q 'does match'
}

@test "Отмена и некорректный ввод в меню не создают .env" {
    for input in '' 4 2 $'2\n203.0.113.256' $'3\nhttps://host.test' \
                 $'3\n203.0.113.10' $'3\nchat.example.test\nbad@email'; do
        run ./install.sh <<< "$input"
        [ "$status" -ne 0 ]
        [ ! -e .env ]
        [ ! -e postgres-started ]
    done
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
    run ./install.sh --init-env <<< 1
    [ "$status" -eq 0 ]
    grep -Eq '^POSTGRES_PASSWORD=[0-9a-f]{64}$' .env
    [ ! -e certs ]
    [ ! -e postgres-started ]
    [ ! -e services-started ]
    [ ! -e .secrets ]
}

@test "--prepare настраивает TLS и БД, остальные сервисы запускаются вручную" {
    DB_MISSING=1 run ./install.sh --prepare <<< 1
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
    run ./install.sh <<< 1
    [ "$status" -eq 0 ]
    [ "$(stat -c %a .env)" = 600 ]
    [ "$(stat -c %a certs/privkey.pem)" = 600 ]
    grep -Eq '^WEBUI_API_KEY=sk-[0-9a-f]{64}$' .env
    [ -s .secrets/team-a.key ]
    [ -s .secrets/team-b.key ]
    [ "$(stat -c %a .secrets/team-a.key)" = 600 ]
    [ -e nginx-tested ]
    [ -e mcp-connected ]
    grep -Eq '^MCP_TOKEN=[a-f0-9]{64}$' .env
    [ ! -e model-pulled ]
    sha256sum .env certs/*.pem .secrets/*.key > previous
    run ./install.sh
    [ "$status" -eq 0 ]
    sha256sum --check previous
}

@test "Ручной режим не меняет интеграции Open WebUI и сохраняет выбранную папку" {
    sed -e 's/^MCP_AUTO_CONNECT=.*/MCP_AUTO_CONNECT=false/' \
        -e 's|^MCP_DATA_DIR=.*|MCP_DATA_DIR=/srv/notes|' .env.example > .env
    run ./install.sh
    [ "$status" -eq 0 ]
    [ ! -e mcp-connected ]
    grep -Fxq 'MCP_DATA_DIR=/srv/notes' .env
    grep -Eq '^MCP_TOKEN=[a-f0-9]{64}$' .env
}

@test "Опечатка в MCP_AUTO_CONNECT останавливает запуск до изменения подключений" {
    sed 's/^MCP_AUTO_CONNECT=.*/MCP_AUTO_CONNECT=flase/' .env.example > .env
    run ./install.sh
    [ "$status" -ne 0 ]
    [[ "$output" == *"MCP_AUTO_CONNECT=true или false"* ]]
    [ ! -e services-started ]
    [ ! -e mcp-connected ]
}

@test "При обновлении старого .env установщик добавляет настройки MCP" {
    sed '/^MCP_/d' .env.example > .env
    run ./install.sh --init-env
    [ "$status" -eq 0 ]
    grep -Fxq 'MCP_AUTO_CONNECT=true' .env
    grep -Fxq 'MCP_DATA_DIR=./data' .env
    grep -Eq '^MCP_TOKEN=[a-f0-9]{64}$' .env
    grep -Eq '^MCP_UID=[1-9][0-9]*$' .env
    [ ! -e mcp-connected ]
}

@test "В старом .env сохраняется пароль приложения и добавляется администратор" {
    sed -e '/^POSTGRES_ADMIN_PASSWORD=/d' -e 's/^POSTGRES_PASSWORD=.*/POSTGRES_PASSWORD=old-value/' .env.example > .env
    run ./install.sh
    [ "$status" -eq 0 ]
    grep -qx POSTGRES_PASSWORD=old-value .env
    grep -Eq '^POSTGRES_ADMIN_PASSWORD=[0-9a-f]{64}$' .env
    [[ "$output" != *"old-value"* ]]
}

@test "Обычному стенду не нужны swap и CPU-образ, даже при обновлении старого .env" {
    sed '/^LOW_MEMORY=/d' .env.example > .env
    NO_CPU_IMAGE=1 run ./install.sh
    [ "$status" -eq 0 ]
    grep -Fxq 'LOW_MEMORY=false' .env
    grep -Fxq 'COMPOSE_FILE=compose.yaml' .env
    [ -e services-started ]
}

@test "LOW_MEMORY проверяет значение, наличие образа и swap до старта контейнеров" {
    sed 's/^LOW_MEMORY=.*/LOW_MEMORY=typo/' .env.example > .env
    run ./install.sh
    [ "$status" -ne 0 ]
    [[ "$output" == *"LOW_MEMORY=true или false"* ]]
    sed -i 's/^LOW_MEMORY=.*/LOW_MEMORY=true/' .env
    NO_CPU_IMAGE=1 run ./install.sh --prepare
    [ "$status" -ne 0 ]
    [[ "$output" == *"devopsai-ollama-cpu"* ]]
    run ./install.sh
    [ "$status" -ne 0 ]
    [[ "$output" == *"активного swap"* ]]
    [ ! -e certs ]
    [ ! -e postgres-started ]
    [ ! -e services-started ]
    echo 'SwapTotal: 3145724 kB' > meminfo
    run ./install.sh
    [ "$status" -eq 0 ]
    grep -Fxq 'COMPOSE_FILE=compose.yaml:compose.low-memory.yaml' .env
    [ -e services-started ]
}

@test "Лимиты и CPU-образ включаются только по флагу, домен и профиль Certbot сохраняются" {
    local cli
    cli=$(PATH="${PATH#*:}" command -v docker) || skip "Нет клиента Docker"
    "$cli" compose version >/dev/null 2>&1 || skip "Нет плагина Compose"
    run ./install.sh --prepare <<< $'3\nchat.example.test\nops@example.test'
    [ "$status" -eq 0 ]
    sha256sum .letsencrypt/live/chat.example.test/*.pem > previous
    sed -i 's/^LOW_MEMORY=.*/LOW_MEMORY=true/' .env
    echo 'SwapTotal: 3145724 kB' > meminfo
    run ./install.sh --prepare
    [ "$status" -eq 0 ]
    grep -Fxq 'COMPOSE_FILE=compose.yaml:compose.domain.yaml:compose.low-memory.yaml' .env
    # Сверяем RAM и RAM со swap для каждого сервиса. Сумма не выявит перестановку лимитов.
    "$cli" compose config --format json | jq -e '
        def limits_mib: [.mem_limit, .memswap_limit] | map(tonumber / 1048576);
        .services as $s |
        ($s.certbot != null) and ([$s.nginx.ports[].published] | sort) == ["443", "80"] and
        $s.ollama.image == "devopsai-ollama-cpu:0.40.25" and $s.ollama.pull_policy == "never" and
        $s.ollama.environment.OLLAMA_NO_CLOUD == "1" and $s.ollama.environment.LLAMA_ARG_THREADS == "1" and
        $s.ollama.environment.OLLAMA_CONTEXT_LENGTH == "2048" and
        ($s.ollama | limits_mib) == [576, 1024] and
        ($s.litellm | limits_mib) == [1024, 2048] and
        ($s["open-webui"] | limits_mib) == [320, 960] and
        ($s.postgres | limits_mib) == [128, 256] and
        ($s.mcp | limits_mib) == [96, 160] and
        ($s.nginx | limits_mib) == [32, 64]'
    sed -i 's/^LOW_MEMORY=.*/LOW_MEMORY=false/' .env
    NO_CPU_IMAGE=1 run ./install.sh --prepare
    [ "$status" -eq 0 ]
    grep -Fxq 'COMPOSE_FILE=compose.yaml:compose.domain.yaml' .env
    "$cli" compose config --format json | jq -e '
        .services.ollama.image == "ollama/ollama:0.40.25" and
        all(.services[]; .mem_limit == null and .memswap_limit == null)'
    sha256sum --check previous
}

@test "Чужой сертификат не заменяется при несовпадении имени хоста" {
    run ./install.sh <<< 1
    [ "$status" -eq 0 ]
    sha256sum certs/*.pem > previous
    sed -i 's/^PUBLIC_HOST=.*/PUBLIC_HOST=another.invalid/' .env
    run ./install.sh
    [ "$status" -eq 1 ]
    [[ "$output" == *"не соответствует"* ]]
    sha256sum --check previous
}

@test "Режим 3 включает Certbot, повторный запуск сохраняет сертификат" {
    run ./install.sh --prepare <<< $'3\nChat.Example.Test\nops@example.test'
    [ "$status" -eq 0 ]
    grep -Fxq 'PUBLIC_HOST=chat.example.test' .env
    grep -Fxq 'ACME_EMAIL=ops@example.test' .env
    grep -Fxq 'TLS_MODE=letsencrypt' .env
    grep -Fxq 'CERT_DIR=./.letsencrypt/live/chat.example.test' .env
    grep -Fxq 'CERT_ARCHIVE=./.letsencrypt/archive/chat.example.test' .env
    grep -Fxq 'COMPOSE_PROFILES=certbot' .env
    grep -Fxq 'COMPOSE_FILE=compose.yaml:compose.domain.yaml' .env
    grep -Fxq "CERTBOT_UID=$EUID" .env
    [ -e http-started ]
    [ -e http-stopped ]
    [ "$(stat -c %a .letsencrypt/webroot)" = 755 ]
    sha256sum .letsencrypt/live/chat.example.test/*.pem > previous
    run ./install.sh --prepare
    [ "$status" -eq 0 ]
    [[ "$output" == *"каждые 12 часов"* ]]
    sha256sum --check previous
}

@test "Сбой HTTP-01 останавливает временный Nginx и не запускает сервисы" {
    ACME_FAILED=1 run ./install.sh <<< $'3\nchat.example.test\nops@example.test'
    [ "$status" -ne 0 ]
    [ -e http-started ]
    [ -e http-stopped ]
    grep -Fxq 'COMPOSE_PROFILES=' .env
    grep -Fxq 'CERT_DIR=./certs' .env
    [ ! -e postgres-started ]
    [ ! -e services-started ]
}

@test "Системный Certbot в режиме standalone блокирует захват порта 80 даже для другого домена" {
    mkdir -p system/letsencrypt/renewal
    echo '  authenticator = standalone' > system/letsencrypt/renewal/another.test.conf
    sha256sum system/letsencrypt/renewal/*.conf > previous
    run ./install.sh <<< $'3\nchat.example.test\nops@example.test'
    [ "$status" -ne 0 ]
    [[ "$output" == *"Конфликт порта 80"* && "$output" == *"another.test.conf"* ]]
    [ ! -e http-started ]
    [ ! -e postgres-started ]
    [ ! -e services-started ]
    sha256sum --check previous
}

@test "Системный standalone не мешает VPS с IP, где порт 80 не нужен" {
    mkdir -p system/letsencrypt/renewal
    echo 'authenticator = standalone' > system/letsencrypt/renewal/another.test.conf
    run ./install.sh --prepare <<< $'2\n203.0.113.10'
    [ "$status" -eq 0 ]
    [ ! -e http-started ]
}

@test "При обновлении старого стенда освобождается порт Certbot без замены сертификата" {
    run ./install.sh --prepare <<< $'3\nchat.example.test\nops@example.test'
    [ "$status" -eq 0 ]
    sed -i '/^COMPOSE_FILE=/d; /^CERTBOT_UID=/d' .env
    echo 'authenticator = standalone' > .letsencrypt/renewal/chat.example.test.conf
    sha256sum .letsencrypt/live/chat.example.test/*.pem > previous
    OLD_CERTBOT=1 run ./install.sh
    [ "$status" -eq 0 ]
    [ -e old-certbot-stopped ]
    [ -e nginx-tested ]
    grep -Fxq 'COMPOSE_FILE=compose.yaml:compose.domain.yaml' .env
    sha256sum --check previous
}

@test "Домен с готовой парой получает HTTP-редирект без выпуска и запуска Certbot" {
    mkdir certs
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 365 \
        -subj '/CN=chat.example.test' -addext 'subjectAltName=DNS:chat.example.test' \
        -keyout certs/privkey.pem -out certs/fullchain.pem
    sha256sum certs/*.pem > previous
    run ./install.sh <<< $'3\nchat.example.test'
    [ "$status" -eq 0 ]
    grep -Fxq 'COMPOSE_FILE=compose.yaml:compose.domain.yaml' .env
    grep -Fxq 'COMPOSE_PROFILES=' .env
    [ ! -e http-started ]
    sha256sum --check previous
}

@test "Compose публикует порт 80 только у доменного Nginx, webroot доступен ему только для чтения" {
    # Для разбора YAML нужен настоящий плагин Compose. К демону Docker не обращаемся.
    local cli
    cli=$(PATH="${PATH#*:}" command -v docker) || skip "Нет клиента Docker"
    "$cli" compose version >/dev/null 2>&1 || skip "Нет плагина Compose"
    command -v jq >/dev/null || skip "Нет jq"
    run ./install.sh --init-env <<< 1
    [ "$status" -eq 0 ]
    "$cli" compose config --format json | jq -e '
        [.services.nginx.ports[].published] == ["8443"] and (.services.certbot == null)'

    sed -i 's/^PUBLIC_HOST=.*/PUBLIC_HOST=203.0.113.10/; s/^HTTPS_PORT=.*/HTTPS_PORT=443/' .env
    run ./install.sh --init-env
    [ "$status" -eq 0 ]
    "$cli" compose config --format json | jq -e '
        [.services.nginx.ports[].published] == ["443"] and (.services.certbot == null)'

    sed -i 's/^PUBLIC_HOST=.*/PUBLIC_HOST=chat.example.test/; s/^TLS_MODE=.*/TLS_MODE=letsencrypt/
            s/^ACME_EMAIL=.*/ACME_EMAIL=ops@example.test/' .env
    run ./install.sh --prepare
    [ "$status" -eq 0 ]
    "$cli" compose config --format json | jq -e '
        .services as $s |
        ($s.nginx.volumes[] | select(.target == "/var/www/certbot")) as $nginx |
        ($s.certbot.volumes[] | select(.target == "/var/www/certbot")) as $certbot |
        ([$s.nginx.ports[].published] | sort) == ["443", "80"] and
        ($s.certbot.ports // []) == [] and $nginx.source == $certbot.source and
        $nginx.read_only and ($certbot.read_only | not)'
}

@test "Неполная пара сертификата и ключа сохраняется" {
    mkdir certs
    echo incomplete > certs/privkey.pem
    run ./install.sh <<< 1
    [ "$status" -eq 1 ]
    [[ "$output" == *"оба файла"* ]]
    grep -qx incomplete certs/privkey.pem
    [ ! -e certs/fullchain.pem ]
}

@test "Сохранившийся ключ блокирует создание новой пустой базы" {
    mkdir .secrets
    echo test-only > .secrets/team-a.key
    DB_MISSING=1 run ./install.sh <<< 1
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
    NO_MODEL=1 run ./install.sh <<< 1
    [ "$status" -eq 0 ]
    [ -e model-pulled ]
    [ ! -e .secrets/team-a.key ]
    [ -s .secrets/team-b.key ]
    grep -qx test-only .secrets/team-a.revoked
}
