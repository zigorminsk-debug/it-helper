#!/usr/bin/env bash
# Проверяет правила diag.sh на образцах журналов и вывода программ: bash tests/test.sh
# На сервере GitHub (CI=true) ещё и ломает систему по-настоящему, поэтому там нужен root.
# shellcheck disable=SC2016,SC2032,SC2034,SC2086,SC2317,SC2329
cd "$(dirname "$0")/.." || exit
DIAG_TEST=1; . ./diag.sh
prepare; failed=0 checked=0
fail() { (( failed++ )); echo "СБОЙ    $1"; if [[ ${CI-} ]]; then echo "::error::$1"; fi; }   # на GitHub сбой виден и на странице запуска

# want что_проверяем проверка ожидаемые «уровень:ключ» через пробел [команда, которая должна быть в советах]... Подменяем команды функциями с образцами.
want() {
    local got i name=$1 check=$2 keys=$3; shift 3; F_LEVEL=() F_KEY=() F_TITLE=() F_SEEN=() F_WHY=() F_URL=() F_FIX=() F_CAUSE=() SKIPPED=()
    "$check"; got=$(for i in "${!F_KEY[@]}"; do echo "${F_LEVEL[i]}:${F_KEY[i]}"; done | sort | paste -sd' ')
    (( checked++ ))
    if [[ $got == "$(printf '%s\n' $keys | sort | paste -sd' ')" ]]; then echo "  ок    $name"; else fail "$name: ждали «$keys», получили «$got»"; fi
    for i in "$@"; do [[ "${F_FIX[*]}" == *"\`$i\`"* ]] || fail "$name: в советах нет команды «$i»"; done
    # Имя известно, а в команде осталось слово заглавными. НОВЫЙ диск и ПАПКУ, которую ещё предстоит найти, программа знать не может.
    got=$(printf '%s\n' "${F_FIX[@]}" | awk -F'`' '{ for (i = 2; i <= NF; i += 2) print $i }' | sed 's/НОВЫЙ//g; s/ПАПКА//g' | LC_ALL=C grep -aE $'(\xD0[\x90-\xAF]){3,}'); [[ $got ]] && fail "$name: имя не подставлено: $got"
    [[ ${SHOW-} ]] && for i in "${!F_KEY[@]}"; do printf '        %s\n' "${F_TITLE[i]}" "${F_SEEN[i]}" "${F_FIX[i]}"; done
    return 0
}
timeout() { shift; "$@"; }
same() { (( checked++ )); if [[ $2 == "$3" ]]; then echo "  ок    $1"; else fail "$1: ждали «$3», получили «$2»"; fi; }
same 'имена в командах: простое, с пробелом, с апострофом, опасные' "$(put ФАЙЛ $'/var/log/a.log\n/var/log/b c.log\n/tmp/$(id)\'x\n-rf\n/tmp/`id`' 'ФАЙЛ `df`, ФАЙЛ `rm ФАЙЛ ФАЙЛ.1`.')" "ФАЙЛ \`df\`, ФАЙЛ \`rm /var/log/a.log /var/log/a.log.1\`, \`rm '/var/log/b c.log' '/var/log/b c.log'.1\`, \`rm '/tmp/\$(id)'\\''x' '/tmp/\$(id)'\\''x'.1\`."
same 'имени нет: слово остаётся' "$(put ФАЙЛ '' 'Удалите `rm ФАЙЛ`.')" 'Удалите `rm ФАЙЛ`.'

