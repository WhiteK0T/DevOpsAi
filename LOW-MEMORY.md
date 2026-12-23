# VPS с 1 vCPU и 2 ГиБ RAM

Режим рассчитан на один запрос к `qwen2.5:0.5b` за раз. На остальных машинах оставьте `LOW_MEMORY=false`. Для новой установки сначала [скачайте проект без запуска](README.md#только-скачать-проект) и подготовьте `.env`. Для действующего стенда сохраните его `.env`, ключи и сертификаты.

**Если экономный режим уже включён**, перенесите обновлённый [compose.low-memory.yaml](compose.low-memory.yaml) в каталог стенда и выполните `./install.sh`. При пересоздании контейнеров Compose применит лимиты из файла. Изменения через `docker update` действуют только для текущего контейнера.

## 1. Передать CPU-образ и обновить файлы

На рабочей машине из корня проекта запустите команды ниже. Здесь `tdev` — SSH-псевдоним VPS. Для действующего стенда первая команда покажет каталог установки. Если он отличается от `~/DevOpsAi`, замените путь в примерах.

```bash
ssh -T tdev 'sudo -n docker inspect -f "{{index .Config.Labels \"com.docker.compose.project.working_dir\"}}" devopsai-nginx-1'
```

Если на VPS осталось всего несколько сотен МиБ доступной памяти и подкачки нет, перед загрузкой образа можно временно остановить самые тяжёлые сервисы. Чат и API станут недоступны до шага 4.

```bash
ssh -T tdev 'sudo -n docker stop devopsai-ollama-1 devopsai-open-webui-1 devopsai-litellm-1'
```

Если на рабочей машине есть готовый архив, передайте его прямо в Docker на VPS.

```bash
ssh -T tdev 'sudo -n docker image load' < .artifacts/devopsai-ollama-cpu-0.40.25-amd64.tar.gz
```

<details>
<summary>Если архива нет, собрать и передать образ с рабочей машины</summary>

Собирайте образ на **машине x86-64 со свободным местом**. Для сборки нужен полный образ Ollama. На VPS передаётся только результат. Если тег уже есть локально, сборку можно пропустить.

```bash
set -o pipefail
docker build -t devopsai-ollama-cpu:0.40.25 ollama
docker image save devopsai-ollama-cpu:0.40.25 | gzip -1 | ssh -T tdev 'sudo -n docker image load'
```

</details>

Для обновления стенда из предыдущей версии передайте изменившиеся файлы. Сохраните локальные правки в этих файлах, если вносили их на VPS. Для установки от root используйте `sudo -n tar -xzf - -C /путь/к/DevOpsAi` в правой части команды.

```bash
tar -czf - install.sh .env.example compose.low-memory.yaml scripts/swap.sh scripts/test.sh LOW-MEMORY.md |
  ssh -T tdev 'cd "$HOME/DevOpsAi" && tar -xzf -'
```

## 2. Освободить место на действующем VPS

Войдите через `ssh tdev` и перейдите в каталог проекта. Запускайте команды от того же пользователя, что при установке. Если проект установлен от root, выполните `sudo -i` и перейдите в каталог по полному пути.

```bash
cd ~/DevOpsAi
docker image inspect devopsai-ollama-cpu:0.40.25 --format '{{.Os}}/{{.Architecture}} {{.Size}}'
docker compose ps -a
df -h /
```

Продолжайте, если загружен образ `linux/amd64` и видите свой стенд. При первой установке пропустите остановку и удаление. Если уже свободно 5 ГиБ или больше, старый образ можно оставить.

```bash
docker compose stop
docker compose rm -f ollama
docker image rm ollama/ollama:0.40.25
df -h /
```

Команды сохраняют тома с моделью, PostgreSQL и историей чатов. Если Docker сообщает, что образ занят, проверьте `docker ps -a --filter ancestor=ollama/ollama:0.40.25`. Не используйте принудительное удаление образа или `down -v`.

## 3. Настроить подкачку вручную

На VPS первый запуск только проверяет хост. Второй создаёт на ext4 или XFS файл `/swapfile.devopsai` на 3 ГиБ с правами `600`, оставляя 2 ГиБ запаса. [ZRAM](https://docs.kernel.org/admin-guide/blockdev/zram.html) хранит до 1 ГиБ данных в сжатом виде в оперативной памяти и имеет приоритет 100, дисковый swap — 10.

```bash
sudo ./scripts/swap.sh --check
sudo ./scripts/swap.sh --apply
swapon --show
free -h
```

При отсутствии модуля ZRAM добавьте `--disk-only` к обеим командам скрипта. После перезагрузки проверьте `swapon --show`. За автозапуск отвечают `swapfile.devopsai.swap` и `devopsai-zram.service` в `/etc/systemd/system/`. Скрипт не правит `/etc/fstab` и не отключает существующую подкачку.

## 4. Включить режим и проверить

В каталоге проекта на VPS измените одну настройку в существующем `.env`. Установщик сам добавит [compose.low-memory.yaml](compose.low-memory.yaml) в `COMPOSE_FILE` и сохранит настройки домена.

```bash
./install.sh --init-env
sed -i 's/^LOW_MEMORY=.*/LOW_MEMORY=true/' .env
./install.sh
docker compose ps
docker stats --no-stream
./scripts/test.sh --login
docker compose exec -T open-webui python - < mcp/tests/chat.py
```

Дождитесь готовности сервисов. На одном ядре старт LiteLLM может занять несколько минут. Для `--login` нужны оба действующих ключа команд и актуальный пароль администратора в `.env`. Последняя команда проверяет вызов поиска и чтения «Документов» в двух временных чатах.

Проверьте [лимиты памяти](https://docs.docker.com/engine/containers/resource_constraints/) работающих контейнеров. Команда выводит имя, RAM и RAM вместе со swap в МиБ.

```bash
docker inspect $(docker compose ps -q ollama litellm) | jq -r '
  .[] | [.Config.Labels["com.docker.compose.service"],
         .HostConfig.Memory / 1048576, .HostConfig.MemorySwap / 1048576] | @tsv'
```

Для Ollama ожидается `576 1024`, для LiteLLM — `1024 2048`. LiteLLM нужен запас RAM при холодном старте. Сумма лимитов RAM шести сервисов составляет 2176 МиБ. Контейнеры расходуют память по мере необходимости, поэтому на VPS с 2 ГиБ RAM оставьте подкачку включённой.

У Ollama один поток генерации, контекст 2048 токенов, выгрузка через 30 секунд простоя. Длинные документы могут попасть в контекст лишь частично.

Если SSH начинает тормозить, остановите Ollama из второго терминала рабочей машины.

```bash
ssh -T tdev 'sudo -n docker stop devopsai-ollama-1'
```

Для возврата к обычному режиму на машине с достаточным объёмом RAM и диска задайте `LOW_MEMORY=false` и запустите `./install.sh`. Docker загрузит полный образ, если его удалили. Настроенная на хосте подкачка сохранится.
