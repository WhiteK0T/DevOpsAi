#!/usr/bin/env bash
# Готовит и запускает стенд DevOpsAi. На хосте уже должен работать Docker с Compose.
# Перед первым запуском на VPS укажите адрес и настройки TLS в .env по образцу .env.example.
#
# Из корня проекта выберите один режим.
#   ./install.sh             — полная установка и запуск всех сервисов
#   ./install.sh --prepare   — подготовка .env, TLS и PostgreSQL для ручного запуска
#   ./install.sh --init-env  — только подготовка .env перед восстановлением из копии
#   ./install.sh --help      — справка по режимам

set -euo pipefail
cd "$(dirname "$0")"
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
        cp .env.example .env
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
    docker compose config --quiet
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
        [[ $check == -checkhost && $host == *.* && $email == ?*@?* ]] ||
            fail "Для Let's Encrypt укажите доменное имя в PUBLIC_HOST и адрес ACME_EMAIL."
        echo "Запрашиваем сертификат Let's Encrypt для $host через HTTP-01."
        docker compose run --rm --no-deps --service-ports --entrypoint certbot certbot \
            certonly --standalone --non-interactive --agree-tos --email "$email" \
            --cert-name "$host" -d "$host"
        use_certbot_dir ./.letsencrypt "$host"
        sed -i 's/^COMPOSE_PROFILES=.*/COMPOSE_PROFILES=certbot/' .env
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

# Дожидается готовности LiteLLM и Ollama, загружает недостающую модель и
# регистрирует ключи до запуска Open WebUI. В конце проверяет конфигурацию Nginx.
start_services() {
    docker compose up -d --wait --wait-timeout 240 litellm
    if ! docker compose exec -T ollama ollama show qwen2.5:0.5b >/dev/null 2>&1; then
        docker compose exec -T ollama ollama pull qwen2.5:0.5b
    fi
    scripts/keys.sh init
    docker compose up -d --wait --wait-timeout 240
    docker compose exec -T nginx nginx -t

    echo "Чат доступен по адресу https://$(value PUBLIC_HOST):$(value HTTPS_PORT)/"
    echo "Администратор указан в .env, ключи команд находятся в .secrets/."
}

# Показывает, на каком этапе останавливается каждый режим установки.
usage() {
    echo "Использование: $0 [--init-env | --prepare]"
    echo "  --init-env  Подготовить только .env перед восстановлением из копии"
    echo "  --prepare   Подготовить .env, TLS и базу для ручного запуска"
    echo "  Без флагов  Подготовить и запустить весь стенд"
}

if (( $# > 1 )); then usage >&2; exit 2; fi
case ${1:-} in
    --help|-h) usage; exit 0 ;;
    --init-env|--prepare|"") ;;
    *) usage >&2; exit 2 ;;
esac

check_docker
init_env
if [[ ${1:-} == --init-env ]]; then exit 0; fi
prepare_tls
prepare_db
if [[ ${1:-} == --prepare ]]; then exit 0; fi
start_services
