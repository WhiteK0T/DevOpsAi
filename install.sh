#!/usr/bin/env bash
# Скачивает и запускает DevOpsAi. Docker и утилиты Ubuntu только проверяет.
# Отдельный файл запустите командой bash install-devopsai.sh. Выберите каталог
# (по умолчанию ./DevOpsAi) и режим доступа. В готовом проекте загрузка пропускается.
#
# Из корня проекта доступны следующие режимы.
#   ./install.sh                  — полная установка и запуск всех сервисов
#   ./install.sh --download-only  — только получить файлы проекта для восстановления
#   ./install.sh --prepare        — подготовка .env, TLS и PostgreSQL для ручного запуска
#   ./install.sh --init-env       — только подготовка .env перед восстановлением из копии
#   ./install.sh --help           — справка по режимам

set -euo pipefail
umask 077

# Выводит причину ошибки в stderr и останавливает установку с кодом 1.
fail() { echo "$*" >&2; exit 1; }

# Читает значение по имени из строки ИМЯ=значение, не исполняя .env как код Bash.
value() { sed -n "s/^$1=//p" .env; }

# Проверяет клиент Docker, плагин Compose и доступ текущего пользователя к демону.
check_docker() {
    command -v docker >/dev/null ||
        fail "Docker не найден. Установите Docker с плагином Compose и повторите запуск."
    docker compose version >/dev/null 2>&1 ||
        fail "Недоступна команда docker compose. Проверьте установку плагина Compose."
    docker info >/dev/null 2>&1 ||
        fail "Нет подключения к Docker. Проверьте запуск демона и права доступа."
    echo "Docker и Docker Compose доступны."
}

