# DevOpsAi

[Nginx](nginx/default.conf) принимает HTTPS-запросы к чату Open WebUI (`/`) и API LiteLLM (`/v1/`). Оба используют локальную модель `qwen2.5:0.5b` в Ollama. PostgreSQL 18 и админка LiteLLM доступны только внутри сети Docker.

## Подготовка на Ubuntu

Установите Docker с плагином Compose через [WhiteK0T/docker-install](https://github.com/WhiteK0T/docker-install). Скрипт стенда только проверяет их доступность.

```bash
sudo apt-get update
sudo apt-get install -y git bash openssl curl jq
git clone https://github.com/WhiteK0T/DevOpsAi.git
cd DevOpsAi
cp -n .env.example .env
```

## Что менять в .env

**Для локального запуска** оставьте настройки из [.env.example](.env.example). Чат будет доступен на [https://localhost:8443](https://localhost:8443).

**На VPS** откройте `.env` и замените пять строк по одному из примеров ниже. В `PUBLIC_HOST` укажите IP или домен без `https://` и порта. `LISTEN_IP=0.0.0.0` открывает порт на всех IPv4-интерфейсах сервера.

**Для установки с нуля оставьте пароли и ключи пустыми.** Скрипт заполнит их автоматически. Для входа со своей почтой укажите её в `WEBUI_ADMIN_EMAIL` до запуска.

<details>
<summary>Полный пример .env для локального запуска</summary>

```dotenv
LISTEN_IP=127.0.0.1
HTTPS_PORT=8443
PUBLIC_HOST=localhost
TLS_MODE=selfsigned
ACME_EMAIL=
CERT_DIR=./certs
CERT_ARCHIVE=
COMPOSE_PROFILES=

POSTGRES_ADMIN_PASSWORD=
POSTGRES_PASSWORD=
LITELLM_MASTER_KEY=
LITELLM_SALT_KEY=
WEBUI_SECRET_KEY=
WEBUI_ADMIN_EMAIL=admin@example.com
WEBUI_ADMIN_PASSWORD=
WEBUI_API_KEY=
```

</details>

### VPS без домена

Замените `203.0.113.10` публичным IPv4 сервера. Откройте TCP-порт 443. Браузер предупредит о самоподписанном сертификате.

```dotenv
LISTEN_IP=0.0.0.0
HTTPS_PORT=443
PUBLIC_HOST=203.0.113.10
TLS_MODE=selfsigned
ACME_EMAIL=
```

### VPS с доменом

Направьте домен на VPS и откройте TCP-порты 80 и 443. Порт 80 должен быть свободен для Certbot. В `PUBLIC_HOST` впишите свой домен, в `ACME_EMAIL` — контактную почту для Let's Encrypt.

```dotenv
LISTEN_IP=0.0.0.0
HTTPS_PORT=443
PUBLIC_HOST=chat.example.org
TLS_MODE=letsencrypt
ACME_EMAIL=ops@example.org
```

Для нового сертификата Certbot проверяет необходимость продления каждые 12 часов. Если сертификат уже есть, укажите в `CERT_DIR` каталог с `fullchain.pem` и `privkey.pem`. Скрипт проверит файлы без перезаписи. Если ключ доступен только root, запускайте стенд из сессии `sudo -i`.

## Первый запуск

**Если есть бэкап**, сначала [восстановите данные](#бэкап-и-восстановление). При обычном запуске установщик создаст пустую базу.

```bash
./install.sh
docker compose ps
./scripts/test.sh --login
```

Адрес чата появится в конце установки. Для входа возьмите `WEBUI_ADMIN_EMAIL` и `WEBUI_ADMIN_PASSWORD` из `.env`. Регистрация закрыта, пользователей добавляет администратор.

<details>
<summary>Первый запуск вручную без install.sh</summary>

```bash
./scripts/docker.sh
./scripts/init-env.sh
./scripts/tls.sh

# Запустить PostgreSQL и создать роль и базу приложения
./scripts/init-db.sh
docker compose up -d --wait --wait-timeout 240 litellm
docker compose exec -T ollama ollama pull qwen2.5:0.5b
./scripts/keys.sh init

docker compose up -d --wait --wait-timeout 240
docker compose exec -T nginx nginx -t
./scripts/test.sh --login
```

</details>

**Повторный запуск** — `docker compose up -d --wait`. Для остановки с сохранением данных используйте `docker compose down` без флага `-v`.

## Учётные записи и ключи

| Назначение | Где хранится |
|---|---|
| Администратор Open WebUI | `WEBUI_ADMIN_EMAIL` и начальный `WEBUI_ADMIN_PASSWORD` в `.env` |
| Сессии чата и служебный ключ LiteLLM | `WEBUI_SECRET_KEY` и `WEBUI_API_KEY` в `.env` |
| Управление LiteLLM и шифрование настроек | `LITELLM_MASTER_KEY` и `LITELLM_SALT_KEY` в `.env` |
| Администратор PostgreSQL `postgres` | `POSTGRES_ADMIN_PASSWORD` в `.env` |
| Владелец базы `litellm` без прав суперпользователя | `POSTGRES_PASSWORD` в `.env` |
| team-a, 5 запросов в минуту | `.secrets/team-a.key` |
| team-b, 20 запросов в минуту | `.secrets/team-b.key` |
| Закрытый ключ TLS | `privkey.pem` в `CERT_DIR` |

### Выдача и отзыв ключа

- `./scripts/keys.sh create analytics 10` выдаёт команде ключ с лимитом 10 запросов в минуту и сохраняет его в `.secrets/analytics.key`.
- `./scripts/keys.sh revoke analytics` отзывает ключ и переименовывает файл в `.secrets/analytics.revoked`.

Для проверки лимитов подождите минуту без запросов и выполните `./scripts/test.sh --limits`. Ожидается HTTP 429 на шестом запросе team-a и на двадцать первом запросе team-b.

## Бэкап и восстановление

```bash
./scripts/backup.sh
backup=$(ls -d backups/*Z | tail -1)
./scripts/restore.sh "$backup" --check
```

Копия содержит базу LiteLLM (`litellm.dump`), роль владельца (`role.sql`), данные чата (`webui.tar.gz`) и `SHA256SUMS`. На время архивации чат останавливается. `--check` восстанавливает базу в пустом контейнере PostgreSQL, проверяет вход под `litellm` и целостность SQLite.

Храните копию вне VPS. Отдельно сохраните `.env`, `.secrets/` и сертификаты. В копии нет паролей PostgreSQL и их хешей.

При восстановлении скрипт создаёт роль `litellm` с паролем из переменной окружения `POSTGRES_PASSWORD` или из `.env`. Существующую роль он не изменяет, существующую базу не перезаписывает. Повторно отзовите ключи, отозванные после даты копии.

### Новый VPS

После [подготовки сервера](#подготовка-на-ubuntu) перенесите в каталог проекта копию, исходный `.env` и `.secrets/`. Обновите адрес и настройки TLS. Оба пароля PostgreSQL можно оставить пустыми для генерации новых. Укажите дату своей копии.

```bash
backup=backups/20261222T120000Z
./scripts/init-env.sh
./scripts/restore.sh "$backup" --db
./scripts/restore.sh "$backup" --webui
./install.sh
./scripts/test.sh
```

`--webui` требует остановленного Open WebUI, пустого тома и прежнего `WEBUI_SECRET_KEY`.

### Удалена база или весь PostgreSQL в Compose

Если данные чата остались, достаточно `--db`. Скрипт поднимет PostgreSQL даже с пустым томом, восстановит роль и базу и запустит LiteLLM.

```bash
./scripts/restore.sh backups/20261222T120000Z --db
./scripts/test.sh
```

<details>
<summary>Переход с прежнего тома postgres18_data</summary>

Сделайте бэкап до обновления. После обновления выполните `./scripts/init-env.sh`, восстановите базу через `--db` и запустите `./install.sh`. Новый кластер использует том `postgres18_cluster`. Для старой копии без `role.sql` скрипт создаст владельца без прав суперпользователя.

</details>

### Отдельный PostgreSQL без Docker

Из копии достаточно `litellm.dump`, `role.sql` и `SHA256SUMS`. Нужны клиентские утилиты PostgreSQL 18 и доступ администратора к базе `postgres` через `.pgpass` или `PGPASSWORD`. Пример для восстановления без старого `.env` на локальном сервере.

```bash
read -rsp 'Новый пароль litellm: ' POSTGRES_PASSWORD
export POSTGRES_PASSWORD
PGHOST=localhost PGUSER=postgres ./scripts/restore.sh backups/20261222T120000Z --external-db
unset POSTGRES_PASSWORD
```
