#!/usr/bin/env bats
# Проверяет scripts/swap.sh без sudo и изменения подкачки хоста.
# Запуск из корня проекта — bats tests/swap.bats. Нужны util-linux и Bats.

# Изолируем системные пути и команды. Реальные dd и mkswap работают только
# с временным файлом на 3 МиБ. Ни один swap в тестах не включается.
setup() {
    cd "$BATS_TEST_TMPDIR" || return 1
    mkdir bin units
    touch swaps
    sed -e "s|^file=.*|file=$PWD/swapfile.devopsai|" \
        -e "s|^units=.*|units=$PWD/units|" \
        -e "s|/run/systemd/system|$PWD/units|g; s|/proc/swaps|$PWD/swaps|g" \
        -e 's/^size_mib=.*/size_mib=3/; s/(( EUID == 0 ))/true/' \
        -e "s/0:600:/$EUID:600:/" "$BATS_TEST_DIRNAME/../scripts/swap.sh" > swap.sh
    export PATH="$PWD/bin:$PATH"
    cat > bin/mock <<'MOCK'
#!/usr/bin/env bash
# Имитирует ответ ядра и systemd. Неизвестные команды запрещены.
case "${0##*/} $*" in
    'df -h /') ;;
    'df -B1 --output=avail /') echo "${SPACE:-6442450944}" ;;
    'findmnt -no FSTYPE --target /') echo "${FS:-ext4}" ;;
    'modprobe -n zram') [[ -z ${NO_ZRAM:-} ]] ;;
    'swapon --show') cat swaps ;;
    'systemctl daemon-reload') touch reloaded ;;
    'systemctl is-active --quiet devopsai-zram.service') [[ -e active ]] ;;
    'systemctl enable --now swapfile.devopsai.swap')
        [[ -s units/swapfile.devopsai.swap && -e reloaded && -f swapfile.devopsai ]] || exit 99
        grep -q swapfile.devopsai swaps || echo "$PWD/swapfile.devopsai file 3068 0 10" >> swaps ;;
    'systemctl enable --now devopsai-zram.service')
        [[ -s units/devopsai-zram.service && -e reloaded ]] || exit 99
        touch active
        grep -q zram swaps || echo '/dev/zram0 partition 1048572 0 100' >> swaps ;;
    *) exit 99 ;;
esac
MOCK
    chmod +x bin/mock
    local tool
    for tool in df findmnt modprobe zramctl swapon systemctl; do ln -s mock "bin/$tool"; done
}

@test "Без явного --apply подкачка и автозагрузка не меняются" {
    run bash swap.sh
    [ "$status" -eq 2 ]
    run bash swap.sh --apply --unknown
    [ "$status" -eq 2 ]
    run bash swap.sh --check
    [ "$status" -eq 0 ]
    [ ! -e swapfile.devopsai ]
    [ ! -e reloaded ]
    [ -z "$(ls -A units)" ]
}

@test "При нехватке места или неподдерживаемой ФС файлы не создаются" {
    SPACE=1610612736 run bash swap.sh --apply
    [ "$status" -ne 0 ]
    [[ "$output" == *"свободного места"* ]]
    FS=btrfs run bash swap.sh --apply
    [ "$status" -ne 0 ]
    [[ "$output" == *"btrfs"* ]]
    [ ! -e swapfile.devopsai ]
    [ ! -e reloaded ]
}

@test "Повторный --apply сохраняет заголовок swap, приоритеты и оба юнита автозапуска" {
    run bash swap.sh --apply
    [ "$status" -eq 0 ]
    [ "$(stat -c '%a:%s' swapfile.devopsai)" = 600:3145728 ]
    grep -Fxq 'Priority=10' units/swapfile.devopsai.swap
    grep -Fxq 'WantedBy=swap.target' units/swapfile.devopsai.swap
    grep -Fq 'zramctl --find --size 1G' units/devopsai-zram.service
    grep -Fq 'swapon --priority 100' units/devopsai-zram.service
    grep -Fxq 'WantedBy=multi-user.target' units/devopsai-zram.service
    sha256sum swapfile.devopsai units/* swaps > previous
    SPACE=0 run bash swap.sh --apply
    [ "$status" -eq 0 ]
    sha256sum --check previous
}

@test "Чужой файл, ссылка и чужая служба ZRAM остаются без изменений" {
    echo existing > swapfile.devopsai
    run bash swap.sh --apply
    [ "$status" -ne 0 ]
    grep -Fxq existing swapfile.devopsai
    mv swapfile.devopsai units/devopsai-zram.service
    run bash swap.sh --apply
    [ "$status" -ne 0 ]
    [ ! -e swapfile.devopsai ]
    grep -Fxq existing units/devopsai-zram.service
    ln -s absent swapfile.devopsai
    run bash swap.sh --apply --disk-only
    [ "$status" -ne 0 ]
    [ -L swapfile.devopsai ]
    [ ! -e absent ]
    [ ! -e reloaded ]
}

@test "Отсутствие модуля и чужой ZRAM допускают явный --disk-only" {
    NO_ZRAM=1 run bash swap.sh --apply
    [ "$status" -ne 0 ]
    [[ "$output" == *"--disk-only"* ]]
    echo '/dev/zram0 partition 524284 0 50' > swaps
    run bash swap.sh --apply
    [ "$status" -ne 0 ]
    [ ! -e swapfile.devopsai ]
    NO_ZRAM=1 run bash swap.sh --apply --disk-only
    [ "$status" -eq 0 ]
    [ -f swapfile.devopsai ]
    [ ! -e units/devopsai-zram.service ]
    grep -Fxq '/dev/zram0 partition 524284 0 50' swaps
}

@test "При ошибке записи не остаётся неполного файла или включённого юнита" {
    ln -s mock bin/dd
    run bash swap.sh --apply
    [ "$status" -ne 0 ]
    [ -z "$(find . -name 'swapfile.devopsai*' -print)" ]
    [ ! -e reloaded ]
}
