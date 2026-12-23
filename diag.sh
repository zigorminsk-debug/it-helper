#!/usr/bin/env bash
# Находит сбои на сервере Linux, называет вероятную причину и порядок ремонта.
# Только читает, ничего не меняет. Нужны bash 4.2+ и права root: sudo bash diag.sh
#
#   --days N      за сколько дней читать журналы, по умолчанию 14, можно дробное: 0.5
#   --seconds N   сколько секунд измерять нагрузку, по умолчанию 10
#   --json        вывести JSON, его собирает в отчёт diag.ps1 -Linux пользователь@сервер
#
# Код выхода: 0 — в порядке, 1 — есть важное, 2 — есть срочное.
#
# Новое правило для журнала ядра: допишите вызов rule в check_kernel по образцу соседних.
# Диск может быть переполнен, поэтому скрипт не создаёт временных файлов, в том числе через << и <<<.
# shellcheck disable=SC1091,SC1112,SC2015,SC2016

BUILD=0   # номер сборки подставляет build.ps1
TABLES_CHECKED=2026-12-22   # когда сверяли сроки поддержки

# Конец поддержки по данным endoflife.date: дистрибутив, версия, дата.
END_OF_SUPPORT='
debian 9 2022-07-01
debian 10 2024-06-30
debian 11 2026-08-31
debian 12 2028-06-30
debian 13 2030-06-30
ubuntu 16.04 2021-04-02
ubuntu 18.04 2023-05-31
ubuntu 20.04 2025-05-31
ubuntu 22.04 2027-06-01
ubuntu 24.04 2029-05-31
ubuntu 26.04 2031-05-29
centos 7 2024-06-30
centos 8 2021-12-31
stream 8 2024-05-31
stream 9 2027-05-31
stream 10 2030-05-31
rhel 7 2024-06-30
rhel 8 2029-05-31
rhel 9 2032-05-31
rhel 10 2035-05-31
sles 12.5 2024-10-31
sles 15.5 2024-12-31
sles 15.6 2025-12-31
sles 15.7 2031-07-31
sles 16.0 2027-11-30
sles 16.1 2028-11-30
opensuse-leap 15.6 2026-04-30
opensuse-leap 16.0 2027-10-31
opensuse-leap 16.1 2028-11-30
proxmox 7 2024-07-31
proxmox 8 2026-08-31
'

# Что обычно занимает место и как это убрать.
HOGS='
/var/log/journal|журнал systemd. `journalctl --vacuum-size=500M`
/var/log|журналы. Проверьте logrotate. Открытый журнал не удаляйте, а обнулите: `truncate -s 0 ФАЙЛ`
/var/lib/docker|образы и тома Docker. `docker system df`, затем `docker image prune -a`: удалит образы, которые не используются
/var/cache|кэш пакетов. `apt clean` или `dnf clean all`
/var/lib/mysql|базы MySQL. Проверьте двоичные журналы: `SHOW BINARY LOGS`
/var/lib/postgresql|базы PostgreSQL. Папка pg_wal растёт из-за забытого слота репликации или сбоя архивации
/var/lib/pgsql|базы PostgreSQL. Папка pg_wal растёт из-за забытого слота репликации или сбоя архивации
/var/crash|дампы сбоев. Удалите после разбора
/var/spool|очереди почты и печати
/tmp|временные файлы. Удалите старые
/root|домашняя папка root: копии и выгрузки
/home|домашние папки пользователей
/boot|старые ядра. `apt autoremove --purge` или `dnf remove --oldinstallonly`
'

KEY_UNITS='^(nginx|apache2|httpd|haproxy|keepalived|mysql|mysqld|mariadb|postgresql|redis|mongod|clickhouse|elasticsearch|rabbitmq|kafka|docker|containerd|kubelet|ssh|sshd|named|bind9|unbound|dnsmasq|isc-dhcp|kea|postfix|dovecot|exim4|smbd|nmbd|winbind|nfs-server|sssd|php.*fpm|srv1cv8|pve|corosync|pacemaker|ceph|libvirtd|zabbix|NetworkManager|systemd-networkd|systemd-resolved|firewalld|cron|crond)'
IDLE_UNITS='^(fwupd-refresh|motd-news|apt-news|esm-cache|ua-timer|ubuntu-advantage|ubuntu-pro|kdump|systemd-networkd-wait-online|NetworkManager-wait-online|dnf-makecache|man-db|plocate-updatedb|systemd-modules-load|vboxadd)'

have() { command -v "$1" >/dev/null 2>&1; }
num() { [[ $1 =~ ^[0-9]+$ ]] && echo "$1" || echo 0; }
first() { sed -n "1,$1p"; }   # как head, но читает всё: без ошибок «Broken pipe» при запуске из планировщика
lines() { [[ $1 ]] && printf '%s\n' "$1" | wc -l || echo 0; }
day() { date -d "@$1" +%d.%m.%Y; }
days_to() { echo $(( ($(date -ud "$(date -d "@$1" +%F)" +%s) - $(date -ud "$(date -d "@$NOW" +%F)" +%s)) / 86400 )); }   # 0 — сегодня, меньше нуля — прошло
when() { local d; d=$(date -d "@${1%.*}" +%d.%m); if [[ $d == "$TODAY" ]]; then date -d "@${1%.*}" 'сегодня в %H:%M' 2>/dev/null || date -d "@${1%.*}" '+сегодня в %H:%M'; else date -d "@${1%.*}" '+%d.%m в %H:%M'; fi; }
span() { if (( PERIOD >= 86400 )); then echo "$(( (PERIOD + 43200) / 86400 )) дн."; elif (( PERIOD >= 7200 )); then echo "$(( (PERIOD + 1800) / 3600 )) ч"; else echo "$(( (PERIOD + 59) / 60 )) мин."; fi; }   # за какой срок читаем журналы
times() { local n=$1; if (( n % 10 >= 2 && n % 10 <= 4 && (n % 100 < 12 || n % 100 > 14) )); then echo "$n раза"; else echo "$n раз"; fi; }
mem() { awk -v k="$1:" '$1 == k { printf "%.0f", $2 * 1024 }' /proc/meminfo; }
size() { awk -v b="$1" 'BEGIN { g = b / 2^30; if (g >= 1024) printf "%.1f ТБ", g / 1024; else if (g >= 10) printf "%.0f ГБ", g; else if (g >= 1) printf "%.1f ГБ", g; else printf "%.0f МБ", b / 2^20 }' | tr . ,; }

# ═══ НАХОДКИ ═══

F_LEVEL=() F_KEY=() F_TITLE=() F_SEEN=() F_WHY=() F_URL=() F_FIX=() F_CAUSE=() OK=() SKIPPED=()