# Собирает одну команду для Ubuntu с теми пакетами, которых не хватает на хосте.
check_tools() {
    local tool
    local -a missing=() tools=(curl tar gzip)
    if [[ ${1:-} != --download-only ]]; then tools+=(openssl jq); fi
    for tool in "${tools[@]}"; do
        command -v "$tool" >/dev/null || missing+=("$tool")
    done
    [[ -s /etc/ssl/certs/ca-certificates.crt ]] || missing+=(ca-certificates)
    if (( ${#missing[@]} )); then
        fail "На Ubuntu установите недостающие пакеты и повторите запуск.
sudo apt-get update && sudo apt-get install -y ${missing[*]}"
    fi
}

# Проверяет наличие файлов, которые нужны для запуска и обслуживания стенда.
is_project() {
    local file
    for file in install.sh compose.yaml compose.domain.yaml compose.low-memory.yaml .env.example litellm/config.yaml \
                nginx/{default.conf,http.conf.template,bootstrap.conf,watch-cert.sh} \
                scripts/{keys.py,keys.sh,postgres.sh,renew.sh} \
                scripts/{backup.sh,restore.sh,test.sh} mcp/{Dockerfile,requirements.txt,connect.py} \
                mcp/app/{server,tools,documents}.py; do
        [[ -s $1/$file && -f $1/$file ]] || return 1
    done
}

# Скачивает архив main в соседний временный каталог. Только после проверки
# переносит проект целиком, чтобы при обрыве связи не оставить неполную установку.
download_project() (
    local target=$1 parent tmp
    if [[ -L $target || ( -e $target && ! -d $target ) ]] ||
       [[ -d $target && -n $(ls -A -- "$target") ]]; then
        fail "В $target уже есть другие файлы. Выберите пустой каталог или готовый проект DevOpsAi."
    fi
    parent=$(dirname -- "$target")
    mkdir -p -- "$parent"
    tmp=$(mktemp -d -- "$parent/.devopsai.XXXXXXXX")
    trap 'rm -rf -- "$tmp"' EXIT

    echo "Скачиваем DevOpsAi из GitHub в $target"
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --retry 2 --connect-timeout 15 --max-time 120 --output "$tmp/main.tar.gz" \
        https://codeload.github.com/WhiteK0T/DevOpsAi/tar.gz/refs/heads/main
    # Сам каталог по умолчанию доступен только владельцу. Файлы конфигурации
    # внутри него должны читаться процессами в контейнерах после монтирования.
    mkdir "$tmp/project"
    umask 022
    tar -xzf "$tmp/main.tar.gz" -C "$tmp/project" --strip-components=1 --no-same-owner --no-same-permissions
    is_project "$tmp/project" || fail "В архиве отсутствуют обязательные файлы DevOpsAi."
    [[ -d $tmp/project/data ]] || fail "В архиве нет каталога data с документами MCP."
    # Секреты и сертификаты создаются на сервере или переносятся владельцем стенда.
    if [[ -e $tmp/project/.env || -e $tmp/project/.secrets || -e $tmp/project/certs ||
          -e $tmp/project/.letsencrypt || -n $(find "$tmp/project" -type l -print -quit) ]]; then
        fail "Архив содержит локальные настройки, сертификаты или символические ссылки."
    fi
    if [[ -d $target ]]; then chmod --reference="$target" "$tmp/project"; fi
    mv -T -- "$tmp/project" "$target"
)

# Внутри проекта используем каталог скрипта. Для отдельного установщика
# относительный путь отсчитываем от каталога, из которого его запустили.
select_project() {
    local dir
    dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
    if ! is_project "$dir"; then
        read -r -p "Каталог установки [./DevOpsAi] " dir || fail "Не удалось прочитать путь установки."
        dir=${dir:-./DevOpsAi}
        if [[ $dir == \~/* ]]; then dir="$HOME/${dir:2}"; fi
        if ! is_project "$dir"; then
            download_project "$dir"
        fi
    fi
    cd -- "$dir"
    printf 'Каталог проекта — %s\n' "$PWD"
}

# Принимает четыре десятичных октета от 0 до 255 без ведущих нулей.
valid_ipv4() {
    local octet='(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])'
    [[ $1 =~ ^($octet\.){3}$octet$ ]]
}

# Проверяет полное доменное имя без схемы, порта и пути. Поддерживает имена в Punycode.
valid_domain() {
    local label='[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
    [[ ${#1} -le 253 && $1 =~ ^($label\.)+$label$ && ${1##*.} == *[A-Za-z]* ]]
}

# Запрашивает параметры только при первом запуске. До завершения диалога
# не создаёт .env, чтобы прерванная настройка не выглядела готовой.
configure_env() {
    local mode host tls=selfsigned email=
    echo "Выберите режим запуска"
    echo "  1. Локально — https://localhost:8443"
    echo "  2. VPS с IPv4 — порт 443, самоподписанный сертификат"
    echo "  3. VPS с доменом — порт 443, Let's Encrypt через порт 80"
    read -r -p "Режим [1–3] " mode || fail "Выберите режим запуска или подготовьте .env вручную."
    case $mode in
        1)
            cp .env.example .env
            return
            ;;
        2)
            read -r -p "Публичный IPv4 сервера " host || fail "Не указан IPv4."
            valid_ipv4 "$host" || fail "Укажите IPv4 без схемы и порта, например 203.0.113.10."
            ;;
        3)
            read -r -p "Домен, например chat.example.org " host || fail "Не указан домен."
            host=${host,,}
            valid_domain "$host" || fail "Укажите домен без схемы, порта и пути."
            tls=letsencrypt
            if ! has_cert_files ./certs && ! has_cert_files "/etc/letsencrypt/live/$host" &&
               ! has_cert_files "./.letsencrypt/live/$host"; then
                read -r -p "Электронная почта для Let's Encrypt " email || fail "Не указана почта."
                if [[ ! $email =~ ^[A-Za-z0-9._%+-]+@ ]] || ! valid_domain "${email#*@}"; then
                    fail "Укажите почту, например ops@example.org."
                fi
            fi
            ;;
        *) fail "Выберите 1, 2 или 3." ;;
    esac

    sed -e 's/^LISTEN_IP=.*/LISTEN_IP=0.0.0.0/' -e 's/^HTTPS_PORT=.*/HTTPS_PORT=443/' \
        -e "s/^PUBLIC_HOST=.*/PUBLIC_HOST=$host/" -e "s/^TLS_MODE=.*/TLS_MODE=$tls/" \
        -e "s/^ACME_EMAIL=.*/ACME_EMAIL=$email/" .env.example > .env
}

# Заполняет только пустую строку ИМЯ= в .env. Второй аргумент задаёт префикс ключа.
generate() {
    local name=$1 prefix=${2:-} secret
    if grep -qx "$name=" .env; then
        secret=$(openssl rand -hex 32)
        sed -i -f - .env <<< "s/^$name=$/$name=$prefix$secret/"
    fi
}

# Создаёт .env при необходимости, ограничивает доступ к нему и проверяет
# итоговую конфигурацию Compose без вывода секретов в терминал.
init_env() {
    if [[ ! -e .env ]]; then
        configure_env
    fi
    chmod 600 .env

    # В старых установках был один пароль для сервера и приложения.
    if ! grep -q '^POSTGRES_ADMIN_PASSWORD=' .env; then
        printf '\nPOSTGRES_ADMIN_PASSWORD=\n' >> .env
    fi
    generate POSTGRES_ADMIN_PASSWORD
    generate POSTGRES_PASSWORD
    generate LITELLM_MASTER_KEY sk-
    generate LITELLM_SALT_KEY sk-
    generate WEBUI_SECRET_KEY
    generate WEBUI_ADMIN_PASSWORD
    generate WEBUI_API_KEY sk-
    # Дополняем .env существующего стенда при обновлении.
    local setting uid=$EUID
    for setting in MCP_DATA_DIR=./data MCP_AUTO_CONNECT=true MCP_TOKEN= MCP_UID= \
                   COMPOSE_FILE=compose.yaml CERTBOT_UID= LOW_MEMORY=false; do
        if ! grep -q "^${setting%%=*}=" .env; then printf '\n%s\n' "$setting" >> .env; fi
    done
    generate MCP_TOKEN
    if (( uid == 0 )); then uid=65534; fi
    sed -i "s/^MCP_UID=$/MCP_UID=$uid/" .env
    case ${MCP_AUTO_CONNECT:-$(value MCP_AUTO_CONNECT)} in
        true|false) ;;
        *) fail "Задайте MCP_AUTO_CONNECT=true или false." ;;
    esac
    # docker compose читает COMPOSE_FILE из .env и при последующем ручном запуске.
    # Для локального стенда и IP дополнительный порт не публикуется.
    local files=compose.yaml
    if valid_domain "$(value PUBLIC_HOST)"; then
        files+=:compose.domain.yaml
    fi
    case $(value LOW_MEMORY) in
        true) files+=:compose.low-memory.yaml ;;
        false) ;;
        *) fail "Задайте LOW_MEMORY=true или false в .env." ;;
    esac
    sed -i "s|^COMPOSE_FILE=.*|COMPOSE_FILE=$files|" .env
    docker compose config --quiet
}

