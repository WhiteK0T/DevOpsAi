#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077

value() { sed -n "s/^$1=//p" .env; }
fail() { echo "$*" >&2; exit 1; }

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

present() {
    [[ -e $1/fullchain.pem || -L $1/fullchain.pem || -e $1/privkey.pem || -L $1/privkey.pem ]]
}

use_certbot_dir() {
    dir="$1/live/$host"
    [[ -d $1/archive/$host ]] || fail "Не найден архив Certbot для $host"
    sed -i "s|^CERT_DIR=.*|CERT_DIR=$dir|;s|^CERT_ARCHIVE=.*|CERT_ARCHIVE=$1/archive/$host|" .env
}

renewal_status() {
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

if present "$dir"; then
    echo "Используем существующий сертификат в $dir."
    if [[ $dir == "/etc/letsencrypt/live/$host" || $dir == "./.letsencrypt/live/$host" ]]; then
        use_certbot_dir "${dir%/live/*}"
    fi
elif present "/etc/letsencrypt/live/$host"; then
    use_certbot_dir /etc/letsencrypt
elif present "./.letsencrypt/live/$host"; then
    use_certbot_dir ./.letsencrypt
elif [[ $mode == letsencrypt && $dir == ./certs ]]; then
    email=$(value ACME_EMAIL)
    [[ $check == -checkhost && $host == *.* && $email == ?*@?* ]] ||
        fail "Для Let's Encrypt укажите доменное имя в PUBLIC_HOST и адрес ACME_EMAIL."
    echo "Запрашиваем сертификат Let's Encrypt для $host через HTTP-01."
    docker compose run --rm --no-deps --service-ports --entrypoint certbot certbot \
        certonly --standalone --non-interactive --agree-tos --email "$email" \
        --cert-name "$host" -d "$host"
    use_certbot_dir ./.letsencrypt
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

cert="$dir/fullchain.pem"
key="$dir/privkey.pem"
[[ -r $cert && -r $key ]] || fail "Нужны оба файла $cert и $key. Существующие файлы сохранены."
openssl x509 -in "$cert" -noout -subject -issuer -dates
renewal_status
openssl x509 -in "$cert" -noout "$check" "$host" | grep -q 'does match certificate' ||
    fail "Сертификат не соответствует $host"
pub=$(openssl x509 -in "$cert" -pubkey -noout)
[[ $(openssl pkey -in "$key" -pubout -passin pass:) == "$pub" ]] || fail "Закрытый ключ не соответствует сертификату"
openssl x509 -in "$cert" -checkend 0 -noout >/dev/null || fail "Срок сертификата истёк"
openssl x509 -in "$cert" -checkend 1209600 -noout >/dev/null || echo "До истечения осталось менее 14 дней."