# ── Журнал ядра ──
klog() { SAMPLE=$1; }
read_klog() { printf '%s\n' "$SAMPLE" | sed "s/^/$(( NOW - 3600 )).5 srv kernel: /"; }
klog 'usb 1-1: new high-speed USB device number 2 using xhci_hcd
EXT4-fs (sda1): mounted filesystem with ordered data mode. Quota mode: none.
EXT4-fs (sda1): re-mounted. Opts: errors=remount-ro
docker0: port 1(veth1a2b3c) entered disabled state
sr 0:0:0:0: [sr0] tag#0 Sense Key : Not Ready [current]
I/O error, dev sr0, sector 0 op 0x0:(READ) flags 0x0 phys_seg 1 prio class 2'
want 'обычный журнал: тихо' check_kernel ''
klog 'mysqld invoked oom-killer: gfp_mask=0x140cca(GFP_HIGHUSER_MOVABLE|__GFP_COMP), order=0, oom_score_adj=0
Out of memory: Killed process 2345 (mysqld) total-vm:12345678kB, anon-rss:8123456kB, file-rss:0kB, shmem-rss:0kB, UID:27 pgtables:16000kB oom_score_adj:0
oom-kill:constraint=CONSTRAINT_NONE,nodemask=(null),cpuset=/,mems_allowed=0,global_oom,task_memcg=/system.slice/mariadb.service,task=mysqld,pid=2345,uid=27'
want 'нехватка памяти' check_kernel 'crit:oom' 'systemctl edit mariadb.service'
klog 'Memory cgroup out of memory: Killed process 777 (java) total-vm:4048576kB, anon-rss:1048576kB, file-rss:0kB, shmem-rss:0kB, UID:1000 pgtables:3000kB oom_score_adj:0
oom-kill:constraint=CONSTRAINT_MEMCG,nodemask=(null),cpuset=/,mems_allowed=0,oom_memcg=/system.slice/docker-0123456789abcdef0123.scope,task_memcg=/system.slice/docker-0123456789abcdef0123.scope,task=java,pid=777,uid=1000
oom-kill:constraint=CONSTRAINT_MEMCG,nodemask=(null),cpuset=/,mems_allowed=0,oom_memcg=/system.slice/tomcat.service,task_memcg=/system.slice/tomcat.service,task=java,pid=778,uid=1000'
docker() { [[ $* == *0123456789ab ]] && echo '/web 1610612736'; }
want 'предел памяти контейнера' check_kernel 'warn:oom-limit' 'docker update --memory 3072m --memory-swap 3072m web' 'systemctl edit tomcat.service'
unset -f docker
klog 'blk_update_request: critical medium error, dev sda, sector 1234567890 op 0x0:(READ) flags 0x0 phys_seg 1 prio class 0
I/O error, dev nvme0n1, sector 2048 op 0x1:(WRITE) flags 0x800 phys_seg 1 prio class 2'
want 'ошибки чтения диска' check_kernel 'crit:disk' 'smartctl -a /dev/sda' 'smartctl -a /dev/nvme0n1'
klog 'ata1.00: exception Emask 0x10 SAct 0x0 SErr 0x4050002 action 0x6 frozen
ata1: hard resetting link
nvme nvme0: I/O 123 QID 4 timeout, aborting'
want 'диск пропадает' check_kernel 'warn:disk-timeout'
klog 'EXT4-fs error (device sda1): ext4_find_entry:1456: inode #2: comm ls: reading directory lblock 0
EXT4-fs (sda1): Remounting filesystem read-only'
want 'повреждён ext4' check_kernel 'crit:fs' 'fsck -f /dev/sda1'
klog 'XFS (dm-0): Metadata corruption detected at xfs_agi_read_verify+0x5e/0x110 [xfs], xfs_agi block 0x2'
want 'повреждён XFS' check_kernel 'crit:fs' 'xfs_repair /dev/dm-0'
klog 'INFO: task jbd2/sda1-8:345 blocked for more than 120 seconds.'
want 'процесс ждёт диск' check_kernel 'warn:hung'
klog 'watchdog: BUG: soft lockup - CPU#2 stuck for 22s! [kworker/2:1:1234]'
want 'процессор зависал' check_kernel 'warn:lockup'
klog 'EDAC MC0: 1 CE memory read error on CPU_SrcID#0_Ha#0_Chan#1_DIMM#0 (channel:1 slot:0 page:0x1234 offset:0x0 grain:32 syndrome:0x0)'
want 'ошибка памяти исправлена' check_kernel 'warn:hw-corrected'
klog 'EDAC MC0: 1 UE memory read error on CPU_SrcID#0_Ha#0_Chan#1_DIMM#0 (channel:1 slot:0 page:0x1234 offset:0x0 grain:32)'
want 'ошибка памяти не исправлена' check_kernel 'crit:hw-fatal'
klog "$(for i in 1 2 3 4 5; do echo "CPU$i: Core temperature above threshold, cpu clock throttled (total events = $i)"; done)"
want 'перегрев' check_kernel 'warn:cpu-throttle'
klog 'nf_conntrack: nf_conntrack: table full, dropping packet'
want 'таблица соединений' check_kernel 'crit:conntrack'
klog "$(for i in 1 2 3; do echo 'nfs: server 10.0.0.5 not responding, still trying'; echo 'igb 0000:01:00.0 eno1: igb: eno1 NIC Link is Down'; echo "php-fpm[$i]: segfault at 0 ip 000055d0 sp 00007ffd error 4 in php-fpm[55d000+1000]"; done)"
want 'NFS, кабель, падение программы' check_kernel 'warn:nfs warn:link warn:app-crash' 'ping -c 100 10.0.0.5' 'coredumpctl info php-fpm'