# Проверяет ресурсы до запуска контейнеров. Настройка swap выполняется отдельно
# от установщика, а тяжёлый исходный образ Ollama для этого режима на VPS не нужен.
check_low_memory() {
    [[ $(value LOW_MEMORY) == true ]] || return 0
    docker image inspect devopsai-ollama-cpu:0.40.25 >/dev/null 2>&1 ||
        fail "Загрузите devopsai-ollama-cpu:0.40.25 по инструкции LOW-MEMORY.md."
    awk '/^SwapTotal:/ {ok = ($2 > 0)} END {exit !ok}' /proc/meminfo ||
        fail "LOW_MEMORY=true требует активного swap. См. LOW-MEMORY.md."
}

# Даже один файл или битая ссылка в каталоге блокирует выпуск новой пары поверх старой.
has_cert_files() {
    [[ -e $1/fullchain.pem || -L $1/fullchain.pem || -e $1/privkey.pem || -L $1/privkey.pem ]]
}

# По корневому каталогу Certbot и домену записывает в .env оба пути для Nginx.
# Символические ссылки из live ведут к файлам в archive.
use_certbot_dir() {
    local root=$1 host=$2
    [[ -d $root/archive/$host ]] || fail "Не найден архив Certbot для $host"
    sed -i "s|^CERT_DIR=.*|CERT_DIR=$root/live/$host|;s|^CERT_ARCHIVE=.*|CERT_ARCHIVE=$root/archive/$host|" .env
}

