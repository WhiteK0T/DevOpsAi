# DevOpsAi

[Nginx](nginx/default.conf) принимает HTTPS-запросы к чату Open WebUI (`/`) и API LiteLLM (`/v1/`). Оба используют локальную модель `qwen2.5:0.5b` в Ollama. PostgreSQL 18 и админка LiteLLM доступны только внутри сети Docker.

[MCP-сервер «Документы»](mcp/README.md) позволяет искать и читать семь заметок в формате Markdown из [data/](data/). После установки «Документы» включены по умолчанию в новых чатах с `qwen2.5:0.5b`. Права на модель сохраняются.

## Установка на Ubuntu

Установите [Docker с плагином Compose](https://github.com/WhiteK0T/docker-install). Для загрузки нужен `curl`. Если его нет, выполните `sudo apt-get update && sudo apt-get install -y curl ca-certificates`. При нехватке других утилит установщик выведет команду для Ubuntu. Пакеты он сам не устанавливает.

**Для VPS с 1 vCPU и 2 ГиБ RAM** начните с [экономного режима](LOW-MEMORY.md). Он включается отдельно для каждого стенда через `LOW_MEMORY=true`.

**Если переносите стенд из бэкапа, начните с [восстановления на новом VPS](#новый-vps).** Обычная установка создаёт пустую базу.

Для нового стенда выполните одну команду. Git не требуется.

```bash
curl -fsSL https://raw.githubusercontent.com/WhiteK0T/DevOpsAi/main/install.sh -o install-devopsai.sh && bash install-devopsai.sh
```

Укажите пустой или новый каталог. Нажмите Enter для `./DevOpsAi`. Установщик скачает архив `main` и предложит выбрать режим.

1. **Локально** — [https://localhost:8443](https://localhost:8443), доступ только с этой машины.
2. **VPS с IP** — введите публичный IPv4 и откройте порт 443. Браузер предупредит о самоподписанном сертификате.
3. **VPS с доменом** — заранее направьте домен на сервер, откройте порты 80 и 443. Введите домен и, если нужен новый сертификат, почту для Let's Encrypt.

Адрес чата появится в конце установки. Логин и пароль администратора находятся в `.env` в полях `WEBUI_ADMIN_EMAIL` и `WEBUI_ADMIN_PASSWORD`. Регистрация закрыта.

Перейдите в каталог проекта и проверьте стенд. В примерах используется путь по умолчанию.

```bash
cd DevOpsAi
docker compose ps
./scripts/test.sh --login
```

В готовом проекте `./install.sh` использует локальные файлы без обновления и пропускает меню, если есть `.env`.

### Только скачать проект

Для ручной настройки или восстановления из копии используйте `--download-only`. Этот режим не создаёт `.env` и не запускает контейнеры.

```bash
curl -fsSL https://raw.githubusercontent.com/WhiteK0T/DevOpsAi/main/install.sh -o install-devopsai.sh && bash install-devopsai.sh --download-only
cd DevOpsAi
```

## Ручная настройка .env

Для нового стенда выполните `cp -n .env.example .env`. Для локального запуска подойдут настройки из [.env.example](.env.example).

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
COMPOSE_FILE=compose.yaml
COMPOSE_PROFILES=
CERTBOT_UID=
LOW_MEMORY=false

POSTGRES_ADMIN_PASSWORD=
POSTGRES_PASSWORD=
LITELLM_MASTER_KEY=
LITELLM_SALT_KEY=
WEBUI_SECRET_KEY=
WEBUI_ADMIN_EMAIL=admin@example.com
WEBUI_ADMIN_PASSWORD=
WEBUI_API_KEY=

MCP_DATA_DIR=./data
MCP_AUTO_CONNECT=true
MCP_TOKEN=
MCP_UID=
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

Направьте A-запись домена на IPv4 VPS. Откройте TCP-порты 80 и 443 для Nginx. В `PUBLIC_HOST` впишите свой домен, в `ACME_EMAIL` — контактную почту для Let's Encrypt.

```dotenv
LISTEN_IP=0.0.0.0
HTTPS_PORT=443
PUBLIC_HOST=chat.example.org
TLS_MODE=letsencrypt
ACME_EMAIL=ops@example.org
```

Установщик добавит [compose.domain.yaml](compose.domain.yaml) в `COMPOSE_FILE` в `.env`. Дальше достаточно обычного `docker compose up -d`. Локально и на VPS с IP порт 80 остаётся свободным для других сервисов.

При первом выпуске Nginx временно обслуживает [HTTP](nginx/http.conf.template). Certbot записывает файл проверки в общую папку `.letsencrypt/webroot`. После выпуска тот же сервис Nginx принимает HTTPS на порту 443. Для обычных HTTP-запросов он возвращает 308 с сохранением пути и параметров. В API сразу используйте HTTPS, чтобы не передать ключ по HTTP.

Certbot проверяет срок каждые 12 часов. После успешного продления Nginx проверяет конфигурацию и перечитывает сертификат в течение 30 секунд. Проверить работу можно через `docker compose logs certbot nginx`.

Если сертификат уже есть, укажите в `CERT_DIR` каталог с `fullchain.pem` и `privkey.pem`. Скрипт проверит файлы без перезаписи. Если ключ доступен только root, запускайте стенд из сессии `sudo -i`.

**Если системный Certbot использует `standalone`**, установщик остановится и покажет файл из `/etc/letsencrypt/renewal/`. Этот режим требует свободного порта 80 даже при продлении другого домена. Вручную настройте совместимый способ продления и проверьте его через `sudo certbot renew --dry-run`. Для старых сертификатов самого проекта в `.letsencrypt/` переход на `webroot` произойдёт при следующем продлении.

После правки `.env` выполните `./install.sh` или запустите сервисы вручную.

Установщик подключит «Документы» к Open WebUI и привяжет их к Qwen. Для [настройки через админку](mcp/README.md#ручное-подключение) задайте `MCP_AUTO_CONNECT=false`. Для своих заметок укажите существующий каталог в `MCP_DATA_DIR`.

<details>
<summary>Первый запуск вручную через Docker Compose</summary>

Флаг `--prepare` проверяет Docker, заполняет `.env`, настраивает TLS и запускает PostgreSQL с ролью и базой `litellm`. Остальные сервисы запустите вручную.

```bash
./install.sh --prepare
docker compose up -d --wait --wait-timeout 240 litellm
docker compose exec -T ollama ollama pull qwen2.5:0.5b
./scripts/keys.sh init

docker compose up -d --wait --wait-timeout 240
docker compose exec -T nginx nginx -t
./scripts/test.sh --login
```

При первом ручном запуске [подключите «Документы» в админке](mcp/README.md#ручное-подключение). Команда `docker compose up` сама не меняет настройки Open WebUI.

</details>

**Повторный запуск** — `docker compose up -d --wait`. Для остановки с сохранением данных используйте `docker compose down` без флага `-v`.

Для проверки скриптов без запуска контейнеров выполните `bats tests`. Понадобится [Bats](https://github.com/bats-core/bats-core).

## Учётные записи и ключи

| Назначение | Где хранится |
|---|---|
| Администратор Open WebUI | `WEBUI_ADMIN_EMAIL` и начальный `WEBUI_ADMIN_PASSWORD` в `.env` |
| Сессии чата и служебный ключ LiteLLM | `WEBUI_SECRET_KEY` и `WEBUI_API_KEY` в `.env` |
| Доступ Open WebUI к «Документам» | `MCP_TOKEN` в `.env` и в настройках подключения Open WebUI |
| Управление LiteLLM и шифрование настроек | `LITELLM_MASTER_KEY` и `LITELLM_SALT_KEY` в `.env` |
| Администратор PostgreSQL `postgres` | `POSTGRES_ADMIN_PASSWORD` в `.env` |
| Владелец базы `litellm` без прав суперпользователя | `POSTGRES_PASSWORD` в `.env` |
| team-a, 5 запросов в минуту | `.secrets/team-a.key` |
| team-b, 20 запросов в минуту | `.secrets/team-b.key` |
| Закрытый ключ TLS | `privkey.pem` в `CERT_DIR` |

### Выдача, проверка и отзыв ключа

Запустите `./scripts/keys.sh create` и введите имя команды. Выберите один или несколько пунктов через запятую, например `1,3,4`. Ограничения действуют на выдаваемый ключ.

1. Запросы в минуту (RPM).
2. Токены в минуту (TPM).
3. Бюджет в USD со сбросом раз в день, неделю, месяц или без сброса.
4. Срок действия в днях.
5. Без ограничений. Выбирается отдельно и требует двух подтверждений.

**Бюджет расходуется при ненулевой цене модели.** Для локальной Qwen тариф по умолчанию выключен. Чтобы включить пример тарифа, раскомментируйте блок `model_info` в [litellm/config.yaml](litellm/config.yaml) и выполните `docker compose restart litellm`.

Для проверки создайте команду `team-c`, выберите пункт `1`, введите `2` и подтвердите выдачу. Выполните три запроса подряд.

```bash
for i in 1 2 3; do ./scripts/keys.sh check team-c; done  # 200, 200, 429
./scripts/keys.sh revoke team-c
./scripts/keys.sh check team-c           # HTTP 401
```

Каждая проверка отправляет один запрос модели. Скрипт читает `.secrets/team-c.key`, после отзыва — `.secrets/team-c.revoked`. Для скрытого ввода ключа из админки запустите `./scripts/keys.sh check` без имени команды. При исчерпании бюджета скрипт покажет `HTTP 422 — бюджет исчерпан`.

<details>
<summary>Выдать или удалить ключ вручную в админке LiteLLM</summary>

На Linux узнайте внутренний адрес контейнера из каталога проекта.

```bash
docker compose exec -T nginx getent hosts litellm
```

Локально откройте `http://IP_КОНТЕЙНЕРА:4000/ui/`. Для VPS подставьте полученный IP в команду на своём компьютере. Оставьте SSH подключённым и откройте [админку через туннель](http://127.0.0.1:4000/ui/).

```bash
ssh -N -L 127.0.0.1:4000:IP_КОНТЕЙНЕРА:4000 user@vps
```

Логин `admin`, пароль — значение `LITELLM_MASTER_KEY` из `.env`. Порт 4000 открывать на VPS не нужно.

1. **Teams → Create Team**. Укажите **Team Name** и выберите `qwen2.5:0.5b` в **Models**. Нажмите **Create Team**.
2. **Virtual Keys → + Create New Key**. Выберите **Service Account**, свою **Team**, задайте **Service Account ID** и выберите модель. Оставьте **Key Type** равным **AI APIs**.
3. **Optional Settings → Rate Limit Settings → Requests per minute Limit (RPM)**. Укажите `2`, нажмите **Create Key** и сразу скопируйте ключ. Он показывается один раз.
4. Для отзыва откройте **Virtual Keys**, нажмите имя ключа в столбце **Key**, затем **⋯ → Delete key**. Введите имя ключа для подтверждения и нажмите **Delete**.

Админка не меняет файлы в `.secrets/`. Для демонстрации выполните `./scripts/keys.sh check team-a` до удаления ключа (HTTP 200) и после (HTTP 401). Проверьте, что `./scripts/keys.sh check team-b` по-прежнему возвращает HTTP 200.

</details>

Для проверки штатных лимитов обоих активных ключей подождите минуту без запросов и выполните `./scripts/test.sh --limits`. Ожидается HTTP 429 на шестом запросе team-a и на двадцать первом запросе team-b.

## Бэкап и восстановление

```bash
./scripts/backup.sh
backup=$(ls -d backups/*Z | tail -1)
./scripts/restore.sh "$backup" --check
```

Копия содержит базу LiteLLM (`litellm.dump`), роль владельца (`role.sql`), данные чата (`webui.tar.gz`) и `SHA256SUMS`. На время архивации чат останавливается. `--check` восстанавливает базу в пустом контейнере PostgreSQL, проверяет вход под `litellm` и целостность SQLite.

Храните копию вне VPS. Данные Open WebUI включают токен подключения MCP. Отдельно сохраните `.env`, `.secrets/`, сертификаты и собственные документы из `MCP_DATA_DIR`. В копии нет паролей PostgreSQL и их хешей.

При восстановлении скрипт создаёт роль `litellm` с паролем из переменной окружения `POSTGRES_PASSWORD` или из `.env`. Существующую роль он не изменяет, существующую базу не перезаписывает. Повторно отзовите ключи, отозванные после даты копии.

### Новый VPS

Установите Docker с Compose и [скачайте проект с флагом `--download-only`](#только-скачать-проект).

Перенесите в выбранный каталог копию, исходный `.env` и `.secrets/`. Обновите адрес и настройки TLS. Оба пароля PostgreSQL можно оставить пустыми для генерации новых. Укажите дату своей копии.

```bash
backup=backups/20261222T120000Z
./install.sh --init-env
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

Сделайте бэкап до обновления. После обновления выполните `./install.sh --init-env`, восстановите базу через `--db` и запустите `./install.sh`. Новый кластер использует том `postgres18_cluster`. Для старой копии без `role.sql` скрипт создаст владельца без прав суперпользователя.

</details>

### Отдельный PostgreSQL без Docker

Из копии достаточно `litellm.dump`, `role.sql` и `SHA256SUMS`. Нужны клиентские утилиты PostgreSQL 18 и доступ администратора к базе `postgres` через `.pgpass` или `PGPASSWORD`. Пример для восстановления без старого `.env` на локальном сервере.

```bash
read -rsp 'Новый пароль litellm: ' POSTGRES_PASSWORD
export POSTGRES_PASSWORD
PGHOST=localhost PGUSER=postgres ./scripts/restore.sh backups/20261222T120000Z --external-db
unset POSTGRES_PASSWORD
```
