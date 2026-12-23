#!/usr/bin/env bash
# Готовит Ubuntu с systemd для DevOpsAi на VPS с 2 ГиБ RAM.
# Создаёт swap-файл на 3 ГиБ и ZRAM на 1 ГиБ. Установщик этот скрипт не вызывает.
#   sudo ./scripts/swap.sh --check   — проверить хост без изменений
#   sudo ./scripts/swap.sh --apply   — включить swap сейчас и при загрузке
# Добавьте --disk-only к любой команде, если ядро не поддерживает ZRAM.

set -euo pipefail
umask 077

file=/swapfile.devopsai
units=/etc/systemd/system
disk=swapfile.devopsai.swap
ram=devopsai-zram.service
size_mib=3072
reserve_mib=2048

# Прерывает работу до изменения занятых файлов или чужих настроек.
fail() { echo "$*" >&2; exit 1; }

# Имя swap-юнита systemd соответствует абсолютному пути файла.
disk_unit() {
    cat <<EOF
[Unit]
Description=DevOpsAi disk swap

[Swap]
What=$file
Priority=10

[Install]
WantedBy=swap.target
EOF
}

# zramctl выделяет свободное устройство. При ошибке освобождаем только его.
# Двойные знаки доллара передают подстановки из systemd в /bin/sh.
ram_unit() {
    cat <<'EOF'
[Unit]
Description=DevOpsAi ZRAM swap
Before=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=modprobe zram
ExecStart=/bin/sh -ec 'dev=$$(zramctl --find --size 1G); trap "zramctl --reset $$dev" EXIT; mkswap "$$dev"; swapon --priority 100 "$$dev"; trap - EXIT'

[Install]
WantedBy=multi-user.target
EOF
}

# При повторном запуске разрешаем только собственные неизменённые юниты.
check_unit() {
    local path=$units/$1
    [[ ! -L $path ]] || fail "$path — ссылка. Проверьте конфигурацию systemd."
    if [[ -e $path ]] && { [[ ! -f $path ]] || ! "$2" | cmp -s - "$path"; }; then
        fail "Уже существует другой $path."
    fi
}

# Проверяет владельца, режим, размер и заголовок ранее созданного файла.
# Для нового файла на корневой ФС оставляем место под данные и логи Docker.
check_disk() {
    local fs free
    check_unit "$disk" disk_unit
    [[ ! -L $file ]] || fail "$file — ссылка. Создание swap отменено."
    if [[ -e $file ]]; then
        [[ -f $file && $(stat -c '%u:%a:%s' "$file") == "0:600:$((size_mib * 1048576))" &&
           $(blkid -p -s TYPE -o value "$file") == swap &&
           $(blkid -p -s LABEL -o value "$file") == devopsai ]] ||
            fail "$file уже существует и не прошёл проверку. Файл сохранён."
        return
    fi
    fs=$(findmnt -no FSTYPE --target /)
    [[ $fs == ext4 || $fs == xfs ]] || fail "Для swap-файла нужна ext4 или xfs. Обнаружена $fs."
    free=$(df -B1 --output=avail / | tail -1)
    (( free >= (size_mib + reserve_mib) * 1048576 )) ||
        fail "На / требуется 5 ГиБ свободного места (3 ГиБ под swap и 2 ГиБ запаса)."
}

# При наличии чужого ZRAM разрешаем настроить отдельно только дисковый swap.
check_ram() {
    check_unit "$ram" ram_unit
    if ! command -v zramctl >/dev/null || ! modprobe -n zram; then
        fail "ZRAM недоступен. Проверьте модуль zram и утилиту zramctl или добавьте --disk-only."
    fi
    if grep -q '^/dev/zram' /proc/swaps &&
       { [[ ! -f $units/$ram ]] || ! systemctl is-active --quiet "$ram"; }; then
        fail "ZRAM уже используется. Для настройки только файла добавьте --disk-only."
    fi
}

# Записывает весь объём без разреженных участков. Публикует готовый файл
# без перезаписи существующего пути и убирает временный файл при ошибке.
create_disk() (
    [[ ! -e $file ]] || exit 0
    local tmp
    tmp=$(mktemp "$file.XXXXXXXX")
    trap 'rm -f -- "$tmp"' EXIT
    dd if=/dev/zero of="$tmp" bs=1M count="$size_mib" conv=fsync status=progress
    mkswap -L devopsai "$tmp"
    ln -T "$tmp" "$file"
)

# Новые файлы создаёт без перезаписи, существующие уже проверены check_unit.
write_unit() {
    local path=$units/$1
    if [[ ! -e $path ]]; then
        (umask 022; set -C; "$2" > "$path")
    fi
}

# Запускает дисковый swap первым, чтобы он работал и при сбое модуля ZRAM.
apply_swap() {
    create_disk
    write_unit "$disk" disk_unit
    if "$use_ram"; then write_unit "$ram" ram_unit; fi
    systemctl daemon-reload
    systemctl enable --now "$disk"
    awk -v file="$file" '$1 == file {ok=1} END {exit !ok}' /proc/swaps ||
        fail "Не удалось активировать $file."
    if "$use_ram"; then
        systemctl enable --now "$ram"
        grep -q '^/dev/zram' /proc/swaps || fail "Проверьте systemctl status $ram."
    fi
    swapon --show
    free -h
}

if [[ $# -lt 1 || $# -gt 2 || ( $1 != --check && $1 != --apply ) ||
      ( $# == 2 && $2 != --disk-only ) ]]; then
    echo "Использование: sudo $0 --check|--apply [--disk-only]" >&2
    exit 2
fi
use_ram=true
if [[ ${2:-} == --disk-only ]]; then use_ram=false; fi
(( EUID == 0 )) || fail "Запустите скрипт через sudo."
[[ -d /run/systemd/system ]] || fail "Для автозапуска требуется systemd."
df -h /
swapon --show
check_disk
if "$use_ram"; then check_ram; fi
if [[ $1 == --check ]]; then
    echo "Проверка пройдена. Для настройки запустите скрипт с --apply."
else
    apply_swap
fi