# Системный Certbot может занимать порт 80 лишь раз в несколько недель.
# Проверяем настройки всех доменов на VPS, даже если сейчас порт свободен.
check_system_certbot() {
    local dir=/etc/letsencrypt/renewal conf
    [[ -d $dir ]] || return 0
    [[ -r $dir && -x $dir ]] || fail "Не удаётся проверить $dir. Повторите запуск с правами на чтение."
    for conf in "$dir"/*.conf; do
        [[ -f $conf ]] || continue
        [[ -r $conf ]] || fail "Не удаётся проверить $conf. Повторите запуск с правами на чтение."
        if grep -Eq "^[[:space:]]*authenticator[[:space:]]*=[[:space:]]*['\"]?standalone['\"]?([[:space:]#]|$)" "$conf"; then
            fail "Конфликт порта 80. Системный Certbot использует standalone в $conf.
Nginx займёт этот порт постоянно. Настройте продление вручную, проверьте его и повторите установку.
Сертификаты и настройки системного Certbot не изменены."
        fi
    done
}

# Поднимает только Nginx с HTTP-01. После выпуска или ошибки останавливает временную
# конфигурацию. Обычный compose up пересоздаст тот же сервис с HTTPS и сертификатом.
issue_certificate() (
    local host=$1 email=$2
    mkdir -p ./certs ./.letsencrypt
    # Внутри общего каталога нет ключей. Файлы проверки должен читать worker Nginx.
    (umask 022; mkdir -p ./.letsencrypt/webroot)
    sed -i "s/^CERTBOT_UID=.*/CERTBOT_UID=$EUID/" .env
    echo "Запрашиваем сертификат Let's Encrypt для $host через HTTP-01."
    NGINX_SITE=bootstrap.conf docker compose up -d --no-deps --wait --wait-timeout 60 nginx
    trap 'docker compose stop nginx' EXIT
    docker compose run --rm --no-deps --entrypoint certbot certbot \
        certonly --webroot --webroot-path /var/www/certbot \
        --work-dir /tmp/work --logs-dir /tmp/logs \
        --non-interactive --agree-tos --email "$email" --cert-name "$host" -d "$host"
    use_certbot_dir ./.letsencrypt "$host"
    sed -i 's/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=certbot/' .env
)

# Ищет настройки продления для каталога и домена в Compose, systemd или cron.
# Наличие расписания само по себе не подтверждает успешное продление.
renewal_status() {
    local dir=$1 host=$2 timer
    if [[ $(value COMPOSE_PROFILES) == certbot ]]; then
        [[ $dir == "./.letsencrypt/live/$host" && -f ./.letsencrypt/renewal/$host.conf ]] ||
            fail "Профиль certbot предназначен для сертификата, выпущенного этим стендом. Проверьте COMPOSE_PROFILES."
        echo "В Compose настроена проверка продления $host каждые 12 часов."
        return
    fi
    if [[ $dir == "/etc/letsencrypt/live/$host" && -f /etc/letsencrypt/renewal/$host.conf ]]; then
        for timer in certbot.timer snap.certbot.renew.timer; do
            if systemctl is-active --quiet "$timer" 2>/dev/null; then
                echo "Найдены настройки продления $host и активный $timer."
                return
            fi
        done
        if [[ -f /etc/cron.d/certbot ]] && grep -Eq '^[^#].*certbot.*renew' /etc/cron.d/certbot; then
            echo "Найдено задание /etc/cron.d/certbot. Его выполнение не подтверждено."
            return
        fi
    fi
    echo "Автообновление не подтверждено. Проверьте расписание владельца сертификата."
}

# Ищет существующий сертификат и при его отсутствии использует TLS_MODE для выпуска.
# Проверяет имя хоста, соответствие закрытого ключа и срок действия сертификата.
prepare_tls() {
    local host mode dir san check email cert key pub
    host=$(value PUBLIC_HOST)
    mode=$(value TLS_MODE)
    dir=$(value CERT_DIR)
    [[ $host =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ && $host != *..* ]] || fail "Укажите имя хоста или IPv4 в PUBLIC_HOST."
    [[ -n $dir ]] || fail "Укажите CERT_DIR в .env"
    if valid_domain "$host"; then check_system_certbot; fi
    if [[ $host =~ ^[0-9.]+$ ]]; then
        san="IP:$host"
        check=-checkip
    else
        san="DNS:$host"
        check=-checkhost
    fi

    if has_cert_files "$dir"; then
        echo "Используем существующий сертификат в $dir."
        if [[ $dir == "/etc/letsencrypt/live/$host" || $dir == "./.letsencrypt/live/$host" ]]; then
            use_certbot_dir "${dir%/live/*}" "$host"
        fi
    elif has_cert_files "/etc/letsencrypt/live/$host"; then
        use_certbot_dir /etc/letsencrypt "$host"
    elif has_cert_files "./.letsencrypt/live/$host"; then
        use_certbot_dir ./.letsencrypt "$host"
    elif [[ $mode == letsencrypt && $dir == ./certs ]]; then
        email=$(value ACME_EMAIL)
        if ! valid_domain "$host" || [[ $email != ?*@?* ]]; then
            fail "Для Let's Encrypt укажите доменное имя в PUBLIC_HOST и адрес ACME_EMAIL."
        fi
        issue_certificate "$host" "$email"
    elif [[ $mode == selfsigned && $dir == ./certs ]]; then
        mkdir -p "$dir"
        echo "Создаём самоподписанный сертификат для $host на 365 дней."
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 365 -sha256 \
            -subj "/CN=$host" -addext "subjectAltName=$san" \
            -keyout "$dir/privkey.pem" -out "$dir/fullchain.pem"
    else
        fail "Сертификат в $dir не найден. Проверьте CERT_DIR и TLS_MODE."
    fi

    dir=$(value CERT_DIR)
    cert="$dir/fullchain.pem"
    key="$dir/privkey.pem"
    [[ -r $cert && -r $key ]] || fail "Нужны оба файла $cert и $key. Существующие файлы сохранены."
    openssl x509 -in "$cert" -noout -subject -issuer -dates
    renewal_status "$dir" "$host"
    openssl x509 -in "$cert" -noout "$check" "$host" | grep -q 'does match certificate' ||
        fail "Сертификат не соответствует $host"
    pub=$(openssl x509 -in "$cert" -pubkey -noout)
    [[ $(openssl pkey -in "$key" -pubout -passin pass:) == "$pub" ]] || fail "Закрытый ключ не соответствует сертификату"
    openssl x509 -in "$cert" -checkend 0 -noout >/dev/null || fail "Срок сертификата истёк"
    openssl x509 -in "$cert" -checkend 1209600 -noout >/dev/null || echo "До истечения осталось менее 14 дней."
}

