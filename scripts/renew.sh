#!/bin/sh
set -eu
trap 'exit 0' TERM INT

# Только успешное продление меняет метку в каталоге сертификата.
while :; do
    # RENEWED_LINEAGE передаёт Certbot только при выполнении команды.
    # shellcheck disable=SC2016
    certbot renew --non-interactive --cert-name "$PUBLIC_HOST" \
        --deploy-hook 'date +%s > "$RENEWED_LINEAGE/.nginx-reload"' ||
        echo "Не удалось продлить сертификат $PUBLIC_HOST. Проверьте логи Certbot." >&2
    sleep 43200 &
    wait "$!"
done