# ── Диски ──
VIRT=none
smartctl() { [[ $1 == --scan ]] && { echo '/dev/sda -d sat # /dev/sda [SAT], ATA device'; return; }; printf '%s\n' "$SMART"; return "$SMART_RC"; }
ata='=== START OF INFORMATION SECTION ===
Device Model:     ST4000NM0035-1V4107
Serial Number:    ZC1234AB
SMART support is: Enabled
SMART overall-health self-assessment test result: PASSED
ID# ATTRIBUTE_NAME          FLAG     VALUE WORST THRESH TYPE      UPDATED  WHEN_FAILED RAW_VALUE'
row() { printf '%3d %-23s 0x0033   100   100   010    Pre-fail  Always       -       %s\n' "$1" "$2" "$3"; }
if (( EUID == 0 )); then
    SMART_RC=0 SMART="$ata"$'\n'"$(row 5 Reallocated_Sector_Ct 0; row 197 Current_Pending_Sector 0; row 194 Temperature_Celsius '35 (Min/Max 20/45)')"; want 'SMART: здоровый диск' check_smart ''
    SMART_RC=0 SMART="$ata"$'\n'"$(row 5 Reallocated_Sector_Ct 24; row 197 Current_Pending_Sector 8)"; want 'SMART: нечитаемые секторы' check_smart 'crit:disk'
    SMART_RC=0 SMART="$ata"$'\n'"$(row 5 Reallocated_Sector_Ct 24)"; want 'SMART: износ' check_smart 'warn:disk-worn'
    SMART_RC=8 SMART="$ata"; want 'SMART: предсказан отказ' check_smart 'crit:disk'
    nvme='Model Number:                       Samsung SSD 980 PRO 1TB
Serial Number:                      S5GXNF0R123456
SMART overall-health self-assessment test result: PASSED
Available Spare:                    100%
Media and Data Integrity Errors:    0'
    SMART_RC=0 SMART="$nvme"$'\nCritical Warning:                   0x00\nPercentage Used:                    3%'; want 'NVMe: здоровый' check_smart ''
    SMART_RC=0 SMART="$nvme"$'\nCritical Warning:                   0x00\nPercentage Used:                    97%'; want 'NVMe: ресурс кончается' check_smart 'warn:disk-worn'
    SMART_RC=8 SMART="${nvme/Errors:    0/Errors:    1,204}"$'\nCritical Warning:                   0x04\nPercentage Used:                    3%'; want 'NVMe: ошибки данных' check_smart 'crit:disk'
    SMART_RC=0 SMART=$'Product:              ST600MM0008\nSerial number:        W0M12345\nSMART support is:     Available - device has SMART capability.\nSMART Health Status: OK\nElements in grown defect list: 12'; want 'SAS: дефекты поверхности' check_smart 'warn:disk-worn'
fi
unset -f smartctl

zpool() { :; }; lvs() { :; }
read_mdstat() { printf '%s\n' 'Personalities : [raid1] [raid6] [raid5] [raid4]' "$MD" 'unused devices: <none>'; }
MD='md0 : active raid1 sdb1[1] sda1[0]
      976630464 blocks super 1.2 [2/2] [UU]
      bitmap: 1/8 pages [4KB], 65536KB chunk'
want 'RAID: исправен' check_raid ''
MD='md0 : active raid1 sdb1[1](F) sda1[0]
      976630464 blocks super 1.2 [2/1] [U_]

md1 : active raid5 sdc1[0] sdd1[1] sde1[2]
      1953260544 blocks super 1.2 level 5, 512k chunk, algorithm 2 [3/3] [UUU]'
