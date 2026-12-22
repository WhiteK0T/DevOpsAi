#!/bin/sh
set -eu
[ "${CERTBOT_PROFILE:-}" = certbot ] || exit 0

# При старте Nginx сам прочитает текущую пару. Далее ждём сигнал от deploy-hook.
marker=/etc/letsencrypt/live/site/.nginx-reload
last=$(cat "$marker" 2>/dev/null || true)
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
