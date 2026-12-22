<#
.SYNOPSIS
  Находит сбои на ПК и серверах Windows, называет вероятную причину и что делать.
.DESCRIPTION
  Только читает, ничего не меняет. Нужны права администратора и Windows PowerShell 5.1 или новее.
  Код выхода: 0 всё в порядке, 1 есть важное, 2 есть срочное.
.PARAMETER ComputerName
  Проверить эти компьютеры по сети через WinRM и собрать один отчёт.
.PARAMETER Linux
  Серверы Linux в виде пользователь@сервер. Вход по ключу SSH, рядом нужен diag.sh.
.PARAMETER Days
  За сколько дней читать журналы событий.
.PARAMETER Seconds
  Сколько секунд измерять нагрузку.
.PARAMETER Out
  Куда сохранить отчёт. По умолчанию рядом со скриптом.
.PARAMETER Json
  Вывести результат в JSON вместо отчёта, например для мониторинга.
.EXAMPLE
  .\diag.ps1
.EXAMPLE
  .\diag.ps1 -ComputerName SRV1,SRV2,PC-17
.EXAMPLE
  .\diag.ps1 -ComputerName (Get-Content hosts.txt) -Linux root@web1,admin@db1
#>
param(
    [string[]]$ComputerName,
    [string[]]$Linux,
    [pscredential]$Credential,
    [int]$Days = 14,
    [int]$Seconds = 10,
    [string]$Out,
    [switch]$Json
)

# ══════════════════════════════ БАЗА ЗНАНИЙ ══════════════════════════════
# Даты и тексты сверены с источниками 22.12.2026. Чтобы добавить правило, допишите строку по образцу.

$TablesChecked = [datetime]'2026-12-22'
$MS = 'https://learn.microsoft.com/en-us/troubleshoot'

# Конец поддержки Windows: первая подходящая строка. esu — до какого дня можно купить продление.
$WindowsEnd = @'
build;type;edition;end;esu
9200;srv;.;2023-10-10;2026-10-13
9600;srv;.;2023-10-10;2026-10-13
14393;srv;.;2027-01-12;2030-01-08
17763;srv;.;2029-01-09;
20348;srv;.;2031-10-14;
26100;srv;.;2034-11-14;
14393;pc;^EnterpriseS;2026-10-13;
17763;pc;^(IoT)?EnterpriseS;2029-01-09;
19044;pc;^IoTEnterpriseS;2032-01-13;
19044;pc;^EnterpriseS;2027-01-12;2030-01-08
19045;pc;.;2025-10-14;2028-10-10
22631;pc;^(Ent|Edu|IoT|ServerRdsh);2026-11-10;
22631;pc;.;2025-11-11;
26100;pc;^IoTEnterpriseS;2034-10-10;
26100;pc;^EnterpriseS;2029-10-09;
26100;pc;^(Ent|Edu|IoT|ServerRdsh);2027-10-12;
26100;pc;.;2026-10-13;
26200;pc;^(Ent|Edu|IoT|ServerRdsh);2028-10-10;
26200;pc;.;2027-10-12;
26300;pc;^(Ent|Edu|IoT|ServerRdsh);2029-10-09;
26300;pc;.;2028-10-10;
28000;pc;^(Ent|Edu|IoT|ServerRdsh);2029-03-13;
28000;pc;.;2028-03-14;
'@ | ConvertFrom-Csv -Delimiter ';'

$SqlEnd = @'
major;name;end;esu
10;2008;2019-07-09;
11;2012;2022-07-12;
12;2014;2024-07-09;2027-07-12
13;2016;2026-07-14;2029-07-17
14;2017;2027-10-12;
15;2019;2030-01-08;
16;2022;2033-01-11;
17;2025;2036-01-06;
'@ | ConvertFrom-Csv -Delimiter ';'

$OfficeEnd = @{ '2016' = '2025-10-14'; '2019' = '2025-10-14'; '2021' = '2026-10-13'; '2024' = '2029-10-09' }