want 'RAID: выпал диск' check_raid 'crit:raid' 'mdadm --manage /dev/md0 --fail /dev/sdb1 --remove /dev/sdb1' 'sgdisk -R /dev/НОВЫЙ /dev/sda && sgdisk -G /dev/НОВЫЙ'
MD='md0 : active raid1 sdb1[2] sda1[0]
      976630464 blocks super 1.2 [2/1] [U_]
      [==>..................]  recovery = 12.6% (123456/976630464) finish=80.1min speed=177000K/sec'
want 'RAID: перестройка' check_raid 'warn:raid'
MD='md127 : inactive sdb1[1](S) sda1[0](S)
      1953260544 blocks super 1.2'
want 'RAID: не собрался' check_raid 'crit:raid' 'mdadm --examine /dev/sda1 /dev/sdb1 | grep -E "/dev/|Events"'
MD=''; zpool() { [[ $1 == list ]] && { printf 'tank\tDEGRADED\nbackup\tONLINE\n'; return; }; printf '%s\n' '  pool: backup' '        backup  ONLINE  0 0 0' '  pool: tank' ' state: DEGRADED' '        NAME        STATE     READ WRITE CKSUM' '        tank        DEGRADED     0     0     0' '          mirror-0  DEGRADED     0     0     0' '            sda     ONLINE       0     0     0' '            sdb     FAULTED      3    85     0  too many errors'; }
want 'ZFS: пул повреждён' check_raid 'crit:raid' 'zpool replace tank sdb НОВЫЙ' 'zpool clear tank && zpool scrub tank'
zpool() { :; }; (( EUID == 0 )) && { lvs() { printf '%s\n' '  -wi-ao---- pve/root  ' '  twi-aotz-- pve/data 96.40 12.10' '  Vwi-aotz-- pve/vm-100 98.00 '; }; want 'LVM: тонкий пул полон' check_raid 'crit:thin'; }
unset -f zpool lvs

# Вывод утилит RAID-контроллеров по документации Broadcom, Huawei и разбору HPE на serverfault.com.
pd() { printf '%s\n' "$1 $2 0 3.637 TB SATA HDD N N 512B ST4000NM000B-2TF100 U -" "Drive /c0/e252/s${1#*:} State :" 'Media Error Count = 0' "Predictive Failure Count = ${3:-0}" 'S.M.A.R.T alert flagged by drive = No'; }
storcli64() { [[ $1 == /call ]] || return 0; printf '%s\n' 'Controller = 0' 'DG/VD TYPE  State Access Consist Cache Cac sCC     Size Name' "0/0   RAID1 $VD  RW     Yes     RWBD  -   ON  1.745 TB main" 'Cachevault_Info :' "CVPM02 $CV 28C  -    2016/11/04"; pd '252:0    48' Onln; pd '252:1    49' "$PD" "$PF"; }
RAID_TOOLS=storcli64
VD=Optl CV=Optimal PD=Onln  PF=0; want 'storcli: исправен' check_raid ''
VD=Dgrd CV=Optimal PD=Offln PF=0; want 'storcli: выпал диск' check_raid 'crit:raid' 'storcli64 /c0/e252/s1 start locate'
VD=Optl CV=Failed  PD=Onln  PF=3; want 'storcli: диск предсказывает отказ, батарея мертва' check_raid 'warn:raid warn:raid-cache' 'storcli64 /c0/e252/s1 start locate'
VD=Dgrd CV=Optimal PD=Rbld  PF=0; want 'storcli: перестройка' check_raid 'warn:raid'
storcli2() { [[ $1 == /call ]] || return 0; printf '%s\n' 'Controller = 0' 'TOPOLOGY :' "$TOPO" 'VD LIST :' 'DG/VD TYPE   State Access CurrentCache DefaultCache      Size Name' "0/2   RAID1  $VD   RW     NR,WB        NR,WB      558.406 GiB sys" 'PD LIST :' \
    'EID:Slt PID State Status  DG        Size Intf Med SED_Type SeSz Model            Sp LU/NS Count Alt-EID' '326:14  297 Conf  Online   0 558.406 GiB SAS  HDD -        512B ST600MM0009      U            1 -' "326:15  298 $PD   0 558.406 GiB SAS  HDD -        512B ST600MM0009      U            1 -" \
    'Type    SubType Voltage(mV) Temperature(C) Status' "Battery None           3896             27 $CV" 'Drive /c0/e326/s15 :' 'LU/NS 0/- Properties for Drive /c0/e326/s15  :' "Predictive Failure Count = $PF" 'Last Predictive Failure Event Sequence Number = 17'; }
