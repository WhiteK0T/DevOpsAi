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

**При первом запуске оставьте пароли и ключи пустыми.** Скрипт заполнит их автоматически. Если хотите использовать свою почту для входа в чат, укажите её в `WEBUI_ADMIN_EMAIL` до запуска.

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

# LiteLLM запустится вместе с PostgreSQL и Ollama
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
| PostgreSQL, роль и база `litellm` | `POSTGRES_PASSWORD` в `.env` |
| team-a, 5 запросов в минуту | `.secrets/team-a.key` |
| team-b, 20 запросов в минуту | `.secrets/team-b.key` |
| Закрытый ключ TLS | `privkey.pem` в `CERT_DIR` |

### Выдача и отзыв ключа

- `./scripts/keys.sh create analytics 10` выдаёт команде ключ с лимитом 10 запросов в минуту и сохраняет его в `.secrets/analytics.key`.
- `./scripts/keys.sh revoke analytics` отзывает ключ и переименовывает файл в `.secrets/analytics.revoked`.

Для проверки лимитов подождите минуту без запросов и выполните `./scripts/test.sh --limits`. Ожидается HTTP 429 на шестом запросе team-a и на двадцать первом запросе team-b.

## Бэкап и восстановление

`backup.sh` сохраняет дамп PostgreSQL и архив данных Open WebUI в `backups/`. На время архивации чат останавливается. Храните копии `.env`, `.secrets/` и сертификатов отдельно от бэкапа.

```bash
./scripts/backup.sh
backup=$(ls -d backups/*Z | tail -1)
./scripts/restore.sh "$backup" --check
```

`--check` проверяет контрольные суммы, восстанавливает дамп во временную БД и проверяет целостность SQLite.

Если база `litellm` удалена, а PostgreSQL и роль `litellm` сохранились, восстановите её из выбранной копии.

```bash
./scripts/restore.sh "$backup" --db
./scripts/test.sh
```

После восстановления повторно отзовите ключи, отозванные после даты бэкапа. Для восстановления чата остановите Open WebUI и выполните `./scripts/restore.sh "$backup" --webui` с пустым томом и исходным `WEBUI_SECRET_KEY`.