# Правила по журналам событий.
#   k   ключ: по нему ищутся причины и одинаковые проблемы на разных машинах
#   ev  источник = номера событий; '*' — любой источник, тогда m уточняет его регулярным выражением
#   who чем различать повторы: {0} — первое поле события; min — сколько повторов одного объекта считать проблемой
$Rules = @(
    @{ k = 'disk'; lvl = 'crit'; log = 'System'; ev = @{ 'disk' = 7, 52, 154 }; who = '{0}'
       t = 'Диск отказывает'
       w = 'Нечитаемые блоки (событие 7), аппаратная ошибка чтения или записи (154) или диск сам предсказал свой отказ (52).'
       f = 'Сначала скопируйте данные или снимите образ. До этого не запускайте `chkdsk /r`: долгая проверка может добить диск.',
           'Посмотрите SMART утилитой производителя. Если диск в RAID, проверьте массив в iDRAC, iLO или утилите контроллера.',
           'Замените диск. Если новый диск сбоит в том же слоте, проверьте кабель, корзину и контроллер.'
       u = "$MS/windows-server/backup-and-storage/troubleshoot-data-corruption-and-disk-errors" }

    @{ k = 'disk-timeout'; lvl = 'warn'; log = 'System'; ev = @{ 'disk' = 153; '*' = 129 }; m = '^(?!Microsoft-)'; who = '{0}'; min = 3
       t = 'Диск или хранилище не отвечает вовремя'
       w = 'Windows сбрасывает порт (129) и повторяет запросы (153). Так ведут себя перегруженное хранилище, плохой кабель или слот, старая прошивка SSD или контроллера и умирающий диск.'
       f = 'Обновите прошивку диска и контроллера и драйвер хранилища с сайта производителя.',
           'Замените кабель или переставьте диск в другой слот. Ошибки ушли за диском: меняйте диск. Остались на месте: слот или контроллер.',
           'ПК: в плане электропитания отключите «PCI Express → Управление питанием состояния связи».',
           'iSCSI и SAN: проверьте пути `mpclaim -s -d`, потери в сети хранения и загрузку массива.',
           'Не увеличивайте TimeOutValue в реестре без указания производителя хранилища.'
       u = "$MS/windows-server/backup-and-storage/troubleshoot-data-corruption-and-disk-errors" }

    @{ k = 'disk-timeout'; lvl = 'warn'; log = 'System'; ev = @{ 'disk' = 11, 51 }; who = '{0}'; min = 3
       t = 'Ошибки контроллера диска'
       w = 'Контроллер или путь к диску сбоит (11) либо ошибка случилась при работе с файлом подкачки (51).'
       f = 'Проверьте кабель и питание диска, переставьте диск в другой слот или порт.',
           'Обновите драйвер и прошивку контроллера.',
           'Посмотрите SMART диска и сделайте копию данных до дальнейших проверок.'
       u = "$MS/windows-server/backup-and-storage/troubleshoot-data-corruption-and-disk-errors" }

    @{ k = 'ntfs'; lvl = 'crit'; log = 'System'; ev = @{ 'Ntfs' = 55; 'Microsoft-Windows-Ntfs' = 55 }; who = 'том {0}'
       t = 'Файловая система повреждена'
       w = 'NTFS нашла нарушение структуры. Обычно виноваты сбой диска, внезапное отключение питания или плохая память.'
       f = 'Сначала проверьте сам диск и сделайте копию данных.',
           'Проверка без остановки: `chkdsk C: /scan` (подставьте букву тома).',
           'Нужен ремонт: выделите окно и выполните `chkdsk C: /spotfix`, не помогло — `chkdsk C: /f`. Том в это время недоступен.',
           'Повторяется на исправном диске: проверьте память командой `mdsched`.'
       u = "$MS/windows-server/backup-and-storage/troubleshoot-data-corruption-and-disk-errors" }

    @{ k = 'hw-fatal'; lvl = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-WHEA-Logger' = 1, 18 }
       t = 'Неисправимая ошибка железа'
       w = 'Процессор, память или шина сообщили об ошибке, которую нельзя исправить. Такие ошибки заканчиваются синим экраном или перезагрузкой.'
       f = 'Сервер: откройте журнал iDRAC, iLO или IPMI. Там указан узел: планка памяти, процессор или слот.',
           'ПК: снимите разгон и профиль XMP, обновите BIOS, проверьте температуру.',
           'Проверьте память: `mdsched` или MemTest86 на ночь.',
           'Повторяется: меняйте узлы по одному, начните с памяти и блока питания.' }

    @{ k = 'hw-corrected'; lvl = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-WHEA-Logger' = 47 }; who = 'память'
       t = 'Планка памяти сбоит'
       w = 'Ошибки памяти пока исправляются (ECC), но это ранний признак отказа планки.'
       f = 'По журналу iDRAC, iLO или IPMI найдите планку (DIMM) и замените её.',
           'Если ошибка осталась в том же слоте с новой планкой, проверьте слот и процессор.' }

    @{ k = 'hw-corrected'; lvl = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-WHEA-Logger' = 17, 19 }; min = 10
       t = 'Железо постоянно исправляет ошибки'
       w = 'Событие 17: шина PCIe (карта, райзер, слот, драйвер). Событие 19: процессор (перегрев, питание, разгон).'
       f = 'Обновите BIOS и драйвер устройства, указанного в событии.',
           'PCIe: переставьте карту, проверьте райзер. На ноутбуках помогает отключить энергосбережение PCIe (ASPM).',
           'Процессор: снимите разгон, проверьте охлаждение и блок питания.' }

    @{ k = 'ram-bad'; lvl = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-MemoryDiagnostics-Results' = 1102, 1202 }
       t = 'Тест памяти нашёл ошибки'
       w = 'Память неисправна. Отсюда случайные синие экраны, падения программ и порча файлов.'
       f = 'Проверьте планки по одной и найдите сбойную.', 'Замените планку. До замены не чините файлы и базы: ошибки появятся снова.' }

    @{ k = 'cpu-throttle'; lvl = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-Kernel-Processor-Power' = 37 }; min = 3; who = 'процессор {1}'
       t = 'Процессор принудительно замедлен'
       w = 'Частоту ограничивает прошивка: перегрев, слабый или неродной блок питания, экономичный профиль BIOS.'
       f = 'Ноутбук: подключите родной блок питания нужной мощности напрямую, без док-станции.',
           'Очистите от пыли, проверьте вентиляторы и температуру.',
           'Обновите BIOS. На сервере включите профиль Performance и проверьте оба блока питания.' }

    @{ k = 'gpu'; lvl = 'warn'; log = 'System'; ev = @{ 'Display' = 4101 }; min = 3; who = 'драйвер {0}'
       t = 'Драйвер видеокарты зависает'
       w = 'Экран гаснет на пару секунд, программы закрываются. Виноваты драйвер, перегрев или сама видеокарта.'
       f = 'Поставьте драйвер с сайта производителя ПК.',
           'Началось после обновления: Диспетчер устройств → Видеоадаптеры → Драйвер → «Откатить».',
           'Проверьте температуру и питание видеокарты.' }

    @{ k = 'registry'; lvl = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-Kernel-General' = 5 }; who = '{2}'
       t = 'Реестр был повреждён и восстановлен'
       w = 'Файл реестра записался не полностью: пропало питание во время записи либо сбоит диск или память.'
       f = 'Проверьте диск и питание (ИБП, блок питания).', 'Проверьте системные файлы: `sfc /scannow`.' }

    @{ k = 'commit'; lvl = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-Resource-Exhaustion-Detector' = 2004 }; who = 'больше всех занял {20}'
       t = 'Системе не хватало памяти'
       w = 'ОЗУ и файл подкачки закончились. В такие минуты программы падают, а службы не запускаются.'
       f = 'Названная программа и есть главный подозреваемый. Перезапустите её и проверьте, растёт ли память снова: это утечка.',
           'Верните файл подкачки «по выбору системы»: `SystemPropertiesPerformance` → Дополнительно → Виртуальная память.',
           'SQL Server: ограничьте max server memory, оставив системе не меньше 4 ГБ.',
           'Нагрузка честная: добавьте ОЗУ.'
       u = "$MS/windows-server/performance/troubleshoot-performance-problems-in-windows" }

    @{ k = 'ip-conflict'; lvl = 'crit'; log = 'System'; ev = @{ 'Tcpip' = 4198, 4199 }; who = '{1}, второе устройство {2}'
       t = 'Конфликт IP-адресов'
       w = 'Такой же адрес есть у другого устройства, поэтому связь то есть, то нет.'
       f = 'Найдите второе устройство по MAC-адресу: таблица MAC коммутатора или аренды DHCP.',
           'Адрес, заданный вручную, исключите из области DHCP или оформите резервированием.' }

    @{ k = 'ports'; lvl = 'warn'; log = 'System'; ev = @{ 'Tcpip' = 4227, 4231 }
       t = 'Заканчиваются сетевые порты'
       w = 'Какая-то программа открывает соединения быстрее, чем закрывает. Новые подключения срываются, хотя сеть исправна.'
       f = 'Найдите виновника: `Get-NetTCPConnection | Group-Object OwningProcess | Sort-Object Count -Descending | Select-Object -First 5`. Имя по номеру: `Get-Process -Id НОМЕР`.',
           'Обновите или перезапустите эту программу.',
           'Временная мера, расширить диапазон: `netsh int ipv4 set dynamicport tcp start=10000 num=55535`.'
       u = "$MS/windows-client/networking/tcp-ip-port-exhaustion-troubleshooting" }

    @{ k = 'dns-client'; lvl = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-DNS-Client' = 1014 }; min = 15; who = '{0}'
       t = 'DNS-серверы временами не отвечают'
       w = 'Имена не находятся с первого раза: паузы при открытии сайтов, папок и программ.'
       f = 'Проверьте каждый DNS-сервер: `nslookup имя адрес-сервера`.',
           'Уберите из настроек сетевой карты и DHCP серверы, которых больше нет.',
           'Имена только внешние: проверьте на своём DNS серверы пересылки.' }

    @{ k = 'smb-guest'; lvl = 'warn'; log = 'Microsoft-Windows-SmbClient/Security'; ev = @{ 'Microsoft-Windows-SMBClient' = 31017 }; who = '{3}'
       t = 'Windows не пускает на сетевую папку без пароля'
       w = 'Гостевой вход в SMB запрещён, а начиная с Windows 11 24H2 и Server 2025 ещё и обязательна подпись. Старые NAS и МФУ этого не умеют.'
       f = 'На NAS или МФУ заведите пользователя с паролем, включите SMB 2/3 и подпись, обновите прошивку.',
           'Подключите папку под ним: `net use \\СЕРВЕР\ПАПКА /user:СЕРВЕР\ПОЛЬЗОВАТЕЛЬ`.',
           'Не разрешайте гостевой вход в Windows: так можно подсунуть пользователю чужой сервер.'
       u = "$MS/windows-client/networking/access-denied-access-smb-file-share" }

    @{ k = 'netlogon'; lvl = 'warn'; log = 'System'; ev = @{ 'NETLOGON' = 5719 }; min = 3
       t = 'Контроллер домена временами недоступен'
       w = 'Компьютер не может найти контроллер или связаться с ним. Отсюда долгий вход и отказы в доступе.'
       f = 'Проверьте, находится ли контроллер: `nltest /dsgetdc:ДОМЕН /force`.',
           'В настройках сети должны быть только внутренние DNS-серверы.',
           'Только при загрузке: включите политику «Всегда ожидать сеть при запуске и входе в систему».'
       u = "$MS/windows-server/networking/best-practices-for-dns-client-settings" }

    @{ k = 'gpo'; lvl = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-GroupPolicy' = 1006, 1030, 1053, 1054, 1055, 1058, 1129 }; min = 3; id = $true
       t = 'Групповые политики не применяются'
       w = 'Компьютер не получает политики: чаще всего нет связи с контроллером, ошибка в DNS или недоступна папка SYSVOL.'
       f = '1054, 1055, 1129: нет связи с контроллером или ошибка DNS. Проверьте `nltest /dsgetdc:ДОМЕН /force`.',
           '1058: не читается gpt.ini. Откройте `\\ДОМЕН\SYSVOL`. Не открывается: DNS, права или репликация SYSVOL.',
           '1006: не принят пароль. Пользователю выйти и войти заново, у компьютера проверить доверие с доменом.',
           'После исправления: `gpupdate /force`, затем `gpresult /h gp.html`.'
       u = "$MS/windows-server/group-policy/applying-group-policy-troubleshooting-guidance" }

    @{ k = 'gpo-pol'; lvl = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-GroupPolicy' = 1096 }; min = 2; who = '{8}'
       t = 'Повреждён файл групповой политики'
       w = 'Windows не может прочитать Registry.pol, и политики реестра не применяются.'
       f = 'Файл лежит на этом ПК: переименуйте `C:\Windows\System32\GroupPolicy\Machine\Registry.pol` и выполните `gpupdate /force`.',
           'Файл лежит в SYSVOL: проверьте его на других контроллерах и репликацию DFSR.' }

    @{ k = 'krb-spn'; lvl = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-Security-Kerberos' = 4 }; min = 3; who = '{0}'
       t = 'Kerberos: билет зашифрован не тем паролем'
       w = 'KRB_AP_ERR_MODIFIED. Имя службы (SPN) записано на чужую учётную запись или имя в DNS ведёт не на тот сервер.'
       f = 'Найдите дубликаты: `setspn -X`. Лишний удалите: `setspn -D SPN УЧЁТКА`.',
           'Проверьте, что имя сервера в DNS указывает на его нынешний адрес.',
           'Имя и адрес верны: сбросьте пароль учётной записи того сервера, `Reset-ComputerMachinePassword`.'
       u = "$MS/windows-server/windows-security/kerberos-event-4-access-denied" }

    @{ k = 'rc4'; lvl = 'crit'; log = 'System'; ev = @{ '*' = 203, 204, 208, 209 }; m = 'kdc|Kerberos-Key-Distribution'; id = $true
       t = 'Kerberos отказывает в старом шифровании RC4'
       w = 'С обновлений июля 2026 контроллеры блокируют RC4. Кто не умеет AES, не может войти или открыть службу.'
       f = '203, 208: клиент умеет только RC4 (старая ОС, NAS, принтер). Обновите систему или прошивку.',
           '204, 209: у учётной записи нет ключей AES. Смените ей пароль, для службы с keytab выпустите новый keytab с AES.',
           'Крайняя мера для одной учётной записи: `msDS-SupportedEncryptionTypes` = 0x1C. Это небезопасно, сразу назначьте срок отмены.'
       u = 'https://support.microsoft.com/en-us/servicing/os/windows/2025/11/how-to-manage-kerberos-kdc-usage-of-rc4-for-service-account-ticket-issuance-changes-related-to-cve-2' }

    @{ k = 'ad-repl'; lvl = 'crit'; log = 'Directory Service'; ev = @{ 'Microsoft-Windows-ActiveDirectory_DomainService' = 2042, 2095, 2103 }; id = $true
       t = 'Репликация Active Directory остановлена'
       w = '2042: контроллер не реплицировался дольше срока хранения удалённых объектов. 2095 и 2103: базу откатили к старой копии (USN rollback), обычно снимком ВМ.'
       f = 'Общая картина: `repadmin /replsummary`.',
           '2095, 2103: выведите этот контроллер из домена и поднимите заново. Не очищайте значение «Dsa Not Writable» в реестре.',
           '2042: сначала уберите устаревшие объекты (`repadmin /removelingeringobjects`), потом разрешайте репликацию.'
       u = "$MS/windows-server/active-directory/common-active-directory-replication-errors" }

    @{ k = 'dfsr'; lvl = 'crit'; log = 'DFS Replication'; ev = @{ 'DFSR' = 2213, 4012 }; id = $true
       t = 'Репликация файлов DFSR остановлена'
       w = '2213: служба аварийно остановилась и ждёт решения. 4012: сервер был отключён дольше допустимого срока, его копия считается устаревшей.'
       f = '2213: сделайте копию реплицируемых папок, затем возобновите: `Get-CimInstance -Namespace root\MicrosoftDFS -ClassName DfsrVolumeConfig -Filter "VolumeGuid=''GUID из события''" | Invoke-CimMethod -MethodName ResumeReplication`.',
           '4012: сначала решите, чья копия правильная. Для SYSVOL выполните неавторитетную синхронизацию этого контроллера.'
       u = "$MS/windows-server/networking/dfsr-event-id-2213" }

    @{ k = 'cluster'; lvl = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-FailoverClustering' = 1069, 1135, 1177 }; id = $true
       t = 'Кластер терял узел или ресурс'
       w = '1135: узел выпал, пропала связь между узлами. 1177: потерян кворум. 1069: упал ресурс.'
       f = '1135: проверьте сетевые карты, коммутатор и UDP 3343 между узлами. ВМ: паузы при снимках и миграции.',
           '1177: проверьте диск-свидетель или папку-свидетель.',
           'Журнал за последний час: `Get-ClusterLog -Destination C:\Temp -TimeSpan 60 -UseLocalTime`.' }

    @{ k = 'vss-lost'; lvl = 'warn'; log = 'System'; ev = @{ 'Volsnap' = 25, 35, 36 }; who = 'том {1}'
       t = 'Теневые копии удалены: не хватило места'
       w = 'Пропали «Предыдущие версии» и точки восстановления, а резервное копирование в этот момент могло прерваться.'
       f = 'Посмотрите лимит: `vssadmin list shadowstorage`.',
           'Увеличьте его: `vssadmin resize shadowstorage /for=D: /on=D: /maxsize=20%`. При уменьшении старые копии пропадут.',
           'Освободите место на томе и перенесите копирование на время без большой записи.' }

    @{ k = 'svc-crash'; lvl = 'warn'; log = 'System'; ev = @{ 'Service Control Manager' = 7031, 7034 }; min = 3; who = '{0}'
       t = 'Служба аварийно завершается'
       w = 'Процесс службы падает раз за разом. Причина обычно в самой программе или в библиотеке, которую она загрузила.'
       f = 'В журнале «Приложение» найдите событие 1000 с тем же временем: модуль сбоя подскажет виновника.',
           'Обновите или переустановите программу, которой принадлежит служба.',
           'На время разбора включите автоперезапуск: `sc.exe failure ИМЯ reset= 86400 actions= restart/60000`.' }

    @{ k = 'app-crash'; lvl = 'warn'; log = 'Application'; ev = @{ 'Application Error' = 1000 }; min = 3; who = '{0}, модуль {3}, код {6}'
       t = 'Программа аварийно закрывается'
       w = 'Один и тот же модуль в каждом сбое обычно и есть причина.'
       f = 'Модуль от самой программы: обновите или переустановите её.',
           'Модуль чужой (антивирус, плагин, драйвер печати): обновите или отключите его.',
           'ntdll.dll, KERNELBASE.dll, ucrtbase.dll сами не виноваты: отключите надстройки программы, затем `sfc /scannow`.',
           'Код c0000006: программа не смогла прочитать свой файл. Проверьте диск или сетевую папку, откуда она запущена.' }

    @{ k = 'app-hang'; lvl = 'warn'; log = 'Application'; ev = @{ 'Application Hang' = 1002 }; min = 3; who = '{0}'
       t = 'Программа зависает'
       w = 'Программа чего-то ждёт: диск, сетевую папку, принтер или базу.'
       f = 'Проверьте нагрузку и диск в этом отчёте: медленный диск даёт такие же зависания.',
           'Попросите показать, на каком действии виснет: открытие, печать, сохранение в сеть.',
           'Отключите надстройки (Outlook: `outlook /safe`), обновите программу.' }

    @{ k = 'slow-logon'; lvl = 'warn'; log = 'Application'; ev = @{ 'Microsoft-Windows-Winlogon' = 6005 }; min = 2; who = '{0}'
       t = 'Вход в систему идёт слишком долго'
       w = 'Один из шагов входа задерживает рабочий стол дольше минуты.'
       f = 'GPClient: тяжёлые групповые политики (сетевые диски, принтеры, скрипты). Время по шагам покажет `gpresult /h gp.html`.',
           'Profiles или Sens: большой перемещаемый профиль или недоступная папка перенаправления.',
           'TrustedInstaller: доустанавливаются обновления, пройдёт само.' }

    @{ k = 'print'; lvl = 'warn'; log = 'Microsoft-Windows-PrintService/Admin'; ev = @{ 'Microsoft-Windows-PrintService' = 372 }; min = 3; who = 'принтер {2}'
       t = 'Документы не печатаются'
       w = 'Диспетчер печати не смог обработать задание: драйвер, порт или переполненная очередь.'
       f = 'Проверьте адрес принтера и его порт, напечатайте пробную страницу с самого принтера.',
           'Переустановите драйвер, лучше универсальный от производителя.',
           'Очистите очередь: `net stop spooler`, удалите файлы из `C:\Windows\System32\spool\PRINTERS`, `net start spooler`.' }

    @{ k = 'virus'; lvl = 'crit'; log = 'Microsoft-Windows-Windows Defender/Operational'; ev = @{ 'Microsoft-Windows-Windows Defender' = 1008, 1118, 1119 }; who = '{7}'
       t = 'Защитник не смог удалить вредоносную программу'
       w = 'Угроза найдена, но осталась на компьютере.'
       f = 'Отключите компьютер от сети.',
           'Запустите автономную проверку: `Start-MpWDOScan`. Компьютер сразу перезагрузится.',
           'Проверьте автозагрузку и задания планировщика, смените пароли пользователя с чистого ПК.' }

    @{ k = 'virus-found'; lvl = 'warn'; log = 'Microsoft-Windows-Windows Defender/Operational'; ev = @{ 'Microsoft-Windows-Windows Defender' = 1116 }; who = '{7}'
       t = 'Защитник находил вредоносные программы'
       w = 'Файл с угрозой попал на компьютер. Важно понять, откуда.'
       f = 'Проверьте, что угроза удалена: `Get-MpThreatDetection | Select-Object InitialDetectionTime, ActionSuccess, Resources`.',
           'Выясните источник: почта, флешка, сетевая папка. Проверьте соседние компьютеры.' }

    @{ k = 'iis-pool'; lvl = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-WAS' = 5002, 5059 }; who = 'пул {0}'
       t = 'IIS отключил пул приложений: сайт отвечает 503'
       w = 'Процесс сайта упал несколько раз подряд (5002) или не запустился (5059).'
       f = 'Запустите пул: `Start-WebAppPool -Name ИМЯ`.',
           'Причина в журнале «Приложение»: события .NET Runtime 1026 и Application Error 1000 с w3wp.exe.',
           '5059: проверьте пароль учётной записи пула.',
           'WsusPool: в дополнительных параметрах пула поставьте Private Memory Limit = 0 и Queue Length = 2000.'
       u = "$MS/mem/configmgr/update-management/windows-server-update-services-best-practices" }

    @{ k = 'sql-disk'; lvl = 'crit'; log = 'Application'; ev = @{ '*' = 823, 824, 825 }; m = '^MSSQL'; id = $true
       t = 'SQL Server получает с диска испорченные данные'
       w = '823 и 824: чтение не удалось или страница повреждена. 825: прочиталось не с первого раза, это раннее предупреждение.'
       f = 'Не отсоединяйте базу и не перезапускайте SQL Server. Сделайте копию базы и журнала.',
           'Оцените ущерб: `DBCC CHECKDB (''БАЗА'') WITH NO_INFOMSGS`.',
           'Восстановите базу из последней целой копии. REPAIR_ALLOW_DATA_LOSS удаляет данные, это крайний случай.',
           'Найдите причину: диск, RAID, контроллер, прошивка.' }

    @{ k = 'sql-slow'; lvl = 'warn'; log = 'Application'; ev = @{ '*' = 833 }; m = '^MSSQL'
       t = 'SQL Server ждёт диск дольше 15 секунд'
       w = 'Дело не в SQL Server, а в пути к диску: перегрузка, сбойный диск или антивирус, который проверяет файлы базы.'
       f = 'Исключите из антивируса файлы .mdf, .ndf, .ldf и .bak.',
           'Проверьте, что в это время нагружает диск: резервное копирование, снимок ВМ, проверка антивирусом.',
           'Разнесите базы и журналы по разным дискам, лучше SSD.'
       u = 'https://learn.microsoft.com/ru-ru/troubleshoot/sql/database-engine/performance/troubleshoot-sql-io-performance' }

    @{ k = 'sql-log'; lvl = 'crit'; log = 'Application'; ev = @{ '*' = 1105, 9002 }; m = '^MSSQL'; id = $true
       t = 'База SQL Server переполнена, запись остановлена'
       w = '9002: закончился журнал транзакций. 1105: закончилось место в файле данных.'
       f = 'Проверьте место на диске и предел роста файлов базы.',
           '9002: узнайте, что держит журнал: `SELECT name, log_reuse_wait_desc FROM sys.databases`.',
           'LOG_BACKUP: сделайте копию журнала и поставьте её в расписание. ACTIVE_TRANSACTION: найдите её через `DBCC OPENTRAN`.',
           'Не удаляйте файл .ldf: база может не открыться.' }

    @{ k = 'sql-backup'; lvl = 'crit'; log = 'Application'; ev = @{ '*' = 3041 }; m = '^MSSQL'
       t = 'Резервное копирование SQL Server не удалось'
       w = 'Копия базы не создана. Обычно нет места, недоступна папка или не хватает прав.'
       f = 'Точная причина записана рядом в журнале SQL Server.',
           'Проверьте место и права учётной записи службы SQL на папку копий.',
           'Сделайте копию вручную и проверьте её: `RESTORE VERIFYONLY FROM DISK = ''файл''`.' }
)

# Слева вероятное следствие, справа причины. Если найдено и то и другое, отчёт советует начать с причины.
$CausedBy = @{
    'ntfs' = 'disk', 'disk-timeout', 'ram-bad', 'power'; 'registry' = 'disk', 'disk-timeout', 'ram-bad', 'power'
    'bsod' = 'hw-fatal', 'ram-bad', 'disk', 'hw-corrected'; 'power' = 'hw-fatal', 'ram-bad'
    'slow-disk' = 'disk', 'disk-timeout', 'ram-low'; 'app-hang' = 'disk', 'slow-disk', 'ram-low'
    'app-crash' = 'ram-bad', 'disk', 'commit'; 'svc-crash' = 'ram-bad', 'commit', 'space'; 'svc-down' = 'space', 'commit'
    'sql-disk' = 'disk', 'disk-timeout'; 'sql-slow' = 'disk', 'disk-timeout', 'slow-disk'; 'sql-log' = 'space'; 'sql-backup' = 'space'
    'vss-lost' = 'space'; 'vss-writer' = 'space', 'disk'; 'backup' = 'space', 'vss-lost', 'vss-writer', 'disk'
    'update' = 'space', 'dns', 'wsus'; 'dns-client' = 'no-net', 'dns', 'loss'
    'dns' = 'no-net'; 'time' = 'no-net', 'dns'; 'trust' = 'no-net', 'dns', 'time'
    'netlogon' = 'no-net', 'dns', 'time', 'loss'; 'gpo' = 'no-net', 'dns', 'time', 'trust', 'netlogon'
    'net-profile' = 'dns', 'trust'; 'krb-spn' = 'time'; 'ad-repl' = 'dns', 'time'; 'slow-logon' = 'dns', 'gpo', 'slow-disk'
}