RAID_TOOLS=storcli2 TOPO=' 0 0    1   326:15   298 DRIVE  Conf  Online  N  558.406 GiB dflt N       -'
VD=Optl CV=Optimal PD='Conf  Online ' PF=0; want 'storcli2: исправен' check_raid ''
VD=Dgrd CV=Optimal PD='UConf Bad    ' PF=0; want 'storcli2: диск неисправен' check_raid 'crit:raid' 'storcli2 /c0/e326/s15 start locate'
VD=Dgrd CV=Optimal PD='Conf  Rebuild' PF=0; want 'storcli2: перестройка' check_raid 'warn:raid'
VD=Optl CV=Failed  PD='Conf  Online ' PF=4; want 'storcli2: диск предсказывает отказ, батарея мертва' check_raid 'warn:raid warn:raid-cache' 'storcli2 /c0/e326/s15 start locate'
TOPO=' 0 0    1   -        -   DRIVE  Conf  Missing -  558.406 GiB -    -       -'; VD=Dgrd CV=Optimal PD='JBOD  Good   ' PF=0; want 'storcli2: диск вынут' check_raid 'crit:raid'
ssacli() { if [[ $* == *config ]]; then printf '%s\n' 'Smart Array P440ar in Slot 3 (Embedded)' "      logicaldrive 1 (931.5 GB, RAID 1, $LD)" '      physicaldrive 1I:1:1 (port 1I:box 1:bay 1, SATA HDD, 1 TB, OK)' "      physicaldrive 1I:1:2 (port 1I:box 1:bay 2, SATA HDD, 1 TB, $PD)" '      physicaldrive 1I:1:3 (port 1I:box 1:bay 3, SATA HDD, 1 TB, OK, spare)'; else printf '   %s\n' 'Controller Status: OK' "Cache Status: $CV" 'Battery/Capacitor Status: OK'; fi; }
RAID_TOOLS=ssacli
LD=OK PD=OK CV=OK; want 'ssacli: исправен' check_raid ''
LD='Interim Recovery Mode' PD=Failed CV=OK; want 'ssacli: выпал диск' check_raid 'crit:raid' 'ssacli ctrl slot=3 pd 1I:1:2 modify led=on'
LD=OK PD='Predictive Failure' CV='Temporarily Disabled'; want 'ssacli: диск предсказывает отказ, кэш отключён' check_raid 'warn:raid warn:raid-cache'
RAID_TOOLS=''; unset -f storcli64 storcli2 ssacli pd

find() { :; }; du() { echo "1	x"; }
df() { printf 'Filesystem Type 1-blocks Used Available Capacity Mounted on\n%s\n' "$DF"; }
DF='/dev/sda2 ext4 107374182400 42949672960 64424509440 40% /'; want 'место есть' check_space ''
DF='/dev/sda2 ext4 107374182400 104152956928 3221225472 97% /'; want 'место кончается' check_space 'crit:space'
DF='/dev/sdb1 xfs 10995116277760 9345848836096 1649267441664 85% /data'; want 'большой диск, занятый на 85%' check_space ''
DF='/dev/sda1 vfat 535805952 522190848 13615104 98% /boot/efi'; want 'раздел EFI не считаем' check_space ''
df() { printf 'Filesystem Inodes IUsed IFree IUse%% Mounted on\n/dev/sda2 6553600 6553580 20 100%% /\n/dev/sdb1 0 0 0 - /btrfs\n'; }; want 'кончились inode' check_inodes 'crit:inodes'
unset -f df find du