# Запускает PostgreSQL и готовит роль и базу litellm. Если сохранились ключи,
# отсутствие базы может означать потерю данных. В этом случае просит восстановить копию.
prepare_db() {
    local exists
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
}

# Вызывает API Open WebUI из контейнера чата. Секрет передаётся через окружение.
connect_mcp() {
    if [[ ${MCP_AUTO_CONNECT:-$(value MCP_AUTO_CONNECT)} == false ]]; then
        echo "Ручное подключение MCP описано в mcp/README.md."
        return
    fi
    MCP_TOKEN="${MCP_TOKEN:-$(value MCP_TOKEN)}" \
        docker compose exec -T -e MCP_TOKEN open-webui python - < mcp/connect.py
}

# Дожидается готовности LiteLLM и Ollama, загружает недостающую модель и
# регистрирует ключи до запуска Open WebUI. В конце проверяет конфигурацию Nginx.
start_services() {
    docker compose up -d --wait --wait-timeout 240 litellm
    if ! docker compose exec -T ollama ollama show qwen2.5:0.5b >/dev/null 2>&1; then
        docker compose exec -T ollama ollama pull qwen2.5:0.5b
    fi
    scripts/keys.sh init
    # В прежней версии порт 80 публиковал Certbot. Освобождаем его до запуска
    # Nginx только в том случае, если старый контейнер этого проекта ещё работает.
    if [[ $(value COMPOSE_PROFILES) == certbot && -n $(docker compose port certbot 80 2>/dev/null || true) ]]; then
        docker compose stop certbot
    fi
    docker compose up -d --wait --wait-timeout 240
    docker compose exec -T nginx nginx -t
    connect_mcp

    echo "Чат доступен по адресу https://$(value PUBLIC_HOST):$(value HTTPS_PORT)/"
    echo "Администратор указан в .env, ключи команд находятся в .secrets/."
}

# Показывает, на каком этапе останавливается каждый режим установки.
usage() {
    echo "Использование: $0 [--download-only | --init-env | --prepare]"
    echo "  --download-only  Получить файлы проекта без создания .env и запуска Docker"
    echo "  --init-env       Подготовить только .env перед восстановлением из копии"
    echo "  --prepare        Подготовить .env, TLS и базу для ручного запуска"
    echo "  Без флагов       Подготовить и запустить весь стенд"
}

if (( $# > 1 )); then usage >&2; exit 2; fi
case ${1:-} in
    --help|-h) usage; exit 0 ;;
    --download-only|--init-env|--prepare|"") ;;
    *) usage >&2; exit 2 ;;
esac

if [[ ${1:-} != --download-only ]]; then check_docker; fi
check_tools "$@"
select_project
if [[ ${1:-} == --download-only ]]; then exit 0; fi
init_env
if [[ ${1:-} == --init-env ]]; then exit 0; fi
check_low_memory
prepare_tls
prepare_db
if [[ ${1:-} == --prepare ]]; then exit 0; fi
start_services
