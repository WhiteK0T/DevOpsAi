#!/bin/sh
# Перезагружает конфигурацию Nginx после успешного продления сертификата.
# При запуске через docker compose up -d образ Nginx автоматически выполняет
# этот файл из /docker-entrypoint.d/. Наблюдение работает только с профилем certbot.
# Для проверки работы смотрите журнал из корня проекта.
#   docker compose logs nginx

set -eu
[ "${CERTBOT_PROFILE:-}" = certbot ] || exit 0

# При старте Nginx сам прочитает текущую пару. Далее ждём сигнал от deploy-hook.
marker=/etc/letsencrypt/live/site/.nginx-reload
last=$(cat "$marker" 2>/dev/null || true)
# Фоновый процесс позволяет Nginx завершить запуск. Если проверка или перезагрузка
# не удалась, метка останется необработанной до следующей попытки через 30 секунд.
(
    while sleep 30; do
        [ -s "$marker" ] || continue
        current=$(cat "$marker") || continue
        [ "$current" != "$last" ] || continue
        if nginx -t && nginx -s reload; then
            last=$current
        fi
    done
) </dev/null &