# found уровень ключ заголовок что_видно почему источник шаги...   Пустые шаги пропускаются.
# CAUSE='ключи' перед вызовом: проверка сама знает причину. Пусто — причина своя, искать другую не нужно.
# Имя для команды: простое — как есть, с пробелами и знаками — в кавычках.
quoted() { if [[ $1 =~ ^[A-Za-z0-9_./:@%+=,-]+$ ]]; then printf '%s' "$1"; else printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; fi; }
# put СЛОВО имена текст: вписывает в команды настоящие имена вместо слова заглавными. Имён несколько, каждое на своей строке, —
# команда повторяется для каждого. Имени нет — слово остаётся. Имена приходят из журналов, а команду копируют и запускают от root:
# берём их в кавычки, а имя с обратной кавычкой, управляющими знаками или минусом впереди не подставляем.
put() {
    local text=$3 out='' cmd name all one names
    names=$(printf '%s\n' "$2" | grep -vE '^-|`|[[:cntrl:]]|^$')
    if [[ $names && $text == *"$1"* ]]; then
        while [[ $text == *'`'*'`'* ]]; do
            out+=${text%%'`'*}; text=${text#*'`'}; cmd=${text%%'`'*}; text=${text#*'`'}; all=''
            while IFS= read -r name; do
                one=$cmd; name=$(quoted "$name"); all+="${all:+, }\`"
                while [[ $one == *"$1"* ]]; do all+=${one%%"$1"*}$name; one=${one#*"$1"}; done
                all+="$one\`"; [[ $cmd == *"$1"* ]] || break
            done < <(printf '%s\n' "$names")
            out+=$all
        done
    fi
    printf '%s' "$out$text"
}
found() {
    F_CAUSE+=("${CAUSE-${CAUSED_BY[$2]-}}")
    F_LEVEL+=("$1") F_KEY+=("$2") F_TITLE+=("$3") F_SEEN+=("$4") F_WHY+=("$5") F_URL+=("$6"); shift 6
    local s all=''; for s in "$@"; do [[ $s ]] && all+="$s"$'\n'; done
    F_FIX+=("${all%$'\n'}")
}
NA=77   # проверке здесь нечего смотреть: она не попадёт ни в «В порядке», ни в «Не проверено»
check() {
    local f=${#F_KEY[@]} s=${#SKIPPED[@]} rc
    "$2"; rc=$?; (( rc != NA && ${#F_KEY[@]} == f && ${#SKIPPED[@]} == s )) && OK+=("$1")
}

# Слева возможное следствие, справа его причины. Найдено и то и другое — отчёт советует начать с причины.
declare -A CAUSED_BY=(
    [fs]='disk disk-timeout power' [raid]='disk' [slow-disk]='disk raid raid-cache disk-timeout ram-low oom' [hung]='disk raid nfs slow-disk disk-timeout'
    [power]='hw-fatal kernel-panic' [dns]='no-net' [time]='no-net dns' [app-crash]='hw-fatal'
)

# При одинаковой срочности сначала идёт то, что грозит данным, затем то, от чего зависит остальное.
FIRST=' disk raid thin fs hw-fatal kernel-panic oom no-net dns '

# ═══ ПРОВЕРКИ ═══

check_load() {
    local a b cpus; cpus=$(getconf _NPROCESSORS_ONLN)
    snap() {
        sed -n 's/^cpu  */cpu /p' /proc/stat
        awk '$3 !~ /^(loop|ram|sr|fd|zram)/ { printf "dsk %s %.0f %.0f %s\n", $3, $4 + $8, $7 + $11, $13 }' /proc/diskstats
        awk '$1 ~ /^pswp(in|out)$/ { print "swp", $1, $2 }' /proc/vmstat
        cat /proc/[0-9]*/stat 2>/dev/null | awk '{ p = $1; i = index($0, "("); match($0, /\)[^)]*$/); n = substr($0, i + 1, RSTART - i - 1); split(substr($0, RSTART + 2), f, " "); gsub(/ /, "_", n)
            printf "prc %s %s %.0f %s %s\n", p, n, f[12] + f[13], f[22], f[1] }'
        grep -sE '^(read|write)_bytes' /proc/[0-9]*/io | awk -F'[/: ]+' '{ s[$3] += $NF } END { for (p in s) printf "io %s %.0f\n", p, s[p] }'
    }
    a=$(snap); sleep "$SECONDS_LOAD"; b=$(snap)
    LOAD=$({ printf '%s\n' "$a"; echo '=='; printf '%s\n' "$b"; } | awk -v cpus="$cpus" -v sec="$SECONDS_LOAD" -v page="$(getconf PAGESIZE)" -v me="$$" '
        $1 == "==" { second = 1; next }
        $1 == "cpu" { t = 0; for (i = 2; i <= 9; i++) t += $i; if (!second) { t0 = t; id0 = $5; io0 = $6; st0 = $9 } else { d = t - t0; if (d < 1) d = 1; idle = 100 * ($5 - id0) / d; iow = 100 * ($6 - io0) / d; steal = 100 * ($9 - st0) / d } next }
        $1 == "dsk" { if (!second) { n0[$2] = $3; m0[$2] = $4; b0[$2] = $5 } else if ($2 in n0) { n = $3 - n0[$2]; busy = ($5 - b0[$2]) / sec / 10; printf "disk\t%s\t%d\t%.1f\t%d\n", $2, n, n ? ($4 - m0[$2]) / n : 0, (busy > 100 ? 100 : busy) } next }
        $1 == "swp" { if (!second) w0[$2] = $3; else swap += ($3 - w0[$2]) / sec; next }
        $1 == "io" { if (!second) r0[$2] = $3; else rw[$2] = $3 - r0[$2]; next }
        $1 == "prc" { if (!second) { c0[$2] = $4; s0[$2] = $6; next } if ($2 == me) next
            name = $3; cnt[name]++; ram[name] += $5 * page; cpu[name] += $4 - c0[$2]; if ($4 - c0[$2] >= most[name]) { most[name] = $4 - c0[$2]; pid[name] = $2 }; of[$2] = name; if ($6 == "D" && s0[$2] == "D") stuck[name]++ }
        END { hz = 100; for (p in rw) io[of[p]] += rw[p]
            printf "cpu\t%d\t%d\t%d\t%d\n", 100 - idle - iow, iow, steal, swap
            for (n in cnt) printf "app\t%s\t%d\t%.1f\t%.0f\t%.0f\t%d\n", n, cnt[n], cpu[n] / hz / sec / cpus * 100, ram[n], io[n] / sec, pid[n]
            for (n in stuck) printf "stuck\t%s\t%d\n", n, stuck[n] }')

    local busy steal swap top pid; IFS=$'\t' read -r _ busy _ steal swap < <(printf '%s\n' "$LOAD" | grep '^cpu')
    CPU=$busy
    top=$(printf '%s\n' "$LOAD" | grep '^app' | sort -t$'\t' -k4 -rn | first 3 | awk -F'\t' '{ printf "%s%s %s%%", s, $2, $4; s = ", " }'); pid=$(printf '%s\n' "$LOAD" | grep '^app' | sort -t$'\t' -k4 -rn | first 1 | cut -f7)
    if (( busy >= 90 )); then
        found warn cpu 'Процессор загружен почти полностью' "За $SECONDS_LOAD с загрузка в среднем $busy%"$'\n'"Больше всех: $top" 'Остальным программам не хватает времени процессора, сервер отвечает рывками.' '' \
            'Проверьте, держится ли нагрузка минутами: `top`, клавиша P сортирует по процессору.' "Служба знакомая: посмотрите её журнал и запросы за это время. Незнакомый процесс: \`ls -l /proc/${pid:-НОМЕР}/exe\` покажет его файл, так часто выглядит майнер." 'Нагрузка обычная: добавьте ядра или разнесите службы.'
    fi
    if (( steal >= 10 )); then
        found warn steal 'Гипервизор отбирает процессор у этой машины' "Отобрано $steal% времени процессора" 'На хосте слишком много виртуальных машин. Внутри этой машины исправить это нельзя.' '' \
            'Свой хост: проверьте его загрузку и перенесите часть машин.' 'Хостинг: напишите в поддержку, приложите `vmstat 1 10`, столбец st.'
    fi

    local total avail; total=$(mem MemTotal); avail=$(mem MemAvailable)
    [[ $avail ]] || avail=$(( $(num "$(mem MemFree)") + $(num "$(mem Buffers)") + $(num "$(mem Cached)") ))   # ядра до 3.14
    if (( avail < total / 10 && avail < 4 * 2**30 || swap > 200 && avail < total / 5 )); then
        top=$(printf '%s\n' "$LOAD" | grep '^app' | sort -t$'\t' -k5 -rn | first 3 | while IFS=$'\t' read -r _ n c _ r _; do echo "$n$( (( c > 1 )) && echo " (процессов: $c)") $(size "$r")"; done | paste -sd, | sed 's/,/, /g')
        found "$( (( avail < total / 25 )) && echo crit || echo warn)" ram-low 'Не хватает оперативной памяти' "Доступно $(size "$avail") из $(size "$total")$( (( swap > 0 )) && echo ", идёт обмен с диском: $swap страниц в секунду")"$'\n'"Больше всех: $top" \
            'Ядро сбрасывает память на диск, а когда она кончится, завершит самый большой процесс.' '' 'Перезапустите службу, которая занимает больше всех. Память снова растёт: это утечка, обновите программу.' \
            'Ограничьте аппетит в настройках: `shared_buffers`, `innodb_buffer_pool_size`, `-Xmx`, число процессов php-fpm.' 'Программы ведут себя нормально: добавьте ОЗУ.'
    fi

    local dev n ms load
    while IFS=$'\t' read -r _ dev n ms load; do
        [[ -e /sys/block/$dev/device ]] && (( n >= 30 && ${ms%.*} >= 25 && load >= 50 )) || continue
        top=$(printf '%s\n' "$LOAD" | grep '^app' | sort -t$'\t' -k6 -rn | first 3 | while IFS=$'\t' read -r _ n _ _ _ r _; do echo "$n $(size "$r")/с"; done | paste -sd';' | sed 's/;/, /g')
        found "$( (( ${ms%.*} >= 50 )) && echo crit || echo warn)" slow-disk 'Диск отвечает слишком медленно' "$dev: ответ ${ms%.*} мс (норма до 25), занят на $load%"$'\n'"Больше всех читают и пишут: $top" 'Программы ждут диск, даже если процессор и память свободны.' '' \
            'Проверьте, что нагружает диск в это время: резервная копия, перестройка RAID, индексация базы.' 'Проверьте SMART: умирающий диск тоже отвечает медленно.' "$([[ $VIRT != none ]] && echo 'Виртуальная машина: проверьте хранилище хоста и старые снимки.' || echo 'Перенесите базы на SSD.')"
    done < <(printf '%s\n' "$LOAD" | grep '^disk')

    local stuck; stuck=$(printf '%s\n' "$LOAD" | awk -F'\t' '$1 == "stuck" && $2 !~ /^(kworker|jbd2|xfsaild|txg_sync)/ { printf "%s%s ×%d", s, $2, $3; s = ", " }')
    if [[ $stuck ]]; then
        found warn hung 'Процессы зависли в ожидании диска или сети' "Ждут дольше $SECONDS_LOAD с: $stuck" 'Такие процессы не завершить даже через kill -9: они ждут ответа хранилища. Из-за них растёт load average, хотя процессор свободен.' '' \
            'Посмотрите, чего они ждут: `ps -eo pid,stat,wchan:30,comm | grep " D"`.' 'nfs_ или rpc_: не отвечает сервер NFS. ext4_, xfs_, jbd2_: ищите проблему с диском.'
    fi
}

check_space() {
    local dev type total used avail mnt pct level what
    while read -r dev type total used avail _ mnt; do
        [[ $mnt == /boot/efi || $mnt == /efi || $mnt == /snap/* || $mnt == /var/lib/docker/* || $mnt == /run/* ]] && continue
        (( total > 200 * 2**20 )) || continue
        pct=$(( 100 * avail / (used + avail + 1) )); level=''
        if (( pct < 5 && avail < 20 * 2**30 )); then level=crit; elif (( pct < 10 && avail < 100 * 2**30 || pct < 20 && avail < 20 * 2**30 )); then level=warn; fi
        [[ $level ]] || continue
        local big='' path hint mb fix=() start=$SECONDS
        while IFS='|' read -r path hint; do
            (( SECONDS - start < 45 )) || break   # медленный диск: размеры папок не стоят ожидания
            [[ -d $path && $(stat -c %d "$path" 2>/dev/null) == "$(stat -c %d "$mnt" 2>/dev/null)" ]] || continue
            mb=$(timeout 20 du -xsm "$path" 2>/dev/null | cut -f1); (( $(num "$mb") >= 300 )) && big+="$mb|$path|$hint"$'\n'
        done < <(printf '%s' "$HOGS")
        while IFS='|' read -r mb path hint; do
            [[ $path == /var/log ]] && hint=$(put ФАЙЛ "$(find /var/log -xdev -type f -size +50M \( -name '*.log' -o -name syslog -o -name messages -o -name maillog -o -name secure -o -name debug -o -name btmp \) -printf '%s %p\n' 2>/dev/null | sort -rn | first 3 | cut -d' ' -f2-)" "$hint")
            [[ $path ]] && fix+=("$(size $(( mb * 2**20 ))) — \`$path\`: $hint.")
        done < <(printf '%s' "$big" | sort -rn | first 5)
        found "$level" space "Заканчивается место на $mnt" "Свободно $(size "$avail") из $(size "$total") ($pct%), устройство $dev, $type" 'Когда место кончится, остановятся базы и журналы, а службы перестанут запускаться.' 'https://docklab.legacies.ro/blog/linux-server-disk-full-what-to-delete' \
            "${fix[@]}" "Найдите крупные папки: \`du -xh --max-depth=2 $(quoted "$mnt") | sort -h | tail -20\`." 'Чистить нечего: расширьте том или перенесите данные.'
    done < <(timeout 20 df -PlT -B1 -x tmpfs -x devtmpfs -x squashfs -x overlay -x iso9660 -x efivarfs -x fuse.snapfuse 2>/dev/null | sed 1d)

    # Файл удалён, но программа держит его открытым: место занято, а du его не видит.
    what=$(find /proc/[0-9]*/fd -maxdepth 1 -lname '/* (deleted)' ! -lname '/memfd:*' ! -lname '/dev/*' ! -lname '/SYSV*' ! -lname '/\[*' 2>/dev/null | while read -r f; do
        read -r n id < <(stat -Lc '%b %d:%i' "$f" 2>/dev/null); (( $(num "$n") > 200000 )) && echo "$n $id $(echo "$f" | cut -d/ -f3) $f $(cat "/proc/$(echo "$f" | cut -d/ -f3)/comm")"
    done | sort -u -k2,2 | sort -rn)
    if [[ $what ]]; then
        total=$(printf '%s\n' "$what" | awk '{ s += $1 * 512 } END { printf "%.0f", s }')
        (( total > 2**30 )) && found warn deleted-open 'Удалённые файлы всё ещё занимают место' "Занято $(size "$total")"$'\n'"$(printf '%s\n' "$what" | first 4 | while read -r n _ p _ c; do echo "$c (процесс $p): $(size $(( n * 512 )))"; done)" \
            'Файл удалили, а программа держит его открытым. Поэтому du показывает меньше, чем df.' '' 'Перезапустите эту службу: место освободится сразу.' "$(put ФАЙЛ "$(printf '%s\n' "$what" | first 4 | cut -d' ' -f4)" 'Перезапуск невозможен, обнулите файл: `truncate -s 0 ФАЙЛ`.')" 'Причина обычно в журнале, который удалили вручную. Настройте logrotate.'
    fi
}

check_inodes() {
    local dev total used free pct mnt
    while read -r dev total used free pct mnt; do
        pct=$(num "${pct%\%}"); (( pct >= 90 )) || continue
        found "$( (( pct >= 98 )) && echo crit || echo warn)" inodes "На $mnt заканчивается место под число файлов" "Занято $pct% inode, осталось $free" 'Место в гигабайтах есть, но новый файл не создаётся: «No space left on device». Обычно виноваты миллионы мелких файлов.' '' \
            "Найдите папку: \`du --inodes -xS $(quoted "$mnt") | sort -rn | head\`." 'Чаще всего это сессии PHP, очередь почты или кэш. Удаляйте так: `find ПАПКА -type f -mtime +7 -delete`.' 'Настройте чистку по расписанию.'
    done < <(timeout 20 df -Pil -x tmpfs -x devtmpfs -x squashfs -x overlay -x iso9660 2>/dev/null | sed 1d)
}

check_smart() {
    [[ $VIRT == none ]] || return $NA
    grep -qs '^0x0104' /sys/bus/pci/devices/*/class && RAID_CARD=1
    if ! have smartctl; then [[ $RAID_TOOLS ]] || SKIPPED+=('SMART дисков: установите smartmontools и повторите.'); return; fi
    (( EUID == 0 )) || return $NA
    local dev kind out rc name bad worn id text n any=''
    while read -r dev _ kind _; do
        out=$(timeout 30 smartctl -iHA "$dev" -d "$kind" 2>/dev/null); rc=$?; bad='' worn=''
        printf '%s\n' "$out" | grep -q 'SMART' || continue
        any=1; name="$dev ($(printf '%s\n' "$out" | sed -nE 's/^(Device Model|Model Number|Product): *//p' | first 1), серийный номер $(printf '%s\n' "$out" | sed -nE 's/^Serial [Nn]umber: *//p' | first 1))"
        attr() { printf '%s\n' "$out" | awk -v i="$1" '$1 == i && NF >= 10 { print $10; exit }'; }
        field() { printf '%s\n' "$out" | sed -nE "s/^$1: *([0-9,]+).*/\\1/p" | first 1 | tr -d ,; }
        (( rc & 8 )) && bad+='диск предсказывает свой отказ; '
        while IFS='|' read -r id text; do n=$(num "$(attr "$id")"); (( n > 0 )) && bad+="$text: $n; "; done < <(printf '%s\n' '187|неисправимых ошибок' '197|секторов ждут замены' '198|секторов не читается')
        n=$(num "$(field 'Media and Data Integrity Errors')"); (( n > 0 )) && bad+="ошибок данных: $n; "
        printf '%s\n' "$out" | grep -E '^Critical Warning' | grep -qv 0x00 && bad+="диск сообщает: $(printf '%s\n' "$out" | sed -n 's/^Critical Warning: *//p'); "
        n=$(num "$(attr 5)"); (( n > 0 )) && worn+="переназначено секторов: $n; "
        n=$(num "$(field 'Elements in grown defect list')"); (( n > 0 )) && worn+="дефектов поверхности: $n; "
        n=$(num "$(field 'Percentage Used')"); (( n >= 90 )) && worn+="ресурс SSD израсходован на $n%; "
        n=$(num "$(attr 199)"); (( n > 100 )) && found info cable 'Ошибки кабеля диска' "$name: ошибок передачи $n" 'Данные портились между диском и контроллером. Сам диск обычно ни при чём.' '' 'Замените кабель SATA или переставьте диск в другой слот.' 'Число больше не растёт: проблема уже ушла, счётчик не обнуляется.'
        if [[ $bad ]]; then
            found crit disk 'Диск отказывает' "$name: $(echo "$bad$worn" | sed 's/; $//')" 'По данным SMART диск уже теряет данные. Такие диски отказывают намного чаще остальных.' 'https://vmheaven.io/blog/guides/smartctl' \
                'Скопируйте данные. Не запускайте проверку файловой системы до копирования.' 'Закажите замену и меняйте по серийному номеру: буквы sda и sdb после перезагрузки меняются.' 'Диск в RAID: сначала выведите его из массива, потом вынимайте.'
        elif [[ $worn ]]; then
            found warn disk-worn 'Диск изнашивается' "$name: ${worn%; }" 'Диск ещё работает, но его запас прочности уходит.' '' 'Проверьте, что данные с него копируются.' 'Запланируйте замену. Число растёт от проверки к проверке: меняйте сразу.'
        fi
    done < <(timeout 30 smartctl --scan 2>/dev/null)
    [[ $any || $RAID_TOOLS ]] || SKIPPED+=("SMART: диски не отдают данные$([[ $RAID_CARD ]] && echo ', они за RAID-контроллером').")
}

# Утилиты RAID-контроллеров: storcli и perccli (Broadcom, Dell, Lenovo), ssacli (HPE). nolog — не писать журнал в текущую папку.
raid_tools() {
    local n t
    for n in storcli perccli; do for t in "${n}64" "$n" "/opt/MegaRAID/$n/${n}64"; do have "$t" && { echo "$t"; break; }; done; done
    for n in storcli2 perccli2; do for t in "$n" "/opt/MegaRAID/$n/$n"; do have "$t" && { echo "$t"; break; }; done; done
    for t in ssacli hpssacli; do have "$t" && { echo "$t"; break; }; done
}
ask_raid() {
    if [[ $1 == *ssacli ]]; then timeout 60 "$1" ctrl all show config; timeout 60 "$1" ctrl all show status
    elif [[ $1 == *2 ]]; then (cd /tmp && timeout 60 "$1" /call show; timeout 120 "$1" /call/eall/sall show all; timeout 60 "$1" /call/sall show all)   # слова nolog он не знает и пишет журнал в текущую папку
    else timeout 60 "$1" /call show nolog; timeout 120 "$1" /call/eall/sall show all nolog; timeout 60 "$1" /call/sall show all nolog; fi 2>/dev/null   # последнее — диски без корзины
}
# Из вывода утилиты оставляет «уровень|текст»: crit — отказ, warn — скоро отказ или перестройка, cache — батарея и кэш, ok — исправный том,
# led — команда, которая подсветит диск.
parse_raid() {
    awk -v tool="$1" 'BEGIN { t["Dgrd"] = "работает без одного из дисков"; t["Pdgd"] = "часть дисков отказала"; t["OfLn"] = "отключён, данные недоступны"
            t["Failed"] = "отказал"; t["UBad"] = "неисправен"; t["Offln"] = "отключён"; t["Msng"] = "пропал"; t["Rbld"] = "идёт перестройка"; t["Cpybck"] = "копируется на замену"
            t["Offline"] = "отключён"; t["Missing"] = "пропал"; t["Bad"] = "неисправен"; t["Rebuild"] = "идёт перестройка"; t["Replace"] = "копируется на замену"; t["Unusable"] = "контроллер не может его использовать"; t["Various"] = "части диска в разном состоянии" }
        function say(level, text) { if (!told[text]++) out = out level "|" text "\n" }
        function volume(   i) { for (i = 4; i < NF; i++) if ($(i + 1) ~ /^[KMGTP]i?B$/) return $i " " $(i + 1) }
        { sub(/\r$/, "") }
        /^Controller = [0-9]/ { card = $3 }
        match($0, / in Slot [0-9]+/) { card = substr($0, RSTART + 9, RLENGTH - 9) }
        /^ *[0-9]+\/[0-9]+ +[^ ]+ +[A-Za-z]+ / { vd[++n] = "том " $1 ", " $2 ", " volume() ": " $3; state[n] = $3; split($1, group, "/"); dg[n] = group[1]; next }
        /^ *[0-9]*-?:[0-9]+ +[0-9]+ +[A-Za-z]+ / { sub(/-:/, ":"); if (!($3 in t) && $4 in t) { $3 = ""; $0 = $0 } }   # у storcli2 состояний два: «Conf Online»
        /^ *[0-9]*:[0-9]+ +[0-9]+ +[A-Za-z]+ / && $3 in t { moving = $3 ~ /^(Rbld|Cpybck|Rebuild|Replace)$/; if (moving) busy[$4] = 1
            split($1, place, ":"); at = "/c" (card == "" ? "all" : card) (place[1] == "" ? "" : "/e" place[1]) "/s" place[2]
            say(moving || $3 ~ /^(Unusable|Various)$/ ? "warn" : "crit", "диск " (card == "" ? $1 : at) ", " volume() ": " $3 ", " t[$3]); if (!moving && $3 !~ /^(Msng|Missing)$/) say("led", tool " " at " start locate"); next }
        /^ *[0-9]+ +[0-9]+ +[0-9]+ .* DRIVE .*(Msng|Missing)/ { say("crit", "диск " $3 " группы " $1 ", " volume() ": " ($0 ~ /Msng/ ? "Msng" : "Missing") ", пропал"); next }   # вынутый диск виден только в составе группы
        /^Drive \/c[^ ]* / { drive = $2 }
        /Predictive Failure Count = [1-9]|alert flagged by drive = Yes/ { say("warn", "диск " drive " предсказывает свой отказ"); say("led", tool " " drive " start locate") }
        /^ *(CV[A-Z]*[0-9]+|[A-Za-z]*BBU[0-9]*) +[A-Za-z]/ && $2 !~ /^(Optimal|Optl|Learn|Charg)/ { say("cache", "батарея " $1 ": " $2) }
        /^ *(Battery|Super[^ ]*) +[^ ]+ +[0-9]+ +-?[0-9]+ +[A-Za-z]/ && $5 !~ /^(Optimal|Learn|Charg)/ { say("cache", "батарея " $1 ": " $5) }
        /^ *(logicaldrive|physicaldrive) / { sub(/^ */, ""); sub(/^logicaldrive/, "том"); sub(/^physicaldrive/, "диск")
            say(/Predictive|Recovering|Rebuild/ ? "warn" : /Failed|Interim Recovery/ ? "crit" : "ok", $0)
            if ($1 == "диск" && /Predictive|Failed/) say("led", tool " ctrl slot=" (card == "" ? 0 : card) " pd " $2 " modify led=on") }
        /^ *(Cache|Battery\/Capacitor) Status: / && !/Status: (OK|Not Configured|Recharging|Charging)/ { sub(/^ */, ""); say("cache", $0) }
        END { for (i = 1; i <= n; i++) if (state[i] == "Optl") print "ok|" vd[i]; else if (state[i] == "Rec" || dg[i] in busy) print "warn|" vd[i] ", идёт перестройка"; else print "crit|" vd[i] (state[i] in t ? ", " t[state[i]] : "")
            printf "%s", out }'
}

read_mdstat() { cat /proc/mdstat 2>/dev/null; }
check_raid() {
    local md state line rebuild dead live led all any=''; read_mdstat | grep -q '^md' && any=1
    while IFS='|' read -r md line rebuild; do
        if [[ $rebuild == inactive ]]; then
            all=$(printf '%s\n' "$line" | grep -oE '[a-z0-9]+\[[0-9]+\]' | sed 's/\[.*//; s|^|/dev/|' | sort | paste -sd' ')
            found crit raid "Массив $md не запустился" "$line" 'Диски есть, но массив из них не собрался, и данные недоступны. Пометка (S) здесь не означает «запасной».' 'https://cleveruptime.com/docs/problems/raid-offline' 'Не выполняйте `mdadm --create`: он затрёт описание массива, и данные не восстановить.' \
                "Сравните счётчики событий на дисках массива: \`mdadm --examine ${all:-/dev/sd?1} | grep -E \"/dev/|Events\"\`." "Отличаются немного: \`mdadm --stop /dev/$md\`, затем \`mdadm --assemble --scan --force\`." 'Отличаются сильно или дисков не хватает: сначала снимите с дисков полные копии.'
        elif [[ $rebuild ]]; then
            found warn raid "Массив $md перестраивается" "$line"$'\n'"$rebuild" 'Пока перестройка не закончится, отказ ещё одного диска уничтожит массив.' '' 'Ничего не вынимайте и не перезагружайте. Следите: `cat /proc/mdstat`.' 'Проверьте, что копия данных свежая.'
        else
            dead=$(printf '%s\n' "$line" | grep -oE '[a-z0-9]+\[[0-9]+\]\(F\)' | sed 's/\[.*//'); live=$(printf '%s\n' "$line" | grep -oE '[a-z0-9]+\[[0-9]+\]( |$)' | first 1 | sed 's/\[.*//' | sed -E 's/^(nvme[0-9]+n[0-9]+|mmcblk[0-9]+)p[0-9]+$/\1/; t; s/[0-9]+$//')
            found crit raid "Массив $md работает без одного из дисков" "$line" 'Запаса прочности нет: следующий отказ уничтожит данные.' 'https://www.linuxdoc.org/HOWTO/Software-RAID-HOWTO.html' 'Проверьте, что копия данных свежая.' "Найдите отказавший диск и его серийный номер: \`mdadm --detail /dev/$md\`, \`lsblk -o NAME,SIZE,SERIAL,MODEL\`." \
                "$([[ $dead ]] && put ДИСК "$dead" "Выведите его из каждого массива, где он есть: \`mdadm --manage /dev/$md --fail /dev/ДИСК --remove /dev/ДИСК\`.")" \
                "$(put ЖИВОЙ "$live" 'Поставьте новый и скопируйте на него разметку, не перепутав диски: GPT — `sgdisk -R /dev/НОВЫЙ /dev/ЖИВОЙ && sgdisk -G /dev/НОВЫЙ`, MBR — `sfdisk -d /dev/ЖИВОЙ | sfdisk /dev/НОВЫЙ`.')" \
                "Добавьте его: \`mdadm --manage /dev/$md --add /dev/НОВЫЙ\`. С массива грузится система: \`grub-install /dev/НОВЫЙ\`."
        fi
    done < <(read_mdstat | awk '/^md[^ ]* : inactive/ { print $1 "|" $0 "|inactive"; next } /^md[^ ]* :/ { md = $1; line = $0; fail = /\(F\)/; next } md && /\[[U_]+\]/ { bad = fail || $NF ~ /_/; st = $NF; if (bad) { getline nx; r = nx ~ /(recovery|reshape|resync) *=/ ? nx : ""; gsub(/^ +/, "", r); print md "|" line " " st "|" r } md = "" }')
    if have zpool; then
        state=$(timeout 20 zpool list -H -o name,health 2>/dev/null); [[ $state ]] && any=1; state=$(printf '%s\n' "$state" | awk 'NF && $2 != "ONLINE" { print $1 ": " $2 }')
        if [[ $state ]]; then
            led=$(timeout 20 zpool status 2>/dev/null | awk '$1 == "pool:" { p = $2 } $2 ~ /^(FAULTED|UNAVAIL|REMOVED|OFFLINE)$/ && $1 != p && $1 !~ /^(mirror|raidz|draid|spare|replacing|logs|cache)/ { printf "%s`zpool replace %s %s НОВЫЙ`", s, p, $1; s = ", " }')
            found crit raid 'Пул ZFS повреждён' "$state" 'Диск в пуле отказал или отключился. Запаса прочности может уже не быть.' 'https://openzfs.github.io/openzfs-docs/Basic%20Concepts/Operations/Troubleshooting.html' 'Подробности: `zpool status -v`.' \
                "Замените диск: ${led:-\`zpool replace ПУЛ СТАРЫЙ НОВЫЙ\`} и дождитесь окончания resilver." "$(put ПУЛ "$(printf '%s\n' "$state" | cut -d: -f1)" 'Диск исправен, пропадал кабель: `zpool clear ПУЛ && zpool scrub ПУЛ`.')"
            led=''
        fi
    fi
    if have lvs && (( EUID == 0 )); then
        local type lv data meta
        while read -r type lv data meta; do
            [[ $type == t* && $data ]] || continue
            any=1; (( ${data%.*} >= 85 || ${meta%.*} >= 85 )) || continue
            found "$( (( ${data%.*} >= 95 || ${meta%.*} >= 95 )) && echo crit || echo warn)" thin "Заканчивается место в тонком пуле $lv" "Данные заняты на $data%, метаданные на $meta%" 'Когда пул заполнится, запись остановится на всех томах и виртуальных машинах сразу, файловые системы повредятся.' 'https://man7.org/linux/man-pages/man7/lvmthin.7.html' \
                'Удалите старые снимки и ненужные тома: `lvs`.' "Добавьте место: \`lvextend -L +50G $(quoted "$lv")\`, метаданные: \`lvextend --poolmetadatasize +1G $(quoted "$lv")\`." 'Верните свободное место внутри машин: `fstrim -av`, у дисков машин должен быть включён discard.'
        done < <(timeout 20 lvs --noheadings --separator ' ' -o lv_attr,lv_full_name,data_percent,metadata_percent 2>/dev/null)
    fi
    local tool hw=''; for tool in $RAID_TOOLS; do hw+=$(ask_raid "$tool" | parse_raid "$tool")$'\n'; done
    if [[ $hw == *'|'* ]]; then
        any=1; state=$(printf '%s\n' "$hw" | sed -n 's/^crit|//p'); line=$(printf '%s\n' "$hw" | sed -n 's/^warn|//p'); rebuild=$(printf '%s\n' "$hw" | sed -n 's/^cache|//p')
        led=$(printf '%s\n' "$hw" | sed -n 's/^led|//p' | first 5 | awk '{ printf "%s`%s`", s, $0; s = ", " }'); led=${led:+Подсветите диск, чтобы не вынуть соседний: $led.}
        if [[ $state ]]; then
            found crit raid 'RAID-контроллер: отказал диск' "$state${line:+$'\n'$line}" 'Запаса прочности нет или он уменьшился: следующий отказ уничтожит данные.' 'https://hostkey.com/documentation/technical/server_state/disk_health/' 'Проверьте, что копия данных свежая.' \
                "$led" 'Замените его, не выключая сервер, на диск того же типа и не меньшего объёма. Перестройка обычно начинается сама.' 'До её конца не перезагружайте сервер и не трогайте другие диски.'
        elif [[ $line ]]; then
            found warn raid 'RAID-контроллер предупреждает о дисках' "$line" 'Массив пока работает, но запас прочности уменьшился или скоро уменьшится.' 'https://hostkey.com/documentation/technical/server_state/disk_health/' 'Проверьте, что копия данных свежая.' 'Предсказан отказ: закажите такой же диск и замените, не дожидаясь.' "$led" 'Идёт перестройка: ничего не вынимайте и не перезагружайте.'
        fi
        [[ $rebuild ]] && found warn raid-cache 'Неисправны батарея или кэш RAID-контроллера' "$rebuild" 'Без батареи контроллер отключает кэш и пишет сразу на диски. Базы и виртуальные машины начинают тормозить.' 'https://phabricator.wikimedia.org/T202051' \
            'Закажите батарею или модуль конденсаторов для этой модели контроллера.' 'Не включайте кэш записи принудительно: при отключении питания данные пропадут.'
    elif [[ $RAID_CARD ]]; then SKIPPED+=('Аппаратный RAID: Linux не видит состояние массива. Установите `storcli64`, `perccli64` или `ssacli`, либо проверьте iDRAC или iLO.'); fi
    [[ $any ]] || return $NA
}

check_mounts() {
    local dev mnt type opts err name seen=' '
    while read -r dev mnt type opts; do
        [[ $CONTAINER == none && $dev == /dev/* && $seen != *" $dev "* && $type =~ ^(ext[234]|xfs|btrfs)$ && ,$opts, =~ ,(ro|emergency_ro|shutdown), && ! $mnt =~ ^/(usr|sysroot|boot|snap|etc|run)(/|$) ]] || continue
        awk -v m="$mnt" '$1 !~ /^#/ && $2 == m && $4 ~ /(^|,)ro(,|$)/ { f = 1 } END { exit !f }' /etc/fstab 2>/dev/null && continue
        seen+="$dev "; name=$(readlink -f "$dev")
        printf '%s\n' "$KLOG" | grep -iE 'remounting filesystem read-only|shutting down filesystem|forced readonly' | grep -qF "${name##*/}" && err=crit || err=warn
        CAUSE=$([[ $err == crit ]] && echo 'disk disk-timeout') found $err fs "Раздел $mnt доступен только для чтения" "$dev, $type" 'Так ядро защищает данные, когда находит ошибку на диске. Базы и журналы на этот раздел не пишутся. Реже раздел подключили так вручную.' '' \
            'Посмотрите причину: `journalctl -k | grep -iE "error|remount"`.' 'Проверьте диск (SMART) и сделайте копию данных.' "Проверьте файловую систему на отключённом томе: \`$([[ $type == xfs ]] && echo xfs_repair || echo 'fsck -f') $(quoted "$dev")\`. Корневой раздел проверяйте с загрузочного диска." 'Не перемонтируйте на запись до проверки: повреждения вырастут.'
    done < <(awk '{ for (i = 7; i < NF; i++) if ($i == "-") { print $(i + 2), $5, $(i + 1), $(i + 3); break } }' /proc/self/mountinfo)   # последнее поле — состояние самой файловой системы
    while read -r dev mnt type _; do
        [[ $type =~ ^(nfs4?|cifs|smb3)$ ]] || continue
        mnt=$(printf '%b' "$mnt"); stat -f "$mnt" >/dev/null 2>&1 & local pid=$! i=0; disown "$pid"   # иначе bash сообщит о его завершении
        while kill -0 "$pid" 2>/dev/null && (( i++ < 25 )); do sleep 0.2; done
        kill -9 "$pid" 2>/dev/null && found crit nfs "Сетевая папка $mnt не отвечает" "$dev, $type: нет ответа за 5 с" 'Каждый, кто обращается к папке, зависает: программы, df, ls и резервное копирование.' 'https://netopsiyon.com/en/nfs-mount-hangs-diagnosis-recovery-safe-unmount' \
            "Проверьте сервер ${dev%%:*}: сеть, службу и диск на нём. Он вернётся, и программы продолжат сами." "Сервер не вернётся: \`umount -f $(quoted "$mnt")\`, не помогло — \`umount -l $(quoted "$mnt")\`. Незаписанные данные пропадут."
    done < /proc/mounts
    if have findmnt; then
        err=$(findmnt --verify 2>/dev/null | awk '/^[^ ]/ { m = $0 } /\[E\]/ { sub(/^ *\[E\] */, ""); print m ": " $0 }' | first 4)
        [[ $err ]] && found warn fstab 'Ошибка в /etc/fstab: сервер может не загрузиться' "$err" 'Сейчас сервер работает, но при следующей загрузке остановится в аварийном режиме.' '' 'Исправьте строку и проверьте: `findmnt --verify`, затем `mount -a`.' 'Диск нужен не всегда: добавьте в параметры `nofail`.'
    fi
}

# rule ключ уровень сколько_повторов образец заголовок почему источник шаги...
# PICK='...' перед вызовом оставляет от строки журнала только то, что в скобках: имя процесса или устройства.
# PUT='СЛОВО=...' вписывает в команды имя, которое в журнале стоит в первых скобках образца.
rule() {
    local key=$1 level=$2 min=$3 re=$4 title=$5 why=$6 url=$7 hits seen names step; local -a steps=(); shift 7
    hits=$(printf '%s\n' "$KLOG" | grep -E -- "$re") || return
    (( $(lines "$hits") >= min )) || return
    seen=$(printf '%s\n' "$hits" | sed -E 's/^([0-9]+)[^ ]* [^ ]+ [^ ]+: (\[ *[0-9.]+\] )?/\1 /' | { [[ ${PICK-} ]] && sed -E "s/^([0-9]+) (.* )?$PICK.*/\\1 \\3/" || cat; } | cut -c1-170 |
        awk '{ t = $1; $1 = ""; k = $0; gsub(/0x[0-9a-f]+|[0-9][0-9][0-9]+/, "#", k); n[k]++; last[k] = t; txt[k] = substr($0, 2) } END { for (k in n) print n[k] "\t" last[k] "\t" txt[k] }' | sort -rn | first 4 |
        while IFS=$'\t' read -r n t txt; do echo "$txt: $( (( n > 1 )) && echo "$(times "$n"), последний ")$(when "$t")"; done)
    names=$([[ ${PUT-} ]] && printf '%s\n' "$KLOG" | sed -nE "s~.*${PUT#*=}.*~\\1~p" | sort | uniq -c | sort -rn | first 3 | sed -E 's/^ *[0-9]+ //')
    for step in "$@"; do steps+=("$(put "${PUT%%=*}" "$names" "$step")"); done
    found "$level" "$key" "$title" "$seen" "$why" "$url" "${steps[@]}"
}

read_klog() {
    if have journalctl; then journalctl -q --no-pager -o short-unix _TRANSPORT=kernel --since "-$PERIOD seconds" 2>/dev/null | tail -n 60000
    else dmesg 2>/dev/null | sed "s/^/$(date +%s) - kernel: /" | tail -n 20000; fi
}
check_kernel() {
    KLOG=$(read_klog)
    if [[ ! $KLOG ]]; then SKIPPED+=('Журнал ядра недоступен.'); return; fi

    PUT='СЛУЖБА=task_memcg=[^,]*/([^/,]+\.service),' PICK='Killed process [0-9]+ \(([^)]*)\)' rule oom crit 1 'Out of memory: Kill(ed)? process' 'Памяти не хватило, ядро завершило процесс' 'Память кончилась на всём сервере. Завершён самый большой процесс, а вырасти мог другой.' '' \
        'Посмотрите, кто рос: в журнале перед этим сообщением ядро печатает таблицу процессов, `journalctl -k | grep -B 60 "Out of memory"`.' 'Ограничьте память этой службе: `systemctl edit СЛУЖБА`, параметр `MemoryMax=`.' 'Памяти мало и в обычный день: добавьте ОЗУ. Файл подкачки только сгладит всплески.'
    local limit='' id name now
    while read -r id; do   # кому поднять предел: служба или контейнер, ему вдвое больше нынешнего
        if [[ $id == *.service ]]; then limit+="${limit:+, }\`systemctl edit $(quoted "$id")\`, параметр \`MemoryMax=\`"
        elif read -r name now < <(timeout 15 docker inspect -f '{{.Name}} {{.HostConfig.Memory}}' "$id" 2>/dev/null) && (( now = $(num "$now") / 2**19 )); then limit+="${limit:+, }\`docker update --memory ${now}m --memory-swap ${now}m ${name#/}\`"; fi
    done < <(printf '%s\n' "$KLOG" | sed -nE 's~.*oom_memcg=[^,]*/(docker[-/]([0-9a-f]{12})[^,/]*|([^/,]+\.service))[,/].*~\2\3~p' | sort -u | first 3)
    PICK='Killed process [0-9]+ \(([^)]*)\)' rule oom-limit warn 1 'Memory cgroup out of memory: Kill' 'Контейнер или служба упёрлись в свой предел памяти' 'На сервере память есть. Закончился предел, заданный контейнеру или службе.' '' \
        "Поднимите предел, например вдвое: ${limit:-\`docker update --memory\` или \`MemoryMax=\` в службе}." 'Память растёт всегда, сколько ни дай: это утечка, обновите программу.'
    PUT='ДИСК=dev ((sd|nvme|vd|xvd|hd)[a-z0-9]+)' rule disk crit 1 '(critical (medium|target) error|I/O error), dev (sd|nvme|vd|xvd|hd)|Unrecovered read error|Medium Error' 'Диск не читается или не пишется' 'Ядро не смогло прочитать или записать данные. Причина в диске, кабеле или контроллере.' '' \
        'Скопируйте данные.' 'Проверьте диск: `smartctl -a /dev/ДИСК`. Серийный номер: `lsblk -o NAME,SIZE,SERIAL,MODEL`.' 'SMART чистый: замените кабель, проверьте слот и контроллер. Виртуальная машина: проверьте хранилище хоста.'
    rule disk-timeout warn 3 'ata[0-9.]+: (hard resetting link|exception Emask|link is slow)|nvme.*(timeout, |controller is down)|task abort: |rejecting I/O to offline device' 'Диск пропадает или не отвечает вовремя' 'Ядро сбрасывает связь с диском. Так ведут себя плохой кабель, слот, старая прошивка SSD и умирающий диск.' '' \
        'Замените кабель или переставьте диск в другой слот.' 'Обновите прошивку диска и контроллера.' 'Ошибки ушли за диском: меняйте диск.'
    local broken='EXT4-fs error|EXT4-fs.*[Rr]emounting filesystem read-only|XFS .*([Cc]orruption|Internal error|metadata I/O error)|BTRFS (error|critical)|Aborting journal|Detected aborted journal' check
    check=$(printf '%s\n' "$KLOG" | grep -E "$broken" | awk 'match($0, /\((device )?[a-z0-9-]+\)/) { d = substr($0, RSTART + 1, RLENGTH - 2); sub(/^device /, "", d); if (!told[d]++) { out = out (out ? ", " : "") "`" (/XFS/ ? "xfs_repair" : /BTRFS/ ? "btrfs check" : "fsck -f") " /dev/" d "`" } } END { print out }')
    rule fs crit 1 "$broken" 'Файловая система повреждена' 'Ядро нашло нарушение структуры. Обычно причина в сбое диска или внезапном отключении питания.' 'https://oneuptime.com/blog/post/2026-03-04-fix-xfs-metadata-io-error-and-recover-a-corrupted-xfs-filesystem-on-rhel/view' \
        'Сделайте копию данных и проверьте диск (SMART).' "Проверьте файловую систему, том перед этим отключите: ${check:-\`fsck -f /dev/ТОМ\`, для XFS \`xfs_repair /dev/ТОМ\`}." 'Корневой раздел: загрузитесь с установочного диска или добавьте `fsck.mode=force` в параметры ядра.'
    PICK='task ([^ ]+) blocked' rule hung warn 1 'blocked for more than [0-9]+ seconds' 'Процессы подолгу ждут диск' 'Процесс не получил ответа от хранилища за две минуты. Завершать его бесполезно.' 'https://nextgen.pk/blog/troubleshooting-linux-uninterruptible-sleep-d-state-processes-hung-task' \
        'Проверьте диски и сетевые папки: там причина.' 'Диск исправен, а памяти много: ядро копит слишком большую запись. Уменьшите `vm.dirty_ratio` до 10 и `vm.dirty_background_ratio` до 5.' 'Совпадает с резервным копированием: перенесите его или ограничьте скорость (`ionice -c3`).' 'Виртуальная машина: проверьте нагрузку на хранилище хоста.'
    rule lockup warn 1 'soft lockup|hard LOCKUP|self-detected stall|detected stalls on CPUs' 'Процессор зависал' 'Ядро не получало процессор десятки секунд. На виртуальной машине это почти всегда перегруженный хост или долгий снимок.' '' \
        'Виртуальная машина: проверьте загрузку хоста и время снимков и миграции.' 'Физический сервер: обновите ядро, BIOS и драйверы, проверьте журнал iDRAC или iLO.'
    rule hw-fatal crit 1 '\[Hardware Error\].*(Uncorrected|[Ff]atal)|EDAC .* [1-9][0-9]* UE|Machine Check Exception' 'Неисправимая ошибка железа' 'Память, процессор или шина сообщили об ошибке, которую нельзя исправить.' '' 'Откройте журнал iDRAC, iLO или IPMI (`ipmitool sel list`): там указана планка или слот.' 'Замените этот узел.'
    rule hw-corrected warn 1 '\[Hardware Error\].*[Cc]orrected|EDAC .* [1-9][0-9]* CE' 'Планка памяти или процессор сбоят' 'Ошибки пока исправляются (ECC), но это ранний признак отказа.' '' 'Найдите планку: `ras-mc-ctl --errors` или журнал iDRAC, iLO.' 'Замените планку. Ошибка осталась в том же слоте: проверьте слот и процессор.'
    PICK='(Core temperature|Package temperature)' rule cpu-throttle warn 5 'temperature above threshold' 'Процессор перегревается' 'Из-за температуры процессор сбрасывает частоту, и сервер работает медленнее.' '' 'Проверьте вентиляторы, пыль и температуру в стойке: `ipmitool sensor`.' 'Замените термопасту, если охлаждение исправно.'
    rule conntrack crit 1 'nf_conntrack: table full|nf_conntrack: nf_conntrack: table full' 'Таблица соединений переполнена, пакеты теряются' 'Брандмауэр помнит каждое соединение, и записи кончились. Новые подключения срываются, хотя сеть исправна.' 'https://github.com/awslabs/aws-ec2rescue-linux/blob/develop/docs/modules/conntrackfull.md' \
        'Сравните: `sysctl net.netfilter.nf_conntrack_count net.netfilter.nf_conntrack_max`.' 'Увеличьте предел: `sysctl -w net.netfilter.nf_conntrack_max=524288`, навсегда — файлом в `/etc/sysctl.d/`. `nf_conntrack_buckets` держите вчетверо меньше.' 'Выясните, откуда столько соединений: `conntrack -L | awk '"'"'{print $5}'"'"' | sort | uniq -c | sort -rn | head`.'
    PUT='СЕРВЕР=nfs: server ([^ ]+) not' PICK='nfs: server ([^ ]+) not' rule nfs warn 3 'nfs: server .* not responding' 'Сервер NFS временами не отвечает' 'Программы, которые работают с этой папкой, в такие минуты зависают.' '' 'Проверьте на сервере NFS нагрузку на диск и сеть.' 'Проверьте потери до него: `ping -c 100 СЕРВЕР`.'
    rule link warn 3 '([Ll]ink is [Dd]own|carrier lost)' 'Сетевой кабель теряет связь' 'Порт отключался и включался снова.' '' 'Замените патч-корд и модуль SFP, попробуйте другой порт коммутатора.' 'Посмотрите ошибки на порту коммутатора.'
    PUT='ПРОЦЕСС= ([^ ]+)\[[0-9]+\]: segfault' PICK='([^ ]+)\[[0-9]+\]: segfault' rule app-crash warn 3 '\]: segfault at' 'Программа аварийно закрывается' 'Программа обратилась к чужой памяти. Обычно это ошибка в ней самой или в её модуле.' '' 'Обновите программу и её модули.' 'Подробности: `coredumpctl list`, затем `coredumpctl info ПРОЦЕСС`.' 'Падают разные программы: проверьте память через memtest86+.'
}

check_boots() {
    [[ $CONTAINER == none ]] || return $NA
    local id bad='' n=0 ids last panic
    panic=$(find /var/lib/systemd/pstore /sys/fs/pstore /var/crash -maxdepth 3 \( -name 'dmesg*' -o -name 'vmcore*' \) -mmin "-$(( PERIOD / 60 + 1 ))" 2>/dev/null | first 4)
    [[ $panic ]] && found crit kernel-panic 'Ядро аварийно останавливалось (kernel panic)' "$panic" 'Сервер перезагрузился из-за ошибки ядра, драйвера или железа. Перед остановкой он сохранил журнал.' '' 'Откройте файл dmesg и найдите строку «Kernel panic» или «BUG»: рядом указан модуль.' 'Обновите ядро и этот драйвер. Разные модули каждый раз: проверьте память.'
    have journalctl || return $NA
    ids=$(journalctl --list-boots --no-pager 2>/dev/null | awk '$1 ~ /^-[0-9]+$/ { print $1 }' | sort -n | tail -8)
    if [[ ! $ids ]]; then
        (( UPTIME < PERIOD )) && [[ ! -d /var/log/journal ]] && SKIPPED+=('Прошлые перезагрузки: журнал не переживает перезагрузку. Включите хранение: `mkdir -p /var/log/journal && systemctl restart systemd-journald`.')
        return
    fi
    for id in $ids; do
        last=$(journalctl -b "$id" -n 1 -q --no-pager -o short-unix 2>/dev/null | cut -d. -f1)
        (( $(num "$last") > NOW - PERIOD )) || continue
        journalctl -b "$id" -n 60 -q --no-pager -o cat 2>/dev/null | grep -qE 'Journal stopped|Shutting down|systemd-shutdown|Reached target.*(Reboot|Power|Shut|Halt)|Received SIGTERM from PID 1' && continue
        bad+="${bad:+, }$(when "$last")"; (( n++ ))
    done
    (( n )) && found "$( (( n >= 3 )) && echo crit || echo warn)" power 'Сервер останавливался аварийно' "$(times $n) за $(span): $bad" 'Журнал обрывается без следов завершения работы: пропало питание, сервер завис или его сбросили.' 'https://access.redhat.com/articles/2642741' \
        "$([[ $VIRT == none ]] && echo 'Проверьте журнал iDRAC, iLO или IPMI за это время (`ipmitool sel list`) и питание.' || echo 'Проверьте на хосте, не сбрасывали ли машину и не перезагружался ли сам хост.')" 'Прочитайте последние строки перед обрывом: `journalctl -b -1 -n 100`.' 'Чтобы поймать причину в следующий раз, включите kdump.'
}

unit_log() { journalctl -u "$1" -n 60 -q --no-pager -o cat 2>/dev/null | grep -vE '^(Start(ing|ed) |Stopp(ing|ed) |(Unm|M)ount(ing|ed) |Failed to (start|mount) |Dependency failed)|dmesg\(1\) may have more|^[^ ]+: (Main process exited|Mount process exited|Control process exited|Failed with result|Scheduled restart|Start request repeated|Service RestartSec|Service hold-off|Consumed |Unit entered failed|Deactivated|Succeeded|Triggering OnFailure|Changed )|^/[^ ]+:[0-9]+: .*ignor(ing|ed)|^$' |
    awk -v n="$2" '{ all[++a] = $0 } tolower($0) ~ /error|fail|denied|cannot|could not|no such|invalid|refused|unknown|not found|emerg|fatal|exception|in use/ { bad[++b] = $0 }
        END { if (b) for (i = b > n ? b - n + 1 : 1; i <= b; i++) print bad[i]; else for (i = a > n ? a - n + 1 : 1; i <= a; i++) print all[i] }' | cut -c1-220; }
unit_hint() {   # итог, код, последние строки журнала
    case "$1 $2 $3" in
        *'Address already in use'*|*'address already in use'*|*'bind()'*98*) echo 'Порт занят другой программой. Найдите её: `ss -ltnp`.' ;;
        *'No space left'*) echo 'Нет места на диске: освободите его и запустите службу снова.' ;;
        *'Read-only file system'*) echo 'Раздел доступен только для чтения: сначала разберитесь с диском.' ;;
        *'oo many open files'*) echo 'Мало открытых файлов. Поднимите предел: `systemctl edit СЛУЖБА`, `LimitNOFILE=65536`.' ;;
        *'ermission denied'*) echo 'Нет прав. Проверьте владельца файлов, а на RHEL, Alma и Rocky ещё и SELinux: `ausearch -m avc -ts recent`.' ;;
        oom-kill*) echo 'Службе не хватило памяти.' ;;
        *'[emerg]'*|*'yntax error'*|*'unknown directive'*|*'nvalid '*'onfig'*) echo 'Ошибка в настройках. Проверьте файл: `nginx -t`, `apachectl configtest`, `sshd -t`.' ;;
        timeout*) echo 'Служба не успела запуститься или остановиться. Проверьте, чего она ждёт: сеть, базу или диск.' ;;
        *' 203 '*) echo 'Файл программы не найден или не исполняемый: проверьте ExecStart.' ;;
        *' 217 '*) echo 'Нет пользователя, от имени которого запускается служба: проверьте User.' ;;
        *' 200 '*) echo 'Нет рабочей папки службы: проверьте WorkingDirectory.' ;;
        start-limit-hit*) echo 'Служба падала несколько раз подряд. Ищите самую первую ошибку в журнале, а не последнюю.' ;;
    esac
}
unit_cause() {   # та же строка: какая из других находок могла это вызвать
    case "$1 $2 $3" in
        *'No space left'*) echo 'space inodes' ;; *'Read-only file system'*) echo 'fs disk' ;; oom-kill*) echo 'oom oom-limit' ;;
        *'ertificate has expired'*|*'ertificate expired'*) echo cert ;; *'name resolution'*|*'resolve host'*) echo 'dns no-net' ;;
    esac
}
check_units() {
    if ! have systemctl || [[ ! -d /run/systemd/system ]]; then SKIPPED+=('Службы: на этом сервере нет systemd.'); return; fi
    local unit q desc result code log level n where down=' '
    while read -r unit; do
        [[ $unit ]] || continue
        desc=$(systemctl show -p Description "$unit"); desc=${desc#*=}; result=$(systemctl show -p Result "$unit"); result=${result#*=}
        code=$(systemctl show -p ExecMainStatus "$unit"); code=${code#*=}; log=$(unit_log "$unit" 2)
        if [[ $unit =~ $IDLE_UNITS ]]; then level=info; elif [[ $unit =~ $KEY_UNITS ]]; then level=crit; else level=warn; fi
        down+="$unit "; q=$(quoted "$unit")
        if [[ $unit == *.mount ]]; then
            where=$(systemctl show -p Where "$unit"); where=${where#*=}
            CAUSE='fstab disk' found warn mount "Раздел $where не подключился" "$log" 'Раздел указан в настройках, но подключить его не удалось. Программы пишут в пустую папку на системном диске.' '' \
                "Проверьте, на месте ли диск и тот ли у него UUID: \`lsblk -f\`, \`grep $(quoted "$where") /etc/fstab\`." "Исправьте и подключите: \`systemctl daemon-reload && systemctl restart $q\`."
            continue
        fi
        CAUSE=$(unit_cause "$result" "$code" "$log") found "$level" svc-down "Служба ${unit%.service} не работает" "$desc, итог: $result${code:+, код $code}"$'\n'"$log" 'Служба включена, но завершилась с ошибкой.' '' \
            "$(put СЛУЖБА "$unit" "$(unit_hint "$result" "$code" "$log")")" "Прочитайте журнал: \`journalctl -u $q -n 100\`." "Устраните причину и запустите: \`systemctl reset-failed $q && systemctl restart $q\`."
    done < <(systemctl list-units --state=failed --plain --no-legend --no-pager 2>/dev/null | awk '{ print $1 }' | first 12)

    n=$(systemctl show '*.service' -p Id -p NRestarts -p SubState 2>/dev/null | awk -F= '$1 == "Id" { id = $2 } $1 == "NRestarts" { r = $2 } $1 == "SubState" { s = $2 } /^$/ { if (r >= 5) print r, id, s; r = 0; s = "" } END { if (r >= 5) print r, id, s }' | sort -rn | first 5)
    while read -r n unit code; do
        [[ $unit && $down != *" $unit "* ]] || continue
        log=$(unit_log "$unit" 2)
        CAUSE=$(unit_cause x "$code" "$log") found "$([[ $code == auto-restart || $unit =~ $KEY_UNITS ]] && echo crit || echo warn)" svc-crash "Служба ${unit%.service} падает и перезапускается" "Перезапусков: $n, сейчас: $code"$'\n'"$log" 'systemd поднимает службу снова и снова, а она опять падает. Пользователи видят обрывы.' 'https://jitsumi.com/posts/systemd-start-request-repeated-too-quickly-fix-restart-loop' \
            "$(put СЛУЖБА "$unit" "$(unit_hint x "$code" "$log")")" "Найдите первую ошибку: \`journalctl -u $(quoted "$unit") -n 200\`."
    done < <(printf '%s\n' "$n")
}

check_docker() {
    have docker || return $NA
    local list; list=$(timeout 15 docker ps -a --format '{{.Names}}|{{.Status}}' 2>/dev/null) || return $NA   # служба стоит: об этом скажет проверка служб
    [[ $list ]] || return $NA
    local name status n bad='' level=warn; local -a names=()
    while IFS='|' read -r name status; do
        case $status in
            Restarting*) level=crit ;;
            Dead*|*'(unhealthy)'*) ;;
            'Up Less than'*|'Up '*' second'*|'Up About a minute'*)   # между падениями контейнер на миг выглядит рабочим
                n=$(num "$(timeout 15 docker inspect -f '{{.RestartCount}}' "$name" 2>/dev/null)"); (( n >= 3 )) || continue
                level=crit; status="только что запущен, перезапусков: $n" ;;
            *) continue ;;
        esac
        bad+="$name: $status"$'\n'; names+=("$name"); (( ${#names[@]} < 8 )) || break
    done < <(printf '%s\n' "$list")
    [[ $bad ]] || return
    CAUSE=$(docker inspect -f '{{.State.OOMKilled}}' "${names[@]}" 2>/dev/null | grep -qx true && echo 'oom-limit oom') found $level container 'Контейнер не работает как надо' "${bad%$'\n'}" 'Restarting: контейнер падает и запускается снова. Unhealthy: запущен, но не проходит проверку.' '' \
        "$(put ИМЯ "$(printf '%s\n' "${names[@]}" | first 3)" 'Прочитайте журнал: `docker logs --tail 50 ИМЯ`.')" "Проверьте, не память ли: \`docker inspect -f '{{.Name}} {{.State.OOMKilled}} {{.State.ExitCode}}' ${names[*]}\`. Ответ true — поднимите предел." \
         'Код 1 или 2: ошибка в настройках или нет связи с базой. Код 137: контейнер завершили принудительно.'
}

check_net() {
    local gw dev sent=20 loss out n b slaves
    read -r gw dev < <(ip -4 route show default 2>/dev/null | awk '{ for (i = 1; i < NF; i++) { if ($i == "via") g = $(i + 1); if ($i == "dev") d = $(i + 1) } if (g) { print g, d; exit } }')
    if ! have ip; then SKIPPED+=('Шлюз и потери в сети: нет команды ip.')
    elif [[ ! $gw ]]; then
        [[ $CONTAINER == none ]] && ! ip -6 route show default 2>/dev/null | grep -q . && found info no-net 'Не задан основной шлюз' "Адреса: $ADDRESSES" 'Доступна только своя подсеть. Для изолированной сети это нормально.' '' 'Сверьте настройки с соседним сервером: `ip route`.'
    elif ! have ping; then SKIPPED+=('Потери в сети: нет команды ping.')
    else
        out=$(ping -n -c "$sent" -i 0.2 -W 1 "$gw" 2>/dev/null); loss=$(printf '%s\n' "$out" | sed -nE 's/.* ([0-9]+)(\.[0-9]+)?% packet loss.*/\1/p')
        if [[ $loss == 100 ]]; then   # шлюз может не отвечать на ping, живой виден в таблице соседей
            ip neigh show "$gw" 2>/dev/null | grep -qE 'REACHABLE|STALE|DELAY|PROBE|PERMANENT' || found crit no-net 'Шлюз не отвечает' "Шлюз $gw через $dev недоступен" 'До маршрутизатора нет связи, поэтому не работают интернет и другие подсети.' '' 'Проверьте кабель, порт коммутатора и VLAN.' 'Сверьте адрес и маску с соседним сервером: `ip addr`, `ip route`.'
        elif (( $(num "$loss") >= 10 )); then
            found warn loss 'В сети теряются пакеты' "До шлюза $gw потеряно $loss% из $sent" 'Связь есть, но с обрывами: тормозят сайты, базы и копирование.' '' 'Замените патч-корд и порт коммутатора.' 'Потери у многих: ищите петлю или перегруженный канал на коммутаторе.'
        fi
    fi
    for b in /proc/net/bonding/*; do
        [[ -f $b ]] || continue
        slaves=$(awk '/^Slave Interface/ { s = $3 } s && /^MII Status: down/ { print s }' "$b" | paste -sd' ')
        [[ $slaves ]] && found warn link "В объединённом канале ${b##*/} не работает порт" "Нет связи на: $slaves" 'Сеть держится на оставшемся порту. Отключится он, и сервер пропадёт.' '' 'Проверьте кабель, модуль SFP и порт коммутатора.' "Состояние: \`cat $b\`."
    done
    for b in /sys/class/net/*; do
        [[ -e $b/device && $(cat "$b/operstate" 2>/dev/null) == up ]] || continue
        n=$(( $(cat "$b/statistics/rx_errors") + $(cat "$b/statistics/tx_errors") )); out=$(( $(cat "$b/statistics/rx_packets") + $(cat "$b/statistics/tx_packets") ))
        (( n > 100 && n > out / 2000 )) && found warn link "Сетевая карта ${b##*/} теряет повреждённые пакеты" "$n ошибок на $out пакетов с момента загрузки" 'Обычно это плохой кабель, разъём или порт коммутатора.' '' 'Замените патч-корд или модуль SFP, попробуйте другой порт.' "Подробности: \`ip -s link show ${b##*/}\`."
        n=$(cat "$b/speed" 2>/dev/null); [[ $VIRT == none && $n =~ ^(10|100)$ && ! -d $b/wireless ]] && found warn link "Сетевая карта ${b##*/} работает на $n Мбит/с" "Обычная скорость сервера — от 1000 Мбит/с" 'Карта сбрасывает скорость, когда в кабеле повреждена пара проводов или порт коммутатора настроен вручную.' '' 'Замените патч-корд, затем попробуйте другой порт.' 'Скорость на карте и коммутаторе должна быть «Авто» с обеих сторон.'
    done
}

# Спрашивает адрес debian.org у сервера и ждёт любой ответ: dig и nslookup стоят не везде.
dns_answers() { ( exec 3<>"/dev/udp/$1/53" && printf '\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x06debian\x03org\x00\x00\x01\x00\x01' >&3 && [[ $(timeout "$2" dd bs=512 count=1 <&3 2>/dev/null | wc -c) -ge 12 ]] ) 2>/dev/null; }
check_dns() {
    local f=/etc/resolv.conf s all='' dead=''
    grep -qsE '^nameserver +127\.0\.0\.53' $f && [[ -f /run/systemd/resolve/resolv.conf ]] && f=/run/systemd/resolve/resolv.conf
    while read -r s; do
        all+="${all:+, }$s"; dns_answers "$s" 2 || dns_answers "$s" 3 || dead+="${dead:+, }$s"
    done < <(awk '$1 == "nameserver" && $2 !~ /^fe80/ && !x[$2]++ { print $2 }' $f 2>/dev/null)
    if [[ ! $all ]]; then SKIPPED+=('DNS: серверы не заданы в /etc/resolv.conf.'); return; fi
    [[ $dead ]] || return
    if [[ $dead == "$all" ]]; then
        found crit dns 'DNS не работает' "Не отвечают: $dead" 'Имена не находятся: не ставятся обновления, не уходит почта, не продлеваются сертификаты.' '' 'Проверьте сеть и UDP 53 на брандмауэре.' 'Впишите рабочие серверы в настройки сети (netplan, NetworkManager, `/etc/network/interfaces`).'
    else
        found warn dns 'Один из DNS-серверов не отвечает' "Не отвечают: $dead"$'\n'"Заданы: $all" 'Часть запросов ждёт мёртвый сервер по 5 секунд, отсюда паузы при входе по SSH и в работе сайтов.' '' 'Сервера больше нет: уберите его из настроек сети или DHCP.' 'Сервер должен работать: проверьте на нём службу DNS и порт 53.'
    fi
}

check_time() {
    [[ $CONTAINER == none ]] || return $NA
    local sync off
    sync=$(timedatectl show -p NTPSynchronized 2>/dev/null | cut -d= -f2); [[ $sync ]] || sync=$(timedatectl 2>/dev/null | sed -nE 's/.*synchronized: *(yes|no).*/\1/p')
    have chronyc && off=$(timeout 5 chronyc -n tracking 2>/dev/null | awk '/^System time/ { print $4 }')
    if [[ ! $sync ]]; then SKIPPED+=('Точность часов: timedatectl не отвечает.'); return; fi
    [[ $sync == yes ]] && awk -v o="${off:-0}" 'BEGIN { exit !(o < 1) }' && return
    found warn time 'Часы ни с кем не сверяются' "$([[ $sync == yes ]] && echo "Расхождение $off с" || echo 'Синхронизация времени не работает')" 'Часы уходят. Ломаются вход через домен, HTTPS, репликация баз и порядок записей в журналах.' '' \
        'Включите: `timedatectl set-ntp true`. Не помогло: установите chrony и запустите `chronyd`.' 'Проверьте UDP 123 до сервера времени: `chronyc sources`.' 'Большое расхождение исправьте сразу: `chronyc makestep`.'
}

check_updates() {
    local n=0 last days fresh why='' new run old
    run=$(uname -r)
    if [[ $CONTAINER == none ]]; then
        [[ -f /var/run/reboot-required ]] && why="Просят: $(sort -u /var/run/reboot-required.pkgs 2>/dev/null | first 4 | paste -sd' ' | sed 's/ /, /g')"
        [[ -f /run/reboot-needed ]] && why='Просит zypper'   # SUSE
        new=$(find /boot -maxdepth 1 -name "vmlinuz-*[.-]${run##*[.-]}" ! -name '*rescue*' 2>/dev/null | sed 's|.*/vmlinuz-||' | sort -V | tail -1)
        [[ $new && $new != "$run" && $(printf '%s\n%s\n' "$new" "$run" | sort -V | tail -1) == "$new" ]] && why+="${why:+$'\n'}Работает ядро $run, установлено $new"
        [[ $why ]] && found warn reboot 'Обновление ждёт перезагрузки' "$why"$'\n'"Работает без перезагрузки $(( UPTIME / 86400 )) дн." 'Исправления ядра и библиотек установлены, но не действуют, пока сервер не перезагрузится.' '' 'Перезагрузите в окно обслуживания.' 'Нужен только перезапуск служб: их покажет `needrestart` или `needs-restarting`.'
    fi
    if have apt-get; then
        old=$(dpkg --audit 2>/dev/null | first 4)
        [[ $old ]] && found warn update 'Установка пакетов прервана' "$(printf '%s\n' "$old" | tail -3)" 'Пакеты настроены наполовину: новые обновления не ставятся.' '' 'Завершите настройку: `dpkg --configure -a`.' 'Затем почините зависимости: `apt -f install`.'
        n=$(timeout 60 apt-get -s -o Debug::NoLocking=true upgrade 2>/dev/null | grep -ciE '^Inst .*security'); last=$(stat -c %Y /var/lib/dpkg/status 2>/dev/null)
        fresh=$(find /var/lib/apt/lists -maxdepth 1 -name '*Packages*' -printf '%T@\n' 2>/dev/null | sort -n | tail -1)
        if [[ ! $fresh ]]; then SKIPPED+=('Обновления безопасности: список пакетов пуст. Выполните `apt update` и повторите.')
        elif (( NOW - ${fresh%.*} > 30 * 86400 )); then SKIPPED+=("Свежие обновления безопасности: список пакетов от $(day "${fresh%.*}"). Выполните \`apt update\` и повторите."); fi
    elif have dnf; then
        if new=$(timeout 90 dnf -C -q updateinfo list --updates --security 2>/dev/null); then n=$(printf '%s\n' "$new" | grep -ciE '/Sec|security')
        else SKIPPED+=('Обновления безопасности: список пакетов пуст. Выполните `dnf makecache` и повторите.'); fi
        last=$(stat -c %Y /var/lib/rpm/rpmdb.sqlite /var/lib/rpm/Packages /usr/lib/sysimage/rpm/rpmdb.sqlite 2>/dev/null | sort -n | tail -1)
    elif have zypper; then
        if [[ $(find /var/cache/zypp/raw -name repomd.xml 2>/dev/null | first 1) ]]; then n=$(num "$(timeout 90 zypper -n --no-refresh patch-check 2>/dev/null | sed -nE 's/.*\(([0-9]+) security patch.*/\1/p')")
        else SKIPPED+=('Обновления безопасности: список пакетов пуст. Выполните `zypper refresh` и повторите.'); fi
        last=$(stat -c %Y /usr/lib/sysimage/rpm/Packages.db /var/lib/rpm/Packages.db /var/lib/rpm/Packages 2>/dev/null | sort -n | tail -1)
    else SKIPPED+=('Обновления безопасности: проверка умеет только apt, dnf и zypper.'); return; fi
    days=$(( last ? (NOW - last) / 86400 : 0 ))
    if (( n > 0 || days > 60 )); then
        found "$( (( days > 45 )) && echo warn || echo info)" update-old "$( (( n > 0 )) && echo "Не установлены обновления безопасности: $n" || echo "Обновления не ставились $days дн.")" "Пакеты последний раз менялись $days дн. назад" 'Сервер открыт для уже известных уязвимостей.' '' \
            "Сделайте снимок или копию, затем: \`$(have apt-get && echo 'apt update && apt upgrade' || { have dnf && echo 'dnf upgrade --security' || echo 'zypper refresh && zypper patch --category security'; })\`." \
            "Чтобы ставились сами: пакет \`$(have apt-get && echo unattended-upgrades || { have dnf && echo dnf-automatic || echo yast2-online-update-configuration; })\`."
    fi
}

check_support() {
    local id ver end left like page
    id=$(. /etc/os-release 2>/dev/null; echo "$ID"); ver=$(. /etc/os-release 2>/dev/null; echo "$VERSION_ID"); like=$id
    have pveversion && { like=proxmox; ver=$(pveversion 2>/dev/null | sed -E 's|^pve-manager/([0-9]+).*|\1|'); }
    [[ $id =~ ^(almalinux|rocky|ol)$ ]] && like=rhel; [[ $id == centos && $OS == *Stream* ]] && like=stream
    end=$(printf '%s' "$END_OF_SUPPORT" | awk -v i="$like" -v v="$ver" '$1 == i && ($2 == v || i ~ /^(rhel|centos|stream)$/ && index(v ".", $2 ".") == 1) { print $3; exit }')
    [[ ! $end && $id == ubuntu && $ver =~ ^([0-9]{2})\.([0-9]{2})$ ]] && end=$(date -d "20${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-01 +10 months -1 day" +%F)   # промежуточные выпуски живут 9 месяцев
    if [[ ! $end ]]; then [[ $id =~ ^(arch|gentoo|opensuse-tumbleweed)$ ]] || SKIPPED+=("Срок поддержки: $OS нет в таблице, уточните у разработчика."); return; fi
    left=$(days_to "$(date -d "$end" +%s)"); (( left <= 180 )) || return
    case $like in stream) page=centos-stream ;; proxmox) page=proxmox-ve ;; opensuse-leap) page=opensuse ;; rhel) [[ $id == rhel ]] && page=rhel || page=$id ;; *) page=$like ;; esac
    [[ $page == ol ]] && page=oracle-linux; [[ $page == rocky ]] && page=rocky-linux
    found "$( (( left > 90 )) && echo info || echo warn)" eol "$( (( left < 0 )) && echo 'Поддержка этой системы закончилась' || echo "Поддержка этой системы закончится через $left дн.")" "$OS, поддержка до $(day "$(date -d "$end" +%s)")" 'После этой даты не выходят исправления новых уязвимостей.' "https://endoflife.date/$page" \
        'Запланируйте переход: поднимите новый сервер и перенесите службы. Так проще вернуться назад, чем при обновлении на месте.' "$([[ $id == ubuntu ]] && echo 'Не успеваете: Ubuntu Pro продлевает исправления, `pro attach`.')"
}

check_certs() {
    have openssl || { SKIPPED+=('Сертификаты: нет openssl.'); return; }
    local file at to web=() out end begin left name served seen=' ' where any=''
    cert_dates() { openssl x509 -noout -startdate -enddate -subject -text 2>/dev/null | grep -E '^(notBefore|notAfter|subject)=|DNS:'; }
    report() {   # данные сертификата, где используется
        end=''; [[ $1 == *notAfter=* ]] || return   # порт без сертификата или файл не читается
        any=1; end=$(date -d "$(printf '%s\n' "$1" | sed -n 's/^notAfter=//p')" +%s)
        begin=$(date -d "$(printf '%s\n' "$1" | sed -n 's/^notBefore=//p')" +%s); left=$(days_to "$end"); name=$(printf '%s\n' "$1" | sed -nE 's/^subject=.*CN ?= ?([^,\/]*).*/\1/p')
        (( left < 20 && (end - NOW) * 4 <= end - begin )) && [[ $seen != *" $end/$name "* ]] || return
        seen+="$end/$name "
        found "$( (( left < 7 )) && echo crit || echo warn)" cert "$( (( end <= NOW )) && echo 'Сертификат просрочен' || { (( left )) && echo "Сертификат истекает через $left дн." || echo 'Сертификат истекает сегодня'; })" "${name:-без имени}, до $(day "$end")"$'\n'"$2" "$( (( end <= NOW )) && echo 'Сайт, почта или подключение выдают ошибку безопасности.' || echo 'Когда срок выйдет, сайт, почта или подключение начнут выдавать ошибку безопасности.')" '' \
            'Let’s Encrypt: `certbot renew` покажет, почему не продлился сам. Обычно закрыт порт 80 или сменился DNS.' 'Свой центр сертификации: выпустите новый и перезагрузите службу.' 'Проверьте, что продление запускается само: `systemctl list-timers | grep -iE "certbot|acme"`.'
    }
    # Что отдают службы прямо сейчас. Служба может слушать и на одном адресе из нескольких, поэтому спрашиваем каждый.
    while read -r at; do
        to=${at/#'*:'/127.0.0.1:}; to=${to/#0.0.0.0:/127.0.0.1:}; to=${to/#'[::]:'/[::1]:}; [[ $at == *:443 ]] && web+=("$to")
        out=$(printf '' | timeout 6 openssl s_client -connect "$to" 2>/dev/null | cert_dates); report "$out" "Отдаёт $at"
    done < <(ss -Hltn 2>/dev/null | awk '{ print $4 }' | grep -E ':(443|8443|9443|465|636|993|995|3269|5986|6443|8006|8883)$' | sort -u | first 20)
    # Файлы из настроек. Заодно ловим частый случай: файл обновлён, а служба отдаёт старый.
    while read -r file; do
        [[ -r $file ]] || continue
        out=$(cert_dates < "$file"); report "$out" "Файл $file"
        name=$(printf '%s\n' "$out" | grep -oE 'DNS:[^, ]+' | first 1 | cut -d: -f2); [[ $name && $name != '*'* && $end ]] || continue
        for to in "${web[@]}"; do
            served=$(printf '' | timeout 6 openssl s_client -connect "$to" -servername "$name" 2>/dev/null | openssl x509 -noout -enddate -checkhost "$name" 2>/dev/null)
            [[ $served == *'does match'* ]] && break
        done
        [[ $served == *'does match'* ]] || continue
        where=$(date -d "$(printf '%s\n' "$served" | sed -n 's/^notAfter=//p')" +%s)
        (( where < end - 86400 )) && found warn cert-old "Сертификат $name обновлён, но служба отдаёт старый" "Файл $file до $(day "$end"), порт 443 отдаёт до $(day "$where")" 'Веб-сервер читает сертификат только при запуске. Продление прошло, а перезагрузки службы не было.' 'https://boringutils.com/guides/site-still-shows-old-certificate' \
            'Перезагрузите службу: `systemctl reload nginx` или `systemctl reload apache2`.' 'Чтобы это происходило само, положите исполняемый файл с этой командой в `/etc/letsencrypt/renewal-hooks/deploy/`.'
    done < <(grep -rhsE '^\s*(ssl_certificate|SSLCertificateFile|smtpd_tls_cert_file|ssl_cert)\b' /etc/nginx /etc/apache2/sites-enabled /etc/httpd/conf.d /etc/postfix/main.cf /etc/dovecot/conf.d 2>/dev/null | sed -E 's/.*[ =<]([^ ;<=]+);?\s*$/\1/' | sort -u | first 40)
    [[ $any ]] || return $NA
}

check_ssh() {
    local n auth
    have journalctl || return $NA
    n=$(journalctl -q --no-pager -o cat --since -24h -t sshd -t sshd-session 2>/dev/null | grep -cE 'Failed password|Invalid user'); (( n >= 200 )) || return
    auth=$(sshd -T 2>/dev/null | awk '$1 == "passwordauthentication" { print $2 }')
    [[ $auth == no ]] && return
    found warn ssh-brute 'По SSH подбирают пароль' "Неудачных попыток за сутки: $n" 'Сервер виден из интернета, и вход по паролю включён.' '' 'Настройте вход по ключу и отключите пароль: `PasswordAuthentication no` в `/etc/ssh/sshd_config`, проверка `sshd -t`, затем `systemctl reload ssh`.' 'Откройте SSH только для своих адресов или через VPN.' 'Временная мера: `fail2ban`.'
}

collect_other() {   # частые ошибки, которых нет в базе: специалист должен их видеть
    have journalctl || return
    journalctl -q --no-pager -o short-unix -p 3 --since "-$PERIOD seconds" 2>/dev/null | tail -n 20000 | grep -vE ' (kernel|systemd|sshd|sshd-session|sudo)(\[[0-9]+\])?: ' |
        awk 'NF > 3 { t = $1; s = $3; sub(/(\[[0-9]+\])?:$/, "", s); $1 = $2 = $3 = ""; x = substr($0, 4, 200); k = s x; gsub(/[0-9a-f]*[0-9][0-9a-f]*/, "#", k); n[k]++; last[k] = t; src[k] = s; txt[k] = x } END { for (k in n) if (n[k] >= 5) print n[k] "\t" last[k] "\t" src[k] "\t" txt[k] }' | sort -rn | first 6
}

# ═══ ВЫВОД ═══

js() { local s=$1; s=${s//\\/\\\\}; s=${s//\"/\\\"}; s=${s//$'\t'/ }; s=${s//$'\n'/\\n}; printf '"%s"' "$s"; }
js_list() { local sep='' s; printf '['; while IFS= read -r s; do [[ $s ]] || continue; printf '%s' "$sep"; js "$s"; sep=,; done < <(printf '%s\n' "$1"); printf ']'; }
name_of() { case $1 in crit) echo 'Срочно' ;; warn) echo 'Важно' ;; *) echo 'К сведению' ;; esac; }

print_json() {
    local i sep=''
    printf '{"Host":'; js "$HOST"; printf ',"OS":'; js "$OS"; printf ',"When":'; js "$(date -d "@$NOW" '+%d.%m.%Y %H:%M')"; printf ',"Took":%d,"Facts":[' $(( $(date +%s) - NOW ))
    while IFS='|' read -r i s; do [[ ${s// } ]] || continue; printf '%s{"Name":' "$sep"; js "$i"; printf ',"Value":'; js "$s"; printf '}'; sep=,; done < <(printf '%s\n' "$FACTS")
    printf '],"Findings":['; sep=''
    for i in $ORDER; do
        printf '%s{"N":%d,"Key":' "$sep" "$i"; js "${F_KEY[i]}"; printf ',"Level":"%s","Title":' "${F_LEVEL[i]}"; js "${F_TITLE[i]}"; printf ',"Seen":'; js_list "${F_SEEN[i]}"
        printf ',"Why":'; js "${F_WHY[i]}"; printf ',"Fix":'; js_list "${F_FIX[i]}"; printf ',"Url":'; js "${F_URL[i]}"; printf ',"After":'; js "$(after "$i")"; printf '}'; sep=,
    done
    printf '],"Load":{"Cpu":%d,"Seconds":%d,"Disks":' "$(num "$CPU")" "$SECONDS_LOAD"
    js_list "$(printf '%s\n' "$LOAD" | awk -F'\t' '$1 == "disk" && $2 !~ /^(dm-|md)/ && $2 !~ /^(sd|vd|xvd|hd)[a-z]+[0-9]+$/ && $2 !~ /^(nvme|mmcblk).*p[0-9]+$/ { print $2 ": ответ " $4 " мс, занят на " $5 "%" }')"
    printf ',"Apps":['; sep=''
    while IFS=$'\t' read -r _ n c p r w _; do [[ $n ]] || continue; printf '%s{"Name":' "$sep"; js "$n"; printf ',"Count":%d,"Cpu":%s,"Ram":' "$c" "$p"; js "$(size "$r")"; printf ',"Io":'; js "$(size "$w")/с"; printf '}'; sep=,; done \
        < <(printf '%s\n' "$LOAD" | grep '^app' | { t=$(cat); { printf '%s\n' "$t" | sort -t$'\t' -k4 -rn | first 5; printf '%s\n' "$t" | sort -t$'\t' -k5 -rn | first 5; } | sort -u -t$'\t' -k2,2 | awk -F'\t' '$4 > 0 || $5 > 0' | sort -t$'\t' -k4,4rn -k5,5rn; })
    printf ']},"Other":['; sep=''
    while IFS=$'\t' read -r n t s x; do [[ $s ]] || continue; printf '%s{"Source":' "$sep"; js "$s"; printf ',"Id":"","Count":%d,"Last":' "$n"; js "$(when "$t")"; printf ',"Text":'; js "$x"; printf '}'; sep=,; done < <(printf '%s\n' "$OTHER")
    printf '],"Ok":'; js_list "$(printf '%s\n' "${OK[@]}")"; printf ',"Skipped":'; js_list "$(printf '%s\n' "${SKIPPED[@]}")"; printf '}\n'
}

after() {   # заголовок вероятной причины, если она тоже найдена
    local k i; for k in ${F_CAUSE[$1]}; do for i in $ORDER; do [[ ${F_KEY[i]} == "$k" && ${F_LEVEL[i]} != info && $i != "$1" ]] && { echo "${F_TITLE[i]}"; return; }; done; done
}

print_text() {
    local i s c n=0 bold='' dim='' off='' color cmd='s/`//g'; local -A tone=([crit]='' [warn]='' [info]='')
    [[ -t 1 ]] && bold=$'\e[1m' dim=$'\e[2m' off=$'\e[0m' tone=([crit]=$'\e[31m' [warn]=$'\e[33m' [info]=$'\e[36m') cmd=$'s/`([^`]*)`/\e[1m\\1\e[0m/g'   # команды выделяем жирным
    printf '\n%s%s%s  %s\n%s\n' "$bold" "$HOST" "$off" "$OS" "$(printf '%s\n' "$FACTS" | grep -E '^(Модель|Работает).*\|.*[^ ]' | sed 's/|/: /' | paste -sd';' | sed 's/;/; /g')"
    for i in $ORDER; do
        color=${tone[${F_LEVEL[i]}]}; (( n++ ))
        printf '\n%s%d. %s.%s %s%s%s\n' "$color" "$n" "$(name_of "${F_LEVEL[i]}")" "$off" "$bold" "${F_TITLE[i]}" "$off"
        printf '%s\n' "${F_SEEN[i]}" | sed '/^$/d; s/^/   /'
        c=$(after "$i"); [[ $c ]] && printf '   Возможно, это следствие. Сначала исправьте «%s».\n' "$c"
        printf '   %s%s%s\n' "$dim" "${F_WHY[i]}" "$off"
        printf '%s\n' "${F_FIX[i]}" | sed -E "$cmd; s/^/   → /"
        [[ ${F_URL[i]} ]] && printf '   %sИсточник: %s%s\n' "$dim" "${F_URL[i]}" "$off"
    done
    (( n )) || printf '\nСбоев не найдено.\n'
    (( ${#SKIPPED[@]} )) && { printf '\n%sНе проверено%s\n' "$bold" "$off"; for s in "${SKIPPED[@]}"; do printf '   %s\n' "$s" | sed -E "$cmd"; done; }
    [[ $OTHER ]] && { printf '\n%sДругие частые ошибки в журнале%s\n' "$bold" "$off"; printf '%s\n' "$OTHER" | while IFS=$'\t' read -r c _ s x; do printf '   %s, %s: %s\n' "$(times "$c")" "$s" "$x"; done; }
    printf '\n%sВ порядке: %d%s%s\n' "$dim" "${#OK[@]}" "$( (( BUILD )) && echo ". IT CSL Helper, сборка $BUILD, csl.by")" "$off"
    [[ $(date +%s) -gt $(date -d "$TABLES_CHECKED +6 months" +%s) ]] && printf 'Сроки поддержки сверялись %s. Обновите diag.sh.\n' "$TABLES_CHECKED"
    return 0
}

# ═══ ЗАПУСК ═══

prepare() {
    PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin
    if locale -a 2>/dev/null | grep -qix 'c\.utf-\?8'; then export LC_ALL=C.UTF-8; else export LC_ALL=C; fi
    unset LANGUAGE; shopt -u patsub_replacement 2>/dev/null
    PERIOD=1209600 SECONDS_LOAD=10 JSON='' RAID_CARD='' LOAD='' CPU=0 OTHER='' KLOG=''
    NOW=$(date +%s); TODAY=$(date +%d.%m); HOST=$(uname -n); UPTIME=$(cut -d. -f1 /proc/uptime)
    OS="$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-Linux}"), ядро $(uname -r)"
    VIRT=$(systemd-detect-virt --vm 2>/dev/null)
    [[ $VIRT ]] || { grep -q '^flags.*hypervisor' /proc/cpuinfo && VIRT=vm || VIRT=none; }
    if [[ -f /.dockerenv || -f /run/.containerenv ]]; then CONTAINER=yes; else CONTAINER=$(systemd-detect-virt --container 2>/dev/null); CONTAINER=${CONTAINER:-none}; fi   # старые версии не узнают Docker
    RAID_TOOLS=$(raid_tools)
    ADDRESSES=$(ip -o -4 addr show scope global 2>/dev/null | awk '$2 !~ /^(docker|br-|veth|virbr|cni|flannel)/ { sub(/\/.*/, "", $4); printf "%s%s", s, $4; s = ", " }')
}
collect_facts() {
    local d=/sys/class/dmi/id
    FACTS="Модель|$(cat $d/sys_vendor 2>/dev/null) $(cat $d/product_name 2>/dev/null)
Серийный номер|$(cat $d/product_serial 2>/dev/null)
BIOS|$(cat $d/bios_version 2>/dev/null) $(cat $d/bios_date 2>/dev/null)
Процессор|$(sed -n 's/^model name[^:]*: *//p' /proc/cpuinfo | first 1), логических ядер: $(getconf _NPROCESSORS_ONLN)
Память|$(size "$(mem MemTotal)")
Диски|$(lsblk -dn -o NAME,SIZE,MODEL -e 1,2,7,11 2>/dev/null | sed -E 's/ +/ /g; s/ $//' | paste -sd';' | sed 's/;/; /g')
Адреса|$ADDRESSES
Виртуализация|$([[ $VIRT == none ]] || echo "$VIRT")
Работает без перезагрузки|$(( UPTIME / 86400 )) дн. $(( UPTIME % 86400 / 3600 )) ч"
}

main() {
    prepare
    while (( $# )); do
        case $1 in
            --json) JSON=1 ;;
            --days) PERIOD=$(awk -v d="$2" 'BEGIN { printf "%d", d * 86400 }'); shift ;;
            --seconds) SECONDS_LOAD=$(num "$2"); shift ;;
            *) echo 'Использование: sudo bash diag.sh [--days 14] [--seconds 10] [--json]' >&2; exit 64 ;;
        esac
        shift
    done
    (( PERIOD > 0 && SECONDS_LOAD > 0 )) || { echo 'Нужны числа больше нуля, для --seconds целое.' >&2; exit 64; }
    [[ $JSON ]] || echo 'Проверяю этот сервер. Обычно до минуты.' >&2
    (( EUID == 0 )) || SKIPPED+=('Скрипт запущен без прав root: SMART, часть журналов и чужие процессы не видны. Запустите через sudo.')

    check 'Нагрузка: процессор, память, диск' check_load
    check 'Место на дисках' check_space
    check 'Число файлов (inode)' check_inodes
    check 'Здоровье дисков (SMART)' check_smart
    check 'RAID, ZFS, LVM' check_raid
    check "Журнал ядра за $(span)" check_kernel
    check 'Разделы, сетевые папки, fstab' check_mounts
    check 'Аварийные перезагрузки' check_boots
    check 'Службы' check_units
    check 'Контейнеры Docker' check_docker
    check 'Сеть и шлюз' check_net
    check 'DNS' check_dns
    check 'Точность часов' check_time
    check 'Обновления и перезагрузка' check_updates
    check 'Срок поддержки системы' check_support
    check 'Сертификаты' check_certs
    check 'Подбор пароля по SSH' check_ssh
    OTHER=$(collect_other); collect_facts

    local i l r; ORDER=${!F_KEY[*]}
    ORDER=$(for i in $ORDER; do   # срочность, причины раньше следствий, место в FIRST, порядок проверок
        case ${F_LEVEL[i]} in crit) l=0 ;; warn) l=1 ;; *) l=2 ;; esac
        r=${FIRST%% "${F_KEY[i]}" *}; [[ $r == "$FIRST" ]] && r=99 || r=${#r}
        echo "$l $([[ $(after "$i") ]] && echo 1 || echo 0) $r $i"
    done | sort -n -k1,1 -k2,2 -k3,3 -k4,4 | cut -d' ' -f4 | paste -sd' ')
    # Вывод программ бывает с управляющими символами и битой кодировкой, JSON такого не терпит.
    if [[ $JSON ]]; then print_json | tr -d '\000-\011\013-\037' | iconv -c -f UTF-8 -t UTF-8; else print_text; fi
    [[ " ${F_LEVEL[*]} " == *' crit '* ]] && exit 2; [[ " ${F_LEVEL[*]} " == *' warn '* ]] && exit 1; exit 0
}

# Скрипт приходит и через stdin (ssh ... bash -s), поэтому проверки не должны его читать.
[[ ${DIAG_TEST-} ]] || main "$@" </dev/null