$StopCodes = @{
    0x0A = 'IRQL_NOT_LESS_OR_EQUAL', 'драйвер или память'
    0x1A = 'MEMORY_MANAGEMENT', 'память'
    0x3B = 'SYSTEM_SERVICE_EXCEPTION', 'драйвер, чаще видео или антивирус'
    0x50 = 'PAGE_FAULT_IN_NONPAGED_AREA', 'драйвер, антивирус или память'
    0x7A = 'KERNEL_DATA_INPAGE_ERROR', 'диск, кабель или контроллер'
    0x7B = 'INACCESSIBLE_BOOT_DEVICE', 'драйвер хранилища или режим SATA/RAID в BIOS'
    0x7E = 'SYSTEM_THREAD_EXCEPTION_NOT_HANDLED', 'драйвер'
    0x9F = 'DRIVER_POWER_STATE_FAILURE', 'драйвер не переносит сон: сеть, видео, USB'
    0xC2 = 'BAD_POOL_CALLER', 'драйвер'
    0xD1 = 'DRIVER_IRQL_NOT_LESS_OR_EQUAL', 'драйвер, чаще сетевой'
    0xEF = 'CRITICAL_PROCESS_DIED', 'системные файлы или диск'
    0x101 = 'CLOCK_WATCHDOG_TIMEOUT', 'процессор, разгон или BIOS'
    0x116 = 'VIDEO_TDR_FAILURE', 'видеокарта или её драйвер'
    0x124 = 'WHEA_UNCORRECTABLE_ERROR', 'железо: процессор, память, питание, перегрев'
    0x133 = 'DPC_WATCHDOG_VIOLATION', 'драйвер хранилища или видео, прошивка SSD'
    0x139 = 'KERNEL_SECURITY_CHECK_FAILURE', 'драйвер или память'
    0x154 = 'UNEXPECTED_STORE_EXCEPTION', 'диск или память'
}

$DismFix = 'Почините хранилище компонентов: `DISM /Online /Cleanup-Image /RestoreHealth`, затем `sfc /scannow`, и поставьте обновление снова.'
$UpdateFix = @{
    '0x800f081f' = "$DismFix Если на Windows 11 стоял KB5127936 (предварительное обновление октября 2026): Параметры → Система → Восстановление → «Переустановить сейчас», файлы и программы останутся."
    '0x80073712' = $DismFix; '0x800f0831' = $DismFix; '0x800736cc' = $DismFix; '0x8007000d' = $DismFix; '0x800f0982' = $DismFix
    '0x800f0984' = $DismFix; '0x800f0986' = $DismFix; '0x8007371b' = $DismFix; '0x80070002' = $DismFix; '0x80070490' = $DismFix
    '0x800f0922' = 'Не хватает места в системном разделе (нужно около 500 МБ) или мешает VPN. Отключите VPN и проверьте раздел.'
    '0x80070070' = 'Нет места на диске C:. Освободите 20 ГБ.'
    '0x8024402c' = 'Не найден сервер обновлений: проверьте прокси и DNS. Прокси системы: `netsh winhttp show proxy`.'
    '0x80072ee2' = 'Сервер обновлений не ответил: проверьте сеть, прокси, брандмауэр и адрес WSUS.'
    '0x80072ee7' = 'Не найден сервер обновлений: проверьте DNS и адрес WSUS.'
    '0x80240034' = 'Файл не скачался. Остановите службы `wuauserv` и `bits`, очистите `C:\Windows\SoftwareDistribution\Download`, запустите поиск снова.'
    '0x80070020' = 'Файл занят, часто антивирусом. Перезагрузите ПК и на время установки отключите сторонний антивирус.'
    '0x8024002e' = 'Служба обновления отключена политикой: проверьте настройки Windows Update и WSUS.'
}

$ServiceErrors = @{
    2 = 'Файл службы не найден: программу удалили не до конца. Переустановите её или удалите службу: `sc.exe delete ИМЯ`.'
    3 = 'Файл службы не найден: программу удалили не до конца. Переустановите её или удалите службу: `sc.exe delete ИМЯ`.'
    5 = 'Нет прав: проверьте учётную запись службы и её доступ к файлам программы.'
    1053 = 'Служба не успела запуститься. Система перегружена при загрузке: поставьте службе «Автоматически (отложенный запуск)».'
    1067 = 'Процесс службы упал. Ищите событие 1000 в журнале «Приложение» с тем же временем.'
    1068 = 'Не запустилась служба, от которой эта зависит. Начните с неё: `sc.exe qc ИМЯ`.'
    1069 = 'Не принят пароль учётной записи службы. Введите новый в services.msc → Вход в систему, проверьте, что учётка не заблокирована.'
    1075 = 'Нет службы, от которой эта зависит: она удалена или отключена.'
    10048 = 'Порт занят другой программой. Найдите её: `netstat -abno`.'
}

$DeviceErrors = @{
    1 = 'неверно настроено'; 3 = 'драйвер повреждён'; 10 = 'не запускается'; 12 = 'не хватает ресурсов'; 14 = 'нужна перезагрузка'
    18 = 'нужно переустановить драйвер'; 19 = 'повреждена запись в реестре'; 28 = 'нет драйвера'; 31 = 'драйвер не загрузился'
    37 = 'драйвер вернул ошибку'; 39 = 'драйвер повреждён'; 43 = 'устройство сообщило о сбое'; 48 = 'драйвер заблокирован'; 52 = 'нет подписи драйвера'
}

$ProcessHints = @{
    'MsMpEng' = 'это проверка Защитника: добавьте в исключения базы 1С и SQL, перенесите проверку на ночь'
    'TiWorker' = 'идёт установка обновлений: подождите и перезагрузите'
    'WmiPrvSE' = 'кто-то забрасывает WMI запросами: смотрите журнал WMI-Activity, событие 5858'
    'SearchIndexer' = 'строится индекс поиска: пройдёт само, при повторе перестройте индекс'
    'spoolsv' = 'зависло задание печати: очистите очередь'
    'sqlservr' = 'тяжёлые запросы SQL: смотрите план и индексы'
    'rphost' = 'рабочий процесс 1С: ищите тяжёлый отчёт или регламентное задание в консоли кластера'
    'w3wp' = 'сайт в IIS: пул видно по `appcmd list wp`'
    'System' = 'драйвер или диск, а не программа'
    'Memory Compression' = 'Windows сжимает память, потому что её не хватает'
}

# Что обычно занимает системный диск и как это убрать.
$Hogs = [ordered]@{
    'Windows.old' = 'прежняя Windows: `cleanmgr` → Очистить системные файлы → Предыдущие установки'
    'hiberfil.sys' = 'гибернация: `powercfg /h off` (выключит и быстрый запуск)'
    'Windows\MEMORY.DMP' = 'дамп памяти: удалите после разбора сбоя'
    'Windows\SoftwareDistribution\Download' = 'кэш обновлений: остановите `wuauserv` и `bits`, очистите папку'
    'Windows\Logs\CBS' = 'журналы обновлений: старые .cab и .log можно удалить'
    'Windows\Temp' = 'временные файлы: удалите всё старше недели'
    'inetpub\logs\LogFiles' = 'журналы IIS: удалите старые, настройте чистку по расписанию'
    '$Recycle.Bin' = 'корзины пользователей: `Clear-RecycleBin -DriveLetter C`'
    'Users\*\AppData\Local\Temp' = 'временные файлы пользователей: удалите всё старше недели'
    'Users\*\Downloads' = 'загрузки: пусть пользователи разберут сами'
}

$Antivirus = 'Kaspersky|Dr\.?Web|ESET|VBA32|Symantec|CrowdStrike|Sentinel|Sophos|Trend Micro|Apex One|Bitdefender|McAfee|Trellix|Cortex XDR|Carbon Black|Avast|AVG|Harmony'
$KeyServices = '^(MSSQL|SQLAgent|NTDS|DNS|DHCPServer|Kdc|Netlogon|LanmanServer|LanmanWorkstation|Dnscache|Dhcp|W3SVC|Spooler|MSExchange|1C|postgres|MySQL|MariaDB|vmms|ClusSvc|Veeam|TermService|NlaSvc|CertSvc|WsusService|DFSR|ADWS|TSGateway|Winmgmt|EventLog)'
$IdleServices = '^(edgeupdate|gupdate|GoogleUpdater|MapsBroker|sppsvc|RemoteRegistry|cbdhsvc|CDPSvc|OneSyncSvc|WbioSrvc|clr_optimization|ShellHWDetection|TrustedInstaller|tiledatamodelsvc|BITS|DoSvc|dbupdate|gpsvc|TabletInputService|TextInputManagementService|Intel\(R\) TPM)'
$NoiseEvents = '^(Microsoft-Windows-DistributedCOM\|10016|Microsoft-Windows-Security-SPP\||Schannel\||Microsoft-Windows-Perflib\||Perflib\||ESENT\||SideBySide\||Microsoft-Windows-Hyper-V-|volmgr\|46)'

$LevelName = @{ crit = 'Срочно'; warn = 'Важно'; info = 'К сведению' }
$LevelRank = @{ crit = 0; warn = 1; info = 2 }

# ══════════════════════════════ ПОМОЩНИКИ ══════════════════════════════

function Get-Events([string]$Log, [string]$Query, [int]$Max = 20000) {
    # Читает журнал от новых к старым. Нет журнала — нет и роли, это не ошибка.
    $q = New-Object System.Diagnostics.Eventing.Reader.EventLogQuery($Log, [System.Diagnostics.Eventing.Reader.PathType]::LogName, $Query)
    $q.ReverseDirection = $true
    try { $r = New-Object System.Diagnostics.Eventing.Reader.EventLogReader($q) }
    catch { if ("$($_.Exception.GetBaseException().GetType().Name)" -eq 'EventLogNotFoundException') { return }; throw }
    try { for ($i = 0; $i -lt $Max; $i++) { $e = $r.ReadEvent(); if (-not $e) { break }; $e } } finally { $r.Dispose() }
}

function Read-Smart([byte[]]$Raw) {
    # Таблица SMART: с третьего байта записи по 12 байт, номер атрибута в первом, значение с шестого.
    $a = @{}
    for ($i = 2; $i + 11 -lt $Raw.Length; $i += 12) { if ($Raw[$i]) { $a[[int]$Raw[$i]] = [BitConverter]::ToUInt32($Raw, $i + 5) } }
    $a
}