# ── Сертификаты, контейнеры ──
expires() { cert_text="notBefore=$(date -ud "$1 -90 days" '+%b %e %T %Y GMT')
notAfter=$(date -ud "$1" '+%b %e %T %Y GMT')
subject=CN = shop.example"; }
ss() { echo 'LISTEN 0 511 0.0.0.0:443 0.0.0.0:*'; }; grep() { [[ $1 == -rhsE ]] || command grep "$@"; }
openssl() { [[ $1 != x509 || ! $cert_text ]] || printf '%s\n' "$cert_text"; }
cert_text='';           want 'порт без сертификата: тихо' check_certs ''
expires '+60 days';     want 'сертификат живёт долго' check_certs ''
expires '+3 days';      want 'сертификат скоро истечёт' check_certs 'crit:cert'
expires '-1 hour';      want 'сертификат просрочен' check_certs 'crit:cert'; [[ ${F_TITLE[0]} == *просрочен ]] || { fail "просроченный назван «${F_TITLE[0]}»"; }
ss() { echo 'LISTEN 0 511 10.0.0.5:443 0.0.0.0:*'; }; openssl() { if [[ $1 == s_client ]]; then echo "$3"; elif [[ $(cat) == 10.0.0.5:443 ]]; then printf '%s\n' "$cert_text"; fi; }
want 'сертификат службы на отдельном адресе' check_certs 'crit:cert'
unset -f ss openssl grep
docker() { printf 'web|Up 3 days\ndb|Up 3 days (unhealthy)\nold|Exited (0) 2 weeks ago\n'; }; want 'Docker: не проходит проверку' check_docker 'warn:container' 'docker logs --tail 50 db'
docker() { printf 'web|Restarting (1) 5 seconds ago\n'; }; want 'Docker: падает по кругу' check_docker 'crit:container'
docker() { if [[ $1 == ps ]]; then printf 'web|Up 2 seconds\nnew|Up 3 seconds\n'; elif [[ $* == *RestartCount*web ]]; then echo 7; else echo 0; fi; }; want 'Docker: падает по кругу, но сейчас запущен' check_docker 'crit:container'
docker() { printf 'web|Up 3 days (healthy)\nold|Exited (0) 2 weeks ago\n'; }; want 'Docker: всё хорошо' check_docker ''
docker() { return 1; }; OK=(); check 'Docker' check_docker; (( checked++ )); (( ${#OK[@]} == 0 )) || { fail 'неприменимая проверка попала в «В порядке»'; }
unset -f docker

# ── Каждый шаг ремонта должен дойти до JSON без искажений ──
F_LEVEL=() F_KEY=() F_TITLE=() F_SEEN=() F_WHY=() F_URL=() F_FIX=() F_CAUSE=() SKIPPED=() OK=(a) FACTS='Модель|X "Y" \Z' OTHER=''
found crit fs 'Кавычки " и \ черта' $'строка 1\nстрока\t2' 'почему' '' 'шаг `a \| b`' '' 'шаг 2'; found warn disk 'Диск' 'x' 'y' '' 'z'; ORDER='0 1'
(( checked++ )); if ! have python3; then echo '  —     JSON: нет python3'
elif print_json | python3 -c 'import json, sys; f = json.load(sys.stdin)["Findings"]; assert f[0]["Title"] == "Кавычки \" и \\ черта" and len(f[0]["Seen"]) == 2 and f[0]["Fix"] == ["шаг `a \\| b`", "шаг 2"] and f[0]["After"] == "Диск"'; then echo '  ок    JSON'; else fail 'JSON'; fi

# Ключ в таблице причин с опечаткой молча не сработает, поэтому сверяем его с кодом.
for k in "${!CAUSED_BY[@]}" $(printf '%s ' "${CAUSED_BY[@]}"); do (( checked++ )); grep -qE "found .* $k ['\"]|rule $k " diag.sh || { fail "ключа $k нет ни в одной проверке"; }; done

# ── Настоящие поломки ──
if [[ ${CI-} && $EUID == 0 && -d /run/systemd/system ]]; then
    unset -f timeout read_mdstat read_klog; root=$PWD; export DEBIAN_FRONTEND=noninteractive
    mkdir -p /tmp/lab /mnt/{full,inodes,ro,nfs} /srv/share; cd /tmp/lab || exit
    { apt-get update -qq; apt-get install -y -qq mdadm lvm2 thin-provisioning-tools nfs-kernel-server zfsutils-linux nginx faketime; } >/dev/null 2>&1 || fail 'не установились пакеты, часть поломок не создать'
    disk() { truncate -s "$2" "$1"; losetup -f --show "$1"; }
    a=$(disk raid1 200M); b=$(disk raid2 200M); expect='raid space inodes fs svc-down svc-crash cert cert-old deleted-open fstab oom container nfs'
    { mdadm --create /dev/md127 --run --level=1 --raid-devices=2 --metadata=1.2 "$a" "$b"; mdadm --wait /dev/md127; mdadm --manage /dev/md127 --fail "$b"; } 2>/dev/null
    truncate -s 400M full inodes ro; mkfs.ext4 -q full; mkfs.ext4 -q -N 64 inodes; mkfs.ext4 -q ro
    mount full /mnt/full; mount inodes /mnt/inodes; mount -o ro ro /mnt/ro; fallocate -l 340M /mnt/full/big; touch /mnt/inodes/{1..200} 2>/dev/null
    a=$(disk lvm 400M); vgcreate -q vgt "$a" >/dev/null && lvcreate -q -L 200M -V 300M -T vgt/pool -n vol >/dev/null && dd if=/dev/urandom of=/dev/vgt/vol bs=1M count=194 oflag=direct 2>/dev/null && expect+=' thin'
    a=$(disk zfs1 200M); b=$(disk zfs2 200M); zpool create -f tank mirror "$a" "$b" 2>/dev/null && zpool offline tank "$b" && expect+=' zfs'
    unit() { printf '%s\n[Service]\nExecStart=/bin/sh -c "%s"\n%s\n' "${4-}" "$2" "${3-}" > "/run/systemd/system/$1.service"; }
    unit zabbix-agent 'echo bind to 0.0.0.0:80 failed: Address already in use; exit 1'; unit looper 'sleep 0.2; exit 3' $'Restart=always\nRestartSec=0.3' $'[Unit]\nStartLimitIntervalSec=0'
    systemctl daemon-reload; systemctl start zabbix-agent looper 2>/dev/null
    cert() { ${4-} openssl req -x509 -newkey rsa:2048 -nodes -keyout "$1.key" -out "$1.pem" -days "$2" -subj "/CN=$3" -addext "subjectAltName=DNS:$3" 2>/dev/null; }
    cert short 90 test.local 'faketime -f -88d'; openssl s_server -accept 127.0.0.5:8443 -cert short.pem -key short.key -quiet >/dev/null 2>&1 &
    python3 -m http.server 8883 >/dev/null 2>&1 &   # порт из списка, но без сертификата
    # Адрес указан: на некоторых машинах GitHub 127.0.0.2:443 занимает её служебный посредник.
    cert web 40 www.test.local; printf '%s\n' 'server {' 'listen 127.0.0.1:443 ssl;' 'server_name www.test.local;' "  ssl_certificate $PWD/web.pem;" "  ssl_certificate_key $PWD/web.key;" '}' > /etc/nginx/conf.d/lab.conf
    systemctl stop nginx apache2 2>/dev/null; nginx; cert web 90 www.test.local
    docker run -d --restart=always --name loop alpine sh -c 'exit 1' >/dev/null 2>&1
    fallocate -l 1200M deleted; sleep 900 3<deleted & sleep 1; rm deleted   # сначала программа должна открыть файл
    echo 'UUID=00000000-0000-0000-0000-000000000000 /data ext4 defaults 0 2' >> /etc/fstab
    echo '<3>Out of memory: Killed process 4242 (mysqld) total-vm:1kB' > /dev/kmsg
    echo '/srv/share 127.0.0.1(rw,no_root_squash)' >> /etc/exports; exportfs -ra 2>/dev/null; for i in 1 2 3 4 5; do mount -t nfs -o vers=4,hard 127.0.0.1:/srv/share /mnt/nfs && break; sleep 2; done; ls /mnt/nfs; iptables -I INPUT -p tcp --dport 2049 -j DROP
    sleep 4; bash "$root/diag.sh" --json --seconds 3 > out.json; code=$?
    for k in $expect; do
        (( checked++ )); if [[ $k == zfs ]] && grep -q 'Пул ZFS повреждён' out.json || grep -q "\"Key\":\"$k\"" out.json; then echo "  ок    поломка $k"; else fail "поломка $k не найдена"; fi
    done
    (( checked++ )); (( code == 2 )) || { fail "код выхода $code"; }
    (( checked++ )); n=$(grep -o '"Key":"cert"' out.json | wc -l); (( n == 1 )) || { fail "находок о сертификатах: $n, а кончается один"; }
    (( checked++ )); [[ $(python3 -c 'import json; print(*[f["After"] for f in json.load(open("out.json"))["Findings"] if f["Key"] in ("svc-down", "svc-crash", "container", "fs")], sep="")') == '' ]] || { fail 'причиной названа чужая поломка'; }
    cd "$root" || exit
fi

echo; echo "Проверок: $checked, сбоев: $failed"; (( failed == 0 ))
