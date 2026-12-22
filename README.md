# DevOpsAi

Стенд запускается из одного [compose.yaml](compose.yaml). Локальная Ollama обслуживает `qwen2.5:0.5b`. Внешний ключ провайдера не нужен.

```text
Браузер ── HTTPS ──► Nginx ── / ───► Open WebUI ──┐
API-клиент ─ HTTPS ► Nginx ── /v1/ ───────────────┴─► LiteLLM ─► Ollama
                                                        │
                                                        └─► PostgreSQL
```

[Nginx](nginx/default.conf) завершает TLS и сохраняет префикс `/v1/` для LiteLLM. Заголовки Upgrade и Connection нужны для WebSocket, отключённая буферизация позволяет сразу показывать фрагменты ответа. Встроенный DNS Docker обновляет адреса пересозданных контейнеров.

Чат ходит только в LiteLLM со служебным ключом. У LiteLLM нет опубликованных портов, админка и управление ключами доступны только внутри сети. К сети PostgreSQL подключены только база и LiteLLM. Ollama доступна шлюзу в отдельной сети. Данные этих сервисов и чата живут в именованных томах.

Для [официального образа PostgreSQL 18](https://hub.docker.com/_/postgres#pgdata) том `postgres18_data` смонтирован в `/var/lib/postgresql`. Сам кластер находится в подкаталоге `18/docker`. При переходе с PostgreSQL 17 данные нужно перенести в новый том через `pg_dump` и `pg_restore`.

## Запуск

Если стенд уже настроен, перейдите к [повторному запуску](#повторный-запуск-и-остановка).

### Подготовка к первому запуску

На чистом сервере Ubuntu сначала установите Docker с плагином Compose, например с помощью [WhiteK0T/docker-install](https://github.com/WhiteK0T/docker-install). Для запуска нужен доступ к демону Docker, файлам проекта и закрытому ключу TLS. Для первой загрузки образов и модели понадобится интернет.

Установите недостающие утилиты и скопируйте проект. Если ключи Certbot доступны только root, выполняйте команды на VPS из сессии `sudo -i`.

```bash
sudo apt-get update
sudo apt-get install -y git bash openssl curl jq
git clone https://github.com/WhiteK0T/DevOpsAi.git
cd DevOpsAi
cp -n .env.example .env
```

Отредактируйте `.env` до первого запуска. Используйте формат `ИМЯ=значение` без кавычек, секреты оставьте пустыми.

| Режим | LISTEN_IP | HTTPS_PORT | PUBLIC_HOST | TLS_MODE |
|---|---|---|---|---|
| Тест на текущей машине | 127.0.0.1 | 8443 | localhost | selfsigned |
| VPS с IPv4 | 0.0.0.0 | 443 | IP сервера | selfsigned |
| VPS с доменом | 0.0.0.0 | 443 | chat.example.org | letsencrypt |

Для нового сертификата Let's Encrypt задайте также `ACME_EMAIL`, направьте DNS-записи домена на VPS и обеспечьте доступ по TCP 80 и 443. Для проверки [HTTP-01](https://letsencrypt.org/docs/challenge-types/) Certbot нужен свободный порт 80. При самоподписанном сертификате достаточно HTTPS-порта.

После настройки `.env` выберите один из двух способов запуска. Все команды выполняйте из корня проекта.

### Первый запуск через install.sh

`install.sh` проверяет Docker и Compose, подготавливает секреты и TLS, загружает модель, создаёт ключи LiteLLM и запускает стенд. Повторный вызов сохраняет секреты и данные.

```bash
./install.sh
```

### Первый запуск вручную

На чистом сервере одной команды `docker compose up` недостаточно. Перед стартом чата нужно подготовить сертификат, загрузить модель в том Ollama и зарегистрировать ключи в LiteLLM. Выполняйте шаги по порядку. Если команда завершилась с ошибкой, устраните причину перед следующим шагом.

```bash
# Проверить Docker, создать секреты в .env и подготовить сертификат Nginx
./scripts/docker.sh
./scripts/init-env.sh
./scripts/tls.sh

# Compose запустит PostgreSQL и Ollama как зависимости LiteLLM
docker compose up -d --wait --wait-timeout 240 litellm

# Загрузить модель и создать служебный ключ чата и ключи двух команд
docker compose exec -T ollama ollama pull qwen2.5:0.5b
./scripts/keys.sh init

# Запустить остальные сервисы и проверить конфигурацию Nginx
docker compose up -d --wait --wait-timeout 240
docker compose exec -T nginx nginx -t
```

### Проверка после первого запуска

Для обоих способов запуска проверьте состояние контейнеров, доступ к API с ключами обеих команд и вход в чат.

```bash
docker compose ps
./scripts/test.sh --login
```

Откройте [локальный чат](https://localhost:8443/) или HTTPS-адрес VPS из `PUBLIC_HOST` и `HTTPS_PORT`. Войдите с `WEBUI_ADMIN_EMAIL` и `WEBUI_ADMIN_PASSWORD` из `.env`, выберите модель и отправьте сообщение.

### Повторный запуск и остановка

Если сохранились `.env`, сертификаты, ключи и тома с данными, для повторного запуска достаточно Docker Compose.

```bash
docker compose up -d --wait --wait-timeout 240
docker compose ps
```

Для остановки используйте `docker compose down`. Флаг `-v` удалит тома с базой LiteLLM, данными чата и моделью.

## Сертификаты

Сначала проверяются `fullchain.pem` и `privkey.pem` в `CERT_DIR` (по умолчанию `./certs`), затем каталог `/etc/letsencrypt/live/<домен>` и хранилище Certbot проекта. Для готовой пары проверяются имя или IP, срок действия и соответствие ключа. Неполную или некорректную пару установщик оставит на месте и остановится.

После выпуска нового сертификата Let's Encrypt установщик включает профиль `certbot` в `.env`. Контейнер резервирует порт 80 для HTTP-01 и запускает `certbot renew` каждые 12 часов. [Let's Encrypt рекомендует](https://letsencrypt.org/docs/integration-guide/#when-to-renew) проверять срок продления как минимум дважды в сутки. Это оставляет время на повторные попытки при сбоях сети или DNS.

При успешном продлении [`--deploy-hook`](https://eff-certbot.readthedocs.io/en/stable/using.html#renewing-certificates) обновляет метку рядом с сертификатом. Контейнер Nginx замечает её в течение 30 секунд, проверяет конфигурацию и выполняет плавную перезагрузку. Для просмотра результатов используйте `docker compose logs certbot nginx`.

Для системного Certbot скрипт ищет конфигурацию продления и таймер systemd либо запись cron. Наличие расписания само по себе не подтверждает успешное продление. Проверить его на сервере можно через [пробный запуск Certbot](https://eff-certbot.readthedocs.io/en/stable/using.html#renewing-certificates) командой `certbot renew --cert-name chat.example.org --dry-run`.

При `TLS_MODE=selfsigned` новый сертификат создаётся на 365 дней. Браузер предупредит о недоверенном издателе. Перед добавлением в доверенные сверьте отпечаток на сервере через `openssl x509 -in certs/fullchain.pem -noout -fingerprint -sha256`. На клиент переносите только публичный `fullchain.pem`. Скрипт проверки доверяет указанному сертификату и проверяет имя сервера.

## Учётные записи и секреты

| Назначение | Где искать |
|---|---|
| Администратор Open WebUI, регистрация закрыта | `WEBUI_ADMIN_EMAIL` и начальный `WEBUI_ADMIN_PASSWORD` в `.env` |
| Секрет сессий чата и его служебный ключ LiteLLM | `WEBUI_SECRET_KEY` и `WEBUI_API_KEY` в `.env` |
| Управление LiteLLM и шифрование его настроек | `LITELLM_MASTER_KEY` и `LITELLM_SALT_KEY` в `.env` |
| PostgreSQL, роль и база `litellm` | `POSTGRES_PASSWORD` в `.env` |
| team-a, 5 запросов в минуту | `.secrets/team-a.key` |
| team-b, 20 запросов в минуту | `.secrets/team-b.key` |
| Закрытый ключ TLS | `privkey.pem` в `CERT_DIR` |

Новых пользователей создаёт администратор в Open WebUI. Пароль администратора задаётся при создании первой учётной записи. После смены пароля в интерфейсе запускайте `./scripts/test.sh` без `--login`.

`.env`, `.secrets/`, `certs/`, `.letsencrypt/` и `backups/` исключены из Git. Храните их резервные копии в защищённом месте вне VPS. Вывод `docker compose config` без флага `--quiet` может содержать секреты.

## Ключи и лимиты

Создание и отзыв выполняются из контейнера LiteLLM через внутренний API. Для одной реплики используется один процесс шлюза. Лимиты заданы на виртуальных ключах. Исчерпав лимит, клиент получает HTTP 429.

Для проверки обоих порогов дайте ключам минуту без трафика и запустите `./scripts/test.sh --limits`. Скрипт ожидает HTTP 429 на шестом запросе team-a и на двадцать первом запросе team-b. До сброса счётчиков эти ключи будут недоступны, чат продолжит работать.

```bash
./scripts/keys.sh create analytics 10
```

Пример для локального стенда. Ключ передаётся curl через стандартный ввод. После отзыва повторите запрос с сохранённой в текущем терминале переменной и проверьте HTTP 401.

```bash
key=$(cat .secrets/analytics.key)
check_models() {
    printf 'Authorization: Bearer %s\n' "$key" |
        curl --cacert certs/fullchain.pem -H @- -sS -o /dev/null -w '%{http_code}\n' \
        https://localhost:8443/v1/models
}
check_models
./scripts/keys.sh revoke analytics
check_models
unset key
```

После отзыва файл переименовывается в `.revoked`. При повторной установке отозванные ключи команд не выдаются заново. Управлять доступом можно и при недоступном внешнем HTTPS.

## Резервное копирование и восстановление

```bash
./scripts/backup.sh
backup=$(ls -d backups/*Z | tail -1)
./scripts/restore.sh "$backup" --check
```

`pg_dump` создаёт архив PostgreSQL. На время копирования тома с SQLite и файлами пользователей скрипт останавливает чат и затем запускает его снова. В каталоге с UTC-временем лежат `litellm.dump`, `webui.tar.gz` и `SHA256SUMS`. Секреты из `.env` и `.secrets/` сохраняйте отдельно. Проверка восстанавливает дамп во временную базу, считает ключи и запускает проверку целостности SQLite в отдельном каталоге.

Если база `litellm` удалена, а PostgreSQL и роль `litellm` сохранились, используйте следующие команды.

```bash
./scripts/restore.sh "$backup" --db
./scripts/test.sh
```

Скрипт откажется заменять существующую базу. Восстановление идёт во временную БД, которая получает имя `litellm` после успешной проверки. Затем запускается шлюз. Состояние ключей возвращается к моменту бэкапа. Повторно отзовите ключи, отозванные после этой даты.

Для восстановления чата из архива нужен остановленный Open WebUI и пустой том данных. Используйте `./scripts/restore.sh "$backup" --webui` с исходным `WEBUI_SECRET_KEY`.