function Get-FolderSize([string]$Path) {
    $sum = 0
    foreach ($p in Get-Item $Path -Force -ErrorAction SilentlyContinue) {
        if ($p.PSIsContainer) { $sum += (Get-ChildItem $p.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { $sum += $p.Length }
    }
    $sum
}

function Format-Size([double]$Bytes) {
    if ($Bytes -ge 1TB) { '{0:n1} ТБ' -f ($Bytes / 1TB) } elseif ($Bytes -ge 10GB) { '{0:n0} ГБ' -f ($Bytes / 1GB) }
    elseif ($Bytes -ge 1GB) { '{0:n1} ГБ' -f ($Bytes / 1GB) } else { '{0:n0} МБ' -f ($Bytes / 1MB) }
}

function Test-Port([string]$Name, [int]$Port, [int]$Timeout = 3000) {
    $c = New-Object Net.Sockets.TcpClient
    try { $c.BeginConnect($Name, $Port, $null, $null).AsyncWaitHandle.WaitOne($Timeout) -and $c.Connected } catch { $false } finally { $c.Close() }
}

function Measure-Load([int]$Seconds) {
    # Сырые счётчики CIM не зависят от языка Windows, в отличие от Get-Counter.
    $snap = {
        @{ cpu = Get-CimInstance Win32_PerfRawData_PerfOS_Processor -Filter "Name='_Total'"
           dsk = @(Get-CimInstance Win32_PerfRawData_PerfDisk_PhysicalDisk -Filter "Name<>'_Total'")
           prc = @(Get-CimInstance Win32_PerfRawData_PerfProc_Process -Filter "Name<>'_Total' AND Name<>'Idle'") }
    }
    $a = & $snap; Start-Sleep $Seconds; $b = & $snap
    $time = [double]($b.cpu.Timestamp_Sys100NS - $a.cpu.Timestamp_Sys100NS)
    $cores = [Environment]::ProcessorCount

    $old = @{}; foreach ($p in $a.prc) { $old["$($p.IDProcess)|$($p.Name -replace '#\d+$')"] = $p }
    $apps = foreach ($g in $b.prc | Where-Object { $_.IDProcess -ne $PID } | Group-Object { $_.Name -replace '#\d+$' }) {
        $cpu = 0; $io = 0; $top = $null; $topCpu = -1
        foreach ($p in $g.Group) {
            $o = $old["$($p.IDProcess)|$($g.Name)"]; if (-not $o) { continue }
            $d = [double]$p.PercentProcessorTime - $o.PercentProcessorTime; $cpu += $d; $io += [double]$p.IODataBytesPersec - $o.IODataBytesPersec
            if ($d -gt $topCpu) { $topCpu = $d; $top = $p.IDProcess }
        }
        [pscustomobject]@{ Name = $g.Name; Count = $g.Count; Pid = $top; Cpu = [math]::Round(100 * $cpu / $time / $cores, 1)
            Ram = [double]($g.Group | Measure-Object WorkingSetPrivate -Sum).Sum; Io = $io / $Seconds }
    }
    $disks = foreach ($d in $b.dsk) {
        $o = $a.dsk | Where-Object Name -eq $d.Name; if (-not $o) { continue }
        $n = [double]$d.AvgDisksecPerTransfer_Base - $o.AvgDisksecPerTransfer_Base; if ($n -lt 0) { $n += 4294967296 }
        $t = [double]$d.AvgDisksecPerTransfer - $o.AvgDisksecPerTransfer; if ($t -lt 0) { $t += 4294967296 }
        $idle = 100 * ([double]$d.PercentIdleTime - $o.PercentIdleTime) / $time
        [pscustomobject]@{ Name = $d.Name; Count = $n; Ms = $(if ($n) { 1000 * $t / $d.Frequency_PerfTime / $n } else { 0 }); Busy = [math]::Max(0, [math]::Min(100, 100 - $idle)) }
    }
    [pscustomobject]@{ Cpu = [math]::Max(0, 100 * (1 - ($b.cpu.PercentProcessorTime - $a.cpu.PercentProcessorTime) / $time)); Apps = @($apps); Disks = @($disks) }
}

# ══════════════════════════════ ПРОВЕРКА ОДНОГО КОМПЬЮТЕРА ══════════════════════════════

function Invoke-Diagnosis([int]$Days, [int]$Seconds) {
    $ErrorActionPreference = 'Stop'
    $now = Get-Date
    $found = New-Object System.Collections.Generic.List[object]
    $ok = New-Object System.Collections.Generic.List[string]
    $skipped = New-Object System.Collections.Generic.List[string]
    $other = @(); $load = $null
    $since = "TimeCreated[timediff(@SystemTime) <= $($Days * 86400000)]"

    function Found($k, $lvl, $t, $seen, $w, $f, $u) {
        $found.Add([pscustomobject]@{ Key = $k; Level = $lvl; Title = $t; Seen = @($seen | Where-Object { $_ }); Why = $w; Fix = @($f | Where-Object { $_ }); Url = "$u"; After = '' })
    }
    function Check([string]$Name, [scriptblock]$Do) {
        $n = $found.Count
        try { & $Do; if ($found.Count -eq $n) { $ok.Add($Name) } }
        catch { $skipped.Add("${Name}: $($_.Exception.Message.Trim())") }
    }
    function When($d) { if ($d.Date -eq $now.Date) { 'сегодня в {0:HH:mm}' -f $d } else { '{0:dd.MM} в {0:HH:mm}' -f $d } }
    function Times($n) { $m = $n % 100; if ($n % 10 -in 2, 3, 4 -and $m -notin 12, 13, 14) { "$n раза" } else { "$n раз" } }

    $os = Get-CimInstance Win32_OperatingSystem
    $cs = Get-CimInstance Win32_ComputerSystem
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $isPC = $os.ProductType -eq 1; $isDC = $os.ProductType -eq 2
    $isVM = "$($cs.Manufacturer) $($cs.Model)" -match 'Virtual|VMware|KVM|QEMU|Xen|HVM|Standard PC|Parallels|Nutanix|Bochs'
    $up = $now - $os.LastBootUpTime
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) { $skipped.Add('Запуск без прав администратора: SMART, часть журналов и служб недоступны. Запустите от имени администратора.') }

    $diskName = @{}; $removable = @{}
    try {
        foreach ($d in Get-Disk) {
            $diskName[[int]$d.Number] = "диск $($d.Number) ($("$($d.FriendlyName)".Trim()), $($d.BusType))"
            if ("$($d.BusType)" -in 'USB', 'SD', 'MMC', 'File Backed Virtual') { $removable[[int]$d.Number] = $true }
        }
    } catch { $skipped.Add("Список дисков: $($_.Exception.Message)") }

    # ── Нагрузка. Первой, чтобы остальные проверки не искажали замер ──
    Check 'Нагрузка: процессор, память, диск' {
        $script:load = $l = Measure-Load $Seconds
        $total = $os.TotalVisibleMemorySize * 1KB; $free = $os.FreePhysicalMemory * 1KB
        $commit = 100 * (1 - $os.FreeVirtualMemory / $os.TotalVirtualMemorySize)
        $byCpu = @($l.Apps | Sort-Object Cpu -Descending | Select-Object -First 3)
        $byRam = @($l.Apps | Sort-Object Ram -Descending | Select-Object -First 3)

        if ($l.Cpu -ge 90) {
            $seen = @("За $Seconds с загрузка в среднем $([math]::Round($l.Cpu))%", "Больше всех: $(($byCpu | ForEach-Object { "$($_.Name) $($_.Cpu)%" }) -join ', ')")
            if ($byCpu[0].Name -eq 'svchost') { $seen += "Службы внутри svchost: $((Get-CimInstance Win32_Service -Filter "ProcessId=$($byCpu[0].Pid)" | ForEach-Object Name) -join ', ')" }
            Found 'cpu' 'warn' 'Процессор загружен почти полностью' $seen 'Одна программа забирает почти всё время процессора.' @(
                $(if ($ProcessHints[$byCpu[0].Name]) { "$($byCpu[0].Name): $($ProcessHints[$byCpu[0].Name])." })
                'Проверьте, держится ли нагрузка минутами: `resmon`, вкладка «ЦП».'
                'Перезапустите или обновите эту программу. Незнакомый процесс проверьте антивирусом.') "$MS/windows-server/performance/troubleshoot-performance-problems-in-windows"
        }
        if ($free -lt $total * 0.1 -or $commit -ge 85) {
            $lvl = if ($free -lt 500MB -or $free -lt $total * 0.05 -or $commit -ge 95) { 'crit' } else { 'warn' }
            Found 'ram-low' $lvl 'Не хватает оперативной памяти' @("Свободно $(Format-Size $free) из $(Format-Size $total), вместе с файлом подкачки занято $([math]::Round($commit))%"
                "Больше всех: $(($byRam | ForEach-Object { "$($_.Name)$(if ($_.Count -gt 1) { " (процессов: $($_.Count))" }) $(Format-Size $_.Ram)" }) -join ', ')") `
                'Windows сбрасывает память на диск, и всё начинает тормозить.' @(
                'Закройте или перезапустите программу, которая занимает больше всех. Память снова растёт: это утечка, обновите программу.'
                $(if ($byRam.Name -contains 'sqlservr') { 'SQL Server по умолчанию забирает всю память. Ограничьте: `EXEC sp_configure ''max server memory'', ЧИСЛО_МБ`, оставив системе не меньше 4 ГБ.' })
                $(if ($isPC -and $total -lt 9GB) { "На ПК всего $(Format-Size $total). Для Windows 11 с браузером и офисом нужно 16 ГБ." } else { 'Нагрузка честная: добавьте ОЗУ.' })) "$MS/windows-server/performance/troubleshoot-performance-problems-in-windows"
        }
        foreach ($d in $l.Disks | Where-Object { $_.Count -ge 30 -and $_.Ms -gt 25 }) {
            $n = [int]($d.Name -split ' ')[0]
            $byIo = @($l.Apps | Sort-Object Io -Descending | Select-Object -First 3)
            Found 'slow-disk' $(if ($d.Ms -gt 50) { 'crit' } else { 'warn' }) 'Диск отвечает слишком медленно' @(
                "$($diskName[$n]): ответ $([math]::Round($d.Ms)) мс (норма до 25), занят на $([math]::Round($d.Busy))%"
                "Больше всех читают и пишут: $(($byIo | ForEach-Object { "$($_.Name) $(Format-Size $_.Io)/с" }) -join ', ')") `
                'Программы ждут диск, даже если процессор и память свободны.' @(
                'Посмотрите, что нагружает диск: `resmon`, вкладка «Диск». Частые виновники: антивирус, резервная копия, обновления, индексация.'
                'Проверьте SMART и кабель: умирающий диск тоже отвечает медленно.'
                $(if ($isVM) { 'ВМ: проверьте хранилище хоста и старые снимки ВМ.' } else { 'Жёсткий диск замените на SSD. Это самое заметное ускорение для старого ПК.' })) "$MS/windows-server/performance/troubleshoot-performance-problems-in-windows"
        }
    }

    # ── Диски ──
    Check 'Место на дисках' {
        foreach ($v in Get-CimInstance Win32_Volume -Filter 'DriveType=3' | Where-Object { $_.Capacity -gt 2GB -and $_.Name -notlike '\\?\*' }) {
            $gb = $v.FreeSpace / 1GB; $pct = 100 * $v.FreeSpace / $v.Capacity
            $lvl = if (($pct -lt 5 -and $gb -lt 50) -or ($pct -lt 10 -and $gb -lt 10)) { 'crit' } elseif ($pct -lt 10 -or ($pct -lt 20 -and $gb -lt 30)) { 'warn' } else { continue }
            $seen = @("Свободно $(Format-Size $v.FreeSpace) из $(Format-Size $v.Capacity) ($([math]::Round($pct))%)"); $fix = @()
            if ($v.DriveLetter -eq $env:SystemDrive) {
                $big = foreach ($h in $Hogs.Keys) { $s = Get-FolderSize (Join-Path "$env:SystemDrive\" $h); if ($s -gt 500MB) { [pscustomobject]@{ Path = $h; Size = $s } } }
                foreach ($b in $big | Sort-Object Size -Descending | Select-Object -First 5) { $fix += "$(Format-Size $b.Size) — $env:SystemDrive\$($b.Path), $($Hogs[$b.Path])." }
                $fix += 'Уберите старые компоненты обновлений: `Dism /Online /Cleanup-Image /StartComponentCleanup`. Папку `C:\Windows\Installer` не трогайте.'
            } else { $fix += "Найдите крупные папки: ``Get-ChildItem $($v.Name) -Directory -Force | ForEach-Object { '{0,8:n1} ГБ  {1}' -f ((Get-ChildItem `$_.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum/1GB), `$_.Name }``" }
            $fix += 'Чистить нечего: расширьте том или перенесите данные.'
            Found 'space' $lvl "Заканчивается место на диске $($v.Name.TrimEnd('\'))" $seen 'Когда место кончится, перестанут ставиться обновления, писаться базы и журналы, запускаться службы.' $fix
        }
    }

    Check 'Здоровье дисков (SMART)' {
        $bad = @{}
        foreach ($p in Get-PhysicalDisk) {
            $name = if ($diskName[[int]$p.DeviceId]) { $diskName[[int]$p.DeviceId] } else { "диск $($p.DeviceId) ($($p.FriendlyName))" }
            if ("$($p.HealthStatus)" -notin 'Healthy', 'Unknown', '') { $bad[$name] += @("Windows считает диск неисправным: $($p.HealthStatus), $($p.OperationalStatus -join ', ')") }
            $c = $p | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
            if ($c.Wear -ge 90 -and $c.Wear -le 255) { $bad[$name] += @("ресурс SSD израсходован на $($c.Wear)%") }
            if ($c.ReadErrorsUncorrected -gt 0) { $bad[$name] += @("неисправимых ошибок чтения: $($c.ReadErrorsUncorrected)") }
        }
        $wmi = { param($Class) Get-CimInstance -Namespace root\wmi -ClassName $Class -ErrorAction SilentlyContinue }
        $drives = Get-CimInstance Win32_DiskDrive
        $label = { param($Instance) $d = $drives | Where-Object { $Instance -like "$($_.PNPDeviceID)*" } | Select-Object -First 1; if ($d) { $diskName[[int]$d.Index] } else { $Instance } }
        foreach ($s in & $wmi MSStorageDriver_FailurePredictStatus) { if ($s.PredictFailure) { $bad[(& $label $s.InstanceName)] += @('диск предсказывает свой отказ') } }
        foreach ($s in & $wmi MSStorageDriver_FailurePredictData) {
            $a = Read-Smart $s.VendorSpecific
            $txt = foreach ($i in @(5, 'переназначено секторов'), @(187, 'неисправимых ошибок'), @(197, 'секторов ждут замены'), @(198, 'секторов не читается')) { if ($a[$i[0]]) { "$($i[1]): $($a[$i[0]])" } }
            if ($txt) { $bad[(& $label $s.InstanceName)] += @($txt -join ', ') }
        }
        foreach ($n in $bad.Keys) {
            Found 'disk' 'crit' 'Диск отказывает' @("${n}: $($bad[$n] -join '; ')") 'Показатели SMART говорят, что поверхность или ячейки разрушаются. Такие диски отказывают намного чаще остальных.' @(
                'Скопируйте данные или снимите образ. До этого не запускайте `chkdsk /r`.'
                'Закажите замену и поменяйте диск, не дожидаясь отказа.'
                'Диск в RAID: меняйте по инструкции контроллера, по одному, дождитесь окончания перестройки.') "$MS/windows-server/backup-and-storage/troubleshoot-data-corruption-and-disk-errors"
        }
        if (Get-Disk | Where-Object { "$($_.BusType)" -eq 'RAID' }) { $skipped.Add('Диски за RAID-контроллером: Windows их не видит. Проверьте массив в iDRAC, iLO или утилите контроллера.') }
    }

    Check 'Файловые системы' {
        foreach ($v in Get-Volume | Where-Object { $_.DriveType -eq 'Fixed' -and "$($_.HealthStatus)" -notin 'Healthy', 'Unknown', '' }) {
            $l = if ($v.DriveLetter) { "$($v.DriveLetter):" } else { $v.FileSystemLabel }
            Found 'ntfs' 'crit' "Том $l требует проверки" @("Состояние: $($v.HealthStatus)") 'Windows нашла повреждения файловой системы и ждёт ремонта.' @(
                'Проверьте диск и сделайте копию данных.', "Проверка без остановки: ``chkdsk $l /scan``.", "Ремонт в выделенное время: ``chkdsk $l /spotfix``, не помогло — ``chkdsk $l /f``.") "$MS/windows-server/backup-and-storage/troubleshoot-data-corruption-and-disk-errors"
        }
    }

    # ── Аварийные перезагрузки ──
    Check 'Аварийные перезагрузки и синие экраны' {
        $seen = @(); $stops = @(); $power = @()
        foreach ($e in Get-Events 'System' "*[System[Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=41 and $since]]") {
            if ([uint32]$e.Properties[0].Value) { $stops += $e } else { $power += $e }
        }
        if (-not $stops -and -not $power) { $power = @(Get-Events 'System' "*[System[Provider[@Name='EventLog'] and EventID=6008 and $since]]") }
        if ($stops) {
            $codes = @($stops | Group-Object { [int]$_.Properties[0].Value } | Sort-Object Count -Descending)
            $fix = @(foreach ($c in $codes) {
                $s = $StopCodes[[int]$c.Name]; $hex = '0x{0:X}' -f [int]$c.Name
                $seen += "$hex$(if ($s) { " $($s[0])" }): $(Times $c.Count), последний $(When $c.Group[0].TimeCreated)"
                if ($s) { "${hex}: чаще всего $($s[1])." }
            })
            if ($codes.Count -gt 2) { $fix += 'Коды разные, поэтому сначала проверьте память (`mdsched` или MemTest86), питание и температуру.' }
            $dump = Get-ChildItem "$env:SystemRoot\Minidump\*.dmp", "$env:SystemRoot\MEMORY.DMP" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
            if ($dump) { $fix += "Откройте дамп `$($dump.FullName)` в WinDbg и выполните `!analyze -v`: строка MODULE_NAME назовёт драйвер.".Replace('`$(', '$(') }
            $fix += 'Обновите этот драйвер, BIOS и прошивку SSD. Началось после обновления: откатите драйвер.'
            Found 'bsod' $(if ($stops.Count -ge 3) { 'crit' } else { 'warn' }) 'Синий экран' $seen 'Windows аварийно остановилась. Один и тот же код указывает на драйвер, разные коды — на память, питание или перегрев.' $fix "$MS/windows-client/performance/event-id-41-restart"
        }
        if ($power) {
            $held = @($power | Where-Object { $_.Id -eq 41 -and $_.Properties[6].Value }).Count
            Found 'power' $(if ($power.Count -ge 3) { 'crit' } else { 'warn' }) 'Компьютер выключался без завершения работы' @(
                "$(Times $power.Count) за $Days дн.: $(($power | Select-Object -First 4 | ForEach-Object { When $_.TimeCreated }) -join ', ')$(if ($power.Count -gt 4) { ' и раньше' })"
                $(if ($held) { "Кнопку питания удерживали: $(Times $held). Значит, компьютер зависал." })) `
                'Синего экрана не было: пропало питание, компьютер завис или его выключили кнопкой.' @(
                $(if ($isVM) { 'ВМ: проверьте на хосте, не сбрасывали ли её и не перезагружался ли сам хост.' })
                $(if (-not $isVM) { 'Спросите, что было в это время: свет, удержание кнопки, зависание.' })
                $(if (-not $isVM) { 'Питание: ИБП и его батарея, розетка, блок питания. Сервер: журнал iDRAC или iLO за то же время.' })
                $(if (-not $isVM) { 'Зависает: проверьте память, температуру, прошивку SSD и драйвер видеокарты.' })) "$MS/windows-client/performance/event-id-41-restart"
        }
    }

    # ── Сеть ──
    $domain = if ($cs.PartOfDomain) { $cs.Domain }
    Check 'Сеть: подключение, шлюз, DNS' {
        $cfg = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE')
        $nic = @(Get-NetAdapter -Physical | Where-Object Status -eq 'Up')
        if (-not $nic) {
            Found 'no-net' 'crit' 'Сеть не подключена' @("Нет ни одной активной сетевой карты: $((Get-NetAdapter -Physical | ForEach-Object { "$($_.Name) — $($_.Status)" }) -join ', ')") 'Кабель не подключён, порт коммутатора выключен или карта отключена.' @(
                'Проверьте кабель и индикатор порта, переставьте в другой порт коммутатора.', 'Проверьте, включена ли карта: `Get-NetAdapter`. Включить: `Enable-NetAdapter -Name "Имя"`.')
            return
        }
        $real = @($cfg | Where-Object { $_.InterfaceIndex -in $nic.ifIndex })
        $gw = $cfg | ForEach-Object { $_.DefaultIPGateway } | Where-Object { $_ -like '*.*' } | Select-Object -First 1
        $apipa = @($real | Where-Object { $_.DHCPEnabled -and "$($_.IPAddress)" -match '\b169\.254\.' })
        if ($apipa) {
            Found 'no-net' $(if ($gw) { 'info' } else { 'crit' }) 'Компьютер не получил адрес от DHCP' @($apipa | ForEach-Object { "$($_.Description): $($_.IPAddress -like '169.254.*')" }) 'Адрес 169.254.x.x Windows назначает себе сама, когда сервер DHCP не ответил.' @(
                'Так только на одном ПК: проверьте кабель, порт и VLAN, затем `ipconfig /renew`.', 'Так на многих: проверьте службу DHCP и не закончились ли адреса в области.')
        }
        if (-not $gw -and -not $apipa) { Found 'no-net' 'warn' 'Не задан основной шлюз' @("Адреса: $(($real | ForEach-Object { $_.IPAddress -like '*.*' }) -join ', ')") 'Без шлюза доступна только своя подсеть. Для изолированных сетей это нормально.' @('Сверьте настройки с соседним компьютером: `ipconfig /all`.', 'Адрес задан вручную: допишите шлюз или включите DHCP.') }
        if ($gw) {
            $ping = New-Object Net.NetworkInformation.Ping
            $ms = @(foreach ($i in 1..20) { if ($i -eq 4 -and -not $ms) { break }; try { $r = $ping.Send($gw, 500) } catch { continue }; if ("$($r.Status)" -eq 'Success') { $ms = $r.RoundtripTime + 1; $r.RoundtripTime } })
            if (-not $ms) {
                # Шлюз может просто не отвечать на ping. Живой виден в таблице соседей.
                $mac = Get-NetNeighbor -IPAddress $gw -ErrorAction SilentlyContinue | Where-Object { "$($_.State)" -notin 'Unreachable', 'Incomplete' -and $_.LinkLayerAddress -notmatch '^(00-?)+$' }
                if (-not $mac) { Found 'no-net' 'crit' 'Шлюз не отвечает' @("Шлюз $gw недоступен") 'До маршрутизатора нет связи, поэтому не работают интернет и другие подсети.' @('Проверьте кабель, порт коммутатора и VLAN.', 'Сверьте адрес и маску с соседним ПК: `ipconfig /all`.', 'Недоступен для всех: проверьте маршрутизатор.') }
            } elseif ($ms.Count -le 18) {
                Found 'loss' 'warn' 'В сети теряются пакеты' @("До шлюза $gw потеряно $(20 - $ms.Count) из 20") 'Связь есть, но с обрывами: тормозят папки, 1С, звонки и RDP.' @('Кабель: поменяйте патч-корд и порт коммутатора.', 'Wi-Fi: проверьте уровень сигнала `netsh wlan show interfaces`, подключите кабелем для сравнения.', 'Потери у многих: ищите петлю или перегруженный канал на коммутаторе.')
            }
        }
        foreach ($n in $nic | Where-Object { $_.MediaType -eq '802.3' -and -not $_.Virtual -and $_.Speed -gt 0 -and $_.Speed -le 100000000 }) {
            Found 'link' 'warn' "Сетевая карта работает на $([math]::Round($n.Speed / 1e6)) Мбит/с" @("$($n.Name): $($n.InterfaceDescription)") 'Гигабитная карта откатывается на 100 Мбит/с, когда в кабеле повреждена пара проводов.' @('Замените патч-корд, затем попробуйте другой порт и розетку.', 'Проверьте, не задана ли скорость вручную на карте или коммутаторе: нужен режим «Авто» с обеих сторон.')
        }
        foreach ($s in $nic | Get-NetAdapterStatistics -ErrorAction SilentlyContinue) {
            $err = $s.ReceivedPacketErrors + $s.OutboundPacketErrors; $all = $s.ReceivedUnicastPackets + $s.SentUnicastPackets
            if ($err -gt 100 -and $err -gt $all * 0.0005) { Found 'link' 'warn' 'Сетевая карта принимает повреждённые пакеты' @("$($s.Name): $err ошибок на $all пакетов с момента загрузки") 'Обычно это плохой кабель, разъём или порт коммутатора.' @('Замените патч-корд и порт коммутатора.', 'Обновите драйвер сетевой карты.', 'Проверьте режим «Авто» на карте и коммутаторе.') }
        }

        $dead = @(); $foreign = @()
        $servers = @($cfg | ForEach-Object { $_.DNSServerSearchOrder } | Where-Object { $_ } | Select-Object -Unique)
        foreach ($s in $servers) {
            $ask = if ($domain) { @{ Name = "_ldap._tcp.dc._msdcs.$domain"; Type = 'SRV' } } else { @{ Name = 'microsoft.com'; Type = 'A' } }
            try { $null = Resolve-DnsName @ask -Server $s -DnsOnly -NoHostsFile -QuickTimeout }
            catch { $c = [int]$_.Exception.NativeErrorCode; if ($c -ge 9001 -and $c -le 9600) { if ($domain -and $c -eq 9003) { $foreign += $s } } else { $dead += $s } }
        }
        if ($dead) {
            $all = $dead.Count -eq $servers.Count
            Found 'dns' $(if ($all) { 'crit' } else { 'warn' }) $(if ($all) { 'DNS не работает' } else { 'Один из DNS-серверов не отвечает' }) @("Не отвечают: $($dead -join ', ')", "Заданы: $($servers -join ', ')") `
                $(if ($all) { 'Имена не находятся: не открываются сайты, папки и домен, хотя сеть исправна.' } else { 'Запрос сначала ждёт мёртвый сервер, отсюда паузы в несколько секунд.' }) @('Уберите из настроек карты или DHCP серверы, которых больше нет.', 'Сервер должен работать: проверьте службу DNS на нём и порт 53 на брандмауэре.', 'Затем очистите кэш: `ipconfig /flushdns`.') "$MS/windows-server/networking/best-practices-for-dns-client-settings"
        }
        if ($foreign) {
            Found 'dns' 'crit' 'В настройках сети чужой DNS-сервер' @("$($foreign -join ', ') не знает домен $domain") 'Компьютер в домене спрашивает имена у внешнего DNS. Ломаются вход, политики и сетевые папки, причём то работает, то нет.' @('Оставьте на карте и в DHCP только DNS-серверы домена.', 'Внешние адреса впишите на самих DNS-серверах в «Серверы пересылки».', 'Затем: `ipconfig /flushdns` и `nltest /dsgetdc:' + $domain + ' /force`.') "$MS/windows-server/networking/best-practices-for-dns-client-settings"
        }
        if ($domain -and -not (Get-NetConnectionProfile | Where-Object { "$($_.NetworkCategory)" -eq 'DomainAuthenticated' })) {
            Found 'net-profile' 'warn' 'Windows не узнала доменную сеть' @("Профиль: $((Get-NetConnectionProfile | ForEach-Object { "$($_.InterfaceAlias) — $($_.NetworkCategory)" }) -join ', ')") 'Брандмауэр включил правила для чужой сети: могут не работать RDP, папки и удалённое управление.' @('Переподключите карту: `Restart-NetAdapter *`. Удалённый сеанс прервётся.', 'Server 2025 на контроллере домена: поставьте обновления не старее KB5060842 (июнь 2025).', 'Проверьте DNS и доступность контроллера домена.')
        }
        $hosts = @(Get-Content "$env:SystemRoot\System32\drivers\etc\hosts" -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\s*[0-9a-f:.]+\s+\S' -and $_ -notmatch '\slocalhost\b' })
        if ($hosts) { Found 'hosts' 'info' 'В файле hosts есть ручные записи' @($hosts | Select-Object -First 5 | ForEach-Object { $_.Trim() }) 'Эти имена не ищутся в DNS. После переезда сервера запись устареет, и он будет «недоступен» только с этого компьютера.' @('Проверьте, нужны ли записи и верны ли адреса: `notepad C:\Windows\System32\drivers\etc\hosts`.') }
    }

    # ── Домен и время ──
    Check 'Точность часов' {
        $src = if ($domain) { $domain } else { ("$((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters').NtpServer)" -split '[ ,]')[0] }
        if (-not $src) { throw 'сервер времени не задан' }
        $m = @(w32tm /stripchart /computer:$src /samples:2 /dataonly | Select-String '([+-]\d+[.,]\d+)s')
        if (-not $m) { throw "нет ответа от $src" }
        $off = [double]($m[-1].Matches[0].Groups[1].Value -replace ',', '.')
        if ([math]::Abs($off) -ge 60) {
            Found 'time' $(if ($domain -and [math]::Abs($off) -ge 300) { 'crit' } else { 'warn' }) 'Часы компьютера врут' @("Расхождение с $src`: $([math]::Round($off)) с") 'При расхождении больше 5 минут Kerberos не пускает в домен. Ломаются также HTTPS, банк-клиенты и подписи.' @(
                'Сверьте часы: `w32tm /resync /force`.', 'Не помогло: `net stop w32time`, `w32tm /unregister`, `w32tm /register`, `net start w32time`.', $(if (-not $isVM) { 'Время сбивается после выключения: замените батарейку CMOS на плате.' } else { 'ВМ: отключите синхронизацию времени с хостом, если машина в домене.' }))
        }
    }

    if ($domain -and -not $isDC) {
        Check 'Доверие с доменом' {
            if (-not (Test-ComputerSecureChannel)) {
                Found 'trust' 'crit' 'Потеряно доверие с доменом' @("Безопасный канал с $domain не работает") 'Пароль компьютера в домене не совпадает с локальным. Обычно после восстановления из копии или снимка либо если в домен ввели другой ПК с тем же именем.' @(
                    'Проверьте, что контроллер доступен: `nltest /dsgetdc:' + $domain + ' /force`.'
                    'Почините без вывода из домена: `Test-ComputerSecureChannel -Repair -Credential ДОМЕН\АДМИН`.'
                    'Не входит под доменной учётной записью: войдите локальным администратором или отключите сеть и войдите с сохранённым паролем.') "$MS/windows-server/windows-security/broken-trust-relationship-domain-joined-device-its-domain-secure-channel-issues"
            }
        }
    }

    if ($isDC) {
        Check 'Репликация Active Directory' {
            $dc = [System.DirectoryServices.ActiveDirectory.DomainController]::GetDomainController((New-Object System.DirectoryServices.ActiveDirectory.DirectoryContext('DirectoryServer', "$env:COMPUTERNAME.$domain")))
            $bad = @($dc.GetAllReplicationNeighbors() | Where-Object { $_.ConsecutiveFailureCount -gt 0 })
            if ($bad) {
                $hint = @{ 1722 = '1722: нет связи. Проверьте DNS, порт 135 и порты 49152–65535 между контроллерами.'; 8453 = '8453: нет прав на репликацию. Проверьте время, затем `dcdiag /test:NCSecDesc`.'
                    8524 = '8524: ошибка DNS. Проверьте запись партнёра в зоне _msdcs.'; 8614 = '8614: контроллер не реплицировался слишком долго. Выведите его из домена и поднимите заново.'; 5 = '5: доступ запрещён. Проверьте расхождение часов.' }
                $lag = ($bad | ForEach-Object { ($now - $_.LastSuccessfulSync).TotalHours } | Measure-Object -Maximum).Maximum
                Found 'ad-repl' $(if ($lag -gt 24) { 'crit' } else { 'warn' }) 'Репликация Active Directory не работает' @($bad | Select-Object -First 6 | ForEach-Object { "$($_.SourceServer), $($_.PartitionName): ошибка $($_.LastSyncResult), подряд $($_.ConsecutiveFailureCount), последний успех $(When $_.LastSuccessfulSync)" }) `
                    'Контроллеры расходятся: новый пароль или учётная запись видны не везде.' @(@($bad.LastSyncResult | Select-Object -Unique | ForEach-Object { $hint[[int]$_] }) + 'Общая картина: `repadmin /replsummary`, подробно `repadmin /showrepl * /errorsonly`.') "$MS/windows-server/active-directory/common-active-directory-replication-errors"
            }
        }
        Check 'Папки SYSVOL и NETLOGON' {
            $miss = @('SYSVOL', 'NETLOGON' | Where-Object { -not (Get-SmbShare -Name $_ -ErrorAction SilentlyContinue) })
            if ($miss) { Found 'sysvol' 'crit' 'Контроллер не раздаёт SYSVOL' @("Нет общих папок: $($miss -join ', ')") 'Компьютеры, которые попали на этот контроллер, не получают политики и скрипты.' @('Проверьте журнал «DFS Replication», события 2213, 4012 и 4614.', 'Проверка: `dcdiag /test:sysvolcheck /test:advertising`.') }
        }
        Check 'Блокировки учётных записей' {
            $l = @(Get-Events 'Security' "*[System[EventID=4740 and TimeCreated[timediff(@SystemTime) <= 86400000]]]" 5000 | Group-Object { "$($_.Properties[0].Value) с компьютера $(if ("$($_.Properties[1].Value)".Trim()) { $_.Properties[1].Value } else { '(не указан)' })" } | Where-Object Count -ge 2 | Sort-Object Count -Descending)
            if ($l) {
                Found 'lockout' 'warn' 'Учётные записи блокируются снова и снова' @($l | Select-Object -First 8 | ForEach-Object { "$($_.Name): $(Times $_.Count) за сутки" }) 'Где-то сохранён старый пароль: служба, задание планировщика, сетевой диск, телефон с почтой или забытый сеанс RDP.' @(
                    'На указанном компьютере проверьте сохранённые пароли: `rundll32 keymgr.dll,KRShowKeyMgr`, службы, задания и отключённые сеансы (`quser`).'
                    'Компьютер не указан: ищите 4771 и 4776 на контроллерах, это телефон, почта, VPN или Wi-Fi.'
                    'Разблокируйте после того, как уберёте старый пароль: `Unlock-ADAccount ЛОГИН`.') 'https://winitpro.ru/index.php/2014/05/07/poisk-istochnika-blokirovki-uchetnoj-zapisi-polzovatelya-v-active-directory/'
            }
        }
    }

    # ── Службы ──
    $services = @(Get-CimInstance Win32_Service)
    Check 'Службы' {
        if ($up.TotalMinutes -lt 3) { throw 'компьютер только что загрузился, повторите через пару минут' }
        $err = @{}
        foreach ($e in Get-Events 'System' "*[System[Provider[@Name='Service Control Manager'] and (EventID=7000 or EventID=7001 or EventID=7009 or EventID=7023 or EventID=7024 or EventID=7031 or EventID=7034 or EventID=7038) and $since]]") {
            $n = "$($e.Properties[$(if ($e.Id -eq 7009) { 1 } else { 0 })].Value)"; if (-not $err[$n]) { $err[$n] = $e }
        }
        foreach ($s in $services | Where-Object { $_.StartMode -eq 'Auto' -and $_.State -eq 'Stopped' -and $_.Name -notmatch $IdleServices }) {
            if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\$($s.Name)\TriggerInfo") { continue }
            $failed = $s.ExitCode -notin 0, 1077
            if (-not $failed -and $s.DelayedAutoStart) { continue }
            $e = if ($err[$s.DisplayName]) { $err[$s.DisplayName] } else { $err[$s.Name] }
            $code = if ($e.Id -in 7038, 7041) { 1069 } elseif ($e.Id -eq 7001) { 1068 } elseif ($e -and "$($e.Properties[1].Value)" -match '%%(\d+)') { [int]$Matches[1] } elseif ($e.Id -eq 7009) { 1053 } elseif ($e.Id -in 7031, 7034) { 1067 } else { [int]$s.ExitCode }
            $seen = @("$($s.DisplayName) ($($s.Name)) остановлена, тип запуска «Автоматически»$(if ($s.StartName -notmatch 'LocalSystem|NT AUTHORITY|NT SERVICE') { ", учётная запись $($s.StartName)" })")
            if ($e) { $seen += "$(When $e.TimeCreated), событие $($e.Id): $((("$($e.FormatDescription())" -split "`n")[0]).Trim())" } elseif (-not $failed) { $seen += 'Ошибок нет: её остановили вручную или она завершилась сама.' } else { $seen += "Код ошибки $code`: $((New-Object ComponentModel.Win32Exception($code)).Message)" }
            Found 'svc-down' $(if ($s.Name -match $KeyServices) { 'crit' } elseif ($failed) { 'warn' } else { 'info' }) "Служба «$($s.DisplayName)» не работает" $seen 'Служба должна запускаться сама, но сейчас остановлена.' @(
                $(if ($ServiceErrors[$code]) { $ServiceErrors[$code].Replace('ИМЯ', $s.Name) }), "Запустите: ``Start-Service '$($s.Name)'``. Не запустилась: точный текст ошибки в журнале «Система».", $(if (-not $failed) { 'Служба не нужна: переведите её в режим «Вручную», чтобы она не мешала в отчёте.' }))
        }
    }

    # ── Обновления и сроки поддержки ──
    $ended = $false
    Check 'Срок поддержки Windows' {
        $kind = if ($isPC) { 'pc' } else { 'srv' }
        $row = $WindowsEnd | Where-Object { $_.build -eq $os.BuildNumber -and $_.type -eq $kind -and $cv.EditionID -match $_.edition } | Select-Object -First 1
        if (-not $row) { if ([int]$os.BuildNumber -ge 26100) { throw "сборки $($os.BuildNumber) нет в таблице, обновите diag.ps1" }; $row = [pscustomobject]@{ end = ''; esu = '' } }
        $left = if ($row.end) { [math]::Ceiling(([datetime]$row.end - $now).TotalDays) } else { -1 }
        if ($left -le 180) {
            $script:ended = $left -lt 0
            $esu = if ($row.esu -and [datetime]$row.esu -gt $now) { "Не успеваете: купите продление ESU, оно действует до $('{0:dd.MM.yyyy}' -f [datetime]$row.esu)." }
            Found 'eol' $(if ($left -le 90) { 'warn' } else { 'info' }) $(if ($left -lt 0) { 'Поддержка этой Windows закончилась' } else { "Поддержка этой Windows закончится через $left дн." }) @("$($os.Caption), сборка $($os.BuildNumber)$(if ($row.end) { ", поддержка до $('{0:dd.MM.yyyy}' -f [datetime]$row.end)" })") `
                'После этой даты Microsoft не закрывает новые уязвимости.' @($(if ($isPC) { 'Обновите до Windows 11 25H2 или 26H2. Проверьте TPM 2.0 и процессор: приложение PC Health Check.' } else { 'Запланируйте переход на Windows Server 2022 или 2025. Контроллеры домена: поднимите новый и передайте роли, а не обновляйте поверх.' }), $esu) $(if ($isPC) { 'https://learn.microsoft.com/en-us/windows/release-health/windows11-release-information' })
        }
    }

    Check 'Срок поддержки SQL Server и Office' {
        $key = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server'
        $names = Get-ItemProperty "$key\Instance Names\SQL" -ErrorAction SilentlyContinue
        foreach ($i in $names.PSObject.Properties | Where-Object Name -notlike 'PS*') {
            $v = (Get-ItemProperty "$key\$($i.Value)\Setup" -ErrorAction SilentlyContinue).Version
            $r = $SqlEnd | Where-Object { $_.major -eq ("$v" -split '\.')[0] }
            if ($r -and [datetime]$r.end -lt $now.AddDays(180)) {
                Found 'eol-sql' 'warn' "SQL Server $($r.name): поддержка $(if ([datetime]$r.end -lt $now) { 'закончилась' } else { 'заканчивается' })" @("Экземпляр $($i.Name), версия $v, поддержка до $('{0:dd.MM.yyyy}' -f [datetime]$r.end)") 'Новые уязвимости не закрываются.' @('Запланируйте переход на SQL Server 2022 или 2025, сначала проверьте совместимость с 1С и другими программами.', $(if ($r.esu -and [datetime]$r.esu -gt $now) { "Можно купить продление ESU до $('{0:dd.MM.yyyy}' -f [datetime]$r.esu)." }))
            }
        }
        $ids = "$((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction SilentlyContinue).ProductReleaseIds)"
        if ($ids -match '(2016|2019|2021|2024)' -and [datetime]$OfficeEnd[$Matches[1]] -lt $now) { $y = $Matches[1]; Found 'eol-office' 'info' "Office ${y}: поддержка закончилась" @("$ids, поддержка до $('{0:dd.MM.yyyy}' -f [datetime]$OfficeEnd[$y])") 'Новые уязвимости в документах и почте не закрываются.' @('Перейдите на Office LTSC 2024 или Microsoft 365.') }
    }

    Check 'Обновления Windows' {
        $last = Get-CimInstance Win32_QuickFixEngineering | ForEach-Object { $_.InstalledOn } | Where-Object { $_ } | Sort-Object | Select-Object -Last 1
        $fail = @{}; $done = @{}
        foreach ($e in Get-Events 'System' "*[System[Provider[@Name='Microsoft-Windows-WindowsUpdateClient'] and (EventID=19 or EventID=20) and $since]]") {
            if ($e.Id -eq 19) { $done["$($e.Properties[0].Value)"] = $true; continue }
            $t = "$($e.Properties[1].Value)"; if ($done[$t] -or $t -match 'KB2267602|^9[A-Z0-9]{11}') { continue }   # сигнатуры и приложения Store обновятся сами
            $c = '0x{0:x8}' -f [int]$e.Properties[0].Value; if (-not $fail[$c]) { $fail[$c] = @{ n = 0; e = $e; t = @() } }; $fail[$c].n++; $fail[$c].t += $t
        }
        foreach ($c in $fail.Keys) {
            Found 'update' 'warn' "Обновления не ставятся, ошибка $c" @($fail[$c].t | Select-Object -Unique -First 3; "$(Times $fail[$c].n), последний $(When $fail[$c].e.TimeCreated)") 'Пока обновление не установлено, компьютер не защищён от уже известных уязвимостей.' @(
                $(if ($UpdateFix[$c]) { $UpdateFix[$c] } else { "Перезагрузите и повторите. Не помогло: $($DismFix.Substring(0,1).ToLower() + $DismFix.Substring(1))" }), 'Подробности: `Get-WindowsUpdateLog` и `C:\Windows\Logs\CBS\CBS.log`.') "$MS/windows-server/installing-updates-features-roles/fix-windows-update-errors"
        }
        if ($last -and -not $ended -and ($now - $last).Days -gt 45) {
            Found 'update-old' 'warn' "Обновления не ставились $(($now - $last).Days) дн." @("Последнее: $('{0:dd.MM.yyyy}' -f $last)") 'Microsoft выпускает обновления каждый месяц, значит, пропущен минимум один выпуск.' @('Проверьте, есть ли обновления и что им мешает: `usoclient StartInteractiveScan` или Параметры → Центр обновления.', 'Ставится через WSUS или Intune: проверьте, одобрены ли обновления и отчитывается ли компьютер.')
        }
        $wu = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -ErrorAction SilentlyContinue
        $use = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -ErrorAction SilentlyContinue).UseWUServer
        if ($use -eq 1 -and $wu.WUServer) {
            $u = [uri]$wu.WUServer
            if (-not (Test-Port $u.Host $u.Port)) { Found 'wsus' 'warn' 'Сервер WSUS недоступен' @("$($wu.WUServer) не принимает подключения") 'Компьютер настроен брать обновления только оттуда, поэтому не получает их вовсе.' @('На сервере WSUS проверьте службы `WsusService` и `W3SVC` и пул WsusPool.', 'Сервер переехал: исправьте адрес в групповой политике «Указать размещение службы обновлений».') "$MS/mem/configmgr/update-management/windows-server-update-services-best-practices" }
        }
    }

    Check 'Перезагрузка' {
        $why = @()
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $why += 'установка компонентов Windows' }
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $why += 'Центр обновления' }
        $fast = $isPC -and (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -ErrorAction SilentlyContinue).HiberbootEnabled -eq 1
        $note = if ($fast) { 'Нужна именно «Перезагрузка». Включён быстрый запуск, и «Завершение работы» систему не перезапускает.' }
        if ($why) { Found 'reboot' 'warn' 'Windows ждёт перезагрузки' @("Просит: $($why -join ', ')", "Работает без перезагрузки $([math]::Floor($up.TotalDays)) дн.") 'Обновления установлены наполовину: новые не ставятся, программы могут сбоить.' @('Перезагрузите компьютер.', $note) }
        elseif ($isPC -and $up.TotalDays -ge 14) { Found 'uptime' 'info' "Компьютер не перезагружали $([math]::Floor($up.TotalDays)) дн." @($(if ($fast) { 'Быстрый запуск включён, поэтому «Завершение работы» не считается перезагрузкой' })) 'За это время копятся утечки памяти и зависшие процессы. Перезагрузка снимает многие жалобы на медленную работу.' @('Перезагрузите компьютер.', $note) }
    }

    Check 'Активация Windows' {
        $l = Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" | Select-Object -First 1
        if ($l -and $l.LicenseStatus -ne 1) {
            Found 'license' 'warn' 'Windows не активирована' @("$($l.Name), причина 0x$('{0:X8}' -f [uint32]$l.LicenseStatusReason)") 'Ключ не подтверждён: не найден сервер KMS, сменилось железо или закончился пробный срок.' @('Подробности: `slmgr /dlv`. Повторить активацию: `slmgr /ato`.', 'KMS: проверьте запись `nslookup -type=srv _vlmcs._tcp` и порт 1688.', $(if ("$($cv.EditionID)" -match 'Eval') { 'Пробная версия Server по окончании срока выключается каждый час. Переведите её в полную: `DISM /Online /Set-Edition:ServerStandard /ProductKey:КЛЮЧ /AcceptEula`.' }))
        }
    }

    # ── Защита ──
    Check 'Антивирус' {
        $foreign = @($services | Where-Object { $_.State -eq 'Running' -and "$($_.DisplayName) $($_.PathName)" -match $Antivirus })
        if (-not $foreign) {
            $m = Get-MpComputerStatus
            if (-not $m.AMServiceEnabled -or -not $m.RealTimeProtectionEnabled) { Found 'av' 'warn' 'Антивирус выключен' @('Защита Microsoft Defender в реальном времени выключена, другого антивируса не видно') 'Компьютер не защищён от вредоносных программ.' @('Включите: `Set-MpPreference -DisableRealtimeMonitoring $false`.', 'Не включается: проверьте групповые политики и защиту от подделки (Tamper Protection).') }
            elseif ($m.AntivirusSignatureAge -gt 7) { Found 'av' 'warn' 'Антивирусные базы устарели' @("Базам Microsoft Defender $($m.AntivirusSignatureAge) дн.") 'Свежие угрозы антивирус не узнает.' @('Обновите: `Update-MpSignature`.', 'Не обновляется: проверьте прокси, WSUS и доступ к узлам Microsoft.') }
        }
    }

    Check 'Сертификаты Secure Boot' {
        $k = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot'
        if ((Get-ItemProperty "$k\State" -ErrorAction SilentlyContinue).UEFISecureBootEnabled -ne 1) { return }
        $st = (Get-ItemProperty "$k\Servicing" -ErrorAction SilentlyContinue).UEFICA2023Status; if (-not $st) { $st = (Get-ItemProperty $k -ErrorAction SilentlyContinue).UEFICA2023Status }
        if ($st -eq 'Updated') { return }
        $e = Get-Events 'System' "*[System[Provider[@Name='Microsoft-Windows-TPM-WMI'] and (EventID=1032 or EventID=1795 or EventID=1796 or EventID=1800 or EventID=1801 or EventID=1802 or EventID=1803 or EventID=1808)]]" 1
        if ($e.Id -eq 1808) { return }
        $by = @{ 1032 = 'Обновление остановлено, чтобы не сработал BitLocker. Проверьте, что ключ восстановления сохранён, приостановите защиту на одну перезагрузку: `Suspend-BitLocker -MountPoint C: -RebootCount 1`.'
            1795 = 'Прошивка отказалась принять сертификаты. Обновите BIOS с сайта производителя.'; 1796 = 'Запись сертификатов не удалась. Обновите BIOS и повторите.'; 1800 = 'Перезагрузите компьютер.'; 1801 = 'Сертификаты готовы, но ещё не записаны в BIOS. Поставьте свежие обновления и перезагрузите.'
            1802 = 'Для этой модели известна ошибка прошивки. Не обновляйте сертификаты силой, сначала обновите BIOS.'; 1803 = 'У производителя нет подписанного ключа для этой модели. Обновите BIOS.' }
        Found 'secureboot' 'warn' 'Сертификаты Secure Boot устарели' @("Состояние: $(if ($st) { $st } else { 'нет данных' })$(if ($e) { ", событие $($e.Id) от $(When $e.TimeCreated)" })") 'Сертификаты 2011 года истекли в 2026. Компьютер загружается, но больше не получает исправлений загрузчика.' @(
            $by[[int]$e.Id], 'Сначала обновите BIOS, затем поставьте обновления Windows и перезагрузите дважды.', 'До работ с BIOS сохраните ключ BitLocker: `manage-bde -protectors -get C:`.') "$MS/windows-client/windows-security/update-secure-boot-certificates"
    }

    Check 'Сертификаты компьютера' {
        $used = @{}
        foreach ($b in Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services\HTTP\Parameters\SslBindingInfo' -ErrorAction SilentlyContinue) { $h = $b.GetValue('SslCertHash'); if ($h) { $used[(($h | ForEach-Object { $_.ToString('X2') }) -join '')] = "HTTPS $($b.PSChildName)" } }
        $rdp = Get-CimInstance -Namespace root\cimv2\TerminalServices -ClassName Win32_TSGeneralSetting -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($rdp.SSLCertificateSHA1Hash) { $used["$($rdp.SSLCertificateSHA1Hash)"] = 'удалённый рабочий стол' }
        foreach ($c in Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.NotAfter -lt $now.AddDays(30) -and ($used[$_.Thumbprint] -or $_.NotAfter -gt $now) }) {
            $left = [math]::Floor(($c.NotAfter - $now).TotalDays); $where = $used[$c.Thumbprint]
            Found 'cert' $(if ($left -lt 7 -and $where) { 'crit' } else { 'warn' }) $(if ($left -lt 0) { 'Сертификат просрочен' } else { "Сертификат истекает через $left дн." }) @("$(if ($c.Subject) { $c.Subject } else { $c.Thumbprint }), до $('{0:dd.MM.yyyy}' -f $c.NotAfter)", $(if ($where) { "Используется: $where" })) 'Когда срок выйдет, сайт, почта или подключение начнут выдавать ошибку безопасности.' @('Выпустите новый сертификат и привяжите его в той же программе.', 'Публичные сертификаты живут не дольше 200 дней, с марта 2027 — 100. Настройте автоматический выпуск (ACME).')
        }
    }

    # ── Рабочее место ──
    Check 'Устройства и драйверы' {
        $d = @(Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode<>0' | Where-Object { $_.ConfigManagerErrorCode -notin 22, 24, 45 })
        if ($d) {
            $hard = @($d | Where-Object { $_.ConfigManagerErrorCode -ne 28 })
            Found 'device' $(if ($hard) { 'warn' } else { 'info' }) $(if ($hard) { 'Устройство не работает' } else { 'Не установлен драйвер' }) @($d | Select-Object -First 6 | ForEach-Object { "$(if ($_.Name) { $_.Name } else { $_.PNPDeviceID }): код $($_.ConfigManagerErrorCode)$(if ($DeviceErrors[[int]$_.ConfigManagerErrorCode]) { ", $($DeviceErrors[[int]$_.ConfigManagerErrorCode])" })" }) 'Windows не смогла запустить устройство или не нашла для него драйвер.' @(
                'Поставьте драйвер с сайта производителя ПК по серийному номеру.', 'Код 43 или 10: отключите питание на минуту, переподключите устройство, проверьте на другом ПК.', 'Началось после обновления: откатите драйвер в Диспетчере устройств.')
        }
    }

    Check 'Очередь печати' {
        $dir = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Printers' -ErrorAction SilentlyContinue).DefaultSpoolDirectory
        if (-not $dir) { $dir = "$env:SystemRoot\System32\spool\PRINTERS" }
        $old = @(Get-ChildItem $dir -Filter *.SPL -Force | Where-Object { $_.LastWriteTime -lt $now.AddMinutes(-60) })
        if ($old) { Found 'spool' 'warn' 'В очереди печати застряли задания' @("$($old.Count) шт., самое старое от $(When ($old | Sort-Object LastWriteTime)[0].LastWriteTime), всего $(Format-Size ($old | Measure-Object Length -Sum).Sum)") 'Зависшее задание не пускает остальные: принтер исправен, но не печатает.' @("Очистите очередь: ``Stop-Service Spooler; Remove-Item '$dir\*' -Force; Start-Service Spooler``. Все задания в очереди пропадут.", 'Застревает снова: переустановите драйвер принтера и проверьте его порт.') 'https://winitpro.ru/index.php/2016/04/12/prinuditelnaya-ochistka-ocheredi-pechati-v-windows/' }
    }

    Check 'Профили пользователей' {
        $bak = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' | Where-Object PSChildName -like '*.bak')
        $tmp = @(Get-Events 'Application' "*[System[Provider[@Name='Microsoft-Windows-User Profiles Service'] and EventID=1511 and $since]]")
        if ($bak -or $tmp) {
            Found 'profile' 'warn' 'Пользователь входит с временным профилем' @($bak | ForEach-Object { "$($_.GetValue('ProfileImagePath')), ветка $($_.PSChildName)" }; $(if ($tmp) { "Вход с временным профилем: $(Times $tmp.Count), последний $(When $tmp[0].TimeCreated)" })) 'Windows не смогла загрузить профиль. Рабочий стол пустой, и всё сохранённое в этом сеансе пропадёт.' @(
                'Попросите ничего не сохранять на рабочий стол и выйти из системы.'
                'Войдите администратором, откройте `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList` и сделайте экспорт ветки.'
                'Две ветки с одним SID: ту, что без .bak, переименуйте в .old, у другой уберите .bak. Значения State и RefCount поставьте 0, проверьте ProfileImagePath.'
                'Перезагрузите. Не помогло: проверьте NTUSER.DAT, диск и антивирус.') 'https://winitpro.ru/index.php/2026/08/25/ne-udaetsya-vojti-v-uchetnuyu-zapis-windows-vremenniy-profil/'
        }
    }

    # ── Резервное копирование ──
    if (-not $isPC) {
        Check 'Компоненты теневого копирования (VSS)' {
            $own = @{ 'System Writer' = 'CryptSvc'; 'SqlServerWriter' = 'SQLWriter'; 'WMI Writer' = 'Winmgmt'; 'IIS Config Writer' = 'AppHostSvc'; 'IIS Metabase Writer' = 'IISADMIN'; 'Microsoft Exchange Writer' = 'MSExchangeIS'; 'Microsoft Hyper-V VSS Writer' = 'vmms'; 'Shadow Copy Optimization Writer' = 'VSS'; 'TermServLicensing' = 'TermServLicensing' }
            $name = ''; $bad = @()
            foreach ($l in vssadmin list writers) { if ($l -match "'(.+)'") { $name = $Matches[1] } elseif ($l -match '\[(\d+)\]' -and [int]$Matches[1] -ge 6) { $bad += $name } }
            if ($LASTEXITCODE) { throw "vssadmin вернул код $LASTEXITCODE" }
            if ($bad) { Found 'vss-writer' 'crit' 'Резервное копирование может не сработать: сбой VSS' @("В состоянии ошибки: $($bad -join ', ')") 'Программа копирования просит Windows заморозить данные, а этот компонент не отвечает.' @($bad | ForEach-Object { if ($own[$_]) { "${_}: ``Restart-Service $($own[$_])``." } else { "${_}: перезапустите службу этой программы." } }; 'Проверьте: `vssadmin list writers`, все должны быть в состоянии [1]. Не помогло: перезагрузите сервер.', 'Повторяется: смотрите нагрузку на диск во время копирования и события VSS в журнале «Приложение».') 'https://www.veeam.com/kb2041' }
        }
        Check 'Система архивации Windows' {
            $e = @(Get-Events 'Microsoft-Windows-Backup' '*[System[EventID=4 or EventID=14 or Level=2]]' 50); if (-not $e) { return }
            $last = $e | Where-Object Id -in 4, 14 | Select-Object -First 1
            if ($e[0].Level -eq 2 -or ($now - $e[0].TimeCreated).Days -gt 7) { Found 'backup' 'crit' 'Резервная копия сервера не создаётся' @("Последняя удачная: $(if ($last) { When $last.TimeCreated } else { 'не найдена' })", $(if ($e[0].Level -eq 2) { "$(When $e[0].TimeCreated), событие $($e[0].Id): $((("$($e[0].FormatDescription())" -split "`n")[0]).Trim())" })) 'При отказе диска или атаке шифровальщика восстанавливать будет не из чего.' @('Проверьте место и доступность диска или папки для копий.', 'Проверьте состояние: `wbadmin get versions` и `vssadmin list writers`.', 'Запустите копию вручную и проверьте восстановление одного файла.') }
        }
        if (Get-Command Get-VMSnapshot -ErrorAction SilentlyContinue) {
            Check 'Старые снимки виртуальных машин' {
                $s = @(Get-VM | Get-VMSnapshot | Where-Object { $_.CreationTime -lt $now.AddDays(-7) } | Sort-Object CreationTime)
                if ($s) { Found 'snapshot' 'warn' 'Старые снимки виртуальных машин' @($s | Select-Object -First 8 | ForEach-Object { "$($_.VMName): «$($_.Name)» от $('{0:dd.MM.yyyy}' -f $_.CreationTime)" }) 'Снимок растёт с каждой записью: ВМ тормозит, а место на хосте кончается.' @('Удалите ненужные в спокойное время: `Remove-VMSnapshot -VMName ИМЯ -Name СНИМОК`. Слияние нагрузит диск.', 'Не храните снимки вместо резервных копий.') }
            }
        }
    }

    # ── Журналы событий: правила из базы знаний ──
    Check "Журналы событий за $Days дн.: $($Rules.Count) известных признаков" {
        $covered = @{}
        foreach ($g in $Rules | Group-Object { $_.log }) {
            $map = @{}; $sel = ''; $hits = @{}
            for ($i = 0; $i -lt $g.Count; $i++) {
                $r = @($g.Group)[$i]
                foreach ($src in $r.ev.Keys) {
                    $ids = (@($r.ev[$src]) | ForEach-Object { $k = "$src|$_"; if (-not $map[$k]) { $map[$k] = @() }; $map[$k] += $i; "EventID=$_" }) -join ' or '
                    $sel += "<Select Path=`"$($g.Name)`">*[System[$(if ($src -ne '*') { "Provider[@Name='$src'] and " })($ids) and $($since.Replace('<', '&lt;'))]]</Select>"
                }
            }
            foreach ($e in Get-Events $null "<QueryList><Query Id=`"0`" Path=`"$($g.Name)`">$sel</Query></QueryList>") {
                foreach ($i in @($map["$($e.ProviderName)|$($e.Id)"]) + @($map["*|$($e.Id)"]) | Where-Object { $null -ne $_ }) {
                    $r = @($g.Group)[$i]
                    if ($r.m -and $e.ProviderName -notmatch $r.m -and -not $map["$($e.ProviderName)|$($e.Id)"]) { continue }
                    $covered["$($e.ProviderName)|$($e.Id)"] = $true
                    $who = if ($r.who) { try { $r.who -f @($e.Properties | ForEach-Object { "$($_.Value)".Trim() }) } catch { '' } } elseif ($r.id) { "событие $($e.Id)" } else { '' }
                    if (-not $hits[$i]) { $hits[$i] = @{} }
                    if (-not $hits[$i][$who]) { $hits[$i][$who] = @{ n = 0; e = $e } }
                    $hits[$i][$who].n++
                }
            }
            foreach ($i in $hits.Keys | Sort-Object) {
                $r = @($g.Group)[$i]; $min = if ($r.min) { $r.min } else { 1 }; $lvl = $r.lvl; $soft = $true
                $seen = @(foreach ($w in $hits[$i].Keys | Where-Object { $hits[$i][$_].n -ge $min } | Sort-Object { -$hits[$i][$_].n } | Select-Object -First 5) {
                    $h = $hits[$i][$w]; $label = $w
                    if ($w -match 'Harddisk(\d+)') { $n = [int]$Matches[1]; if (-not $diskName[$n]) { $label = "диск $n (сейчас не подключён)" } else { $label = $diskName[$n] }; if ($diskName[$n] -and -not $removable[$n]) { $soft = $false } } else { $soft = $false }
                    if (-not $label -or $r.id) { $label = (@($label, ("$($h.e.FormatDescription())" -replace '\s+', ' ').Trim()) | Where-Object { $_ }) -join ': '; if ($label.Length -gt 260) { $label = $label.Substring(0, 260) + '…' } }
                    "${label}: $(Times $h.n), последний $(When $h.e.TimeCreated)$(if (-not $r.id) { " ($($h.e.ProviderName), событие $($h.e.Id))" })"
                })
                if (-not $seen) { continue }
                if ($soft) { Found 'disk-usb' 'info' 'Ошибки на съёмном диске' $seen 'Диск внешний или уже отключён. Чаще всего флешку вынули без извлечения, но она может и отказывать.' @('Проверьте флешку или внешний диск на другом ПК, важные данные скопируйте.', 'Это был внутренний диск: он пропадает из системы, проверьте кабель и питание.'); continue }
                Found $r.k $lvl $r.t $seen $r.w $r.f $r.u
            }
        }

        # Остальные частые ошибки: базе они неизвестны, но специалист должен их видеть.
        $script:other = @(foreach ($log in 'System', 'Application') { Get-Events $log "*[System[(Level=1 or Level=2) and $since]]" 5000 | Where-Object { -not $covered["$($_.ProviderName)|$($_.Id)"] -and "$($_.ProviderName)|$($_.Id)" -notmatch $NoiseEvents -and "$($_.ProviderName)" -notmatch '^(Microsoft-Windows-Kernel-Power|EventLog|Service Control Manager|Microsoft-Windows-WindowsUpdateClient)$' } } ) |
            Group-Object { "$($_.ProviderName)|$($_.Id)" } | Where-Object Count -ge 5 | Sort-Object Count -Descending | Select-Object -First 6 | ForEach-Object {
                $m = ("$($_.Group[0].FormatDescription())" -replace '\s+', ' ').Trim(); if ($m.Length -gt 200) { $m = $m.Substring(0, 200) + '…' }
                [pscustomobject]@{ Source = $_.Group[0].ProviderName; Id = $_.Group[0].Id; Count = $_.Count; Last = When $_.Group[0].TimeCreated; Text = $m } }
    }

    # ── Итог ──
    $order = @{}; $i = 0; foreach ($f in $found) { $order[$f] = $i++ }
    $list = @($found | Sort-Object { $LevelRank[$_.Level] }, { $order[$_] })
    foreach ($f in $list) {
        $root = foreach ($k in $CausedBy[$f.Key]) { $list | Where-Object { $_.Key -eq $k -and $_.Level -ne 'info' } | Select-Object -First 1 }
        if ($root) { $f.After = @($root)[0].Title }
    }
    $ip = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE' | ForEach-Object { $_.IPAddress } | Where-Object { $_ -like '*.*' })
    $bios = Get-CimInstance Win32_BIOS
    [pscustomobject]@{
        Host = $env:COMPUTERNAME
        OS = "$($os.Caption -replace '^(Microsoft|Майкрософт)\s+') $($cv.DisplayVersion) (сборка $($os.BuildNumber).$($cv.UBR))"
        When = '{0:dd.MM.yyyy HH:mm}' -f $now
        Took = [math]::Round(((Get-Date) - $now).TotalSeconds)
        Facts = @(
            @('Модель', "$($cs.Manufacturer) $($cs.Model)"), @('Серийный номер', $bios.SerialNumber), @('BIOS', "$($bios.SMBIOSBIOSVersion) от $('{0:dd.MM.yyyy}' -f $bios.ReleaseDate)")
            @('Процессор', "$(@(Get-CimInstance Win32_Processor)[0].Name.Trim()), логических ядер: $([Environment]::ProcessorCount)"), @('Память', (Format-Size ($os.TotalVisibleMemorySize * 1KB)))
            @('Диски', ($diskName.Keys | Sort-Object | ForEach-Object { $diskName[$_] }) -join '; '), @('Адреса', $ip -join ', '), @('Домен', $(if ($domain) { $domain } else { "рабочая группа $($cs.Workgroup)" }))
            @('Пользователь', "$($cs.UserName)"), @('Работает без перезагрузки', "$([math]::Floor($up.TotalDays)) дн. $($up.Hours) ч")
        ) | Where-Object { "$($_[1])".Trim() } | ForEach-Object { [pscustomobject]@{ Name = $_[0]; Value = "$($_[1])" } }
        Findings = $list
        Load = $(if ($load) { [pscustomobject]@{ Cpu = [math]::Round($load.Cpu); Seconds = $Seconds
            Disks = @($load.Disks | ForEach-Object { "$($_.Name): ответ $([math]::Round($_.Ms, 1)) мс, занят на $([math]::Round($_.Busy))%" })
            Apps = @(@($load.Apps | Sort-Object Cpu -Descending | Select-Object -First 5) + @($load.Apps | Sort-Object Ram -Descending | Select-Object -First 5) | Sort-Object Name -Unique | Sort-Object Cpu, Ram -Descending | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Count = $_.Count; Cpu = $_.Cpu; Ram = Format-Size $_.Ram; Io = "$(Format-Size $_.Io)/с" } }) } })
        Other = @($other); Ok = @($ok); Skipped = @($skipped)
    }
}

