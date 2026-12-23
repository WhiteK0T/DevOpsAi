#!/bin/sh
# Проверяет необходимость продления сертификата для PUBLIC_HOST каждые 12 часов.
# При активном профиле certbot команда docker compose up -d запускает этот файл
# внутри контейнера Certbot. Домен и каталог сертификатов передаёт Compose.
# Для проверки работы смотрите журнал из корня проекта.
#   docker compose logs certbot

set -eu
trap 'exit 0' TERM INT

# Только успешное продление меняет метку в каталоге сертификата.
while :; do
    # RENEWED_LINEAGE передаёт Certbot только при выполнении команды.
    # shellcheck disable=SC2016
    certbot renew --non-interactive --cert-name "$PUBLIC_HOST" \
        --deploy-hook 'date +%s > "$RENEWED_LINEAGE/.nginx-reload"' ||
        echo "Не удалось продлить сертификат $PUBLIC_HOST. Проверьте логи Certbot." >&2
    # Ожидание через wait позволяет обработать сигнал остановки во время паузы.
    sleep 43200 &
    wait "$!"
done