# ══════════════════════════════ ОТЧЁТ ══════════════════════════════

function Get-Counts($Findings) {
    $n = @{ crit = 0; warn = 0; info = 0 }; foreach ($f in $Findings) { $n[$f.Level]++ }; $n
}

function ConvertTo-Ticket($r) {
    # Текст для заявки: без разметки, вставляется в любую систему.
    $t = @("Диагностика $($r.Host), $($r.When)", $r.OS, (@($r.Facts | Where-Object Name -in 'Модель', 'Серийный номер' | ForEach-Object { "$($_.Name): $($_.Value)" }) -join '. '))
    $i = 0
    foreach ($f in $r.Findings) {
        $i++; $t += '', "$i. $($LevelName[$f.Level]). $($f.Title)"; $t += $f.Seen | ForEach-Object { "   $_" }
        if ($f.After) { $t += "   Вероятно, следствие проблемы «$($f.After)»." }
        $t += '   Что делать:'; $t += $f.Fix | ForEach-Object { "   - $($_ -replace '`')" }
    }
    if (-not $r.Findings) { $t += '', 'Сбоев не найдено.' }
    if ($r.Skipped) { $t += '', 'Не проверено:'; $t += $r.Skipped | ForEach-Object { "   - $_" } }
    $t -join "`r`n"
}

function ConvertTo-Report($Results) {
    $h = { param($s) [Net.WebUtility]::HtmlEncode("$s") }
    $md = { param($s) [Net.WebUtility]::HtmlEncode("$s") -replace '`([^`]+)`', '<code>$1</code>' }
    $sum = { param($n) if (-not ($n.crit + $n.warn + $n.info)) { '<span class="good">Сбоев не найдено</span>' } else { (@('crit', 'warn', 'info') | Where-Object { $n[$_] } | ForEach-Object { "<span class=`"tag $_`">$($LevelName[$_]): $($n[$_])</span>" }) -join ' ' } }
    $many = $Results.Count -gt 1
    $sorted = @($Results | Sort-Object { -(Get-Counts $_.Findings).crit }, { -(Get-Counts $_.Findings).warn }, Host)
    $b = New-Object Text.StringBuilder
    $w = { param($s) [void]$b.AppendLine($s) }

    & $w "<!DOCTYPE html><html lang=`"ru`"><head><meta charset=`"utf-8`"><meta name=`"viewport`" content=`"width=device-width, initial-scale=1`"><title>$(& $h $(if ($many) { "Диагностика: $($Results.Count) машин" } else { "$($Results[0].Host): диагностика" }))</title><style>"
    & $w @'
body{margin:0 auto;max-width:900px;padding:28px 20px 60px;font:15px/1.5 "Segoe UI",system-ui,Roboto,Arial,sans-serif;color:#1d2125;background:#fff}
h1{font-size:28px;line-height:1.2;margin:0 0 4px;font-weight:600}h2{font-size:19px;margin:36px 0 8px;font-weight:600}
h3{font-size:18px;line-height:1.35;margin:0 0 6px;font-weight:600}p{margin:6px 0}a{color:#0b5cad}
.sub{color:#56606b}.good{color:#1c6b36;font-weight:600}
.tag{display:inline-block;padding:1px 9px;border-radius:3px;color:#fff;font-size:13px;font-weight:600;white-space:nowrap}
.crit{background:#b3261e}.warn{background:#8a5300}.info{background:#56606b}
.f{display:flex;padding:20px 0;border-top:1px solid #d9dee3}.f:first-of-type{margin-top:16px}
.f>div:first-child{flex:0 0 112px}.f>div:last-child{flex:1;min-width:0}
.seen{margin:0 0 8px;padding:0;list-style:none}.seen li{overflow-wrap:anywhere;word-wrap:break-word}
ol{margin:4px 0;padding-left:22px}ol li{margin:4px 0;overflow-wrap:anywhere;word-wrap:break-word}
code{font:13px/1.5 Consolas,"Cascadia Mono",monospace;background:#eef1f4;padding:1px 5px;border-radius:3px;-webkit-user-select:all;user-select:all}
.after{color:#8a5300}.src{font-size:13px}
table{border-collapse:collapse;width:100%;margin:8px 0}th,td{text-align:left;padding:7px 12px 7px 0;border-bottom:1px solid #e3e7eb;vertical-align:top}
th{font-weight:600;color:#56606b;font-size:13px}td.n,th.n{text-align:right;white-space:nowrap;font-variant-numeric:tabular-nums}.wide{overflow-x:auto}
details{border-top:1px solid #d9dee3;padding:10px 0}summary{cursor:pointer;font-weight:600}details .f:first-of-type{border-top:0}
textarea{width:100%;height:190px;box-sizing:border-box;font:13px/1.45 Consolas,monospace;padding:10px;border:1px solid #c4cbd2;border-radius:4px}
button{font:inherit;padding:7px 16px;border:0;border-radius:4px;background:#0b5cad;color:#fff;cursor:pointer}button:hover{background:#084a8c}
@media(max-width:620px){.f{display:block}.f>div:first-child{margin-bottom:8px}}
@media print{button,textarea{display:none}body{max-width:none}}
</style></head><body>
'@
    if ($many) {
        & $w "<h1>Проверено машин: $($Results.Count)</h1><p class=`"sub`">$(& $h $Results[0].When)</p>"
        $same = @($Results | ForEach-Object { $r = $_; $r.Findings | Where-Object { $_.Level -ne 'info' -and $_.Key -ne 'offline' } | Sort-Object Key -Unique | ForEach-Object { [pscustomobject]@{ Key = $_.Key; Title = $_.Title; Level = $_.Level; Host = $r.Host } } } | Group-Object Key | Where-Object { $_.Count -ge 2 } | Sort-Object Count -Descending)
        if ($same) {
            & $w '<h2>Повторяется на нескольких машинах</h2><p class="sub">Ищите общую причину: обновление, политика, DNS, коммутатор, хранилище.</p><div class="wide"><table>'
            foreach ($s in $same) { & $w "<tr><td>$(& $h $s.Group[0].Title)</td><td class=`"n`">$($s.Count)</td><td>$(& $h ($s.Group.Host -join ', '))</td></tr>" }
            & $w '</table></div>'
        }
        & $w '<h2>Все машины</h2><div class="wide"><table><tr><th>Машина</th><th>Итог</th><th>С чего начать</th></tr>'
        $i = 0; foreach ($r in $sorted) { $i++; & $w "<tr><td><a href=`"#m$i`" onclick=`"var d=document.getElementById('m$i');d.open=true`">$(& $h $r.Host)</a></td><td>$(& $sum (Get-Counts $r.Findings))</td><td>$(& $h $(if ($r.Findings) { @($r.Findings)[0].Title }))</td></tr>" }
        & $w '</table></div><h2>Подробно</h2>'
    }
    $i = 0
    foreach ($r in $sorted) {
        $i++; $n = Get-Counts $r.Findings
        if ($many) { & $w "<details id=`"m$i`"><summary>$(& $h $r.Host)</summary><p class=`"sub`">$(& $h $r.OS)</p>" }
        else { & $w "<h1>$(& $h $r.Host)</h1><p class=`"sub`">$(& $h $r.OS)<br>Проверено $(& $h $r.When) за $($r.Took) с. Отчёт ничего не меняет, все действия выполняет специалист.</p><p>$(& $sum $n)</p>" }
        foreach ($f in $r.Findings) {
            & $w "<div class=`"f`"><div><span class=`"tag $($f.Level)`">$($LevelName[$f.Level])</span></div><div><h3>$(& $h $f.Title)</h3><ul class=`"seen`">$(($f.Seen | ForEach-Object { "<li>$(& $h $_)</li>" }) -join '')</ul>"
            if ($f.After) { & $w "<p class=`"after`">Вероятно, это следствие: сначала исправьте «$(& $h $f.After)».</p>" }
            & $w "<p>$(& $md $f.Why)</p><ol>$(($f.Fix | ForEach-Object { "<li>$(& $md $_)</li>" }) -join '')</ol>$(if ($f.Url) { "<p class=`"src`"><a href=`"$(& $h $f.Url)`">Источник</a></p>" })</div></div>"
        }
        if ($r.Skipped) { & $w "<h2>Не проверено</h2><ul>$(($r.Skipped | ForEach-Object { "<li>$(& $h $_)</li>" }) -join '')</ul>" }
        if ($r.Findings) { & $w "<h2>Текст для заявки</h2><textarea readonly id=`"t$i`">$(& $h (ConvertTo-Ticket $r))</textarea><p><button onclick=`"var t=document.getElementById('t$i');t.select();document.execCommand('copy');this.textContent='Скопировано'`">Скопировать</button></p>" }
        if (-not $many) { & $w '<h2>Подробности</h2>' }
        if ($r.Other) {
            & $w '<details><summary>Другие частые ошибки в журналах</summary><p class="sub">Базе они не знакомы. Посмотрите сами или найдите в сети.</p><div class="wide"><table><tr><th>Источник</th><th class="n">Раз</th><th>Последний</th><th>Текст</th></tr>'
            foreach ($o in $r.Other) { & $w "<tr><td><a href=`"https://www.google.com/search?q=$([uri]::EscapeDataString("`"$($o.Source)`" event id $($o.Id)"))`">$(& $h $o.Source) $($o.Id)</a></td><td class=`"n`">$($o.Count)</td><td>$(& $h $o.Last)</td><td>$(& $h $o.Text)</td></tr>" }
            & $w '</table></div></details>'
        }
        if ($r.Load) {
            & $w "<details><summary>Нагрузка: процессор $($r.Load.Cpu)% за $($r.Load.Seconds) с</summary>"
            foreach ($d in $r.Load.Disks) { & $w "<p>Диск $(& $h $d)</p>" }
            & $w '<div class="wide"><table><tr><th>Программа</th><th class="n">Процессор, %</th><th class="n">Память</th><th class="n">Ввод-вывод</th></tr>'
            foreach ($a in $r.Load.Apps) { & $w "<tr><td>$(& $h $a.Name)$(if ($a.Count -gt 1) { " ×$($a.Count)" })</td><td class=`"n`">$($a.Cpu)</td><td class=`"n`">$(& $h $a.Ram)</td><td class=`"n`">$(& $h $a.Io)</td></tr>" }
            & $w '</table></div></details>'
        }
        if ($r.Facts) { & $w "<details><summary>О компьютере</summary><div class=`"wide`"><table>$(($r.Facts | ForEach-Object { "<tr><td>$(& $h $_.Name)</td><td>$(& $h $_.Value)</td></tr>" }) -join '')</table></div></details>" }
        if ($r.Ok) { & $w "<details><summary>В порядке: $($r.Ok.Count)</summary><ul>$(($r.Ok | ForEach-Object { "<li>$(& $h $_)</li>" }) -join '')</ul></details>" }
        if ($many) { & $w '</details>' }
    }
    if ((Get-Date) -gt $TablesChecked.AddMonths(6)) { & $w "<p class=`"sub`">Сроки поддержки и коды ошибок сверялись $('{0:dd.MM.yyyy}' -f $TablesChecked). Обновите diag.ps1.</p>" }
    & $w '</body></html>'
    $b.ToString()
}

# ══════════════════════════════ НЕСКОЛЬКО МАШИН ══════════════════════════════

function New-Offline([string]$Name, [string]$Why, $Fix, [string]$Detail) {
    [pscustomobject]@{ Host = $Name; OS = 'Нет связи'; When = '{0:dd.MM.yyyy HH:mm}' -f (Get-Date); Took = 0; Facts = @(); Load = $null; Other = @(); Ok = @(); Skipped = @()
        Findings = @([pscustomobject]@{ Key = 'offline'; Level = 'crit'; Title = 'Не удалось подключиться'; Seen = @($Why, $Detail | Where-Object { $_ }); Why = 'Проверка на этой машине не запускалась.'; Fix = @($Fix); Url = ''; After = '' }) }
}

function Get-OfflineReason([string]$Name, [string]$Message) {
    try { $null = [Net.Dns]::GetHostAddresses($Name) } catch { return New-Offline $Name 'Имя не находится в DNS' @('Проверьте имя и запись в DNS: `nslookup ' + $Name + '`.') }
    if (Test-Port $Name 5985) { return New-Offline $Name 'Машина на связи, но не пускает' @('Нужны права администратора на той машине. Другая учётная запись: `-Credential (Get-Credential)`.', 'Машина не в домене: добавьте её в доверенные, `Set-Item WSMan:\localhost\Client\TrustedHosts -Value ' + $Name + ' -Concatenate`.') $Message }
    $alive = $false; try { $alive = "$((New-Object Net.NetworkInformation.Ping).Send($Name, 1500).Status)" -eq 'Success' } catch { }
    if ($alive) { return New-Offline $Name 'Отвечает на ping, но удалённое управление закрыто (порт 5985)' @('Включите WinRM на той машине: `Enable-PSRemoting -Force`, в домене — групповой политикой.', 'Или запустите `diag.cmd` прямо на ней.') }
    New-Offline $Name 'Не отвечает ни на ping, ни на порт 5985' @('Проверьте, включена ли машина, питание и сеть.', 'Сервер: зайдите через iDRAC, iLO или консоль гипервизора.')
}

function Invoke-Fleet {
    $jobs = @()
    if ($Linux) {
        $sh = Join-Path $PSScriptRoot 'diag.sh'
        if (-not (Test-Path $sh)) { throw "Рядом с diag.ps1 нужен diag.sh" }
        $jobs = @(foreach ($s in $Linux) {
            $o = [IO.Path]::GetTempFileName(); $e = [IO.Path]::GetTempFileName()
            $p = Start-Process ssh -ArgumentList '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', $s, '"if [ $(id -u) != 0 ] && sudo -n true 2>/dev/null; then sudo -n bash -s -- --json; else bash -s -- --json; fi"' -RedirectStandardInput $sh -RedirectStandardOutput $o -RedirectStandardError $e -NoNewWindow -PassThru
            [pscustomobject]@{ Name = $s; Proc = $p; Out = $o; Err = $e }
        })
    }
    if ($ComputerName) {
        $code = [scriptblock]::Create("param(`$d, `$s) & {`n$(Get-Content -LiteralPath $PSCommandPath -Raw -Encoding UTF8)`n} -Json -Days `$d -Seconds `$s")
        $a = @{ ComputerName = $ComputerName; ScriptBlock = $code; ArgumentList = $Days, $Seconds; ErrorAction = 'SilentlyContinue'; ErrorVariable = 'bad' }
        if ($Credential) { $a.Credential = $Credential }
        $seen = @{}
        Invoke-Command @a | ForEach-Object { $seen[$_.PSComputerName] = $true; "$_" | ConvertFrom-Json }
        foreach ($c in $ComputerName | Where-Object { -not $seen[$_] }) {
            $m = @($bad | Where-Object { "$($_.TargetObject)" -eq $c -or "$($_.OriginInfo.PSComputerName)" -eq $c })[0]
            Get-OfflineReason $c "$($m.Exception.Message)".Trim()
        }
    }
    foreach ($j in $jobs) {
        if (-not $j.Proc.WaitForExit(300000)) { $j.Proc.Kill() }
        $t = Get-Content -LiteralPath $j.Out -Raw -Encoding UTF8
        try { $r = $t | ConvertFrom-Json; if (-not $r.Host) { throw } ; $r }
        catch { New-Offline $j.Name 'Нет ответа по SSH' @("Проверьте вход по ключу: ``ssh $($j.Name)``. Пароль скрипт не спрашивает.", 'На сервере нужен bash, для полной проверки — root или sudo без пароля.') "$(Get-Content -LiteralPath $j.Err -Raw)".Trim() }
        Remove-Item $j.Out, $j.Err -ErrorAction SilentlyContinue
    }
}

# ══════════════════════════════ ЗАПУСК ══════════════════════════════

if ($MyInvocation.InvocationName -eq '.') { return }   # подключён тестом

if ($Json) {
    $result = Invoke-Diagnosis $Days $Seconds
    if ($PSCommandPath) { try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { } }
    $result | ConvertTo-Json -Depth 6 -Compress
    $results = @($result)
} else {
    if ($ComputerName -or $Linux) {
        Write-Host "Проверяю машин: $(@($ComputerName).Count + @($Linux).Count). Обычно до двух минут."
        $results = @(Invoke-Fleet)
    } else {
        Write-Host 'Проверяю этот компьютер. Обычно до минуты.'
        $results = @(Invoke-Diagnosis $Days $Seconds)
    }
    foreach ($r in $results) {
        Write-Host "`n$($r.Host)  $($r.OS)" -ForegroundColor White
        foreach ($f in $r.Findings) {
            Write-Host ('  {0,-11}' -f $LevelName[$f.Level]) -ForegroundColor @{ crit = 'Red'; warn = 'Yellow'; info = 'Gray' }[$f.Level] -NoNewline; Write-Host $f.Title
            foreach ($s in $f.Seen) { Write-Host "             $s" -ForegroundColor DarkGray }
        }
        if (-not $r.Findings) { Write-Host '  Сбоев не найдено' -ForegroundColor Green }
        foreach ($s in $r.Skipped) { Write-Host "  Не проверено: $s" -ForegroundColor DarkYellow }
    }
    if (-not $Out) {
        $name = "diag-$(if ($results.Count -eq 1) { $results[0].Host } else { 'сводка' })-$('{0:yyyy-MM-dd_HHmm}' -f (Get-Date)).html"
        $Out = Join-Path $PSScriptRoot $name
        try { [IO.File]::OpenWrite($Out).Close() } catch { $Out = Join-Path $env:TEMP $name }
    }
    [IO.File]::WriteAllText($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out), (ConvertTo-Report $results), (New-Object Text.UTF8Encoding $true))
    Write-Host "`nОтчёт: $Out"
    if ([Environment]::UserInteractive -and -not $env:CI) { try { Invoke-Item -LiteralPath $Out } catch { } }
}

if ($PSCommandPath) {
    $n = Get-Counts ($results | ForEach-Object { $_.Findings })
    exit $(if ($n.crit) { 2 } elseif ($n.warn) { 1 } else { 0 })
}
