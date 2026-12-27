<#
.SYNOPSIS
  Находит сбои на ПК и серверах Windows, называет вероятную причину и порядок ремонта.
.DESCRIPTION
  Только читает, ничего не меняет. Нужны права администратора и Windows PowerShell 5.1 или новее.
  Код выхода: 0 — в порядке, 1 — есть важное, 2 — есть срочное, 3 — проверить не удалось.
.PARAMETER ComputerName
  Проверить эти компьютеры по сети через WinRM и собрать один отчёт.
.PARAMETER Linux
  Серверы Linux в виде пользователь@сервер. Вход по ключу SSH, рядом нужен diag.sh.
.PARAMETER Credential
  Учётная запись для -ComputerName, если текущая не администратор на тех машинах.
.PARAMETER Days
  За сколько дней читать журналы событий. Можно дробное: 0.5 — за 12 часов.
.PARAMETER Seconds
  Сколько секунд измерять нагрузку.
.PARAMETER Out
  Куда сохранить отчёт. По умолчанию рядом со скриптом.
.PARAMETER Json
  Вывести результат в JSON вместо отчёта, например для мониторинга.
.PARAMETER Live
  Для программы it-csl-helper.exe: по ходу проверки выводить строки JSON, каждую отдельно. Отчёт сохраняется как обычно.
.EXAMPLE
  .\diag.ps1
.EXAMPLE
  .\diag.ps1 -ComputerName SRV1,SRV2,PC-17
.EXAMPLE
  .\diag.ps1 -ComputerName (Get-Content hosts.txt) -Linux root@web1,admin@db1
#>
#requires -Version 4.0
param(
    [string[]]$ComputerName,
    [string[]]$Linux,
    [pscredential]$Credential,
    [double]$Days = 14,
    [int]$Seconds = 10,
    [string]$Out,
    [switch]$Json,
    [switch]$Live
)

$Build = 0   # номер сборки подставляет build.ps1
$Threats = ''   # и таблицу уязвимостей, для машин без интернета. Как она устроена, написано у Get-Threats

# ═══ БАЗА ЗНАНИЙ ═══ Чтобы добавить правило, допишите запись по образцу соседних.

$TablesChecked = [datetime]'2026-12-22'   # когда сверяли сроки и коды; через полгода отчёт напомнит обновить
$MS = 'https://learn.microsoft.com/en-us/troubleshoot'
$MSStorage = "$MS/windows-server/backup-and-storage/troubleshoot-data-corruption-and-disk-errors"
$MSPerf = "$MS/windows-server/performance/troubleshoot-performance-problems-in-windows"
$MSDns = "$MS/windows-server/networking/best-practices-for-dns-client-settings"
$MSCrash = "$MS/windows-client/performance/event-id-41-restart"

# Конец поддержки Windows по данным endoflife.date, берётся первая подходящая строка. esu — до какого дня продаётся продление.
$WindowsEnd = @'
build;type;edition;end;esu;last;rev
9200;srv;.;2023-10-10;
9600;srv;.;2023-10-10;
14393;srv;.;2027-01-12;2030-01-08
17763;srv;.;2029-01-09;
20348;srv;.;2031-10-14;
26100;srv;.;2034-11-14;
17763;pc;^(IoT)?EnterpriseS;2029-01-09;
19044;pc;^IoTEnterpriseS;2032-01-13;
19044;pc;^EnterpriseS;2027-01-12;2030-01-08
19045;pc;.;2025-10-14;2028-10-10;KB5066791;6456
26100;pc;^IoTEnterpriseS;2034-10-10;
26100;pc;^EnterpriseS;2029-10-09;
26100;pc;^(Ent|Edu|IoT|ServerRdsh);2027-10-12;
26100;pc;.;2026-10-13;
26200;pc;^(Ent|Edu|IoT|ServerRdsh);2028-10-10;
26200;pc;.;2027-10-12;
26300;pc;^(Ent|Edu|IoT|ServerRdsh);2029-10-09;
26300;pc;.;2028-10-10;
28000;pc;^(Ent|Edu|ServerRdsh);2029-03-13;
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

$Impacts = @{ 'Remote Code Execution' = 'удалённый запуск кода'; 'Elevation of Privilege' = 'повышение прав'; 'Information Disclosure' = 'утечка данных'; 'Security Feature Bypass' = 'обход защиты'; 'Spoofing' = 'подмена'; 'Denial of Service' = 'отказ в обслуживании'; 'Tampering' = 'изменение данных' }

# Чужие программы, на которые уже нападали: с какой версии дыра закрыта. Несколько версий — по одной на ветку, «9.0.116-9.0.117» — дыра появилась в первой и закрыта во второй.
# Разные дыры одной программы — отдельные строки. kev — «производитель:продукт» в каталоге CISA.
# Появится там запись новее $TablesChecked — отчёт скажет о ней сам, но версию впишите сюда: её называет services.nvd.nist.gov.
$AppFixes = @'
name;match;fixed;cve;kev;url
Google Chrome;^Google Chrome$;157.0.8103.50;CVE-2026-125350;^Google:.*Chrom;https://www.google.com/chrome/
Mozilla Firefox;^Mozilla Firefox;115.16.1 128.3.1 131.0.2;CVE-2024-9680;^Mozilla:.*Firefox;https://www.mozilla.org/firefox/
Adobe Acrobat;^Adobe (Acrobat|Reader);24.001.30362 26.001.21411;CVE-2026-34621;^Adobe:.*(Acrobat|Reader);https://get.adobe.com/reader/enterprise/
WinRAR;^WinRAR;7.13;CVE-2025-8088;WinRAR;https://www.rarlab.com/download.htm
7-Zip;^7-Zip;24.09;CVE-2025-0411;7-Zip;https://www.7-zip.org/
Notepad++;^Notepad\+\+;8.8.9;CVE-2025-15556;Notepad\+\+;https://notepad-plus-plus.org/downloads/
TrueConf;^TrueConf(?!.*Server);8.5.3.884;CVE-2026-3502;^TrueConf:Client;https://trueconf.ru/downloads/windows.html
TrueConf Server;^TrueConf Server;5.3.9 5.4.9 5.5.5;CVE-2026-72530;^TrueConf:Server;https://trueconf.com/blog/news/security-fixes-updates-and-advisories
VMware Tools;^VMware Tools;12.5.4 13.0.5;CVE-2025-41244;VMware.*Tools;https://packages.vmware.com/tools/releases/latest/windows/
VMware Workstation;^VMware Workstation;17.6.3;CVE-2025-22224;VMware.*Workstation;https://support.broadcom.com/
Veeam Backup & Replication;^Veeam Backup & Replication;12.2.0.334;CVE-2024-40711;^Veeam:.*Backup;https://www.veeam.com/download-version.html
Veeam Service Provider Console;^Veeam (Service Provider|Availability) Console(?!.*Agent);9.3.0.35057;CVE-2026-58073;^Veeam:Service Provider;https://www.veeam.com/kb4893
NAKIVO Backup & Replication;^NAKIVO Backup & Replication;11.0.0.88174;CVE-2024-48248;NAKIVO;https://helpcenter.nakivo.com/Release-Notes/Content/Release-Notes.htm
ScreenConnect;^ScreenConnect Client;26.6.5.9742;CVE-2026-84869;ScreenConnect;https://www.connectwise.com/company/trust/security-bulletins/2026-09-08-screenconnect-bulletin
Trend Micro Apex One;^Trend Micro Apex One;14.0.17079;CVE-2026-34926;^Trend Micro:Apex One;https://success.trendmicro.com/en-US/solution/KA-0023430
PaperCut;^PaperCut (NG|MF);24.1.10 25.0.13 26.0.5;CVE-2026-81578;PaperCut;https://www.papercut.com/kb/Main/security-bulletin-27-aug-2026-urgent-security-advisory/
Apache HTTP Server;^Apache HTTP Server$;2.4.60;CVE-2024-38474;^Apache:HTTP Server;https://www.apachelounge.com/download/
PHP;^PHP$;8.2.35 8.3.36 8.4.27 8.5.12;CVE-2026-109618;^PHP Group:PHP;https://windows.php.net/download/
Apache Tomcat;^Apache Tomcat;9.0.99 10.1.35 11.0.3;CVE-2025-24813;^Apache:Tomcat;https://tomcat.apache.org/security.html
Apache Tomcat;^Apache Tomcat;9.0.116-9.0.117 10.1.53-10.1.54 11.0.20-11.0.21;CVE-2026-34486;^Apache:Tomcat;https://tomcat.apache.org/security.html
Serv-U;^Serv-U;15.5.4.109;CVE-2026-28318;Serv-U;https://www.solarwinds.com/trust-center/security-advisories/cve-2026-28318
Wing FTP Server;^Wing FTP Server;7.4.4;CVE-2025-47812;Wing FTP;https://www.wftpserver.com/serverhistory.htm
SmarterMail;^SmarterMail;100.0.9511;CVE-2026-24423;SmarterMail;https://www.smartertools.com/smartermail/release-notes/current
MDaemon;^MDaemon(?! Connector);24.5.1;CVE-2024-11182;^MDaemon:;https://mdaemon.com/pages/downloads-critical-updates
MongoDB;^MongoDB \d;4.4.30 5.0.32 6.0.27 7.0.28 8.0.17 8.2.3;CVE-2025-14847;^MongoDB:;https://jira.mongodb.org/browse/SERVER-115508
SQL Server;^SQL Server;12.0.5000-12.0.5223.6 12.0.5400-12.0.5659.1 12.0.6000-12.0.6108.1 12.0.6200-12.0.6293.0 13.0.4001-13.0.4259.0 13.0.4400-13.0.4604.0 13.0.5026-13.0.5101.9 13.0.5149-13.0.5366.0 14.0.1000-14.0.2027.2 14.0.3006-14.0.3192.2;CVE-2019-1068;^Microsoft:SQL Server;https://msrc.microsoft.com/update-guide/vulnerability/CVE-2019-1068
FortiClient EMS;^FortiClient (Endpoint Management Server|EMS);7.0.1-7.0.11 7.2.0-7.2.3;CVE-2023-48788;FortiClient EMS;https://www.fortiguard.com/psirt/FG-IR-24-007
FortiClient EMS;^FortiClient (Endpoint Management Server|EMS);7.4.4-7.4.7;CVE-2026-21643, CVE-2026-35616;FortiClient EMS;https://www.fortiguard.com/psirt/FG-IR-26-099
Configuration Manager;^Configuration Manager$;5.0.9106;CVE-2024-43468;^Microsoft:Configuration Manager;https://learn.microsoft.com/intune/configmgr/core/servers/manage/updates
WPS Office;^WPS Office;12.2.0.13110-12.2.0.17115;CVE-2024-7262;WPS Office;https://www.wps.com/download/
DAEMON Tools Lite;^DAEMON Tools Lite;12.5.0.2421-12.6;CVE-2026-8398;Daemon Tools;https://blog.daemon-tools.cc/post/security-incident
ASUS Live Update;^ASUS Live Update;3.6.6;CVE-2025-59374;^ASUS:Live Update;https://www.asus.com/support/faq/1018727/
'@ | ConvertFrom-Csv -Delimiter ';'

$OfficeEnd = @{ '2007' = '2017-10-10'; '2010' = '2020-10-13'; '2013' = '2023-04-11'; '2016' = '2025-10-14'; '2019' = '2025-10-14'; '2021' = '2026-10-13' }

# Правила по журналам событий.
#   key  связывает причины со следствиями и одинаковые проблемы на разных машинах
#   ev   источник = номера событий; '*' — любой источник, подходящий под match
#   who  чем различать повторы, {0} — первое поле события; min — сколько повторов считать проблемой
#   id   показать номер и текст: у одного правила разные события значат разное
#   bad  только предупреждения и ошибки: под тем же номером Windows сообщает и о том, что всё в порядке
#   here только о внутренних дисках, которые есть сейчас: диск, пропавший насовсем, обычно флешка или образ, который подключала программа копирования
#   put  какие имена вписать в команды вместо слов заглавными: слово = номер поля события или образец, по которому имя ищут в полях.
#        ДОМЕН и DNS-СЕРВЕР подставляются сами. Не нашлось имени — слово остаётся
$Rules = @(
    @{ key = 'disk'; level = 'crit'; log = 'System'; ev = @{ disk = 7, 52, 154 }; who = '{0}'
       title = 'Диск отказывает'
       why = 'Нечитаемые блоки (событие 7), аппаратная ошибка чтения или записи (154) или диск сам предсказал свой отказ (52).'
       fix = 'Сначала скопируйте данные или снимите образ. До этого не запускайте `chkdsk /r`: долгая проверка может добить диск.',
             'Посмотрите SMART утилитой производителя. Если диск в RAID, проверьте массив в iDRAC, iLO или утилите контроллера.',
             'Замените диск. Если новый диск сбоит в том же слоте, проверьте кабель, корзину и контроллер.'
       url = $MSStorage }

    @{ key = 'disk-timeout'; level = 'warn'; log = 'System'; ev = @{ disk = 153; '*' = 129 }; match = '^(?!Microsoft-)'; who = '{0}'; min = 3
       title = 'Диск или хранилище не отвечает вовремя'
       why = 'Windows сбрасывает порт (129) и повторяет запросы (153). Так ведут себя перегруженное хранилище, плохой кабель или слот, старая прошивка SSD или контроллера и умирающий диск.'
       fix = 'Обновите прошивку диска и контроллера и драйвер хранилища с сайта производителя.',
             'Замените кабель или переставьте диск в другой слот. Ошибки ушли за диском: меняйте диск. Остались на месте: слот или контроллер.',
             'ПК: в плане электропитания отключите «PCI Express → Управление питанием состояния связи».',
             'iSCSI и SAN: проверьте пути `mpclaim -s -d`, потери в сети хранения и загрузку массива.',
             'Не увеличивайте TimeOutValue в реестре без указания производителя хранилища.'
       url = $MSStorage }

    @{ key = 'disk-timeout'; level = 'warn'; log = 'System'; ev = @{ disk = 157 }; who = '{0}'; here = $true
       title = 'Диск отключался на ходу'
       why = 'Диск пропал из системы без команды и потом вернулся. Обычно это плохой контакт, кабель, питание, корзина или прошивка диска.'
       fix = 'Сделайте копию данных: в следующий раз диск может не вернуться.',
             'Проверьте кабели данных и питания, переставьте диск в другой слот или порт.',
             'Обновите прошивку диска и драйвер контроллера.',
             'Время совпадает с резервным копированием, а ошибок диска нет: так программа копирования отпускает диск с копиями, это не поломка.'
       url = $MSStorage }

    @{ key = 'disk-timeout'; level = 'warn'; log = 'System'; ev = @{ disk = 11, 51 }; who = '{0}'; min = 3
       title = 'Ошибки контроллера диска'
       why = 'Контроллер или путь к диску сбоит (11) либо ошибка случилась при работе с файлом подкачки (51).'
       fix = 'Проверьте кабель и питание диска, переставьте диск в другой слот или порт.',
             'Обновите драйвер и прошивку контроллера.',
             'Посмотрите SMART диска и сделайте копию данных до дальнейших проверок.'
       url = $MSStorage }

    @{ key = 'raid'; level = 'crit'; log = 'System'; ev = @{ 'Server Administrator' = 2048, 2056, 2057, 2082, 2083, 2094, 2310; Cissesrv = 24596, 24597, 24602, 24603, 24604, 24605, 24606 }; id = $true
       title = 'RAID-контроллер сообщал о сбое диска'
       why = 'Событие записала программа производителя сервера: Dell OpenManage или HPE Smart Array. Сама Windows дисков за контроллером не видит.'
       fix = 'Проверьте, что копия данных свежая.',
             'Посмотрите, что с массивом сейчас, в iDRAC, iLO или утилите контроллера: диск могли уже заменить.',
             'Замените диск из слота, указанного в событии, не выключая сервер. До конца перестройки не перезагружайте.'
       url = 'https://www.dell.com/support/manuals/en-us/dell-srvr-pro-mgmt-pck-3.0.1-for-ms-center-virt-machine-mangr/propak_v3.0.1_ug-v1/alerts-and-recovery-actions?guid=guid-186b0299-ea90-49f2-bb6b-3e405b2303ff&lang=en-us' }

    @{ key = 'ntfs'; level = 'crit'; log = 'System'; ev = @{ Ntfs = 55; 'Microsoft-Windows-Ntfs' = 55 }; who = 'том {0}'; put = @{ 'ТОМ' = '^[A-Z]:(?=\\?$)' }
       title = 'Файловая система повреждена'
       why = 'NTFS нашла нарушение структуры. Обычно причина в сбое диска, внезапном отключении питания или плохой памяти.'
       fix = 'Сначала проверьте сам диск и сделайте копию данных.',
             'Проверка без остановки: `chkdsk ТОМ /scan`.',
             'Нужен ремонт: выделите окно и выполните `chkdsk ТОМ /spotfix`, не помогло — `chkdsk ТОМ /f`. Том в это время недоступен.',
             'Повторяется на исправном диске: проверьте память командой `mdsched`.'
       url = $MSStorage }

    @{ key = 'ntfs'; level = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-Ntfs' = 98 }; bad = $true; id = $true; who = 'том {0}'; put = @{ 'ТОМ' = '^[A-Z]:(?=\\?$)' }
       title = 'Том ждёт проверки'
       why = 'Windows нашла в файловой системе повреждения, которые на ходу не исправить: том надо отключить и проверить.'
       fix = 'Сначала проверьте сам диск и сделайте копию данных.',
             'Быстрый ремонт, секунды: `chkdsk ТОМ /spotfix`. Windows просит полную проверку (Full Chkdsk): выделите время и выполните `chkdsk ТОМ /f`. Системный том проверится при перезагрузке.',
             'После проверки том снова просит её: ищите причину в диске, кабеле или памяти.'
       url = $MSStorage }

    @{ key = 'hw-fatal'; level = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-WHEA-Logger' = 1, 18 }
       title = 'Неисправимая ошибка железа'
       why = 'Процессор, память или шина сообщили об ошибке, которую нельзя исправить. Такие ошибки заканчиваются синим экраном или перезагрузкой.'
       fix = 'Сервер: откройте журнал iDRAC, iLO или IPMI. Там указан узел: планка памяти, процессор или слот.',
             'ПК: снимите разгон и профиль XMP, обновите BIOS, проверьте температуру.',
             'Проверьте память: `mdsched` или MemTest86 на ночь.',
             'Повторяется: меняйте узлы по одному, начните с памяти и блока питания.' }

    @{ key = 'hw-corrected'; level = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-WHEA-Logger' = 47 }
       title = 'Планка памяти сбоит'
       why = 'Ошибки памяти пока исправляются (ECC), но это ранний признак отказа планки.'
       fix = 'По журналу iDRAC, iLO или IPMI найдите планку (DIMM) и замените её.',
             'Ошибка осталась в том же слоте с новой планкой: проверьте слот и процессор.' }

    @{ key = 'hw-corrected'; level = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-WHEA-Logger' = 17, 19 }; min = 10; id = $true
       title = 'Железо постоянно исправляет ошибки'
       why = 'Событие 17: шина PCIe (карта, райзер, слот, драйвер). Событие 19: процессор (перегрев, питание, разгон).'
       fix = 'Обновите BIOS и драйвер устройства, указанного в событии.',
             'PCIe: переставьте карту, проверьте райзер. На ноутбуках помогает отключить энергосбережение PCIe (ASPM).',
             'Процессор: снимите разгон, проверьте охлаждение и блок питания.' }

    @{ key = 'ram-bad'; level = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-MemoryDiagnostics-Results' = 1102, 1202 }
       title = 'Тест памяти нашёл ошибки'
       why = 'Память неисправна. Отсюда случайные синие экраны, падения программ и порча файлов.'
       fix = 'Проверьте планки по одной и найдите сбойную.',
             'Замените планку. До замены не чините файлы и базы: ошибки появятся снова.' }

    @{ key = 'cpu-throttle'; level = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-Kernel-Processor-Power' = 37 }; min = 10
       title = 'Процессор принудительно замедлен'
       why = 'Частоту ограничивает прошивка: перегрев, слабый или неродной блок питания, экономичный профиль BIOS.'
       fix = 'Ноутбук: подключите родной блок питания нужной мощности напрямую, без док-станции.',
             'Очистите от пыли, проверьте вентиляторы и температуру.',
             'Обновите BIOS. На сервере включите профиль Performance и проверьте оба блока питания.' }

    @{ key = 'gpu'; level = 'warn'; log = 'System'; ev = @{ Display = 4101 }; min = 3; who = 'драйвер {0}'
       title = 'Драйвер видеокарты зависает'
       why = 'Экран гаснет на пару секунд, программы закрываются. Причина в драйвере, перегреве или самой видеокарте.'
       fix = 'Поставьте драйвер с сайта производителя ПК.',
             'Началось после обновления: Диспетчер устройств → Видеоадаптеры → Драйвер → «Откатить».',
             'Снимите разгон, проверьте температуру и питание видеокарты.'
       url = 'https://pcworkman.dev/guides/windows-errors/' }

    @{ key = 'registry'; level = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-Kernel-General' = 5 }; who = '{2}'
       title = 'Реестр был повреждён и восстановлен'
       why = 'Файл реестра записался не полностью: пропало питание во время записи либо сбоит диск или память.'
       fix = 'Проверьте диск и питание (ИБП, блок питания).', 'Проверьте системные файлы: `sfc /scannow`.' }

    @{ key = 'commit'; level = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-Resource-Exhaustion-Detector' = 2004 }; who = 'больше всех занял {20}'
       title = 'Системе не хватало памяти'
       why = 'ОЗУ и файл подкачки закончились. В такие минуты программы падают, а службы не запускаются.'
       fix = 'Начните с названной программы. Перезапустите её и проверьте, растёт ли память снова: это утечка.',
             'Верните файл подкачки «по выбору системы»: `SystemPropertiesPerformance` → Дополнительно → Виртуальная память.',
             'SQL Server: ограничьте max server memory, оставив системе не меньше 4 ГБ.',
             'Нагрузка обычная, а памяти всё равно мало: добавьте ОЗУ.'
       url = $MSPerf }

    @{ key = 'ip-conflict'; level = 'crit'; log = 'System'; ev = @{ Tcpip = 4198, 4199 }; who = '{1}, второе устройство {2}'
       title = 'Конфликт IP-адресов'
       why = 'Такой же адрес есть у другого устройства, поэтому связь то есть, то нет.'
       fix = 'Найдите второе устройство по MAC-адресу: таблица MAC коммутатора или аренды DHCP.',
             'Адрес, заданный вручную, исключите из области DHCP или оформите резервированием.' }

    @{ key = 'ports'; level = 'warn'; log = 'System'; ev = @{ Tcpip = 4227, 4231 }; id = $true
       title = 'Заканчиваются сетевые порты'
       why = 'Какая-то программа открывает соединения быстрее, чем закрывает. Новые подключения срываются, хотя сеть исправна.'
       fix = 'Найдите её: `Get-NetTCPConnection | Group-Object OwningProcess | Sort-Object Count -Descending | Select-Object -First 5 Count, @{n=''Программа'';e={(Get-Process -Id $_.Name).Name}}`.',
             'Обновите или перезапустите эту программу.',
             'Временная мера, расширить диапазон: `netsh int ipv4 set dynamicport tcp start=10000 num=55535`.'
       url = "$MS/windows-client/networking/tcp-ip-port-exhaustion-troubleshooting" }

    @{ key = 'dns-client'; level = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-DNS-Client' = 1014 }; min = 30
       title = 'DNS-серверы временами не отвечают'
       why = 'Имена не находятся с первого раза: паузы при открытии сайтов, папок и программ.'
       put = @{ 'ИМЯ' = 0 }
       fix = 'Проверьте каждый DNS-сервер: `nslookup ИМЯ DNS-СЕРВЕР`.',
             'Уберите из настроек сетевой карты и DHCP серверы, которых больше нет.',
             'Не находятся только внешние имена: проверьте на своём DNS серверы пересылки.'
       url = $MSDns }

    @{ key = 'smb-net'; level = 'warn'; log = 'Microsoft-Windows-SmbClient/Connectivity'; ev = @{ 'Microsoft-Windows-SMBClient' = 30803 }; who = 'сервер {3}'; min = 10; put = @{ 'СЕРВЕР' = 3 }   # чаще раза в полминуты Windows его не пишет
       title = 'Сервер с общими папками не отвечает'
       why = 'Компьютер много раз пытался открыть сетевую папку или принтер, но связи не было. Дело в сети или порте 445, а не в паролях и правах.'
       fix = 'Проверьте порт: `Test-NetConnection СЕРВЕР -Port 445`. Закрыт: включите сервер, проверьте его брандмауэр и VPN.',
             'Сервера больше нет: уберите сетевые диски и принтеры, которые на него ссылаются. Из-за них Проводник и окна «Открыть» подолгу ждут.',
             'Папки открываются, а ошибки идут: у сервера несколько сетевых карт, и Windows пробует все. Уберите из DNS адреса, которые отсюда недоступны.',
             'Ноутбук: вне офиса такие ошибки обычны.'
       url = "$MS/windows-client/networking/cannot-access-shared-folder-file-explorer" }

    @{ key = 'smb-net'; level = 'warn'; log = 'Microsoft-Windows-SmbClient/Connectivity'; ev = @{ 'Microsoft-Windows-SMBClient' = 30804 }; who = 'сервер {3}'; min = 50; put = @{ 'СЕРВЕР' = 3 }
       title = 'Связь с сетевыми папками обрывается'
       why = 'Соединение с сервером рвётся посреди работы: программы зависают, а базы, открытые по сети, портятся.'
       fix = 'Посмотрите, теряются ли пакеты: `ping -n 100 СЕРВЕР`.',
             'Проверьте кабель, розетку и порт коммутатора. Ноутбук подключите кабелем вместо Wi-Fi.',
             'Отключите сетевой карте энергосбережение и обновите её драйвер.',
             'Рвётся у всех сразу: проверьте журнал, нагрузку и сетевую карту сервера и коммутатор.',
             'Базу 1С, которую открывают по сети, переведите на сервер 1С.'
       url = "$MS/windows-client/networking/cannot-access-shared-folder-file-explorer" }

    @{ key = 'smb-guest'; level = 'warn'; log = 'Microsoft-Windows-SmbClient/Security'; ev = @{ 'Microsoft-Windows-SMBClient' = 31017 }; who = '{3}'; put = @{ 'СЕРВЕР' = 3 }
       title = 'Windows не пускает на сетевую папку без пароля'
       why = 'Гостевой вход в SMB запрещён, а с Windows 11 24H2 и Server 2025 обязательна ещё и подпись. Старые NAS и МФУ этого не умеют.'
       fix = 'На NAS или МФУ заведите пользователя с паролем, включите SMB 2/3 и подпись, обновите прошивку.',
             'Подключите папку под ним: `net use \\СЕРВЕР\ПАПКА /user:СЕРВЕР\ПОЛЬЗОВАТЕЛЬ`.',
             'Не разрешайте гостевой вход в Windows: так можно подсунуть пользователю чужой сервер.'
       url = "$MS/windows-client/networking/access-denied-access-smb-file-share" }

    @{ key = 'netlogon'; level = 'warn'; log = 'System'; ev = @{ NETLOGON = 5719 }; min = 3; put = @{ 'ДОМЕН' = 0 }
       title = 'Контроллер домена временами недоступен'
       why = 'Компьютер не может найти контроллер или связаться с ним. Отсюда долгий вход и отказы в доступе.'
       fix = 'Проверьте, находится ли контроллер: `nltest /dsgetdc:ДОМЕН /force`.',
             'В настройках сети должны быть только внутренние DNS-серверы.',
             'Только при загрузке: включите политику «Всегда ожидать сеть при запуске и входе в систему».'
       url = $MSDns }

    @{ key = 'trust-dc'; level = 'warn'; log = 'System'; ev = @{ NETLOGON = 3210 }; who = '{1}'; put = @{ 'ДОМЕН' = 0 }
       title = 'Контроллер домена не признал этот компьютер'
       why = 'Пароль компьютера не подошёл контроллеру. Для людей это «не удалось установить доверительные отношения» при входе и отказы в доступе.'
       fix = 'Проверьте, работает ли доверие сейчас: `nltest /sc_verify:ДОМЕН`.',
             'Отказывает только один контроллер: проверьте на нём время и репликацию Active Directory, `repadmin /replsummary`.',
             'Повторяется после починки: ищите в сети второй компьютер с тем же именем или машину, которую вернули из снимка.'
       url = "$MS/windows-server/windows-security/broken-trust-relationship-domain-joined-device-its-domain-secure-channel-issues" }

    @{ key = 'gpo'; level = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-GroupPolicy' = 1006, 1030, 1053, 1054, 1055, 1058, 1129 }; min = 3; id = $true
       title = 'Групповые политики не применяются'
       why = 'Компьютер не получает политики: чаще всего нет связи с контроллером, ошибка в DNS или недоступна папка SYSVOL.'
       fix = '1054, 1055, 1129: нет связи с контроллером или ошибка DNS. Проверьте `nltest /dsgetdc:ДОМЕН /force`.',
             '1058: не читается gpt.ini. Откройте `\\ДОМЕН\SYSVOL`. Не открывается: DNS, права или репликация SYSVOL.',
             '1006: не принят пароль. Пользователю выйти и войти заново, у компьютера проверить доверие с доменом.',
             'После исправления: `gpupdate /force`, затем `gpresult /h gp.html`.'
       url = "$MS/windows-server/group-policy/applying-group-policy-troubleshooting-guidance" }

    @{ key = 'gpo-pol'; level = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-GroupPolicy' = 1096 }; min = 2; who = '{8}'
       title = 'Повреждён файл групповой политики'
       why = 'Windows не может прочитать Registry.pol, и политики реестра не применяются.'
       fix = 'Файл лежит на этом ПК: переименуйте `C:\Windows\System32\GroupPolicy\Machine\Registry.pol` и выполните `gpupdate /force`.',
             'Файл лежит в SYSVOL: проверьте его на других контроллерах и репликацию DFSR.' }

    @{ key = 'krb-spn'; level = 'warn'; log = 'System'; ev = @{ 'Microsoft-Windows-Security-Kerberos' = 4 }; min = 3; who = '{0}'; put = @{ 'SPN' = '^[^/\s]+/\S+$' }
       title = 'Kerberos: билет зашифрован не тем паролем'
       why = 'Ошибка KRB_AP_ERR_MODIFIED. Имя службы (SPN) записано на чужую учётную запись или имя в DNS ведёт не на тот сервер.'
       fix = 'Узнайте, на какую учётную запись записано имя: `setspn -Q SPN`. Запись не та или их две: лишнюю удалите, `setspn -D SPN УЧЁТКА`.',
             'Проверьте, что имя сервера в DNS указывает на его нынешний адрес.',
             'Имя и адрес верны: на том сервере сбросьте пароль его учётной записи, `Reset-ComputerMachinePassword`.'
       url = "$MS/windows-server/windows-security/kerberos-event-4-access-denied" }

    @{ key = 'rc4'; level = 'crit'; log = 'System'; ev = @{ '*' = 203, 204, 208, 209 }; match = 'kdc|Kerberos-Key-Distribution'; id = $true
       title = 'Kerberos отказывает в старом шифровании RC4'
       why = 'С обновлений июля 2026 контроллеры блокируют RC4. Кто не умеет AES, не может войти или открыть службу.'
       fix = '203, 208: клиент умеет только RC4 (старая ОС, NAS, принтер). Обновите систему или прошивку.',
             '204, 209: у учётной записи нет ключей AES. Смените ей пароль, для службы с keytab выпустите новый keytab с AES.',
             'Крайняя мера для одной учётной записи: `msDS-SupportedEncryptionTypes` = 0x1C. Это небезопасно, сразу назначьте срок отмены.'
       url = 'https://support.microsoft.com/en-us/servicing/os/windows/2025/11/how-to-manage-kerberos-kdc-usage-of-rc4-for-service-account-ticket-issuance-changes-related-to-cve-2' }

    @{ key = 'ad-repl'; level = 'crit'; log = 'Directory Service'; ev = @{ 'Microsoft-Windows-ActiveDirectory_DomainService' = 2042, 2095, 2103 }; id = $true
       title = 'Репликация Active Directory остановлена'
       why = '2042: контроллер не реплицировался дольше срока хранения удалённых объектов. 2095 и 2103: базу откатили к старой копии (USN rollback), обычно снимком ВМ.'
       fix = 'Общая картина: `repadmin /replsummary`.',
             '2095, 2103: выведите этот контроллер из домена и поднимите заново. Не меняйте значение «Dsa Not Writable» в реестре.',
             '2042: сначала уберите устаревшие объекты (`repadmin /removelingeringobjects`), потом разрешайте репликацию.'
       url = "$MS/windows-server/active-directory/common-active-directory-replication-errors" }

    @{ key = 'dfsr'; level = 'crit'; log = 'DFS Replication'; ev = @{ DFSR = 2213, 4012 }; id = $true
       title = 'Репликация файлов DFSR остановлена'
       why = '2213: служба аварийно остановилась и ждёт решения. 4012: сервер был отключён дольше допустимого срока, его копия считается устаревшей.'
       fix = '2213: сделайте копию реплицируемых папок и возобновите репликацию командой из текста события, она уже с нужным GUID.',
             '4012: сначала решите, чья копия правильная. Для SYSVOL выполните неавторитетную синхронизацию этого контроллера.'
       url = "$MS/windows-server/networking/dfsr-event-id-2213" }

    @{ key = 'cluster'; level = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-FailoverClustering' = 1069, 1135, 1177 }; id = $true
       title = 'Кластер терял узел или ресурс'
       why = '1135: узел выпал, пропала связь между узлами. 1177: потерян кворум. 1069: упал ресурс.'
       fix = '1135: проверьте сетевые карты, коммутатор и UDP 3343 между узлами. ВМ: паузы при снимках и миграции.',
             '1177: проверьте диск-свидетель или папку-свидетель.',
             'Журнал за последний час: `Get-ClusterLog -Destination C:\Temp -TimeSpan 60 -UseLocalTime`.' }

    @{ key = 'vss-lost'; level = 'warn'; log = 'System'; ev = @{ Volsnap = 25, 35, 36 }; who = 'том {1}'; put = @{ 'ТОМ' = '^[A-Z]:(?=\\?$)' }
       title = 'Теневые копии удалены: не хватило места'
       why = 'Пропали «Предыдущие версии» и точки восстановления, а резервное копирование в этот момент могло прерваться.'
       fix = 'Посмотрите лимит: `vssadmin list shadowstorage`.',
             'Увеличьте его: `vssadmin resize shadowstorage /for=ТОМ /on=ТОМ /maxsize=20%`. При уменьшении старые копии пропадут.',
             'Освободите место на томе и перенесите копирование на время без большой записи.' }

    @{ key = 'svc-crash'; level = 'warn'; log = 'System'; ev = @{ 'Service Control Manager' = 7031, 7034 }; min = 3; who = '{0}'; put = @{ 'СЛУЖБА' = 0 }
       title = 'Служба аварийно завершается'
       why = 'Процесс службы падает раз за разом. Причина обычно в самой программе или в библиотеке, которую она загрузила.'
       fix = 'В журнале «Приложение» найдите событие 1000 с тем же временем: модуль сбоя подскажет причину.',
             'Обновите или переустановите программу, которой принадлежит служба.',
             'На время разбора включите автоперезапуск: `sc.exe failure СЛУЖБА reset= 86400 actions= restart/60000`.' }

    @{ key = 'app-crash'; level = 'warn'; log = 'Application'; ev = @{ 'Application Error' = 1000 }; min = 3; who = '{0}, модуль {3}, код {6}'
       title = 'Программа аварийно закрывается'
       why = 'Один и тот же модуль в каждом сбое обычно и есть причина.'
       fix = 'Модуль от самой программы: обновите или переустановите её.',
             'Модуль чужой (антивирус, плагин, драйвер печати): обновите или отключите его.',
             'ntdll.dll, KERNELBASE.dll, ucrtbase.dll обычно ни при чём: отключите надстройки программы, затем `sfc /scannow`.',
             'Код c0000006: программа не смогла прочитать свой файл. Проверьте диск или сетевую папку, откуда она запущена.' }

    @{ key = 'app-hang'; level = 'warn'; log = 'Application'; ev = @{ 'Application Hang' = 1002 }; min = 3; who = '{0}'
       title = 'Программа зависает'
       why = 'Программа чего-то ждёт: диск, сетевую папку, принтер или базу.'
       fix = 'Проверьте нагрузку и диск в этом отчёте: медленный диск даёт такие же зависания.',
             'Попросите показать, на каком действии виснет: открытие, печать, сохранение в сеть.',
             'Отключите надстройки (Outlook: `outlook /safe`), обновите программу.' }

    @{ key = 'slow-logon'; level = 'warn'; log = 'Application'; ev = @{ 'Microsoft-Windows-Winlogon' = 6005 }; min = 2; who = 'шаг {0}'
       title = 'Вход в систему идёт слишком долго'
       why = 'Один из шагов входа задерживает рабочий стол дольше минуты.'
       fix = 'GPClient: тяжёлые групповые политики (сетевые диски, принтеры, скрипты). Время по шагам покажет `gpresult /h gp.html`.',
             'Profiles или Sens: большой перемещаемый профиль или недоступная папка перенаправления.',
             'TrustedInstaller: доустанавливаются обновления, пройдёт само.' }

    @{ key = 'print'; level = 'warn'; log = 'Microsoft-Windows-PrintService/Admin'; ev = @{ 'Microsoft-Windows-PrintService' = 372 }; min = 3; who = 'принтер {2}'
       title = 'Документы не печатаются'
       why = 'Диспетчер печати не смог обработать задание: драйвер, порт или переполненная очередь.'
       fix = 'Проверьте адрес принтера и его порт, напечатайте пробную страницу с самого принтера.',
             'Переустановите драйвер, лучше универсальный от производителя.',
             'Очистите очередь: `net stop spooler`, удалите файлы из `C:\Windows\System32\spool\PRINTERS`, `net start spooler`.' }

    @{ key = 'virus'; level = 'crit'; log = 'Microsoft-Windows-Windows Defender/Operational'; ev = @{ 'Microsoft-Windows-Windows Defender' = 1119 }; who = '{7}'
       title = 'Защитник не смог удалить вредоносную программу'
       why = 'Угроза найдена, но действие над ней закончилось ошибкой.'
       fix = 'Отключите компьютер от сети.',
             'Запустите автономную проверку: `Start-MpWDOScan`. Компьютер сразу перезагрузится.',
             'Проверьте автозагрузку и задания планировщика, смените пароли пользователя с чистого ПК.' }

    @{ key = 'virus-found'; level = 'warn'; log = 'Microsoft-Windows-Windows Defender/Operational'; ev = @{ 'Microsoft-Windows-Windows Defender' = 1116 }; who = '{7}'
       title = 'Защитник находил вредоносные программы'
       why = 'Файл с угрозой попал на компьютер. Важно понять, откуда.'
       fix = 'Проверьте, что угроза удалена: `Get-MpThreatDetection | Select-Object InitialDetectionTime, ActionSuccess, Resources`.',
             'Выясните источник: почта, флешка, сетевая папка. Проверьте соседние компьютеры.' }

    @{ key = 'mail'; level = 'crit'; log = 'Application'; ev = @{ MSExchangeTransport = 15004, 15006, 15007 }; id = $true
       title = 'Exchange отказывался принимать почту'
       why = 'Серверу не хватило места или памяти. Отправители получают «452 4.3.1 Insufficient system resources», письма ждут в очередях.'
       fix = 'Чего не хватает, сказано в тексте события. Чаще всего это место на диске с очередью (`TransportRoles\data\Queue`).',
             'Освободите место: старые журналы IIS и папка Logging в каталоге Exchange. Журналы транзакций баз не удаляйте, их убирает резервное копирование.',
             'Приём возобновится сам. Не возобновился: `Restart-Service MSExchangeTransport`.'
       url = 'https://practical365.com/exchange-transport-server-back-pressure/' }

    @{ key = 'iis-pool'; level = 'crit'; log = 'System'; ev = @{ 'Microsoft-Windows-WAS' = 5002, 5059 }; who = 'пул {0}'; put = @{ 'ПУЛ' = 0 }
       title = 'IIS отключил пул приложений: сайт отвечает 503'
       why = 'Процесс сайта упал несколько раз подряд (5002) или не запустился (5059).'
       fix = 'Запустите пул: `Start-WebAppPool -Name ПУЛ`.',
             'Причина в журнале «Приложение»: события .NET Runtime 1026 и Application Error 1000 с w3wp.exe.',
             '5059: проверьте пароль учётной записи пула.',
             'WsusPool: в дополнительных параметрах пула поставьте Queue Length = 2000, Private Memory Limit = 0, Idle Time-out = 0, Regular Time Interval = 0, Ping Enabled = False.'
       url = "$MS/mem/configmgr/update-management/windows-server-update-services-best-practices" }

    @{ key = 'sql-disk'; level = 'crit'; log = 'Application'; ev = @{ '*' = 823, 824, 825 }; match = '^MSSQL'; id = $true
       title = 'SQL Server получает с диска испорченные данные'
       why = '823 и 824: чтение не удалось или страница повреждена. 825: прочиталось не с первого раза, это раннее предупреждение.'
       put = @{ 'ФАЙЛ' = '[A-Za-z]:\\[^''"]+\.[mnl]df' }
       fix = 'Не отсоединяйте базу и не перезапускайте SQL Server. Сделайте копию базы и журнала.',
             'Оцените ущерб в базе, которой принадлежит файл: `DECLARE @db sysname = (SELECT DB_NAME(database_id) FROM sys.master_files WHERE physical_name = ''ФАЙЛ''); DBCC CHECKDB (@db) WITH NO_INFOMSGS`.',
             'Восстановите базу из последней целой копии. REPAIR_ALLOW_DATA_LOSS удаляет данные, это крайний случай.',
             'Найдите причину: диск, RAID, контроллер, прошивка.' }

    @{ key = 'sql-slow'; level = 'warn'; log = 'Application'; ev = @{ '*' = 833 }; match = '^MSSQL'; id = $true
       title = 'SQL Server ждёт диск дольше 15 секунд'
       why = 'Дело обычно не в SQL Server, а в пути к диску: перегрузка, сбойный диск или антивирус, который проверяет файлы базы.'
       fix = 'Исключите из антивируса файлы .mdf, .ndf, .ldf и .bak.',
             'Проверьте, что в это время нагружает диск: резервное копирование, снимок ВМ, проверка антивирусом.',
             'Разнесите базы и журналы по разным дискам, лучше SSD.'
       url = "$MS/sql/database-engine/performance/troubleshoot-sql-io-performance" }

    @{ key = 'sql-log'; level = 'crit'; log = 'Application'; ev = @{ '*' = 1101, 1105, 9002 }; match = '^MSSQL'; id = $true
       title = 'База SQL Server переполнена, запись остановлена'
       why = '9002: закончился журнал транзакций. 1101 и 1105: закончилось место в файле данных.'
       fix = 'Проверьте место на диске и предел роста файлов базы.',
             '9002: узнайте, что держит журнал: `SELECT name, log_reuse_wait_desc FROM sys.databases`.',
             'LOG_BACKUP: сделайте копию журнала (если её не было никогда, две подряд) и поставьте в расписание. ACTIVE_TRANSACTION: найдите самую старую, `SELECT s.session_id, DB_NAME(t.database_id) AS db, t.database_transaction_begin_time AS since FROM sys.dm_tran_database_transactions t JOIN sys.dm_tran_session_transactions s ON s.transaction_id = t.transaction_id ORDER BY since`.',
             'Не удаляйте файл .ldf: база может не открыться.'
       url = 'https://learn.microsoft.com/en-us/sql/relational-databases/logs/troubleshoot-a-full-transaction-log-sql-server-error-9002' }

    @{ key = 'sql-backup'; level = 'crit'; log = 'Application'; ev = @{ '*' = 3041 }; match = '^MSSQL'; id = $true
       title = 'Резервное копирование SQL Server завершалось ошибкой'
       why = 'Копия базы не создана. Обычно нет места, недоступна папка или не хватает прав.'
       put = @{ 'БАЗА' = '(?<=BACKUP (DATABASE|LOG) \[?)[^\[\]]+?(?=\]?( WITH .*)?\.?$)' }
       fix = 'В журнале Windows причины нет. Она записана перед ошибкой 3041 в журнале SQL Server: `EXEC sp_readerrorlog`.',
             'Проверьте место и права учётной записи службы SQL на папку копий.',
             'Сделайте копию вручную и проверьте её: `BACKUP DATABASE [БАЗА] TO DISK = ''БАЗА.bak'' WITH CHECKSUM; RESTORE VERIFYONLY FROM DISK = ''БАЗА.bak''`. Файл ляжет в папку копий этого SQL Server.'
       url = 'https://support.microsoft.com/en-us/kb/2646329' }
)

# Слева возможное следствие, справа его причины. Найдено и то и другое — отчёт советует начать с причины.
$CausedBy = @{
    'ntfs' = 'disk', 'raid', 'disk-timeout', 'ram-bad', 'power'; 'registry' = 'disk', 'raid', 'disk-timeout', 'ram-bad', 'power'
    'bsod' = 'hw-fatal', 'ram-bad', 'disk', 'hw-corrected'; 'power' = 'hw-fatal', 'ram-bad'
    'slow-disk' = 'disk', 'raid', 'raid-cache', 'disk-timeout', 'ram-low'; 'app-hang' = 'disk', 'slow-disk', 'ram-low'
    'slow-boot' = 'disk', 'slow-disk', 'ram-low'; 'slow-logon' = 'dns', 'gpo', 'slow-disk'
    'app-crash' = 'ram-bad', 'commit'; 'svc-crash' = 'ram-bad', 'commit'; 'vss-writer' = 'disk', 'raid', 'slow-disk'
    'sql-disk' = 'disk', 'raid', 'disk-timeout'; 'sql-slow' = 'disk', 'raid', 'raid-cache', 'disk-timeout', 'slow-disk'
    'dns-client' = 'no-net', 'dns', 'loss'; 'dns' = 'no-net'; 'time' = 'no-net', 'dns'; 'trust' = 'no-net', 'dns', 'time'
    'netlogon' = 'no-net', 'dns', 'time', 'loss'; 'trust-dc' = 'trust', 'time'; 'smb-net' = 'no-net', 'dns', 'loss'; 'gpo' = 'no-net', 'dns', 'time', 'trust', 'netlogon'
    'net-profile' = 'dns', 'trust'; 'ad-repl' = 'dns', 'time'
}
# При одинаковой срочности сначала идёт то, что грозит данным, затем то, от чего зависит остальное.
$First = 'disk', 'raid', 'ntfs', 'sql-disk', 'virus', 'hw-fatal', 'ram-bad', 'no-net', 'dns'

$RaidStates = @{   # сокращения storcli и perccli; полные слова — от storcli2 и perccli2
    Dgrd = 'работает без одного из дисков'; Pdgd = 'часть дисков отказала'; OfLn = 'отключён, данные недоступны'; Failed = 'отказал'; UBad = 'неисправен'
    Msng = 'пропал'; Rbld = 'идёт перестройка'; Cpybck = 'копируется на замену'
    Offline = 'отключён'; Missing = 'пропал'; Bad = 'неисправен'; Rebuild = 'идёт перестройка'; Replace = 'копируется на замену'; Unusable = 'контроллер не может его использовать'; Various = 'части диска в разном состоянии'
}

$StopCodes = @{
    0x0A = 'IRQL_NOT_LESS_OR_EQUAL', 'драйвер или память'
    0x1A = 'MEMORY_MANAGEMENT', 'память'
    0x1E = 'KMODE_EXCEPTION_NOT_HANDLED', 'драйвер'
    0x24 = 'NTFS_FILE_SYSTEM', 'диск или файловая система'
    0x3B = 'SYSTEM_SERVICE_EXCEPTION', 'драйвер, чаще видео или антивирус'
    0x50 = 'PAGE_FAULT_IN_NONPAGED_AREA', 'драйвер, антивирус или память'
    0x7A = 'KERNEL_DATA_INPAGE_ERROR', 'диск, кабель или контроллер'
    0x7B = 'INACCESSIBLE_BOOT_DEVICE', 'драйвер хранилища или режим SATA/RAID в BIOS'
    0x7E = 'SYSTEM_THREAD_EXCEPTION_NOT_HANDLED', 'драйвер'
    0x80 = 'NMI_HARDWARE_FAILURE', 'железо, смотрите журнал iDRAC или iLO'
    0x9F = 'DRIVER_POWER_STATE_FAILURE', 'драйвер не переносит сон: сеть, видео, USB'
    0xC2 = 'BAD_POOL_CALLER', 'драйвер'
    0xD1 = 'DRIVER_IRQL_NOT_LESS_OR_EQUAL', 'драйвер, чаще сетевой'
    0xEF = 'CRITICAL_PROCESS_DIED', 'системные файлы или диск'
    0x101 = 'CLOCK_WATCHDOG_TIMEOUT', 'процессор, разгон или BIOS'
    0x116 = 'VIDEO_TDR_FAILURE', 'видеокарта или её драйвер'
    0x124 = 'WHEA_UNCORRECTABLE_ERROR', 'железо: процессор, память, питание, перегрев'
    0x12B = 'FAULTY_HARDWARE_CORRUPTED_PAGE', 'память'
    0x133 = 'DPC_WATCHDOG_VIOLATION', 'драйвер хранилища или видео, прошивка SSD'
    0x139 = 'KERNEL_SECURITY_CHECK_FAILURE', 'драйвер или память'
    0x154 = 'UNEXPECTED_STORE_EXCEPTION', 'диск или память'
    0xC0000218 = 'STATUS_CANNOT_LOAD_REGISTRY_FILE', 'повреждённый реестр или диск'
    0xC000021A = 'STATUS_SYSTEM_PROCESS_TERMINATED', 'системные файлы, неудачное обновление или антивирус'
}

$DismFix = 'Почините хранилище компонентов: `DISM /Online /Cleanup-Image /RestoreHealth`, затем `sfc /scannow`, и поставьте обновление снова.'
$UpdateFix = @{
    '0x800f081f' = "$DismFix Нет доступа к Windows Update: добавьте к DISM ``/Source:\\СЕРВЕР\C`$\Windows /LimitAccess``, где та же версия Windows. Если на Windows 11 стоял KB5127936 (предварительное обновление октября 2026): Параметры → Система → Восстановление → «Переустановить сейчас», файлы и программы останутся."
    '0x800f0922' = 'На Windows 10 так заканчивается установка без платного продления ESU. На других: не хватает места в системном разделе (нужно около 500 МБ) или мешает VPN. Отключите VPN и проверьте раздел.'
    '0x80070070' = 'Нет места на диске C:. Освободите 20 ГБ.'
    '0x8024402c' = 'Не найден сервер обновлений: проверьте прокси и DNS. Прокси системы: `netsh winhttp show proxy`.'
    '0x80072ee2' = 'Сервер обновлений не ответил: проверьте сеть, прокси, брандмауэр и адрес WSUS.'
    '0x80072ee7' = 'Не найден сервер обновлений: проверьте DNS и адрес WSUS.'
    '0x80240034' = 'Файл не скачался. Остановите службы `wuauserv` и `bits`, очистите `C:\Windows\SoftwareDistribution\Download`, запустите поиск снова.'
    '0x80070020' = 'Файл занят, часто антивирусом. Перезагрузите ПК и на время установки отключите сторонний антивирус.'
    '0x8024002e' = 'Служба обновления отключена политикой: проверьте настройки Windows Update и WSUS.'
}
foreach ($c in '80070002', '80070490', '8007000d', '80073712', '800736cc', '8007371b', '800f0831', '800f0982', '800f0984', '800f0986') { $UpdateFix["0x$c"] = $DismFix }

$ServiceErrors = @{
    2 = 'Файл службы не найден: программу удалили не до конца. Переустановите её или удалите службу: `sc.exe delete СЛУЖБА`.'
    3 = 'Файл службы не найден: программу удалили не до конца. Переустановите её или удалите службу: `sc.exe delete СЛУЖБА`.'
    5 = 'Нет прав: проверьте учётную запись службы и её доступ к файлам программы.'
    1053 = 'Служба не успела запуститься. Система перегружена при загрузке: поставьте службе «Автоматически (отложенный запуск)».'
    1067 = 'Процесс службы упал. Ищите событие 1000 в журнале «Приложение» с тем же временем.'
    1068 = 'Не запустилась служба, от которой эта зависит. Какая из них стоит: `Get-Service СЛУЖБА -RequiredServices`. Начните с неё.'
    1069 = 'Не принят пароль учётной записи службы. Введите новый в `services.msc` → Вход в систему, проверьте, что запись не заблокирована.'
    1075 = 'Служба, от которой зависит эта, удалена или отключена: `sc.exe qc СЛУЖБА`.'
    10048 = 'Порт занят другой программой. Найдите её: `netstat -abno`.'
}

$DeviceErrors = @{
    1 = 'неверно настроено'; 3 = 'драйвер повреждён'; 10 = 'не запускается'; 12 = 'не хватает ресурсов'; 14 = 'нужна перезагрузка'
    18 = 'нужно переустановить драйвер'; 19 = 'повреждена запись в реестре'; 28 = 'нет драйвера'; 31 = 'драйвер не загрузился'
    37 = 'драйвер вернул ошибку'; 39 = 'драйвер повреждён'; 43 = 'устройство сообщило о сбое'; 48 = 'драйвер заблокирован'; 52 = 'нет подписи драйвера'
}

$ProcessHints = @{
    'MsMpEng' = 'это проверка Защитника. Исключите базы 1С и SQL, перенесите проверку на ночь'
    'TiWorker' = 'идёт установка обновлений. Подождите и перезагрузите'
    'WmiPrvSE' = 'какая-то программа забрасывает WMI запросами. Её покажет журнал WMI-Activity, событие 5858'
    'SearchIndexer' = 'строится индекс поиска. Обычно проходит само, при повторе перестройте индекс'
    'spoolsv' = 'зависло задание печати. Очистите очередь'
    'sqlservr' = 'тяжёлые запросы SQL. Смотрите планы и индексы'
    'rphost' = 'рабочий процесс 1С. Ищите тяжёлый отчёт или регламентное задание в консоли кластера'
    'w3wp' = 'сайт в IIS. Какой именно, видно в диспетчере IIS: Рабочие процессы'
    'System' = 'это драйвер или диск, а не программа'
}

# Что обычно занимает системный диск и как это убрать.
$Hogs = [ordered]@{
    'Windows.old' = 'прежняя Windows. `cleanmgr` → Очистить системные файлы → Предыдущие установки'
    'hiberfil.sys' = 'гибернация. `powercfg /h off` выключит её и быстрый запуск'
    'Windows\MEMORY.DMP' = 'дамп памяти. Удалите после разбора сбоя'
    'Windows\SoftwareDistribution\Download' = 'кэш обновлений. Остановите `wuauserv` и `bits`, очистите папку'
    'Windows\Logs\CBS' = 'журналы обновлений. Старые .cab и .log можно удалить'
    'Windows\Temp' = 'временные файлы. Удалите всё старше недели'
    'Program Files*\1cv8\srvinfo' = 'журналы регистрации 1С. Конфигуратор → Администрирование → Настройка журнала регистрации → «Сократить». Файл 1Cv8.lgd от этого не уменьшится: сначала смените там же формат на последовательный'
    'inetpub\logs\LogFiles' = 'журналы IIS. Удалите старые, настройте чистку по расписанию'
    '$Recycle.Bin' = 'корзины пользователей. Папку можно удалить целиком, Windows создаст её заново'
    'Users\*\AppData\Local\Temp' = 'временные файлы пользователей. Удалите всё старше недели'
    'Users\*\AppData\*\1C\1cv8' = 'кэш 1С. Закройте 1С и удалите папки с длинными именами из букв и цифр. Соседнюю папку 1CEStart не трогайте: там список баз'
    'Users\*\Downloads' = 'загрузки. Пусть пользователи разберут сами'
}

$WriterService = @{   # veeam.com/kb2041
    'System Writer' = 'CryptSvc'; 'SqlServerWriter' = 'SQLWriter'; 'WMI Writer' = 'Winmgmt'; 'BITS Writer' = 'BITS'; 'IIS Config Writer' = 'AppHostSvc'
    'IIS Metabase Writer' = 'IISADMIN'; 'Microsoft Exchange Writer' = 'MSExchangeIS'; 'Microsoft Hyper-V VSS Writer' = 'vmms'; 'DHCP Jet Writer' = 'DHCPServer'
    'DFS Replication service writer' = 'DFSR'; 'FSRM Writer' = 'srmsvc'; 'TermServLicensing' = 'TermServLicensing'; 'NTDS' = 'NTDS'
    'ASR Writer' = 'VSS'; 'COM+ REGDB Writer' = 'VSS'; 'Registry Writer' = 'VSS'; 'Shadow Copy Optimization Writer' = 'VSS'
}

$Antivirus = 'Kaspersky|Dr\.?Web|\bESET\b|VBA32|Symantec|CrowdStrike|SentinelOne|Sentinel Agent|Sophos|Trend Micro|Apex One|Bitdefender|McAfee|Trellix|Cortex XDR|Carbon Black|Avast|\bAVG\b|Check Point Endpoint'
$NotAntivirus = 'klnagent|kladminserver|Network Agent|Агент администрирования|Security Center'
$BackupTools = 'Veeam|Acronis|Кибер ?Бэкап|Cyber ?(Protect|Backup)|Commvault|NetBackup|Backup ?Exec|Arcserve|Bacula|Bareos|Altaro|Hornetsecurity|Nakivo|Handy ?Backup|RuBackup|Cobian|Iperius|UrBackup|Duplicati|Rubrik|Cohesity|Azure Backup|obengine|Macrium|Unitrends|Datto|Druva|Zerto|Avamar|NetWorker|Spectrum Protect|TSM Client|Data Protector'
$KeyServices = '^(MSSQL|SQLAgent|NTDS|DNS|DHCPServer|Kdc|Netlogon|Lanman|Dnscache|Dhcp|W3SVC|Spooler|MSExchange|1C|postgres|MySQL|MariaDB|vmms|ClusSvc|Veeam|TermService|NlaSvc|CertSvc|WsusService|DFSR|ADWS|TSGateway|Winmgmt|EventLog)'
$IdleServices = '^(edgeupdate|gupdate|GoogleUpdater|MapsBroker|sppsvc|RemoteRegistry|cbdhsvc|CDPSvc|OneSyncSvc|WbioSrvc|clr_optimization|ShellHWDetection|TrustedInstaller|tiledatamodelsvc|BITS|DoSvc|dbupdate|gpsvc|TabletInputService|TextInputManagementService|Intel\(R\) TPM)'
$NoiseEvents = '^(Microsoft-Windows-DistributedCOM\|10016|Microsoft-Windows-Security-SPP\||Schannel\||Microsoft-Windows-Perflib\||Perflib\||ESENT\||SideBySide\||Microsoft-Windows-Hyper-V-|volmgr\|46)'

$LevelName = @{ crit = 'Срочно'; warn = 'Важно'; info = 'К сведению' }
$LevelRank = @{ crit = 0; warn = 1; info = 2 }
$NA = 'неприменимо'   # так отвечает проверка, которой здесь нечего смотреть: она не попадёт в «В порядке»

# ═══ ПОМОЩНИКИ ═══

function Get-Events([string]$Log, [string]$Query, [int]$Max = 20000) {
    # От новых к старым. Без имени журнала запрос задаётся в XML. Нет журнала — нет и роли, это не ошибка.
    $path = if ($Log) { $Log } else { [NullString]::Value }
    $q = New-Object Diagnostics.Eventing.Reader.EventLogQuery $path, 'LogName', $Query
    $q.ReverseDirection = $true
    try { $r = New-Object Diagnostics.Eventing.Reader.EventLogReader $q } catch [Diagnostics.Eventing.Reader.EventLogNotFoundException] { return }
    try { for ($i = 0; $i -lt $Max; $i++) { $e = $r.ReadEvent(); if (-not $e) { break }; $e } } finally { $r.Dispose() }
}

function ConvertTo-Signed($Code) { $n = [long]$Code; if ($n -gt [int]::MaxValue) { [int]($n - 4294967296) } else { [int]$n } }   # ошибки вида 0xC000021A журнал и WMI отдают без знака, в [int] они не помещаются

function Get-EventText($Event, [int]$Max = 260) {
    $t = "$($Event.FormatDescription())" -replace '\s+', ' '
    if ($t.Length -gt $Max) { $t.Substring(0, $Max).TrimEnd() + '…' } else { $t.Trim() }
}

function Get-DeadPorts($Targets, [int]$Timeout = 3000) {
    # Проверяет все адреса «узел:порт» одновременно и возвращает те, что не ответили.
    $tries = foreach ($t in $Targets | Select-Object -Unique) {
        $c = New-Object Net.Sockets.TcpClient
        try { $w = $c.BeginConnect(($t -replace ':\d+$'), [int]($t -replace '^.*:'), $null, $null) } catch { $w = $null }
        [pscustomobject]@{ Name = $t; Client = $c; Wait = $w }
    }
    $until = (Get-Date).AddMilliseconds($Timeout)
    foreach ($o in $tries) {
        $left = [int][math]::Max(0, ($until - (Get-Date)).TotalMilliseconds)
        if (-not ($o.Wait -and $o.Wait.AsyncWaitHandle.WaitOne($left) -and $o.Client.Connected)) { $o.Name }
        $o.Client.Close()
    }
}

function Read-Smart([byte[]]$Raw) {
    # Таблица SMART: с третьего байта записи по 12 байт, номер атрибута в первом, значение с шестого.
    $a = @{}
    for ($i = 2; $i + 11 -lt $Raw.Length; $i += 12) { if ($Raw[$i]) { $a[[int]$Raw[$i]] = [BitConverter]::ToUInt32($Raw, $i + 5) } }
    $a
}

function Read-Raid([string[]]$Lines, [string]$Tool) {
    # Вывод storcli, perccli и ssacli. crit — отказ, warn — скоро отказ или перестройка, cache — батарея и кэш, ok — исправный том, led — команда, которая подсветит диск.
    $vol = [ordered]@{}; $out = [ordered]@{}; $led = [ordered]@{}; $busy = @{}; $drive = ''; $card = ''
    foreach ($l in $Lines) {
        if ($l -cmatch '^\s*((\d+)/\d+)\s+(\S+)\s+([A-Za-z]+)\s.*?([\d.]+ [KMGTP]i?B)') { $vol["том $($Matches[1]), $($Matches[3]), $($Matches[5]): $($Matches[4])"] = $Matches[4], $Matches[2] }
        elseif ($l -match '^Controller = (\d+)') { $card = $Matches[1] }
        elseif ($l -match ' in Slot (\d+)') { $card = $Matches[1] }
        elseif ($l -cmatch '^\s*(\d*)-?:(\d+)\s+\d+\s+(?:[A-Za-z]+\s+)?(Failed|UBad|Offln|Msng|Rbld|Cpybck|Bad|Offline|Missing|Rebuild|Replace|Unusable|Various)\s+(\S+)\s+([\d.]+ [KMGTP]i?B)') {   # у storcli2 состояний два: «Conf Online»
            $null, $box, $slot, $state, $group, $size = $Matches[0..5]; $moving = $state -in 'Rbld', 'Cpybck', 'Rebuild', 'Replace'; $at = "/c$(if ($card) { $card } else { 'all' })$(if ($box) { "/e$box" })/s$slot"
            $busy[$group] = $moving -or $busy[$group]
            $out["диск $(if ($card) { $at } else { "${box}:$slot" }), ${size}: $state, $($RaidStates[($state -replace 'Offln', 'OfLn')] -replace ',.*')"] = if ($moving -or $state -in 'Unusable', 'Various') { 'warn' } else { 'crit' }
            if (-not $moving -and $state -notin 'Msng', 'Missing') { $led["$Tool $at start locate"] = $true }
        }
        elseif ($l -cmatch '^\s*(\d+)\s+\d+\s+(\d+)\s.*\sDRIVE\s.*\b(Msng|Missing)\b.*?([\d.]+ [KMGTP]i?B)') { $out["диск $($Matches[2]) группы $($Matches[1]), $($Matches[4]): $($Matches[3]), пропал"] = 'crit' }   # вынутый диск виден только в составе группы
        elseif ($l -match '^Drive (/c\S+) ') { $drive = $Matches[1] }
        elseif ($l -match 'Predictive Failure Count = [1-9]|alert flagged by drive = Yes') { $out["диск $drive предсказывает свой отказ"] = 'warn'; $led["$Tool $drive start locate"] = $true }
        elseif ($l -cmatch '^\s*(CV[A-Z]*\d+|[A-Za-z]*BBU\d*)\s+([A-Za-z]\S*)' -and $Matches[2] -notmatch '^(Optimal|Optl|Learn|Charg)') { $out["батарея $($Matches[1]): $($Matches[2])"] = 'cache' }
        elseif ($l -cmatch '^\s*(Battery|Super\S*)\s+\S+\s+\d+\s+-?\d+\s+([A-Za-z].*?)\s*$' -and $Matches[2] -notmatch '^(Optimal|Learn|Charg)') { $out["батарея $($Matches[1]): $($Matches[2])"] = 'cache' }
        elseif ($l -match '^\s*(logical|physical)drive ((\S+).*)$') {
            $disk = $Matches[1] -eq 'physical'; $id = $Matches[3]; $text = "$(if ($disk) { 'диск' } else { 'том' }) $($Matches[2])"   # следующее -match заменит $Matches
            $out[$text] = if ($l -match 'Predictive|Recovering|Rebuild') { 'warn' } elseif ($l -match 'Failed|Interim Recovery') { 'crit' } else { 'ok' }
            if ($disk -and $l -match 'Predictive|Failed') { $led["$Tool ctrl slot=$(if ($card) { $card } else { 0 }) pd $id modify led=on"] = $true }
        }
        elseif ($l -match '^\s*((Cache|Battery/Capacitor) Status: .+)$' -and $l -notmatch 'Status: (OK|Not Configured|Recharging|Charging)') { $out[$Matches[1].Trim()] = 'cache' }
    }
    foreach ($v in $vol.Keys) {
        $state, $group = $vol[$v]
        if ($state -eq 'Optl') { [pscustomobject]@{ Level = 'ok'; Text = $v } } elseif ($state -eq 'Rec' -or $busy[$group]) { [pscustomobject]@{ Level = 'warn'; Text = "$v, идёт перестройка" } }
        else { [pscustomobject]@{ Level = 'crit'; Text = "$v$(if ($RaidStates[$state]) { ", $($RaidStates[$state])" })" } }
    }
    foreach ($t in $out.Keys) { [pscustomobject]@{ Level = $out[$t]; Text = $t } }
    foreach ($t in $led.Keys) { [pscustomobject]@{ Level = 'led'; Text = $t } }
}

function Get-PathSize([string]$Path) {
    $sum = 0
    foreach ($p in Get-Item $Path -Force -ErrorAction SilentlyContinue) {
        if ($p.PSIsContainer) { $sum += (Get-ChildItem -LiteralPath $p.FullName -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { $sum += $p.Length }
    }
    $sum
}

function Format-Number([double]$Number, [string]$Format = '0.#') { $Number.ToString($Format, [Globalization.CultureInfo]'ru-RU') }

function Format-Size([double]$Bytes) {
    if ($Bytes -ge 1TB) { "$(Format-Number ($Bytes / 1TB) '0.0') ТБ" } elseif ($Bytes -ge 10GB) { "$(Format-Number ($Bytes / 1GB) '0') ГБ" }
    elseif ($Bytes -ge 1GB) { "$(Format-Number ($Bytes / 1GB) '0.0') ГБ" } else { "$(Format-Number ($Bytes / 1MB) '0') МБ" }
}

function Measure-Load([int]$Seconds, [int]$Cores) {
    # Сырые счётчики CIM не зависят от языка Windows, в отличие от Get-Counter.
    $snap = {
        @{ cpu = Get-CimInstance Win32_PerfRawData_Counters_ProcessorInformation -Filter "Name='_Total'"
           dsk = @(Get-CimInstance Win32_PerfRawData_PerfDisk_PhysicalDisk -Filter "Name<>'_Total'")
           prc = @(Get-CimInstance Win32_PerfRawData_PerfProc_Process -Filter "Name<>'_Total' AND Name<>'Idle'") }
    }
    $a = & $snap; Start-Sleep $Seconds; $b = & $snap
    $time = [double]($b.cpu.Timestamp_Sys100NS - $a.cpu.Timestamp_Sys100NS)

    $old = @{}; foreach ($p in $a.prc) { $old["$($p.IDProcess)|$($p.Name -replace '#\d+$')"] = $p }
    $apps = foreach ($g in $b.prc | Where-Object { $_.IDProcess -ne $PID } | Group-Object { $_.Name -replace '#\d+$' }) {
        $cpu = 0; $io = 0; $top = 0; $most = -1
        foreach ($p in $g.Group) {
            $o = $old["$($p.IDProcess)|$($g.Name)"]   # нет в первом замере: процесс новый, и всё его время наше
            $d = [double]$p.PercentProcessorTime - $o.PercentProcessorTime; $cpu += $d; $io += [double]$p.IODataBytesPersec - $o.IODataBytesPersec
            if ($d -gt $most) { $most = $d; $top = $p.IDProcess }
        }
        [pscustomobject]@{ Name = $g.Name; Count = $g.Count; Id = $top; Cpu = [math]::Round(100 * $cpu / $time / $Cores, 1)
            Ram = [double]($g.Group | Measure-Object WorkingSetPrivate -Sum).Sum; Io = $io / $Seconds }
    }
    $wrap = { param($New, $Old) $d = [double]$New - $Old; if ($d -lt 0) { $d + 4294967296 } else { $d } }   # счётчики 32-битные
    $disks = foreach ($d in $b.dsk) {
        $o = $a.dsk | Where-Object Name -eq $d.Name; if (-not $o) { continue }
        $n = & $wrap $d.AvgDisksecPerTransfer_Base $o.AvgDisksecPerTransfer_Base
        $t = & $wrap $d.AvgDisksecPerTransfer $o.AvgDisksecPerTransfer
        $idle = 100 * ([double]$d.PercentIdleTime - $o.PercentIdleTime) / $time
        [pscustomobject]@{ Name = $d.Name; Number = [int]($d.Name -split ' ')[0]; Count = $n
            Ms = $(if ($n) { 1000 * $t / $d.Frequency_PerfTime / $n } else { 0 }); Busy = [math]::Max(0, [math]::Min(100, 100 - $idle)) }
    }
    [pscustomobject]@{ Cpu = [math]::Max(0, 100 * (1 - ($b.cpu.PercentProcessorTime - $a.cpu.PercentProcessorTime) / $time)); Apps = @($apps); Disks = @($disks) }
}

function Quote([string]$Name) {   # имя для команды: простое — как есть, с пробелами и знаками — в кавычках
    if ($Name -match '^\w[\w.:/\\@-]*$') { $Name } else { "'$($Name -replace "['‘’‚‛]", '$0$0')'" }
}
function Set-Names([string[]]$Text, [hashtable]$Names) {
    # Вписывает в команды настоящие имена вместо слов заглавными. Имён несколько — команда повторяется для каждого, имени нет — слово остаётся.
    # Имена приходят из журналов, а команду копируют и запускают. Имя со знаками, которые cmd примет за другую команду, не подставляем.
    foreach ($word in $Names.Keys | Sort-Object Length -Descending) {   # «DNS-СЕРВЕР» раньше, чем «СЕРВЕР»
        $all = @($Names[$word] | ForEach-Object { "$_".Trim(' \'.ToCharArray()) } | Where-Object { $_ -and $_ -notmatch '^-|[`"&|<>^%\p{C}]' } | Select-Object -Unique -First 5)
        if (-not $all) { continue }
        $Text = @(foreach ($t in $Text) {
            $part = $t -split '`'   # команды — каждая вторая часть
            for ($i = 1; $i -lt $part.Count; $i += 2) {
                $cmd = $part[$i]; if (-not $cmd.Contains($word)) { continue }
                $part[$i] = @(foreach ($name in $all) {
                    $piece = $cmd.Split([string[]]$word, 'None'); $line = $before = $piece[0]
                    foreach ($p in $piece | Select-Object -Skip 1) {
                        $line += $(if ($before.EndsWith('[')) { $name.Replace(']', ']]') } elseif (($before -split "'").Count % 2 -eq 0) { $name -replace "['‘’‚‛]", '$0$0' } else { Quote $name }) + $p
                        $before += $p
                    }
                    $line
                }) -join '`, `'
            }
            $part -join '`'
        })
    }
    $Text
}

function Send($Line) {
    # Строка JSON в UTF-8 мимо консоли: её кодировка нужна для чтения w32tm, vssadmin и других программ.
    $b = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Line -Depth 7 -Compress) + "`n")
    $o = [Console]::OpenStandardOutput(); $o.Write($b, 0, $b.Length); $o.Flush()
}

# Проверить машину не вышло: вместо результатов одна находка. По ключу offline программа знает, что сравнивать с такой проверкой нечего.
function New-Blank([string]$Name, [string]$OS, [string]$Title, [string[]]$Seen, [string]$Why, [string[]]$Fix, [string]$Url) {
    [pscustomobject]@{ Host = $Name; OS = $OS; When = '{0:dd.MM.yyyy HH:mm}' -f (Get-Date); Took = 0; Facts = @(); Load = $null; Other = @(); Ok = @(); Skipped = @()
        Findings = @([pscustomobject]@{ N = 0; Key = 'offline'; Level = 'crit'; Title = $Title; Seen = @($Seen | Where-Object { $_ }); Why = $Why; Fix = $Fix; Url = $Url; After = '' }) }
}

# ── Уязвимости, которыми уже пользуются ──

function Get-Web([string]$Url, [string]$Post, [int]$Timeout = 30000) {
    # Не Invoke-WebRequest: в 5.1 он не понимает сжатых ответов и просит настроенный Internet Explorer.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072   # TLS 1.2, старые Windows сами его не предлагают
    $q = [Net.WebRequest]::CreateHttp($Url); $q.Timeout = $q.ReadWriteTimeout = $Timeout; $q.AutomaticDecompression = 'GZip, Deflate'; $q.UserAgent = 'it-csl-helper'; $q.Headers.Add('Accept-Language', 'en-US')   # иначе Каталог отвечает на каком придётся языке
    if ($q.Proxy) { $q.Proxy.Credentials = [Net.CredentialCache]::DefaultNetworkCredentials }
    if ($Post) { $b = [Text.Encoding]::UTF8.GetBytes($Post); $q.Method = 'POST'; $q.ContentType = 'application/x-www-form-urlencoded'; $s = $q.GetRequestStream(); $s.Write($b, 0, $b.Length); $s.Close() }
    $r = $q.GetResponse()
    try { (New-Object IO.StreamReader $r.GetResponseStream(), ([Text.Encoding]::UTF8)).ReadToEnd() } finally { $r.Close() }
}

function Get-SystemFiles {
    # Файлы Windows, которые вирусы чаще всего портят или подменяют: EXE-процессы и ядерные DLL из System32.
    # Этот список — и для проверки, и для ремонта, и для репозитория чистых файлов: где-то один раз, где-то в трёх.
    return @('svchost.exe', 'explorer.exe', 'cmd.exe', 'services.exe', 'winlogon.exe', 'csrss.exe', 'taskmgr.exe', 'taskhostw.exe', 'dllhost.exe', 'conhost.exe',
        'ntdll.dll', 'kernel32.dll', 'advapi32.dll', 'gdi32.dll', 'user32.dll', 'shell32.dll', 'ole32.dll', 'jscript.dll', 'KernelBase.dll')
}

function Get-RepoTag {
    # Идентификатор репозитория чистых файлов для этой Windows: сборка и архитектура. Как в Find-Package: сначала 32-разрядная подсистема, потом эта.
    $arch = switch -Regex ("$env:PROCESSOR_ARCHITEW6432 $env:PROCESSOR_ARCHITECTURE") { 'ARM64' { 'arm64'; break } '64' { 'x64'; break } default { 'x86' } }
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    return "win$($cv.CurrentBuildNumber)-$arch"
}

function Get-Threats {
    # Скачивает таблицу: какими уязвимостями пользуются в атаках и с какой сборки они закрыты. Источники открытые, без ключей.
    # Сама Microsoft отмечает атаки не всегда: у CVE-2026-145705 о них сказано только в истории правок. Поэтому список дополняет каталог CISA.
    $from = (Get-Date).AddDays(-400)
    $ask = {
        param($Table, $Filter, $Tail)
        $next = "https://api.msrc.microsoft.com/sug/v2.0/en-US/${Table}?`$filter=$([uri]::EscapeDataString($Filter))$Tail"
        while ($next) { $r = Get-Web $next | ConvertFrom-Json; $r.value; $next = if (-not $Tail) { $r.'@odata.nextLink' } }
    }
    $after = { param($Days) "releaseDate gt $('{0:yyyy-MM-dd}' -f (Get-Date).AddDays(-$Days))T00:00:00Z" }
    $day = { param($Value) if ($Value -is [datetime]) { '{0:yyyy-MM-dd}' -f $Value } else { "$Value".Substring(0, 10) } }
    $null = Get-Web 'https://api.msrc.microsoft.com/sug/v2.0/en-US/vulnerability?$top=1' -Timeout 10000   # нет связи — узнаем сразу
    $list = @(& $ask vulnerability "exploited eq 'Yes' and $(& $after 400)")
    $kev = @(try { Get-Web 'https://raw.githubusercontent.com/cisagov/kev-data/develop/known_exploited_vulnerabilities.csv' | ConvertFrom-Csv | Where-Object { [datetime]$_.dateAdded -gt $from } } catch { })   # без каталога остаётся то, что отметила Microsoft
    $more = @(($kev | Where-Object vendorProject -eq 'Microsoft').cveID | Where-Object { $_ -and $_ -notin $list.cveNumber })
    if ($more) { $list += @(& $ask vulnerability "cveNumber in ('$($more -join "','")') and $(& $after 400)") }
    $cve = [ordered]@{}
    foreach ($v in $list | Sort-Object releaseDate -Descending) {
        $name = "$($v.cveTitle)" -replace '\s*Vulnerability\s*$'; foreach ($i in $Impacts.Keys) { $name = $name -replace " $i`$", ": $($Impacts[$i])" }
        $cve[$v.cveNumber] = [ordered]@{ T = $name; S = "$($v.baseScore)"; D = & $day $v.releaseDate }
    }
    $ids = "cveNumber in ('$($cve.Keys -join "','")')"

    $win = [ordered]@{}   # накопительное обновление Windows закрывает всё, что закрыли прежние, поэтому хватает номера сборки
    $take = {
        param($Rows)
        foreach ($r in $Rows) {
            $d = & $day $r.releaseDate
            foreach ($k in $r.kbArticles) {
                if ("$($k.fixedBuildNumber)" -notmatch '^\d+\.\d+\.(\d{4,})\.(\d+)$') { continue }
                $base = [int]$Matches[1]; $rev = [int]$Matches[2]; $server = [int]($r.product -match 'Server'); $id = "$base $server KB$($k.articleName)"
                if (-not $win[$id]) { $win[$id] = [ordered]@{ B = $base; Srv = $server; U = $rev; K = "KB$($k.articleName)"; D = @{}; Hot = [int]($k.downloadName -match 'Hotpatch'); C = @() } }
                $w = $win[$id]; $w.D[$d]++
                if ($cve.Contains($r.cveNumber) -and $w.C -notcontains $r.cveNumber) { $w.C += $r.cveNumber }
            }
        }
    }
    $os = "(productFamily eq 'Windows' or productFamily eq 'ESU')"   # ESU — платное продление: Windows 10 22H2, Server 2016, а также Exchange 2016 и 2019
    $rows = @(& $ask affectedProduct "$os and $ids"); & $take $rows
    foreach ($b in $rows.baseProductVersion | Select-Object -Unique) { & $take @(& $ask affectedProduct "$os and baseProductVersion eq '$b' and $(& $after 100)" '&$orderby=releaseDate desc&$top=40') }   # самое свежее обновление каждой Windows, даже если атак ещё нет
    foreach ($w in $win.Values) { $w.D = ($w.D.GetEnumerator() | Sort-Object @{ Expression = 'Value'; Descending = $true }, Name | Select-Object -First 1).Name }   # день выпуска: тот, на который приходится больше всего записей

    $net = foreach ($r in & $ask affectedProduct "productFamily eq 'Developer Tools' and $ids" | Where-Object product -like '*.NET Framework*') {
        foreach ($k in $r.kbArticles) { if ("$($k.fixedBuildNumber)" -match '\b(4\.\d+)\.(\d+)') { [ordered]@{ P = $r.platform; V = $Matches[1]; N = $r.product -replace '^.*Framework\s*' -replace '^.*AND\s*'; U = [int]$Matches[2]; K = "KB$($k.articleName)"; D = & $day $r.releaseDate; C = @($r.cveNumber) } } }
    }
    $mail = foreach ($r in & $ask affectedProduct "productFamily eq 'Server Software' and $ids" | Where-Object product -like '*Exchange*') {
        $k = @($r.kbArticles)[0]; [ordered]@{ P = $r.product; F = "$($k.fixedBuildNumber)"; K = "$(if ($k) { "KB$($k.articleName)" })"; D = & $day $r.releaseDate; C = @($r.cveNumber) }
    }
    $share = foreach ($r in & $ask affectedProduct "productFamily eq 'Microsoft Office' and $ids" | Where-Object product -match 'SharePoint.*(2016|2019|Subscription)') {
        $k = @($r.kbArticles); if ("$($k[0].fixedBuildNumber)" -match '^16(\.\d+){3}$') { [ordered]@{ P = $r.product; F = "$($k[0].fixedBuildNumber)"; K = ($k | ForEach-Object { "KB$($_.articleName)" }) -join ', '; D = & $day $r.releaseDate; C = @($r.cveNumber) } }
    }
    $guard = foreach ($r in & $ask affectedProduct "productFamily eq 'System Center' and $ids" | Where-Object product -match 'Malware Protection Engine|Antimalware Platform|^Windows Defender$') {   # 1.1.… — ядро, 4.18.… — сама программа
        foreach ($k in $r.kbArticles) { if ("$($k.fixedBuildNumber)" -match '^\d+(\.\d+){3}$') { [ordered]@{ V = "$($k.fixedBuildNumber)"; D = & $day $r.releaseDate; C = @($r.cveNumber) } } }
    }
    $sql = @(try {   # SQL Server: последнее обновление безопасности каждой версии. Версий и ветвей восемь, поэтому берём свежие уязвимости и смотрим, чем их закрыли в каждой
        $late = @((& $ask affectedProduct "productFamily eq 'SQL Server' and $(& $after 200)" '&$orderby=releaseDate desc&$top=15').cveNumber | Select-Object -Unique | Select-Object -First 8)
        $rows = @(if ($late) { & $ask affectedProduct "cveNumber in ('$($late -join "','")')" }) | ForEach-Object { $r = $_; foreach ($k in $r.kbArticles) { if ("$($k.fixedBuildNumber)" -match '^1[4-9](\.\d+){3}$') { [pscustomobject]@{ V = [version]"$($k.fixedBuildNumber)"; K = "KB$($k.articleName)"; D = & $day $r.releaseDate } } } }
        $rows | Group-Object { "$($_.V.Major) $($_.V.Build -ge 3000)" } | ForEach-Object { $x = @($_.Group | Sort-Object V)[-1]; [ordered]@{ V = "$($x.V)"; K = $x.K; D = $x.D } }
    } catch { })
    $edge = @(foreach ($c in @(($kev | Where-Object product -like '*Chromium*').cveID)) {   # Edge из Chromium: первая безопасная версия каждого канала. В каталог попадают и старые дыры, поэтому берём ту, что закрыта последней
        , @(& $ask affectedProduct "productFamily eq 'Browser' and cveNumber eq '$c'" | ForEach-Object { $r = $_; foreach ($k in $r.kbArticles) { if ("$($k.fixedBuildNumber)" -match '^\d+(\.\d+){3}$') { [ordered]@{ V = "$($k.fixedBuildNumber)"; C = $c; D = & $day $r.releaseDate } } } })
    }) | Where-Object { $_ } | Sort-Object { ($_ | ForEach-Object { [version]$_.V } | Measure-Object -Maximum).Maximum } | Select-Object -Last 1
    $office = @(try {   # выпуски Office по каналам обновления: сборка, день выпуска, конец поддержки
        foreach ($c in (Get-Web 'https://clients.config.office.net/releases/v1.0/OfficeReleases' | ConvertFrom-Json)) {
            $id = "$(@($c.officeVersions)[0].cdnBaseUrl)" -replace '^.*/'; if ($id -and $c.channelId -ne 'BetaChannel') { [ordered]@{ Id = $id; N = $c.channelId; V = @($c.officeVersions | Select-Object -First 30 | ForEach-Object { "$($_.buildVersion) $(& $day $_.availabilityDate) $(& $day $_.endOfSupportDate)" }) } }
        }
    } catch { })
    $ssu = @(try { Get-StackList } catch { })
    $new = @(foreach ($a in $AppFixes) { foreach ($k in $kev | Where-Object { [datetime]$_.dateAdded -gt $TablesChecked -and "$($_.vendorProject):$($_.product)" -match $a.kev }) { [ordered]@{ N = $a.name; C = $k.cveID; D = $k.dateAdded } } })
    [ordered]@{ Date = '{0:yyyy-MM-dd}' -f (Get-Date); Cve = $cve; Win = @($win.Values); Net = @($net); Exch = @($mail); Share = @($share); Edge = @($edge); Office = $office; Guard = @($guard); Sql = $sql; Ssu = $ssu; New = $new } | ConvertTo-Json -Depth 6 -Compress
}

function Get-Table {   # свежая таблица, а без интернета — та, что лежит в программе. Fresh — таблица сегодняшняя, Why — почему нет
    $text = $Threats; $why = ''
    if (-not $text -or ($text | ConvertFrom-Json).Date -ne '{0:yyyy-MM-dd}' -f (Get-Date)) { try { $text = Get-Threats } catch { $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }; $why = "$($e.Message)".Trim() } }
    if (-not $text) { throw "Таблица уязвимостей не скачалась с api.msrc.microsoft.com: $why" }
    [pscustomobject]@{ Text = $text; T = $text | ConvertFrom-Json; Fresh = -not $why; Why = $why }
}

function Set-Table([string]$Script, [string]$Table) {   # вписать таблицу в текст diag.ps1. Кириллица и кавычки уходят в \u0000, чтобы строка не зависела от кодировки
    $i = $Script.IndexOf("`n`$Threats = '"); $j = $Script.IndexOf("`n", $i + 1); if ($i -lt 0) { throw 'В diag.ps1 нет строки $Threats' }
    $Script.Substring(0, $i + 1) + "`$Threats = '" + [regex]::Replace($Table, "[^\x20-\x7E]|'", { '\u{0:x4}' -f [int][char]$args[0].Value }) + "'" + $Script.Substring($j)
}

function Get-Safe([string]$Have, [string]$Fixed) {
    # С какой версии программа безопасна. У веток она своя, «128.3.1 131.0.2»: берём самую похожую на ту, что стоит, а если такой нет — последнюю.
    # «9.0.116-9.0.117» касается только версий от первой до второй. Стоит другая — пусто.
    $p = @($Have -split '[^\d]+' | Where-Object { $_ } | ForEach-Object { [long]$_ }); $all = @($Fixed -split '\s+' | Where-Object { $_ -match '^\d+(\.\d+){1,3}(-\d+(\.\d+){1,3})?$' }); if (-not $all -or -not $p) { return }
    if ($Fixed -match '-') { $v = [version]"$($p[0]).$([long]$p[1]).$([long]$p[2]).$([long]$p[3])"; foreach ($r in $all) { $from, $to = $r -split '-'; if ($v -ge [version]$from -and $v -lt [version]$to) { return $to } }; return }
    $all | Sort-Object @{ Expression = { $n = 0; foreach ($x in $_ -split '\.') { if ($n -lt $p.Count -and [long]$x -eq $p[$n]) { $n++ } else { break } }; $n }; Descending = $true }, @{ Expression = { [version]$_ }; Descending = $true } | Select-Object -First 1
}

function Get-TomcatVersion([string]$Folder) {   # номер версии Tomcat записан только внутри его библиотеки, это обычный zip
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem; $z = [IO.Compression.ZipFile]::OpenRead("$Folder\lib\catalina.jar")
        try { $r = New-Object IO.StreamReader $z.GetEntry('org/apache/catalina/util/ServerInfo.properties').Open(); $text = $r.ReadToEnd(); $r.Dispose() } finally { $z.Dispose() }
        if ($text -match 'server\.number=(\d+\.\d+\.\d+)') { $Matches[1] }
    } catch { }
}

function Get-Support {   # строка из $WindowsEnd для этой Windows: до какого дня заплатки выходят для всех и до какого продаётся продление
    $v = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; $type = if ("$($v.InstallationType)" -eq 'Client') { 'pc' } else { 'srv' }
    $WindowsEnd | Where-Object { $_.build -eq $v.CurrentBuildNumber -and $_.type -eq $type -and $v.EditionID -match $_.edition } | Select-Object -First 1
}

function Test-Esu {   # есть ли продление Windows 10: ключ организации на этот год, Windows 365 или подписка владельца компьютера
    $key = @{ '2026-10-13' = 'f520e45e-7413-4a34-a497-d2765967d094'; '2027-10-12' = '1043add5-23b1-4afb-9a0f-64343c8f3f8d'; '2028-10-10' = '83d49986-add3-41d7-ba33-87c7bfb5c0fb' }   # одни у всех: learn.microsoft.com/windows/whats-new/enable-extended-security-updates
    $today = '{0:yyyy-MM-dd}' -f (Get-Date); $year = $key.Keys | Where-Object { $_ -ge $today } | Sort-Object | Select-Object -First 1
    if ($year -and (Get-CimInstance SoftwareLicensingProduct -Filter "ID='$($key[$year])' and LicenseStatus=1" -ErrorAction SilentlyContinue)) { return $true }
    if ((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SoftwareProtectionPlatform\ESU' -ErrorAction SilentlyContinue).Win10CommercialW365ESUEligible -eq 1) { return $true }
    [bool](Get-ChildItem Registry::HKEY_USERS -ErrorAction SilentlyContinue | Where-Object PSChildName -match '^S-1-(5-21|12-1)-[\d-]+$' | ForEach-Object { Get-ItemProperty "Registry::$($_.Name)\Software\Microsoft\Windows NT\CurrentVersion\Windows\ConsumerESU" -ErrorAction SilentlyContinue } | Where-Object ESUEligibility -in 3, 5, 11, 12, 13)
}

function Get-StackList {   # новые версии стека обслуживания, которые Microsoft выпускает отдельно: сейчас только для Server 2016. У более новых Windows он внутри накопительного обновления
    $seen = @{}; $web = Get-Web "https://api.msrc.microsoft.com/sug/v2.0/en-US/affectedProduct?`$filter=$([uri]::EscapeDataString("cveNumber eq 'ADV990001'"))" | ConvertFrom-Json
    foreach ($r in $web.value) { foreach ($k in $r.kbArticles) { if ("$($k.fixedBuildNumber)" -match '^\d+\.\d+\.(\d+)\.(\d+)$' -and -not $seen[$Matches[1]]) { $seen[$Matches[1]] = 1; [ordered]@{ B = [int]$Matches[1]; U = [int]$Matches[2]; K = "KB$($k.articleName)" } } } }
}

function Get-Stack($Rows) {   # KB стека обслуживания, если он у этой Windows старый: без нового накопительное обновление не встанет
    $row = @($Rows | Where-Object B -eq ([Environment]::OSVersion.Version.Build))[0]; if (-not $row) { return }
    $own = Get-ChildItem "$env:windir\servicing\Version" -ErrorAction SilentlyContinue | Where-Object Name -match '^\d+(\.\d+){3}$' | ForEach-Object { [version]$_.Name } | Sort-Object | Select-Object -Last 1
    if ($own -and $own.Revision -lt $row.U) { $row.K }
}

function Get-Exposure($T) {
    # Что из таблицы открыто на этом компьютере и чем закрыть. Из этого получаются находки проверки и страница «Обновления».
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; $server = [int]("$($cv.InstallationType)" -ne 'Client'); $base = [int]$cv.CurrentBuildNumber; $rev = [int]$cv.UBR
    $odd = { param($d) $x = [datetime]$d; -not ("$($x.DayOfWeek)" -eq 'Tuesday' -and $x.Day -in 8..14) }   # плановые обновления выходят во второй вторник месяца
    $mine = @($T.Win | Where-Object { $_.B -eq $base -and $_.Srv -eq $server } | Sort-Object U); $hot = @($mine | Where-Object Hot | ForEach-Object U)
    $line = if ($rev -in $hot) { @($mine | Where-Object Hot) } else { @($mine | Where-Object { -not $_.Hot }) }   # «горячие» обновления Server 2025 и Enterprise нумеруются отдельно
    $last = $line | Select-Object -Last 1; $iis = [bool](Get-Service W3SVC -ErrorAction SilentlyContinue)
    $all = foreach ($id in $mine | ForEach-Object C | Select-Object -Unique) {
        $by = @($mine | Where-Object { $_.C -contains $id }); $c = $T.Cve.$id; $shut = @($by | Where-Object { $rev -ge $_.U -and (-not $_.Hot -or $rev -in $hot) })
        $fix = @($by | Where-Object { $_.Hot -eq [int]($rev -in $hot) })[0]; if (-not $fix) { $fix = $by[0] }
        [pscustomobject]@{ Id = $id; Name = $c.T; Score = $c.S; Day = $c.D; Open = -not $shut; By = $fix.K; Odd = & $odd $fix.D; Note = "$(if ($c.T -match 'Internet Information Services' -and -not $iis) { 'IIS здесь не установлен' })" }
    }
    $out = [ordered]@{ Date = $T.Date; System = "$base.$rev"; Known = [bool]$mine; Cve = @($all | Sort-Object Day -Descending); Last = $null; End = $null; Net = $null; Exchange = $null; SharePoint = $null; Office = $null; Defender = $null; Sql = @(); Apps = @() }
    if ($last) { $out.Last = [ordered]@{ Kb = $last.K; Build = "$base.$($last.U)"; Day = $last.D; Odd = & $odd $last.D; Have = $rev -ge $last.U; Stack = "$(Get-Stack $T.Ssu)"; Before = '' } }
    $end = Get-Support
    if ($end -and $last -and $last.D -gt $end.end) {   # заплатка вышла уже после конца поддержки: без продления ESU Windows её не примет
        $paid = [bool]$end.esu -or $base -lt 22000   # в Windows 11 заплатки у всех редакций общие и ставятся и после срока, просто Windows их не предлагает
        $free = @($line | Where-Object D -le $end.end)[-1]; if (-not $free -and $end.last) { $free = [pscustomobject]@{ K = $end.last; U = [int]$end.rev; D = $end.end } }   # последнее обновление, которое получали все
        $late = if ($paid -and $free -and $rev -lt $free.U) { [ordered]@{ Kb = $free.K; Build = "$base.$($free.U)"; Day = $free.D } } else { $null }   # без else пустота ушла бы в JSON как {}
        if ($base -eq 19045 -and ($rev -gt [int]$end.rev -or (Test-Esu))) { if ($late) { $out.Last.Before = $late.Kb } }   # сборка новее последней для всех — заплатки сюда уже ставятся. С продлением они требуют обновления от июля 2025 или новее
        else { $out.End = [ordered]@{ Day = $end.end; Paid = $paid; Free = $late } }
    }

    # .NET Framework: отдельное обновление, в накопительное Windows не входит. Судим по самой новой версии его файлов.
    $name = if ($server) { "$($cv.ProductName)" -replace '^.*?(Windows Server \d{4}( R2)?).*$', '$1' } else { "Windows 1\d Version $(if ($cv.DisplayVersion) { $cv.DisplayVersion } else { $cv.ReleaseId })" }
    $files = foreach ($f in 'Framework', 'Framework64', 'FrameworkArm64') { Get-ChildItem "$env:windir\Microsoft.NET\$f\v4.0.30319" -Filter *.dll -ErrorAction SilentlyContinue | Where-Object Name -match '^(System|webengine4|clr|mscor)' | ForEach-Object { $v = $_.VersionInfo; if ($v.FileMajorPart -eq 4 -and $v.FileMinorPart -in 6, 7, 8) { New-Object version $v.FileMajorPart, $v.FileMinorPart, $v.FileBuildPart } } }
    $files = $files | Sort-Object | Select-Object -Last 1
    $full = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' -ErrorAction SilentlyContinue).Release; $kind = if ($full -ge 533320) { '4.8.1' } elseif ($full -ge 528040) { '4.8' } elseif ($full -ge 461808) { '4.7.2' } elseif ($full -ge 461308) { '4.7.1' } elseif ($full -ge 460798) { '4.7' } else { '4.6.2' }
    $rows = @($T.Net | Where-Object { $_.P -match "^$name`$" -and $kind -in ($_.N -split '/') -and $files -and [version]"$($_.V).0" -ge [version]"$($files.Major).$($files.Minor).0" } | Sort-Object U)
    if ($rows) {   # у Server 2016 с .NET до 4.7.2 исправление лежит в самом накопительном обновлении Windows: тогда нужно последнее из них
        $r = $rows[-1]; $late = @($rows | Where-Object { $files -lt [version]"$($_.V).$($_.U)" })
        $out.Net = [ordered]@{ Name = ".NET Framework $kind"; Have = "$files"; Need = "$($r.V).$($r.U)"; Kb = $(if ($r.K -in $mine.K) { $last.K } else { $r.K }); Day = $(if ($r.K -in $mine.K) { $last.D } else { $r.D }); Open = [bool]$late; Cve = @($late | ForEach-Object C | Select-Object -Unique) }
    }

    $ex = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\ExchangeServer\v15\Setup' -ErrorAction SilentlyContinue
    if ($ex) {
        $exe = Get-Item "$($ex.MsiInstallPath)\bin\ExSetup.exe" -ErrorAction SilentlyContinue; $v = if ($exe) { [version]("{0}.{1}.{2}.{3}" -f $exe.VersionInfo.FileMajorPart, $exe.VersionInfo.FileMinorPart, $exe.VersionInfo.FileBuildPart, $exe.VersionInfo.FilePrivatePart) } else { [version]"$($ex.MsiProductMajor).$($ex.MsiProductMinor).$($ex.MsiBuildMajor).$($ex.MsiBuildMinor)" }
        $own = @($T.Win | Where-Object B -eq $v.Build) + @($T.Exch | Where-Object { $_.F -match '^\d+\.\d+\.(\d+)\.(\d+)$' -and [int]$Matches[1] -eq $v.Build } | ForEach-Object { $_.F -match '\.(\d+)$' | Out-Null; [pscustomobject]@{ U = [int]$Matches[1]; K = $_.K; D = $_.D; C = $_.C } }) | Sort-Object U
        $bare = @($T.Exch | Where-Object { -not $_.F -and $_.P -like "*$(switch ($v.Build) { 2507 { '2016' } { $_ -in 1544, 1748 } { '2019' } default { 'Subscription' } })*" })   # заплатки ещё нет
        $need = @($own)[-1]; $out.Exchange = [ordered]@{ Have = "$v"; Kb = $need.K; Day = $need.D; Open = [bool]($need -and $v.Revision -lt $need.U); Cve = @($own | Where-Object { $v.Revision -lt $_.U } | ForEach-Object C | Select-Object -Unique); Bare = @($bare | ForEach-Object C); Guard = "$((Get-Service MSExchangeMitigation -ErrorAction SilentlyContinue).Status)" -eq 'Running' }
    }

    $dll = Get-Item "$env:CommonProgramFiles\Microsoft Shared\Web Server Extensions\16\ISAPI\Microsoft.SharePoint.dll" -ErrorAction SilentlyContinue
    if ($dll) {
        $i = $dll.VersionInfo; $v = New-Object version $i.FileMajorPart, $i.FileMinorPart, $i.FileBuildPart, $i.FilePrivatePart; $kind = if ($v.Build -lt 9000) { '2016' } elseif ($v.Build -lt 12000) { '2019' } else { 'Subscription' }
        $own = @($T.Share | Where-Object P -like "*$kind*" | Sort-Object { [version]$_.F }); $late = @($own | Where-Object { $v -lt [version]$_.F })
        $out.SharePoint = [ordered]@{ Have = "$v"; Need = $own[-1].F; Kb = $own[-1].K; Day = $own[-1].D; Open = [bool]$late; Cve = @($late | ForEach-Object C | Select-Object -Unique) }
    }

    $m = try { Get-MpComputerStatus -ErrorAction Stop } catch { $null }
    if ($m.AMServiceEnabled -and $m.AMEngineVersion -match '^1\.' -and $m.AMProductVersion -match '^4\.') {   # стоит другой антивирус — Defender выключен
        $late = @($T.Guard | Where-Object { [version]$_.V -gt [version]$(if ($_.V -like '1.*') { $m.AMEngineVersion } else { $m.AMProductVersion }) } | Sort-Object { [version]$_.V })
        $need = foreach ($k in '4.*', '1.*') { $x = @($T.Guard | Where-Object V -like $k | Sort-Object { [version]$_.V })[-1]; if ($x) { "$(if ($k -eq '1.*') { 'ядро ' })$($x.V)" } }
        $out.Defender = [ordered]@{ Have = "$($m.AMProductVersion), ядро $($m.AMEngineVersion)"; Need = $need -join ', '; Open = [bool]$late; Engine = [bool]($late.V -like '1.*'); Platform = [bool]($late.V -like '4.*'); Cve = @($late | ForEach-Object C | Select-Object -Unique) }
    }

    $u = 'Microsoft\Windows\CurrentVersion\Uninstall\*'
    $have = @(Get-ItemProperty (@("HKLM:\SOFTWARE\$u", "HKLM:\SOFTWARE\WOW6432Node\$u") + @(Get-ChildItem Registry::HKEY_USERS -ErrorAction SilentlyContinue | Where-Object PSChildName -match '^S-1-5-21-[\d-]+$' | ForEach-Object { "Registry::$($_.Name)\SOFTWARE\$u" })) -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and $_.DisplayVersion } | ForEach-Object { [pscustomobject]@{ Name = "$($_.DisplayName)"; Version = "$($_.DisplayVersion)" } })
    $live = @(foreach ($s in Get-CimInstance Win32_Service | Where-Object PathName -match '\\(httpd|tomcat\d+|Serv-U)\.exe') {   # версия самих файлов: запись об установке после обновления файлами остаётся старой
        if ($s.PathName -notmatch '^"?(.+?\\(?:httpd|tomcat\d+|Serv-U)\.exe)') { continue }; $f = Get-Item -LiteralPath $Matches[1] -ErrorAction SilentlyContinue; if (-not $f) { continue }
        if ($f.Name -like 'tomcat*') { $v = Get-TomcatVersion (Split-Path $f.DirectoryName); if ($v) { [pscustomobject]@{ Name = 'Apache Tomcat'; Version = $v } } }
        else { [pscustomobject]@{ Name = $(if ($f.Name -eq 'httpd.exe') { 'Apache HTTP Server' } else { 'Serv-U' }); Version = "$($f.VersionInfo.ProductVersion)" -replace ',\s*', '.' } }
    })
    foreach ($n in $live.Name | Select-Object -Unique) { $have = @($have | Where-Object Name -notlike "$n*") }; $have += $live
    $php = @("$env:SystemDrive\php*\php.exe", "$env:SystemDrive\xampp\php\php.exe", "$env:ProgramFiles\PHP\*\php.exe", "${env:ProgramFiles(x86)}\PHP\*\php.exe") + @(Get-Content "$env:windir\System32\inetsrv\config\applicationHost.config" -ErrorAction SilentlyContinue | Select-String 'fullPath="([^"]+)\\php-cgi\.exe"' -AllMatches | ForEach-Object Matches | ForEach-Object { "$([Environment]::ExpandEnvironmentVariables($_.Groups[1].Value))\php.exe" })
    $sccm = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\SMS\Setup' -ErrorAction SilentlyContinue).'Full Version'; if ("$sccm" -match '^\d+(\.\d+){1,3}$') { $have += [pscustomobject]@{ Name = 'Configuration Manager'; Version = "$([version]$sccm)" } }
    foreach ($f in Get-Item $php -ErrorAction SilentlyContinue | Sort-Object FullName -Unique) { $have += [pscustomobject]@{ Name = 'PHP'; Version = "$($f.VersionInfo.ProductVersion)" } }
    $key = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server'; $sql = Get-ItemProperty "$key\Instance Names\SQL" -ErrorAction SilentlyContinue
    $out.Sql = @(foreach ($i in $sql.PSObject.Properties | Where-Object Name -notlike 'PS*') {
        $p = Get-ItemProperty -LiteralPath "$key\$($i.Value)\Setup" -ErrorAction SilentlyContinue; if ("$($p.PatchLevel) $($p.Version)" -notmatch '\d+(\.\d+){2,3}') { continue }; $v = [version]$Matches[0]
        $n = "SQL Server $(@($SqlEnd | Where-Object major -eq $v.Major)[0].name)$(if ($i.Name -ne 'MSSQLSERVER') { ", экземпляр $($i.Name)" })"; $have += [pscustomobject]@{ Name = $n; Version = "$v" }
        $r = @($T.Sql | Where-Object { $x = [version]$_.V; $x.Major -eq $v.Major -and ($x.Build -ge 3000) -eq ($v.Build -ge 3000) })[0]   # у каждой версии две ветви: только заплатки (GDR) и накопительные обновления (CU)
        if ($r) { [ordered]@{ Name = $n; Have = "$v"; Need = $r.V; Kb = $r.K; Day = $r.D; Late = $v -lt [version]$r.V } }
    })
    $list = @($AppFixes | Select-Object name, match, fixed, cve, url); if ($T.Edge) { $list += [pscustomobject]@{ name = 'Microsoft Edge'; match = '^Microsoft Edge$'; fixed = $T.Edge.V -join ' '; cve = @($T.Edge)[0].C; url = 'https://www.microsoft.com/edge/business/download' } }
    $out.Apps = @(foreach ($h in $have | Sort-Object Name, Version -Unique) {
        $rows = @($list | Where-Object { $h.Name -match $_.match }); if (-not $rows -or $h.Version -notmatch '\d+(\.\d+){1,3}') { continue }; $v = [version]$Matches[0]
        $bad = @($rows | Where-Object { $x = Get-Safe $h.Version $_.fixed; $x -and $v -lt [version]$x } | Sort-Object { [version](Get-Safe $h.Version $_.fixed) }); $show = @(if ($bad) { $bad } else { $rows[0] }); $a = $show[-1]
        [ordered]@{ Name = $h.Name; Have = $h.Version; Need = "$(Get-Safe $h.Version $a.fixed)"; Cve = @($show.cve) -join ', '; Url = $a.url; Open = [bool]$bad; New = @($T.New | Where-Object N -in $rows.name | ForEach-Object C | Select-Object -Unique) }
    })

    $c2r = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction SilentlyContinue
    if ("$($c2r.VersionToReport)" -match '^16\.0\.(\d+\.\d+)$') {   # Office, который обновляется сам
        $v = [version]$Matches[1]; $ch = $T.Office | Where-Object Id -eq ("$($c2r.UpdateChannel)$(if (-not $c2r.UpdateChannel) { $c2r.CDNBaseUrl })" -replace '/+$' -replace '^.*/') | Select-Object -First 1
        $all = @($ch.V | ForEach-Object { $x = $_ -split ' '; if ($x[0] -match '^\d+(\.\d+){1,3}$') { [pscustomobject]@{ V = [version]$x[0]; D = $x[1]; End = $x[2] } } } | Sort-Object V)
        $next = @($all | Where-Object { $_.V -gt $v }); $same = @($next | Where-Object { $_.V.Major -eq $v.Major }); $live = $all | Where-Object { $_.V.Major -eq $v.Major -and $_.End -notlike '0001*' -and $_.End -gt $T.Date }
        if ($live) { $next = $same }   # у корпоративных каналов несколько ветвей сразу, и каждая получает исправления
        if ($all) { $out.Office = [ordered]@{ Name = "Office $($ch.N)"; Have = "$v"; Last = "$($all[-1].V)"; Since = "$(if ($next) { @($next | Sort-Object D)[0].D })" } }
    }
    $out
}

# ═══ ПРОВЕРКА ОДНОГО КОМПЬЮТЕРА ═══

function Invoke-Diagnosis([double]$Days, [int]$Seconds) {
    $ErrorActionPreference = 'Stop'
    $now = Get-Date
    $found = New-Object Collections.Generic.List[object]
    $ok = New-Object Collections.Generic.List[string]
    $skipped = New-Object Collections.Generic.List[string]
    $state = @{ load = $null; other = @(); updated = $null }   # общее для проверок: у каждой своя область видимости
    $since = "TimeCreated[timediff(@SystemTime) <= $([long]($Days * 86400000))]"
    $span = if ($Days -ge 1) { "$([math]::Round($Days)) дн." } elseif ($Days * 24 -ge 2) { "$([math]::Round($Days * 24)) ч" } else { "$([math]::Ceiling($Days * 1440)) мин." }

    function Found([hashtable]$f) {
        if ($Live) { Send @{ Found = $f.title; Level = $f.level } }
        $into = @{ 'ДОМЕН' = $domain; 'DNS-СЕРВЕР' = $net.dns }; if ($f.put) { foreach ($word in $f.put.Keys) { if ($f.put[$word]) { $into[$word] = $f.put[$word] } } }
        $found.Add([pscustomobject]@{ N = $found.Count; Key = $f.key; Level = $f.level; Title = $f.title; Seen = @($f.seen | Where-Object { $_ })
            Why = $f.why; Fix = @(Set-Names @($f.fix | Where-Object { $_ }) $into); Url = "$($f.url)"; After = $(if ($f.ContainsKey('cause')) { $f.cause } else { $CausedBy[$f.key] }) })   # пока ключи возможных причин, в конце — заголовок найденной
    }
    function Check([string]$Name, [scriptblock]$Do) {
        # Сбой одной проверки не мешает остальным, а попадает в раздел «Не проверено».
        $n = $found.Count; if ($Live) { Send @{ Step = $Name } }
        try { $out = & $Do; if ($found.Count -eq $n -and $out -notcontains $NA) { $ok.Add($Name) } } catch { $skipped.Add("${Name}: $("$($_.Exception.Message)".Trim())") }
    }
    function When($d) { if ($d.Date -eq $now.Date) { 'сегодня в {0:HH:mm}' -f $d } else { '{0:dd.MM} в {0:HH:mm}' -f $d } }
    function Day($d) { '{0:dd.MM.yyyy}' -f [datetime]$d }
    function Often($n, $d) { if ($n -gt 1) { "$(Times $n), последний $(When $d)" } else { When $d } }
    function Times($n) { if ($n % 10 -in 2, 3, 4 -and $n % 100 -notin 12, 13, 14) { "$n раза" } else { "$n раз" } }

    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    try {   # без WMI не узнать почти ничего. Зависшая служба не отвечает вовсе, поэтому первый вопрос задаём из отдельного потока
        $ask = [powershell]::Create().AddScript('Get-CimInstance Win32_OperatingSystem')
        if (-not $ask.BeginInvoke().AsyncWaitHandle.WaitOne(60000)) { throw 'Служба не ответила за минуту' }
        $os = Get-CimInstance Win32_OperatingSystem
        $cs = Get-CimInstance Win32_ComputerSystem
        $services = @(Get-CimInstance Win32_Service)
    } catch {
        return New-Blank $env:COMPUTERNAME "Windows, сборка $($cv.CurrentBuildNumber).$($cv.UBR)" 'Служба WMI не работает' "$($_.Exception.Message)".Trim() `
            'Через WMI Windows рассказывает о себе. Без неё слепнут мониторинг и программы копирования, не работают фильтры групповых политик и почти все проверки этого отчёта.' `
            'Перезапустите службу: `Restart-Service Winmgmt -Force`. Не останавливается: перезагрузите компьютер.',
            'Служба отключена: `Set-Service Winmgmt -StartupType Automatic; Start-Service Winmgmt`.',
            'Не помогло: проверьте хранилище, `winmgmt /verifyrepository`. Повреждено (inconsistent): `winmgmt /salvagerepository`, затем перезагрузите компьютер.',
            'Папку Repository не удаляйте: вместе с ней пропадут данные установленных программ и ролей.' 'https://learn.microsoft.com/en-us/windows/win32/wmisdk/winmgmt'
    }
    $isPC = $os.ProductType -eq 1; $isDC = $os.ProductType -eq 2
    $isVM = "$($cs.Manufacturer) $($cs.Model)" -match 'Virtual|VMware|KVM|QEMU|Xen|HVM|Standard PC|Parallels|Nutanix|Bochs|OpenStack|Amazon EC2|Google Compute'
    $domain = if ($cs.PartOfDomain) { $cs.Domain }
    $up = $now - $os.LastBootUpTime
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $admin) { $skipped.Add('Скрипт запущен без прав администратора: SMART, часть журналов и служб недоступны. Запустите от имени администратора.') }

    $diskName = @{}; $removable = @{}
    try {
        foreach ($d in Get-Disk) {
            $diskName[[int]$d.Number] = "диск $($d.Number) ($("$($d.FriendlyName)".Trim()), $($d.BusType))"
            if ("$($d.BusType)" -in 'USB', 'SD', 'MMC', 'File Backed Virtual') { $removable[[int]$d.Number] = $true }
        }
    } catch { $skipped.Add("Список дисков: $($_.Exception.Message)") }

    # ── Нагрузка: первой, чтобы остальные проверки не искажали замер ──
    Check 'Нагрузка: процессор, память, диск' {
        $state.load = $l = Measure-Load $Seconds $cs.NumberOfLogicalProcessors
        $total = $os.TotalVisibleMemorySize * 1KB; $free = $os.FreePhysicalMemory * 1KB
        $commit = 100 * (1 - $os.FreeVirtualMemory / $os.TotalVirtualMemorySize)
        $byCpu = @($l.Apps | Sort-Object Cpu -Descending | Select-Object -First 3)
        $byRam = @($l.Apps | Sort-Object Ram -Descending | Select-Object -First 3)
        $byIo = @($l.Apps | Sort-Object Io -Descending | Select-Object -First 3)

        if ($l.Cpu -ge 90) {
            $top = $byCpu[0]
            Found @{ key = 'cpu'; level = 'warn'; title = 'Процессор загружен почти полностью'; url = $MSPerf
                seen = "За $Seconds с загрузка в среднем $([math]::Round($l.Cpu))%", "Больше всех: $(($byCpu | ForEach-Object { "$($_.Name) $(Format-Number $_.Cpu)%" }) -join ', ')",
                    "$(if ($top.Name -eq 'svchost') { "Службы внутри svchost: $((($services | Where-Object ProcessId -eq $top.Id).Name) -join ', ')" })"
                why = 'Остальным программам не хватает времени процессора, всё работает рывками.'
                fix = "$(if ($ProcessHints[$top.Name]) { "$($top.Name): $($ProcessHints[$top.Name])." })",
                    'Проверьте, держится ли нагрузка минутами: `resmon`, вкладка «ЦП».', 'Перезапустите или обновите эту программу. Незнакомый процесс проверьте антивирусом.' }
        }
        if ($free -lt [math]::Min($total * 0.1, 4GB) -or $commit -ge 85) {
            $rest = [math]::Min($total / 2, [math]::Max(4GB, $total / 10))   # сколько памяти SQL Server должен оставить системе
            Found @{ key = 'ram-low'; level = $(if ($free -lt 500MB -or $commit -ge 95) { 'crit' } else { 'warn' }); title = 'Не хватает оперативной памяти'; url = $MSPerf
                seen = "Свободно $(Format-Size $free) из $(Format-Size $total), вместе с файлом подкачки занято $([math]::Round($commit))%",
                    "Больше всех: $(($byRam | ForEach-Object { "$($_.Name)$(if ($_.Count -gt 1) { " (процессов: $($_.Count))" }) $(Format-Size $_.Ram)" }) -join ', ')"
                why = 'Windows сбрасывает память на диск, и всё начинает тормозить.'
                fix = 'Перезапустите программу, которая занимает больше всех. Память снова растёт: это утечка, обновите программу.',
                    $(if ($byRam.Name -contains 'sqlservr') { "SQL Server по умолчанию забирает всю память. Оставьте системе $(Format-Size $rest): ``EXEC sp_configure 'show advanced options', 1; RECONFIGURE; EXEC sp_configure 'max server memory', $([math]::Floor(($total - $rest) / 1MB)); RECONFIGURE``. Рядом работает другая тяжёлая программа, например 1С: дайте SQL ещё меньше." }),
                    $(if ($isPC -and $total -lt 9GB) { "На ПК всего $(Format-Size $total). Для Windows 11 с браузером и офисом нужно 16 ГБ." } else { 'Программа ведёт себя нормально, а памяти мало: добавьте ОЗУ.' }) }
        }
        foreach ($d in $l.Disks | Where-Object { $_.Count -ge 30 -and $_.Ms -gt 25 -and $_.Busy -ge 50 }) {
            Found @{ key = 'slow-disk'; level = $(if ($d.Ms -gt 50) { 'crit' } else { 'warn' }); title = 'Диск отвечает слишком медленно'; url = $MSPerf
                seen = "$($diskName[$d.Number]): ответ $([math]::Round($d.Ms)) мс (норма до 25), занят на $([math]::Round($d.Busy))%",
                    "Больше всех читают и пишут: $(($byIo | ForEach-Object { "$($_.Name) $(Format-Size $_.Io)/с" }) -join ', ')"
                why = 'Программы ждут диск, даже если процессор и память свободны.'
                fix = 'Посмотрите, что нагружает диск: `resmon`, вкладка «Диск». Чаще всего это антивирус, резервная копия, обновления или индексация.',
                    'Проверьте SMART и кабель: умирающий диск тоже отвечает медленно.',
                    $(if ($isVM) { 'ВМ: проверьте хранилище хоста и старые снимки ВМ.' } else { 'Жёсткий диск замените на SSD. Для старого ПК это самое заметное ускорение.' }) }
        }
    }

    # ── Диски ──
    Check 'Место на дисках' {
        foreach ($v in Get-CimInstance Win32_Volume -Filter 'DriveType=3' | Where-Object { $_.Capacity -gt 2GB -and $_.Name -notlike '\\?\*' -and $_.Label -notmatch 'recovery|восстанов|reserved|зарезерв' }) {
            $gb = $v.FreeSpace / 1GB; $pct = 100 * $v.FreeSpace / $v.Capacity
            $level = if ($pct -lt 5 -and $gb -lt 20) { 'crit' } elseif (($pct -lt 10 -and $gb -lt 100) -or ($pct -lt 20 -and $gb -lt 20)) { 'warn' } else { continue }
            $fix = @()
            if ($v.DriveLetter -eq $env:SystemDrive) {
                $watch = [Diagnostics.Stopwatch]::StartNew()
                $big = foreach ($h in $Hogs.Keys) { if ($watch.Elapsed.TotalSeconds -gt 60) { break }; $s = Get-PathSize (Join-Path "$env:SystemDrive\" $h); if ($s -gt 500MB) { [pscustomobject]@{ Path = $h; Size = $s } } }
                $fix += $big | Sort-Object Size -Descending | Select-Object -First 5 | ForEach-Object { "$(Format-Size $_.Size) — ``$env:SystemDrive\$($_.Path)``: $($Hogs[$_.Path])." }
                $fix += 'Уберите старые компоненты обновлений: `Dism /Online /Cleanup-Image /StartComponentCleanup`. Папку `C:\Windows\Installer` не трогайте.'
            } else {
                $fix += 'Найдите крупные папки: `Get-ChildItem X:\ -Directory -Force | Select-Object Name, @{n=''ГБ'';e={[math]::Round((Get-ChildItem $_.FullName -Recurse -File -Force -EA 0 | Measure-Object Length -Sum).Sum/1GB)}} | Sort-Object ГБ -Descending`.'.Replace('X:\', $v.Name)
            }
            Found @{ key = $(if ($v.DriveLetter -eq $env:SystemDrive) { 'space-sys' } else { 'space' }); level = $level; title = "Заканчивается место на диске $($v.Name.TrimEnd('\'))"
                seen = "Свободно $(Format-Size $v.FreeSpace) из $(Format-Size $v.Capacity) ($([math]::Round($pct))%)"
                why = 'Когда место кончится, перестанут ставиться обновления, писаться базы и журналы, запускаться службы.'
                fix = $fix + 'Чистить нечего: расширьте том или перенесите данные.' }
        }
    }

    $raidCli = @(Get-Command storcli64, storcli, perccli64, perccli, storcli2, perccli2, ssacli, hpssacli -CommandType Application -ErrorAction SilentlyContinue | ForEach-Object { $_.Source }) +
        @(Get-Item "$env:ProgramFiles\Smart Storage Administrator\ssacli\bin\ssacli.exe", "$env:ProgramFiles\hp\hpssacli\bin\hpssacli.exe", "$env:SystemDrive\Program Files*\*\storcli64.exe", "$env:SystemDrive\Program Files*\*\perccli64.exe", "$env:SystemDrive\Program Files*\*\storcli2.exe", "$env:SystemDrive\Program Files*\*\perccli2.exe" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }) |
        Group-Object { (Split-Path $_ -Leaf) -replace '(64)?\.\w+$' } | ForEach-Object { $_.Group[0] }   # одна утилита под разными именами
    $poolDisk = { param($d) "диск $(@($d.FriendlyName, $(if ("$($d.SerialNumber)".Trim()) { "серийный номер $("$($d.SerialNumber)".Trim())" })) -ne $null -join ', ')" }   # у дисков пула номеров в системе нет
    Check 'RAID' {
        $spaces = @(Get-VirtualDisk -ErrorAction SilentlyContinue); $sick = 0
        foreach ($d in $spaces | Where-Object { "$($_.HealthStatus)" -in 'Warning', 'Unhealthy' -or "$($_.DetachedReason)" -notin 'None', 'By Policy', '' }) {
            $sick++; $busy = "$($d.OperationalStatus)" -match 'In ?Service'; $alive = "$($d.HealthStatus)" -eq 'Warning'
            Found @{ key = 'raid'; level = $(if ($busy) { 'warn' } else { 'crit' }); title = "Массив Storage Spaces «$($d.FriendlyName)» $(if ($busy) { 'восстанавливается' } elseif ($alive) { 'работает без запаса прочности' } else { 'недоступен' })"
                seen = @("Состояние: $($d.HealthStatus), $($d.OperationalStatus -join ', ')$(if ("$($d.DetachedReason)" -notin 'None', '') { ", $($d.DetachedReason)" })") +
                    @(Get-PhysicalDisk | Where-Object { "$($_.HealthStatus)" -in 'Warning', 'Unhealthy' } | ForEach-Object { "$(& $poolDisk $_): $($_.OperationalStatus -join ', ')" })
                url = 'https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-states'
                why = $(if ($alive) { 'Диск пропал или отказал. Следующий отказ уничтожит данные.' } else { 'Пропало больше дисков, чем массив может пережить. Если вернуть их нельзя, данные придётся восстанавливать из копии.' })
                fix = $(if ($busy) { 'Дождитесь конца, ничего не вынимайте и не перезагружайте. Ход работ: `Get-StorageJob`.' } else {
                    'Проверьте, что копия данных свежая.', 'Верните пропавшие диски: проверьте кабель, питание и полку. В кластере S2D включите все узлы.', 'Отказавший диск замените и добавьте новый в пул: `Add-PhysicalDisk`.',
                    "Затем ``Repair-VirtualDisk -FriendlyName $(Quote $d.FriendlyName)``, ход работ покажет ``Get-StorageJob``. S2D восстанавливается сам." }) }
        }
        $lost = @(if (-not $sick) { Get-PhysicalDisk | Where-Object { "$($_.OperationalStatus)" -match 'Lost Communication' } })
        if ($lost) {
            Found @{ key = 'raid'; level = 'warn'; title = 'Из пула Storage Spaces пропал диск'; seen = $lost | ForEach-Object { & $poolDisk $_ }; url = 'https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/storage-spaces-states'
                why = 'Данные пока целы, но запасного диска больше нет.'; fix = 'Проверьте кабель, питание и полку. В кластере S2D включите все узлы.', 'Диск не вернулся: замените его.' }
        }
        $seen = $false; $p = @(foreach ($exe in $raidCli) {   # nolog: не писать журнал в текущую папку. storcli2 такого слова не знает, поэтому зовём из временной
            $name = (Split-Path $exe -Leaf) -replace '\.\w+$'; $q = if ($name -like '*2') { '2>nul' } else { 'nolog 2>nul' }; Push-Location $env:TEMP
            $text = @(if ($exe -match 'ssacli') { cmd /c "`"$exe`" ctrl all show config 2>nul & `"$exe`" ctrl all show status 2>nul" } else { cmd /c "`"$exe`" /call show $q & `"$exe`" /call/eall/sall show all $q & `"$exe`" /call/sall show all $q" })   # последнее — диски без корзины
            Pop-Location; if ($text -match '^\s*(PD LIST|physicaldrive)') { $seen = $true }
            Read-Raid -Tool $(if (Get-Command $name -ErrorAction SilentlyContinue) { $name } else { "& '$exe'" }) $text
        })
        $bad = @($p | Where-Object Level -eq 'crit'); $soon = @($p | Where-Object Level -eq 'warn'); $cache = @($p | Where-Object Level -eq 'cache')
        $led = @($p | Where-Object Level -eq 'led' | Select-Object -First 5 | ForEach-Object { "``$($_.Text)``" }); $led = if ($led) { "Подсветите диск, чтобы не вынуть соседний: $($led -join ', ')." }
        $url = 'https://hostkey.com/documentation/technical/server_state/disk_health/'
        if ($bad) {
            Found @{ key = 'raid'; level = 'crit'; title = 'RAID-контроллер: отказал диск'; seen = ($bad + $soon).Text; url = $url; why = 'Запаса прочности нет или он уменьшился: следующий отказ уничтожит данные.'
                fix = 'Проверьте, что копия данных свежая.', $led,
                    'Замените его, не выключая сервер, на диск того же типа и не меньшего объёма. Перестройка обычно начинается сама.', 'До её конца не перезагружайте сервер и не трогайте другие диски.' }
        } elseif ($soon) {
            Found @{ key = 'raid'; level = 'warn'; title = 'RAID-контроллер предупреждает о дисках'; seen = $soon.Text; url = $url; why = 'Массив пока работает, но запас прочности уменьшился или скоро уменьшится.'
                fix = 'Проверьте, что копия данных свежая.', 'Предсказан отказ: закажите такой же диск и замените, не дожидаясь.', $led, 'Идёт перестройка: ничего не вынимайте и не перезагружайте.' }
        }
        if ($cache) {
            Found @{ key = 'raid-cache'; level = 'warn'; title = 'Неисправны батарея или кэш RAID-контроллера'; seen = $cache.Text; url = 'https://phabricator.wikimedia.org/T202051'
                why = 'Без батареи контроллер отключает кэш и пишет сразу на диски. Базы и виртуальные машины начинают тормозить.'; fix = 'Закажите батарею или модуль конденсаторов для этой модели контроллера.', 'Не включайте кэш записи принудительно: при отключении питания данные пропадут.' }
        }
        if ($p -or $spaces -or $seen) { return }
        if (-not $isVM -and (Get-Disk | Where-Object { "$($_.BusType)" -eq 'RAID' -or $_.FriendlyName -match 'PERC|LOGICAL VOLUME|RAID|AVAGO|\bMR9' })) {
            $skipped.Add("RAID: Windows не видит дисков за контроллером. $(if ($isPC) { 'Проверьте массив в Intel Rapid Storage или утилите производителя.' } else { 'Установите `storcli64`, `perccli64` или `ssacli` (для MegaRAID 9600 и PERC 12 — `storcli2` или `perccli2`), либо проверьте iDRAC или iLO.' })"); return
        }
        $NA
    }

    Check 'Здоровье дисков (SMART)' {
        $bad = @{}; $worn = @{}
        foreach ($p in Get-PhysicalDisk) {
            $id = if ("$($p.DeviceId)" -match '^\d+$') { [int]$p.DeviceId } else { -1 }   # у пропавшего диска номера нет
            if ($removable[$id] -or "$($p.OperationalStatus)" -match 'Lost Communication') { continue }   # о пропавших сказала проверка RAID
            $name = if ($diskName[$id]) { $diskName[$id] } else { & $poolDisk $p }
            if ("$($p.HealthStatus)" -notin 'Healthy', 'Unknown', '') { $bad[$name] += @("Windows считает диск неисправным: $($p.HealthStatus), $($p.OperationalStatus -join ', ')") }
            $c = $p | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
            if ($c.ReadErrorsUncorrected -gt 0) { $bad[$name] += @("неисправимых ошибок чтения: $($c.ReadErrorsUncorrected)") }
            if ($c.Wear -ge 90 -and $c.Wear -le 255) { $worn[$name] += @("ресурс SSD израсходован на $($c.Wear)%") }
        }
        $drives = Get-CimInstance Win32_DiskDrive
        $label = { param($Instance) $d = $drives | Where-Object { $Instance.StartsWith($_.PNPDeviceID, 'OrdinalIgnoreCase') } | Select-Object -First 1; if ($d) { $diskName[[int]$d.Index] } else { $Instance } }
        foreach ($s in Get-CimInstance -Namespace root\wmi -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction SilentlyContinue) { if ($s.PredictFailure) { $bad[(& $label $s.InstanceName)] += @('диск предсказывает свой отказ') } }
        foreach ($s in Get-CimInstance -Namespace root\wmi -ClassName MSStorageDriver_FailurePredictData -ErrorAction SilentlyContinue) {
            $a = Read-Smart $s.VendorSpecific; $name = & $label $s.InstanceName
            foreach ($i in @(187, 'неисправимых ошибок'), @(197, 'секторов ждут замены'), @(198, 'секторов не читается')) { if ($a[$i[0]]) { $bad[$name] += @("$($i[1]): $($a[$i[0]])") } }
            if ($a[5]) { $worn[$name] += @("переназначено секторов: $($a[5])") }
        }
        foreach ($n in $bad.Keys) {
            Found @{ key = 'disk'; level = 'crit'; title = 'Диск отказывает'; seen = "${n}: $((@($bad[$n]) + @($worn[$n]) | Where-Object { $_ }) -join '; ')"; url = $MSStorage
                why = 'По данным SMART диск уже теряет данные. Такие диски отказывают намного чаще остальных.'
                fix = 'Скопируйте данные или снимите образ. До этого не запускайте `chkdsk /r`.', 'Закажите замену и поменяйте диск, не дожидаясь отказа.',
                    'Диск в RAID: меняйте по инструкции контроллера, по одному, дождитесь окончания перестройки.' }
        }
        foreach ($n in $worn.Keys | Where-Object { -not $bad[$_] }) {
            Found @{ key = 'disk-worn'; level = 'warn'; title = 'Диск изнашивается'; seen = "${n}: $($worn[$n] -join '; ')"; url = $MSStorage
                why = 'Диск ещё работает, но его запас прочности уходит.'
                fix = 'Проверьте, что данные с него копируются.', 'Запланируйте замену. Число растёт от проверки к проверке: меняйте сразу.' }
        }
        if ($isVM) { return $NA }   # у виртуального диска SMART нет, смотреть надо на хосте
    }

    Check 'Файловые системы' {
        foreach ($v in Get-Volume | Where-Object { "$($_.DriveType)" -eq 'Fixed' -and "$($_.HealthStatus)" -notin 'Healthy', 'Unknown', '' }) {
            $l = if ($v.DriveLetter) { "$($v.DriveLetter):" } else { "$($v.Path)".TrimEnd('\') }
            Found @{ key = 'ntfs'; level = 'crit'; title = "Том $(if ($v.DriveLetter) { $l } else { "без буквы «$($v.FileSystemLabel)»" }) требует проверки"; seen = "Состояние: $($v.HealthStatus)"; url = $MSStorage
                why = 'Windows нашла повреждения файловой системы и ждёт ремонта.'
                fix = 'Проверьте диск и сделайте копию данных.', "Проверка без остановки: ``chkdsk $l /scan``.", "Ремонт в выделенное время: ``chkdsk $l /spotfix``, не помогло — ``chkdsk $l /f``." }
        }
    }

    # ── Аварийные перезагрузки ──
    Check 'Аварийные перезагрузки и синие экраны' {
        $all = @(Get-Events 'System' "*[System[Provider[@Name='Microsoft-Windows-Kernel-Power'] and EventID=41 and $since]]")
        $stops = @($all | Where-Object { $_.Properties[0].Value }); $power = @($all | Where-Object { -not $_.Properties[0].Value })
        if (-not $all) { $power = @(Get-Events 'System' "*[System[Provider[@Name='EventLog'] and EventID=6008 and $since]]") }
        if ($stops) {
            $codes = @($stops | Group-Object { [long]$_.Properties[0].Value } | Sort-Object Count -Descending | ForEach-Object {
                [pscustomobject]@{ Hex = '0x{0:X}' -f [long]$_.Name; Info = $StopCodes[(ConvertTo-Signed $_.Name)]; Count = $_.Count; Last = $_.Group[0].TimeCreated } })
            $dump = Get-ChildItem "$env:SystemRoot\Minidump\*.dmp", "$env:SystemRoot\MEMORY.DMP" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1
            Found @{ key = 'bsod'; level = $(if ($stops.Count -ge 3) { 'crit' } else { 'warn' }); title = 'Синий экран'; url = $MSCrash
                seen = $codes | ForEach-Object { "$($_.Hex) $(if ($_.Info) { $_.Info[0] }): $(Often $_.Count $_.Last)" }
                why = 'Windows аварийно остановилась. Один и тот же код указывает на драйвер, разные коды — на память, питание или перегрев.'
                fix = @($codes | Where-Object Info | ForEach-Object { "$($_.Hex): чаще всего $($_.Info[1])." }) +
                    $(if ($codes.Count -gt 2) { 'Коды разные, поэтому сначала проверьте память (`mdsched` или MemTest86), питание и температуру.' }) +
                    $(if ($dump) { "Откройте ``$($dump.FullName)`` в WinDbg и выполните ``!analyze -v``: строка MODULE_NAME назовёт драйвер." }) +
                    'Обновите этот драйвер, BIOS и прошивку SSD. Началось после обновления: откатите драйвер.' }
        }
        if ($power) {
            $held = @($power | Where-Object { $_.Id -eq 41 -and $_.Properties[6].Value }).Count
            Found @{ key = 'power'; level = $(if ($power.Count -ge 3) { 'crit' } else { 'warn' }); title = 'Компьютер выключался без завершения работы'; url = $MSCrash
                seen = "$(Times $power.Count) за ${span}: $(($power | Select-Object -First 4 | ForEach-Object { When $_.TimeCreated }) -join ', ')$(if ($power.Count -gt 4) { ' и раньше' })",
                    $(if ($held) { "Кнопку питания удерживали: $(Times $held). Значит, компьютер зависал." })
                why = 'Синего экрана не было: пропало питание, компьютер завис или его выключили кнопкой.'
                fix = $(if ($isVM) { 'ВМ: проверьте на хосте, не сбрасывали ли её и не перезагружался ли сам хост.' } else {
                    'Спросите, что было в это время: свет, удержание кнопки, зависание.',
                    'Питание: ИБП и его батарея, розетка, блок питания. Сервер: журнал iDRAC или iLO за то же время.',
                    'Зависает: проверьте память, температуру, прошивку SSD и драйвер видеокарты.' }) }
        }
    }

    # ── Сеть ──
    $nic = @(); $net = @{ gw = $null; dns = @(); dead = @(); foreign = @() }
    Check 'Сеть: подключение и шлюз' {
        $cfg = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE')
        $net.dns = @($cfg | ForEach-Object { $_.DNSServerSearchOrder } | Where-Object { $_ } | Select-Object -Unique)
        $net.gw = $gw = $cfg | ForEach-Object { $_.DefaultIPGateway } | Where-Object { $_ -like '*.*' } | Select-Object -First 1
        $cards = @(Get-NetAdapter -Physical); $linked = @($cards | Where-Object { "$($_.Status)" -eq 'Up' })
        $ask = 'Так только на одном ПК: проверьте кабель, порт и VLAN, затем `ipconfig /renew`.', 'Так на многих: проверьте службу DHCP и не закончились ли адреса в области.'
        if (-not $linked) {
            Found @{ key = 'no-net'; level = 'crit'; title = 'Сеть не подключена'; seen = $cards | ForEach-Object { "$($_.Name): $($_.Status)" }
                why = 'Кабель не подключён, порт коммутатора выключен или карта отключена.'
                fix = 'Проверьте кабель и индикатор порта, переставьте в другой порт коммутатора.', $(if ("$($cards.Status)" -match 'Disabled') { 'Карта отключена в самой Windows, включите её: `Enable-NetAdapter -Name КАРТА`.' })
                put = @{ 'КАРТА' = ($cards | Where-Object { "$($_.Status)" -eq 'Disabled' }).Name } }
            return
        }
        $noDhcp = @($cfg | Where-Object { $_.InterfaceIndex -in $linked.ifIndex -and $_.DHCPEnabled -and "$($_.IPAddress)" -match '\b169\.254\.' })
        if ($noDhcp) {
            Found @{ key = 'no-net'; level = $(if ($gw) { 'info' } else { 'crit' }); title = 'Компьютер не получил адрес от DHCP'; seen = $noDhcp | ForEach-Object { "$($_.Description): $($_.IPAddress -like '169.254.*')" }
                why = 'Адрес 169.254.x.x Windows назначает себе сама, когда сервер DHCP не ответил.'; fix = $ask }
        } elseif (-not $gw) {
            Found @{ key = 'no-net'; level = 'info'; title = 'Не задан основной шлюз'; seen = "Адреса: $(($cfg | ForEach-Object { $_.IPAddress -like '*.*' }) -join ', ')"
                why = 'Доступна только своя подсеть. Для изолированной сети это нормально.'; fix = 'Сверьте настройки с соседним компьютером: `ipconfig /all`.', 'Адрес задан вручную: допишите шлюз или включите DHCP.' }
        }
        if ($gw) {
            $ping = New-Object Net.NetworkInformation.Ping; $sent = 0; $back = 0
            while ($sent -lt 20 -and ($back -or $sent -lt 3)) { $sent++; try { if ("$($ping.Send($gw, 700).Status)" -eq 'Success') { $back++ } } catch { }; Start-Sleep -Milliseconds 50 }
            if (-not $back) {
                # Шлюз может не отвечать на ping. Живой виден в таблице соседей.
                $alive = Get-NetNeighbor -IPAddress $gw -ErrorAction SilentlyContinue | Where-Object { "$($_.State)" -notin 'Unreachable', 'Incomplete' -and $_.LinkLayerAddress -match '[1-9A-F]' }
                if (-not $alive) {
                    Found @{ key = 'no-net'; level = 'crit'; title = 'Шлюз не отвечает'; seen = "Шлюз $gw недоступен"; why = 'До маршрутизатора нет связи, поэтому не работают интернет и другие подсети.'
                        fix = 'Проверьте кабель, порт коммутатора и VLAN.', 'Сверьте адрес и маску с соседним ПК: `ipconfig /all`.', 'Недоступен для всех: проверьте маршрутизатор.' }
                }
            } elseif ($sent - $back -ge 2) {
                Found @{ key = 'loss'; level = 'warn'; title = 'В сети теряются пакеты'; seen = "До шлюза $gw потеряно $($sent - $back) из $sent"; why = 'Связь есть, но с обрывами: тормозят папки, 1С, звонки и RDP.'
                    fix = 'Кабель: поменяйте патч-корд и порт коммутатора.', 'Wi-Fi: проверьте уровень сигнала `netsh wlan show interfaces`, подключите кабелем для сравнения.', 'Потери у многих: ищите петлю или перегруженный канал на коммутаторе.' }
            }
        }
        if ($isVM) { return }
        $cable = 'Замените патч-корд, затем попробуйте другой порт и розетку.', 'Скорость на карте и коммутаторе должна быть «Авто» с обеих сторон.'
        foreach ($n in $linked | Where-Object { "$($_.MediaType)" -eq '802.3' -and $_.Speed -gt 0 -and $_.Speed -le 100000000 -and $_.InterfaceDescription -match 'Gig|GbE|Ethernet Con' }) {
            Found @{ key = 'link'; level = $(if ($isPC) { 'info' } else { 'warn' }); title = "Гигабитная карта работает на $([math]::Round($n.Speed / 1e6)) Мбит/с"; seen = "$($n.Name): $($n.InterfaceDescription)"
                why = 'Карта откатывается на 100 Мбит/с, когда в кабеле повреждена пара проводов. Старый коммутатор или IP-телефон на 100 Мбит/с дают то же самое.'; fix = $cable }
        }
        foreach ($s in $linked | Get-NetAdapterStatistics -ErrorAction SilentlyContinue) {
            $err = $s.ReceivedPacketErrors + $s.OutboundPacketErrors; $all = $s.ReceivedUnicastPackets + $s.SentUnicastPackets
            if ($err -gt 100 -and $err -gt $all * 0.0005) {
                Found @{ key = 'link'; level = 'warn'; title = 'Сетевая карта теряет повреждённые пакеты'; seen = "$($s.Name): $err ошибок на $all пакетов с момента загрузки"
                    why = 'Обычно это плохой кабель, разъём или порт коммутатора.'; fix = $cable + 'Обновите драйвер сетевой карты.' }
            }
        }
    }

    Check 'DNS' {
        if (-not $net.dns) { throw 'DNS-серверы не заданы' }
        $ask = if ($domain) { @{ Name = "_ldap._tcp.dc._msdcs.$domain"; Type = 'SRV' } } else { @{ Name = 'microsoft.com'; Type = 'A' } }
        foreach ($s in $net.dns) {
            try { $null = Resolve-DnsName @ask -Server $s -DnsOnly -NoHostsFile -QuickTimeout }
            catch { $c = [int]$_.Exception.NativeErrorCode; if ($c -lt 9001 -or $c -gt 9701) { $net.dead += $s } elseif ($domain -and $c -eq 9003) { $net.foreign += $s } }   # 9001–9701: сервер ответил, 9003: имени не знает
        }
        $answers = @($net.dns | Where-Object { $_ -notin $net.dead })
        if ($net.dead) {
            Found @{ key = 'dns'; level = $(if ($answers) { 'warn' } else { 'crit' }); title = $(if ($answers) { 'Один из DNS-серверов не отвечает' } else { 'DNS не работает' }); url = $MSDns
                seen = "Не отвечают: $($net.dead -join ', ')", "Заданы: $($net.dns -join ', ')"
                why = $(if ($answers) { 'Часть запросов ждёт мёртвый сервер, отсюда паузы в несколько секунд.' } else { 'Имена не находятся: не открываются сайты, папки и домен, хотя сеть исправна.' })
                fix = 'Сервера больше нет: уберите его из настроек карты или DHCP.', 'Сервер должен работать: проверьте на нём службу DNS и порт 53 на брандмауэре.', 'Затем очистите кэш: `ipconfig /flushdns`.' }
        }
        if ($net.foreign -and $net.foreign.Count -lt $answers.Count) {
            Found @{ key = 'dns'; level = 'crit'; title = 'В настройках сети чужой DNS-сервер'; seen = "$($net.foreign -join ', ') не знает домен $domain"; url = $MSDns
                why = 'Компьютер в домене то и дело спрашивает имена у внешнего DNS. Вход, политики и сетевые папки то работают, то нет.'
                fix = 'Оставьте на карте и в DHCP только DNS-серверы домена.', 'Внешние адреса впишите на самих DNS-серверах в «Серверы пересылки».', "Затем: ``ipconfig /flushdns`` и ``nltest /dsgetdc:$domain /force``." }
        } elseif ($net.foreign) {
            Found @{ key = 'dns'; level = $(if ($isPC) { 'info' } else { 'crit' }); title = 'Компьютер не видит свой домен'; seen = "DNS-серверы $($net.foreign -join ', ') не знают домен $domain"; url = $MSDns
                why = 'Так бывает вне офиса без VPN. В офисе это значит, что в сетевых настройках нет DNS-сервера домена.'
                fix = 'Вне офиса: подключите VPN.', 'В офисе: укажите в DHCP или на карте только DNS-серверы домена.' }
        }
        $away = $answers.Count -eq $net.foreign.Count   # домена не видно совсем, остальные доменные проверки бессмысленны
        if ($domain -and -not $away -and -not (Get-NetConnectionProfile | Where-Object { "$($_.NetworkCategory)" -eq 'DomainAuthenticated' })) {
            Found @{ key = 'net-profile'; level = 'warn'; title = 'Windows не узнала доменную сеть'; seen = Get-NetConnectionProfile | ForEach-Object { "$($_.InterfaceAlias): профиль $($_.NetworkCategory)" }
                why = 'Брандмауэр включил правила для чужой сети: могут не работать RDP, папки и удалённое управление.'
                put = @{ 'КАРТА' = (Get-NetConnectionProfile).InterfaceAlias }; fix = 'Переподключите карту: `Restart-NetAdapter -Name КАРТА`. Удалённый сеанс прервётся.', 'Server 2025 на контроллере домена: поставьте обновления не старее KB5060842 (июнь 2025).', 'Проверьте доступность контроллера домена.' }
        }
    }
    $seesDomain = $domain -and @($net.dns | Where-Object { $_ -notin $net.dead -and $_ -notin $net.foreign }).Count

    Check 'Файл hosts' {
        $own = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE' | ForEach-Object { $_.IPAddress })
        $lines = @(Get-Content "$env:SystemRoot\System32\drivers\etc\hosts" | Where-Object { $_ -match '^\s*[0-9a-f:.]+\s+\S' -and $_ -notmatch '\s(localhost|\S+\.docker\.internal)\b' -and ($_.Trim() -split '\s+')[0] -notin $own })
        if ($lines) {
            Found @{ key = 'hosts'; level = 'info'; title = 'В файле hosts есть ручные записи'; seen = $lines | Select-Object -First 5 | ForEach-Object { $_.Trim() -replace '\s+', ' ' }
                why = 'Эти имена не ищутся в DNS. После переезда сервера запись устареет, и он будет «недоступен» только с этого компьютера.'
                fix = 'Проверьте, нужны ли записи и верны ли адреса: `notepad C:\Windows\System32\drivers\etc\hosts`.' }
        }
    }

    # ── Домен и время ──
    Check 'Точность часов' {
        $src = if ($seesDomain) { $domain } else { ("$((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters').NtpServer)" -split '[ ,]')[0] }
        if ($seesDomain -and "$(w32tm /query /source)" -match 'CMOS|Free-running') {
            Found @{ key = 'time'; level = 'warn'; title = 'Часы ни с кем не сверяются'; seen = "Источник времени: $("$(w32tm /query /source)".Trim())"
                why = 'Часы медленно уходят. При расхождении больше 5 минут Kerberos не пускает в домен.'
                fix = 'Обычный компьютер домена: `w32tm /config /syncfromflags:domhier /update`, затем `Restart-Service w32time`.',
                    'Главный контроллер (роль PDC): `w32tm /config /manualpeerlist:"0.pool.ntp.org,0x8 1.pool.ntp.org,0x8" /syncfromflags:manual /reliable:yes /update`, затем `Restart-Service w32time`. Есть свои серверы времени: впишите их вместо pool.ntp.org.' }
        }
        if (-not $src) { throw 'сервер времени не задан' }
        $m = @(w32tm /stripchart /computer:$src /samples:2 /dataonly | Select-String '([+-]\d+[.,]\d+)s')
        if (-not $m) { throw "нет ответа от $src" }
        $off = [math]::Abs([double]::Parse(($m[-1].Matches[0].Groups[1].Value -replace ',', '.'), [Globalization.CultureInfo]::InvariantCulture))
        if ($off -ge 60) {
            Found @{ key = 'time'; level = $(if ($domain -and $off -ge 300) { 'crit' } else { 'warn' }); title = 'Часы компьютера врут'; seen = "Расхождение с ${src}: $([math]::Round($off)) с"
                why = 'При расхождении больше 5 минут Kerberos не пускает в домен. Ломаются также HTTPS, банк-клиенты и электронная подпись.'
                fix = 'Сверьте часы: `w32tm /resync /force`.', 'Не помогло: `net stop w32time`, `w32tm /unregister`, `w32tm /register`, `net start w32time`.',
                    $(if ($isVM) { 'ВМ в домене: отключите синхронизацию времени с хостом.' } else { 'Время сбивается после выключения: замените батарейку CMOS на плате.' }) }
        }
    }

    if ($seesDomain -and -not $isDC) {
        Check 'Доверие с доменом' {
            # Командлет есть только в Windows PowerShell, поэтому вызываем её явно.
            if ("$(powershell.exe -NoProfile -Command Test-ComputerSecureChannel)".Trim() -ne 'True') {
                Found @{ key = 'trust'; level = 'crit'; title = 'Потеряно доверие с доменом'; seen = "Безопасный канал с $domain не работает"
                    url = 'https://winitpro.ru/index.php/2014/09/18/vosstanovlenie-doveritelnyx-otnoshenij-bez-perevvoda-v-domen/'
                    why = 'Пароль компьютера в домене не совпадает с локальным. Обычно так бывает после восстановления из копии или снимка либо когда в домен ввели другой ПК с тем же именем.'
                    fix = "Проверьте, что контроллер доступен: ``nltest /dsgetdc:$domain /force``.", 'Почините без вывода из домена: `Test-ComputerSecureChannel -Repair -Credential (Get-Credential)`.',
                        'Доменная учётная запись не входит: войдите локальным администратором или отключите сеть и войдите с сохранённым паролем.' }
            }
        }
    }

    if ($isDC) {
        Check 'Репликация Active Directory' {
            $ctx = New-Object DirectoryServices.ActiveDirectory.DirectoryContext 'DirectoryServer', "$env:COMPUTERNAME.$domain"
            $bad = @([DirectoryServices.ActiveDirectory.DomainController]::GetDomainController($ctx).GetAllReplicationNeighbors() | Where-Object ConsecutiveFailureCount -gt 0)
            if ($bad) {
                $hint = @{ 5 = '5: доступ запрещён. Проверьте расхождение часов.'; 1722 = '1722: нет связи. Проверьте DNS, порт 135 и порты 49152–65535 между контроллерами.'
                    8453 = '8453: нет прав на репликацию. Проверьте время, затем `dcdiag /test:NCSecDesc`.'; 8524 = '8524: ошибка DNS. Проверьте запись партнёра в зоне _msdcs.'
                    8614 = '8614: контроллер не реплицировался слишком долго. Выведите его из домена и поднимите заново.' }
                $lag = ($bad | ForEach-Object { ($now - $_.LastSuccessfulSync).TotalHours } | Measure-Object -Maximum).Maximum
                Found @{ key = 'ad-repl'; level = $(if ($lag -gt 24) { 'crit' } else { 'warn' }); title = 'Репликация Active Directory не работает'; url = "$MS/windows-server/active-directory/common-active-directory-replication-errors"
                    seen = $bad | Select-Object -First 6 | ForEach-Object { "$($_.SourceServer), $($_.PartitionName): ошибка $($_.LastSyncResult), подряд $($_.ConsecutiveFailureCount), последний успех $(When $_.LastSuccessfulSync)" }
                    why = 'Контроллеры расходятся: новый пароль или учётная запись видны не везде.'
                    fix = @($bad.LastSyncResult | Select-Object -Unique | ForEach-Object { $hint[[int]$_] }) + 'Общая картина: `repadmin /replsummary`, подробно: `repadmin /showrepl * /errorsonly`.' }
            }
        }
        Check 'Папки SYSVOL и NETLOGON' {
            $miss = @('SYSVOL', 'NETLOGON' | Where-Object { -not (Get-SmbShare -Name $_ -ErrorAction SilentlyContinue) })
            if ($miss) {
                Found @{ key = 'sysvol'; level = 'crit'; title = 'Контроллер не раздаёт SYSVOL'; seen = "Нет общих папок: $($miss -join ', ')"; why = 'Компьютеры, которые попали на этот контроллер, не получают политики и скрипты.'
                    fix = 'Посмотрите журнал «DFS Replication»: события 2213, 4012 и 4614.', 'Проверка: `dcdiag /test:sysvolcheck /test:advertising`.' }
            }
        }
        Check 'Блокировки учётных записей' {
            $l = @(Get-Events 'Security' '*[System[EventID=4740 and TimeCreated[timediff(@SystemTime) <= 86400000]]]' 5000 | Group-Object { "$($_.Properties[0].Value) с компьютера $(if ("$($_.Properties[1].Value)".Trim()) { $_.Properties[1].Value } else { '(не указан)' })" } | Where-Object Count -ge 2 | Sort-Object Count -Descending)
            if ($l) {
                Found @{ key = 'lockout'; level = 'warn'; title = 'Учётные записи блокируются снова и снова'; seen = $l | Select-Object -First 8 | ForEach-Object { "$($_.Name): $(Times $_.Count) за сутки" }
                    url = 'https://winitpro.ru/index.php/2014/05/07/poisk-istochnika-blokirovki-uchetnoj-zapisi-polzovatelya-v-active-directory/'
                    why = 'Где-то сохранён старый пароль: служба, задание планировщика, сетевой диск, телефон с почтой или забытый сеанс RDP.'
                    fix = 'На указанном компьютере проверьте сохранённые пароли (`rundll32 keymgr.dll,KRShowKeyMgr`), службы, задания и отключённые сеансы (`quser`).',
                        'Компьютер не указан: ищите 4771 и 4776 на контроллерах, это телефон, почта, VPN или Wi-Fi.', 'Сначала уберите старый пароль, потом разблокируйте: `Unlock-ADAccount ЛОГИН`.'
                    put = @{ 'ЛОГИН' = $l | ForEach-Object { $_.Group[0].Properties[0].Value } } }
            }
        }
    }

    # ── Службы ──
    Check 'Службы' {
        if ($up.TotalMinutes -lt 3) { throw 'компьютер только что загрузился, повторите через пару минут' }
        $last = @{}   # последняя ошибка каждой службы
        foreach ($e in Get-Events 'System' "*[System[Provider[@Name='Service Control Manager'] and (EventID=7000 or EventID=7001 or EventID=7009 or EventID=7023 or EventID=7024 or EventID=7031 or EventID=7034 or EventID=7038) and $since]]") {
            $n = "$($e.Properties[$(if ($e.Id -eq 7009) { 1 } else { 0 })].Value)"; if (-not $last[$n]) { $last[$n] = $e }
        }
        foreach ($s in $services | Where-Object { $_.StartMode -eq 'Auto' -and $_.State -eq 'Stopped' -and $_.Name -notmatch $IdleServices }) {
            if (Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$($s.Name)\TriggerInfo") { continue }   # запускается по событию, стоять ей нормально
            if ((Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$($s.Name)" -ErrorAction SilentlyContinue).Type -band 0x80) { continue }   # своя у каждого, кто вошёл: CDPUserSvc_1a2b3 на Server 2016 падает всегда и ничему не мешает
            $failed = $s.ExitCode -notin 0, 1077
            if (-not $failed -and $s.DelayedAutoStart) { continue }
            $e = if ($last[$s.DisplayName]) { $last[$s.DisplayName] } else { $last[$s.Name] }
            $code = if ($e.Id -eq 7038) { 1069 } elseif ($e.Id -eq 7001) { 1068 } elseif ($e.Id -eq 7009) { 1053 } elseif ($e.Id -in 7031, 7034) { 1067 }
                elseif ($e -and "$($e.Properties[1].Value)" -match '%%(\d+)') { ConvertTo-Signed $Matches[1] } else { ConvertTo-Signed $s.ExitCode }
            Found @{ key = 'svc-down'; level = $(if ($s.Name -match $KeyServices) { 'crit' } elseif ($failed -or $e) { 'warn' } else { 'info' }); title = "Служба «$($s.DisplayName)» не работает"
                seen = "Имя $($s.Name), запуск «Автоматически», сейчас остановлена$(if ($s.StartName -notmatch 'LocalSystem|NT AUTHORITY|NT SERVICE') { ", учётная запись $($s.StartName)" })",
                    $(if ($e) { "$(When $e.TimeCreated), событие $($e.Id): $(Get-EventText $e)" } elseif ($failed) { "Код ошибки $(if ($code -lt 0) { '0x{0:X8}' -f $code } else { $code }): $((New-Object ComponentModel.Win32Exception $code).Message)" } else { 'Ошибок нет: её остановили вручную или она завершилась сама' })
                cause = $(if ($code -eq 112) { 'space-sys', 'space' } elseif ($code -in 8, 14, 1450, 1455) { 'commit' })
                why = 'Служба должна запускаться сама, но сейчас остановлена.'
                put = @{ 'СЛУЖБА' = $s.Name }
                fix = $ServiceErrors[$code], "Запустите: ``Start-Service $(Quote $s.Name)``. Не запустилась: точный текст ошибки в журнале «Система».",
                    $(if (-not $failed -and -not $e) { 'Служба не нужна: переведите её в режим «Вручную».' }) }
        }
    }

    if (-not $isPC) {
        Check 'Терминальный сервер (RDS)' {
            $t = Get-CimInstance -Namespace root\cimv2\TerminalServices -ClassName Win32_TerminalServiceSetting -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($t.TerminalServerMode -ne 1) { return $NA }   # 1 — роль узла сеансов, 0 — только администрирование
            if ($t.Logons -eq 1 -or $t.SessionBrokerDrainMode) {
                Found @{ key = 'rds-drain'; level = 'warn'; title = 'Терминальный сервер не пускает новых пользователей'; seen = 'Вход новых сеансов запрещён в настройках сервера'; url = 'https://learn.microsoft.com/en-us/windows/win32/termserv/win32-terminalservicesetting'
                    why = 'Обычно вход запрещают на время работ и забывают разрешить.'; fix = 'Работы закончены: `change logon /enable`.', 'Сервер в ферме: разрешите подключения к нему и в диспетчере серверов, раздел «Службы удалённых рабочих столов».' }
            }
            $ask = { param($Method) try { Invoke-CimMethod -InputObject $t -MethodName $Method } catch { } }
            $lic = @((& $ask GetSpecifiedLicenseServerList).SpecifiedLSList | Where-Object { $_ }); $left = (& $ask GetGracePeriodDays).DaysLeft
            $grace = if ($left) { "Льготный период: осталось $left дн." } elseif ($null -ne $left) { 'Льготный период закончился' }
            $setup = 'Политика «Службы удалённых рабочих столов → Узел сеансов → Лицензирование»: укажите сервер и режим лицензирования. Она главнее настроек в диспетчере серверов.', 'Проверьте итог: `lsdiag.msc`.'
            if (-not $lic) {
                if ((& $ask FindLicenseServers).LicenseServersList) { return }   # нашёлся сам через домен
                Found @{ key = 'rds'; level = $(if ($null -ne $left -and $left -le 14) { 'crit' } else { 'warn' }); title = 'Терминальному серверу не указан сервер лицензий'; seen = $grace; url = "$MS/windows-server/remote/troubleshoot-rds-licensing-guidance"
                    why = 'Без сервера лицензий пользователи работают 120 дней. Потом войти сможет только администратор: `mstsc /admin`.'; fix = @('Активируйте сервер лицензий и установите на него лицензии RDS CAL.') + $setup }
            } else {
                $dead = @(Get-DeadPorts ($lic | ForEach-Object { "${_}:135" }) | ForEach-Object { $_ -replace ':135$' })
                if ($dead.Count -eq $lic.Count) {
                    Found @{ key = 'rds'; level = $(if ($left -eq 0) { 'crit' } else { 'warn' }); title = 'Сервер лицензий RDS недоступен'; seen = "Не отвечают: $($dead -join ', ')", $grace; url = "$MS/windows-server/remote/troubleshoot-rds-licensing-guidance"
                        why = 'Новые устройства и пользователи не получат лицензию и не войдут на терминальный сервер.'; fix = @('Проверьте, включён ли этот сервер и работает ли на нём служба `TermServLicensing`.', 'Откройте до него порты TCP 135 и 49152–65535.') + $setup }
                }
            }
        }
    }

    # ── Обновления и сроки поддержки ──
    Check 'Обновления Windows' {
        $dates = foreach ($q in Get-CimInstance Win32_QuickFixEngineering) {
            $d = [datetime]::MinValue
            if ($q.InstalledOn -is [datetime]) { $q.InstalledOn } elseif ([datetime]::TryParse("$($q.InstalledOn)", [Globalization.CultureInfo]::InvariantCulture, 'None', [ref]$d)) { $d }
        }
        $state.updated = $dates | Sort-Object | Select-Object -Last 1
        $fail = @{}; $done = @{}
        foreach ($e in Get-Events 'System' "*[System[Provider[@Name='Microsoft-Windows-WindowsUpdateClient'] and (EventID=19 or EventID=20) and $since]]") {
            if ($e.Id -eq 19) { $done["$($e.Properties[0].Value)"] = $true; continue }
            $t = "$($e.Properties[1].Value)"
            if ($done[$t] -or $t -match 'KB2267602|^9[A-Z0-9]{11}') { continue }   # потом установилось; базы Защитника и приложения Store обновятся сами
            $c = '0x{0:x8}' -f $e.Properties[0].Value
            if (-not $fail[$c]) { $fail[$c] = @{ n = 0; last = $e.TimeCreated; what = @() } }; $fail[$c].n++; $fail[$c].what += $t
        }
        foreach ($c in $fail.Keys) {
            Found @{ key = 'update'; level = 'warn'; title = "Обновления не ставятся, ошибка $c"; url = "$MS/windows-server/installing-updates-features-roles/fix-windows-update-errors"
                seen = @($fail[$c].what | Select-Object -Unique -First 3) + "$(Often $fail[$c].n $fail[$c].last)"
                cause = $(switch -regex ($c) { '80070070|800f0922' { 'space-sys' } '8024402c|80072ee7' { 'no-net', 'dns' } '80072ee2' { 'no-net', 'wsus', 'dns' } })
                why = 'Пока обновление не установлено, компьютер открыт для уже известных уязвимостей.'
                fix = $(if ($UpdateFix[$c]) { $UpdateFix[$c] } else { "Перезагрузите и повторите. Не помогло. $DismFix" }), 'Подробности: `Get-WindowsUpdateLog` и `C:\Windows\Logs\CBS\CBS.log`.' }
        }
        $au = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        $wsus = $state.wsus = "$((Get-ItemProperty $au -ErrorAction SilentlyContinue).WUServer)"
        if ($wsus -and (Get-ItemProperty "$au\AU" -ErrorAction SilentlyContinue).UseWUServer -eq 1 -and (Get-DeadPorts "$(([uri]$wsus).Host):$(([uri]$wsus).Port)")) {
            Found @{ key = 'wsus'; level = 'warn'; title = 'Сервер WSUS недоступен'; seen = "$wsus не принимает подключения"; url = "$MS/mem/configmgr/update-management/windows-server-update-services-best-practices"
                why = 'Компьютер настроен брать обновления только оттуда, поэтому не получает их вовсе.'
                fix = 'На сервере WSUS проверьте службы `WsusService` и `W3SVC` и пул WsusPool.', 'Сервер переехал: исправьте адрес в групповой политике «Указать размещение службы обновлений».' }
        }
    }

    Check 'Срок поддержки Windows' {
        $row = Get-Support
        if (-not $row -and [int]$os.BuildNumber -ge 26100) { throw "сборки $($os.BuildNumber) нет в таблице, обновите diag.ps1" }
        $left = if ($row) { [math]::Ceiling(([datetime]$row.end - $now).TotalDays) } else { -1 }
        $stale = $state.updated -and ($now - $state.updated).Days -gt 45
        if ($left -le 180) {
            $paid = if ($left -ge 0) { $false } elseif ([int]$os.BuildNumber -eq 19045) { [int]$cv.UBR -gt [int]$row.rev -or (Test-Esu) } else { $left -lt -60 -and $row.esu -and [datetime]$row.esu -gt $now -and $state.updated -and -not $stale }   # не Windows 10: обновления идут и после срока
            Found @{ key = 'eol'; level = $(if ($left -gt 90 -or $paid) { 'info' } else { 'warn' }); title = $(if ($left -lt 0) { 'Поддержка этой Windows закончилась' } else { "Поддержка этой Windows закончится через $left дн." })
                url = "https://endoflife.date/windows$(if (-not $isPC) { '-server' })"
                seen = "$($os.Caption), сборка $($os.BuildNumber)$(if ($row) { ", поддержка до $(Day $row.end)" })", $(if ($paid) { 'Заплатки с продлением ESU сюда ставятся' })
                why = 'После этой даты Microsoft не закрывает новые уязвимости.'
                fix = $(if ($isPC) { 'Обновите до Windows 11 25H2 или 26H2. Подходит ли ПК, покажет приложение PC Health Check: нужны TPM 2.0 и новый процессор.' } else { 'Запланируйте переход на Windows Server 2022 или 2025. Контроллер домена не обновляйте поверх: поднимите новый и передайте роли.' }),
                    $(if ($row.esu -and [datetime]$row.esu -gt $now -and -not $paid) { "Не успеваете: купите продление ESU, оно действует до $(Day $row.esu)." }) }
        }
        if ($stale -and $left -ge 0) {
            Found @{ key = 'update-old'; level = 'warn'; title = "Обновления не ставились $(($now - $state.updated).Days) дн."; seen = "Последнее: $(Day $state.updated)"
                why = 'Microsoft выпускает обновления каждый месяц, значит, пропущен минимум один выпуск.'
                fix = 'Проверьте, что мешает: Параметры → Центр обновления Windows → Проверить наличие обновлений.', 'Обновления идут через WSUS или Intune: проверьте, одобрены ли они и отчитывается ли компьютер.' }
        }
    }

    Check 'Срок поддержки SQL Server и Office' {
        $key = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server'
        foreach ($i in (Get-ItemProperty "$key\Instance Names\SQL" -ErrorAction SilentlyContinue).PSObject.Properties | Where-Object Name -notlike 'PS*') {
            $v = "$((Get-ItemProperty -LiteralPath "$key\$($i.Value)\Setup" -ErrorAction SilentlyContinue).Version)"
            $r = $SqlEnd | Where-Object major -eq ($v -split '\.')[0]
            if ($r -and [datetime]$r.end -lt $now.AddDays(180)) {
                Found @{ key = 'eol-sql'; level = 'warn'; url = 'https://endoflife.date/mssqlserver'; title = "SQL Server $($r.name): поддержка $(if ([datetime]$r.end -lt $now) { 'закончилась' } else { 'заканчивается' })"; seen = "Экземпляр $($i.Name), версия $v, поддержка до $(Day $r.end)"
                    why = 'Новые уязвимости не закрываются.'
                    fix = 'Запланируйте переход на SQL Server 2022 или 2025. Сначала проверьте совместимость с 1С и другими программами.', $(if ($r.esu -and [datetime]$r.esu -gt $now) { "Можно купить продление ESU до $(Day $r.esu)." }) }
            }
        }
        $ids = "$((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration' -ErrorAction SilentlyContinue).ProductReleaseIds)"
        if ($ids -notmatch '20\d\d') {   # обычная установка из дистрибутива, без самообновления
            $u = 'Microsoft\Windows\CurrentVersion\Uninstall\*'
            $ids = "$(@(Get-ItemProperty "HKLM:\SOFTWARE\$u", "HKLM:\SOFTWARE\WOW6432Node\$u" -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match '^Microsoft Office .*\b(2007|2010|2013|2016)$' -and -not $_.SystemComponent } | ForEach-Object DisplayName | Sort-Object { $_ -replace '^.*(\d{4})$', '$1' })[0])"
        }
        if ($ids -match '(20\d\d)' -and $OfficeEnd[$Matches[1]] -and [datetime]$OfficeEnd[$Matches[1]] -lt $now) {
            Found @{ key = 'eol-office'; level = $(if ([datetime]$OfficeEnd[$Matches[1]] -lt $now.AddYears(-2)) { 'warn' } else { 'info' }); url = 'https://endoflife.date/office'; title = "Office $($Matches[1]): поддержка закончилась"; seen = "$ids, поддержка до $(Day $OfficeEnd[$Matches[1]])"; why = 'Новые уязвимости в документах и почте не закрываются.'; fix = 'Перейдите на Office LTSC 2024 или Microsoft 365.' }
        }
    }

    Check 'Уязвимости, которыми уже пользуются' {
        $t = Get-Table; if (-not $t.Fresh) { $skipped.Add("Самые новые уязвимости: таблица от $(Day $t.T.Date), свежую скачать не удалось. $($t.Why)") }
        $x = $state.open = Get-Exposure $t.T; $web = [bool](Get-Service W3SVC -ErrorAction SilentlyContinue)
        if (-not $x.Known) { throw "для сборки $($os.BuildNumber) Microsoft заплаток не выпускает" }
        $open = @($x.Cve | Where-Object Open); $boot = 'Перезагрузите компьютер: до перезагрузки защиты нет.'
        $l = $x.Last; $free = $x.End.Free; $best = if ($free) { $free.Kb } elseif ($l.Before) { $l.Before } else { $l.Kb }   # что ставить этому компьютеру первым
        $get = { param($Kb) if ($state.wsus) { "Обновления идут через WSUS: одобрите $Kb там." }; "Windows не предлагает $($Kb): вкладка «Обновления» в IT CSL Helper на этом компьютере скачает нужный файл с сайта Microsoft и поставит. Вручную то же самое — по ссылке ниже." }
        if ($open) {
            $hot = $open | Where-Object { -not $_.Note -and ($_.Odd -or [double]$_.Score -ge 9 -or [datetime]$_.Day -lt $now.AddDays(-30)) }   # срочно: Microsoft не стала ждать планового вторника, дыра опаснее 9 баллов или ей больше месяца
            Found @{ key = 'cve'; level = $(if ($hot) { 'crit' } else { 'warn' }); title = "Не закрыты уязвимости, которыми уже пользуются: $($open.Count)"; url = "https://www.catalog.update.microsoft.com/Search.aspx?q=$best"
                seen = @("Сборка Windows $($x.System), последняя $($x.Last.Build)") + @($open | Select-Object -First 8 | ForEach-Object { "$($_.Id) от $(Day $_.Day), $($_.Name). Закрывает $($_.By)$(if ($_.Odd) { ', внеплановое' })$(if ($_.Note) { ". $($_.Note)" })" }) + $(if ($open.Count -gt 8) { "и ещё $($open.Count - 8)" })
                why = 'Об атаках через эти дыры сообщили Microsoft или агентство CISA. Искать их на вашем компьютере будут первыми.'
                fix = @(if ($x.End) { "Поддержка этой Windows закончилась $(Day $x.End.Day). $(if ($x.End.Paid) { 'Заплатки новее получают только компьютеры с платным продлением ESU, а на этом его не видно: обычно Windows отменяет их установку. Переходите на поддерживаемую версию или купите продление.' } else { 'Обновите её до следующей версии: заплатки выходят там.' })" }) +
                    $(if ($free) { "До этого поставьте $($free.Kb) от $(Day $free.Day), последнее для всех: оно закроет всё, что нашли до того дня." }
                    elseif ($l.Before) { "Сначала поставьте $($l.Before) и перезагрузите компьютер: без него $($l.Kb) не встанет." }
                    elseif (-not $x.End.Paid) { "Поставьте $($l.Kb) от $(Day $l.Day)$(if ($l.Odd) { ', внеплановое' }). Оно накопительное, закрывает всё сразу: Параметры → Центр обновления Windows → Проверить наличие обновлений." }) +
                    $(if ($l.Stack) { "Перед ним нужно $($l.Stack), новый стек обслуживания: без него $($l.Kb) не встанет. Центр обновления поставит оба сам$(if ($state.wsus) { ', если оба одобрены в WSUS' })." }) +
                    $(if ($free -or -not $x.End.Paid) { @(& $get $best) + $boot }) }
        }
        $n = $x.Net
        if ($n.Open) {
            Found @{ key = 'cve-net'; level = $(if ($web) { 'crit' } else { 'warn' }); title = "$($n.Name): не закрыта уязвимость, которой уже пользуются"; url = "https://www.catalog.update.microsoft.com/Search.aspx?q=$($n.Kb)"
                seen = @("Версия файлов $($n.Have), безопасна с $($n.Need)") + @($n.Cve | ForEach-Object { "$_ от $(Day $t.T.Cve.$_.D), $($t.T.Cve.$_.T)" }) + $(if (-not $web) { 'IIS здесь не установлен' })
                why = "$(if ($n.Kb -eq $x.Last.Kb) { 'Исправление лежит в том же накопительном обновлении Windows.' } else { 'Обновление .NET Framework ставится отдельно: накопительное обновление Windows его не содержит.' }) Опаснее всего это для сайтов на ASP.NET."; fix = @("Поставьте $($n.Kb) от $(Day $n.Day): Параметры → Центр обновления Windows.") + @(& $get $n.Kb) + $boot }
        }
        $n = $x.Exchange
        if ($n.Open) {
            Found @{ key = 'cve-exchange'; level = 'crit'; title = 'Exchange Server: не закрыты уязвимости, которыми уже пользуются'; url = 'https://learn.microsoft.com/en-us/exchange/new-features/build-numbers-and-release-dates'
                seen = "Версия $($n.Have), заплатка $($n.Kb) от $(Day $n.Day)", ($n.Cve -join ', '); why = 'Почтовый сервер виден из интернета, и через него попадают во всю сеть.'; fix = "Поставьте $($n.Kb) или более новое, из командной строки администратора.", 'После установки прогоните Exchange HealthChecker с сайта Microsoft: он назовёт оставшиеся шаги.' }
        }
        $s = $x.SharePoint
        if ($s.Open) {
            Found @{ key = 'cve-sharepoint'; level = 'crit'; title = 'SharePoint: не закрыты уязвимости, которыми уже пользуются'; url = "https://support.microsoft.com/help/$($s.Kb -replace '^KB' -replace ',.*')"
                seen = "Версия $($s.Have), безопасна с $($s.Need)", ($s.Cve -join ', '); why = 'Через такие дыры взламывают сервер портала, а с него идут дальше в сеть.'; fix = "Поставьте $($s.Kb) от $(Day $s.Day) на все серверы фермы.", 'После установки запустите на каждом «Мастер настройки продуктов SharePoint»: без него обновление не действует.' }
        }
        if ($n.Bare) {
            Found @{ key = 'cve-guard'; level = $(if ($n.Guard) { 'info' } else { 'crit' }); title = 'Exchange Server: заплатки ещё нет, есть только временная защита'; url = "https://msrc.microsoft.com/update-guide/vulnerability/$($n.Bare[0])"
                seen = ($n.Bare -join ', '), $(if ($n.Guard) { 'Служба временной защиты работает' } else { 'Служба временной защиты MSExchangeMitigation не работает' }); why = 'Этими уязвимостями уже пользуются, а обновления Microsoft ещё не выпустила.'
                fix = "$(if (-not $n.Guard) { 'Запустите службу: `Set-Service MSExchangeMitigation -StartupType Automatic; Start-Service MSExchangeMitigation`. Серверу нужен доступ к `officeclient.microsoft.com`.' })", 'Проверьте, что защита применилась: `Get-ExchangeServer | Format-List Name, MitigationsApplied`.', 'Сервер без интернета: выполните на нём скрипт EOMT с сайта Microsoft.' }
        }
    }

    Check 'Программы с известными уязвимостями' {
        $x = $state.open; if (-not $x) { throw 'нет таблицы уязвимостей' }; $bad = @($x.Apps | Where-Object Open); $new = @($x.Apps | Where-Object { -not $_.Open -and $_.New })
        foreach ($s in $x.Sql | Where-Object Late) {
            Found @{ key = 'sql-patch'; level = 'info'; title = "$($s.Name): не установлено обновление безопасности"; url = 'https://learn.microsoft.com/en-us/troubleshoot/sql/releases/download-and-install-latest-updates'
                seen = "Версия $($s.Have), с последним обновлением $($s.Need), $($s.Kb) от $(Day $s.Day)"; why = 'Обновления Windows сервер баз не трогают. Атак через эти уязвимости пока нет, но вход в SQL Server обычно открыт всей сети.'
                fix = 'Сделайте копию баз, включая системные.', "Поставьте $($s.Kb) в нерабочее время: служба SQL Server перезапустится. Кластер и группы доступности обновляйте по одному узлу.", 'Базы 1С после обновления проверять не нужно: формат баз не меняется.' }
        }
        if ($x.Defender.Open) {
            Found @{ key = 'cve-defender'; level = 'warn'; title = 'Защитник Windows: не закрыта уязвимость, которой уже пользуются'; url = "https://msrc.microsoft.com/update-guide/vulnerability/$(@($x.Defender.Cve)[-1])"
                seen = "Стоит $($x.Defender.Have), безопасно с $($x.Defender.Need)", ($x.Defender.Cve -join ', '); why = 'Антивирус работает с правами системы: через его ошибку программа без прав становится администратором.'
                fix = "$(if ($x.Defender.Engine) { 'Обновите ядро и базы: `Update-MpSignature`.' })", "$(if ($x.Defender.Platform) { 'Обновите саму программу: Параметры → Центр обновления Windows, «Обновление платформы защиты от вредоносных программ» (KB4052623).' })",
                    'Не обновляется: проверьте WSUS (нужны «Определения» для Microsoft Defender Antivirus) и доступ в интернет.' }
        }
        if ($bad) {
            Found @{ key = 'cve-app'; level = 'warn'; title = "Программы с уязвимостями, которыми уже пользуются: $($bad.Count)"; url = $bad[0].Url; seen = $bad | ForEach-Object { "$($_.Name) $($_.Have): $($_.Cve), безопасна с $($_.Need)" }
                why = 'Через них заражают компьютер: присланным файлом или чужим сайтом, а серверные программы — прямо по сети.'; fix = @($bad | ForEach-Object { "$($_.Name): поставьте новую версию, $($_.Url)" }) + 'Программа не нужна: удалите её.' }
        }
        if ($new) {
            Found @{ key = 'cve-new'; level = 'info'; title = "Свежие уязвимости в программах: $($new.Count)"; url = $new[0].Url; seen = $new | ForEach-Object { "$($_.Name) $($_.Have): $($_.New -join ', ')" }
                why = 'Об атаках через них сообщило агентство CISA уже после выхода этой сборки. Какая версия безопасна, программа ещё не знает.'; fix = $new | ForEach-Object { "$($_.Name): поставьте последнюю версию, $($_.Url)" } }
        }
        $o = $x.Office
        if ($o.Since -and ($now - [datetime]$o.Since).Days -gt 30) {
            Found @{ key = 'cve-office'; level = 'warn'; title = "Office не обновлялся: пропущены выпуски с $(Day $o.Since)"; url = 'https://learn.microsoft.com/en-us/officeupdates/microsoft365-apps-security-updates'; seen = "$($o.Name), стоит $($o.Have), последняя сборка $($o.Last)"
                why = 'Вирусы приходят в документах и письмах, а дыры в Office закрывают каждый месяц.'; fix = 'Обновите: в Word «Файл» → «Учётная запись» → «Параметры обновления» → «Обновить».', 'Для всех пользователей компьютера: `& "$env:CommonProgramFiles\microsoft shared\ClickToRun\OfficeC2RClient.exe" /update user displaylevel=false forceappshutdown=true`. Открытые документы закроются.' }
        }
    }

    Check 'Известные ошибки обновлений' {   # пока только Windows 11: 24H2–26H2 (сборки 26100–26300) и 26H1 (28000)
        $n = [int]$os.BuildNumber; if (-not $isPC -or $n -lt 26100) { return $NA }; $new = $n -ge 28000
        $t = Get-ScheduledTask -TaskPath '\Microsoft\Windows\CertificateServicesClient\' -TaskName KeyPreGenTask -ErrorAction SilentlyContinue
        if ($t) {
            $code = '0x{0:x8}' -f [long]($t | Get-ScheduledTaskInfo).LastTaskResult; $log = 'Microsoft-Windows-TaskScheduler/Operational'
            $many = @(if ($log -in $logs) { Get-Events $log "*[System[(EventID=324 or EventID=203) and TimeCreated[timediff(@SystemTime) <= 86400000]]]" 500 | Where-Object { $_.Properties[0].Value -like '*KeyPreGenTask' } }).Count
            if ("$($t.State)" -ne 'Disabled' -and ($code -in '0x80090010', '0x80090030' -or $many -ge 50)) {
                $tpm = try { [bool](Get-CimInstance Win32_Tpm -Namespace root\cimv2\Security\MicrosoftTpm -ErrorAction Stop) } catch { $null }
                Found @{ key = 'tpm-task'; level = 'warn'; title = 'Windows тормозит из-за задания KeyPreGenTask'; seen = "Последний ответ задания $code$(if ($many) { ", сбоев и повторов за сутки $(if ($many -ge 500) { 'больше 500' } else { $many })" })", $(if ($null -ne $tpm) { "TPM: $(if ($tpm) { 'есть' } else { 'нет' })" })
                    url = "https://support.microsoft.com/help/$(if ($new) { '5132059' } else { '5132061' })"
                    why = 'После ноябрьского обновления 2026 года Windows 11 без TPM 2.0 или с чужим виртуальным TPM без конца повторяет это задание: процессор занят, вход долгий, окна не отвечают.'
                    fix = 'Включите TPM 2.0 в BIOS (Intel PTT, AMD fTPM), а виртуальной машине добавьте виртуальный TPM. Проверка: `Get-Tpm`. Не очищайте TPM: пропадут ключи Windows Hello.',
                        "TPM включить нельзя: попросите у поддержки Microsoft политику отката «$(if ($new) { 'KB5132265 261203_15271' } else { 'KB5132057 261203_15272' }) Known Issue Rollback», задайте ей «Отключено» и перезагрузите.",
                        'Работать невозможно: отключите само задание, `schtasks /change /tn "\Microsoft\Windows\CertificateServicesClient\KeyPreGenTask" /disable`. Потом верните: без него перестаёт работать гибридное подключение к Entra ID.' }
            }
        }
        $f = Get-Item "$env:windir\System32\drivers\PxHlpa64.sys" -ErrorAction SilentlyContinue; $v = if ($f) { New-Object version $f.VersionInfo.FileMajorPart, $f.VersionInfo.FileMinorPart, $f.VersionInfo.FileBuildPart }
        $ubr = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR
        if ($v -and $v -lt [version]'3.1.17' -and $ubr -lt $(if ($new) { 3779 } else { 10248 }) -and $(try { (Get-CimInstance Win32_DeviceGuard -Namespace root\Microsoft\Windows\DeviceGuard -ErrorAction Stop).VirtualizationBasedSecurityStatus -ne 0 } catch { $true })) {   # без защиты на основе виртуализации драйвер не мешает
            Found @{ key = 'pxhlp'; level = 'warn'; title = 'После обновления Windows может не загрузиться'; seen = "$($f.FullName), версия $v"; url = "https://support.microsoft.com/help/$(if ($new) { '5135564' } else { '5135566' })"
                why = 'Старый драйвер записи дисков (Photoshop Elements 9, прежние Roxio, Corel, Sonic) несовместим с обновлениями от 28.10 до 07.12.2026.'
                fix = "Ставьте сразу $(if ($new) { 'KB5135564' } else { 'KB5135566' }) или более новое: в нём ошибка исправлена.", 'Программа записи дисков не нужна: удалите её и перезагрузите.',
                    'Компьютер уже не загружается: в среде восстановления выберите «Поиск и устранение неисправностей → Дополнительные параметры → Быстрое восстановление компьютера» или в командной строке переименуйте файл `PxHlpa64.sys` в папке `Windows\System32\drivers`.' }
        }
    }

    Check 'Перезагрузка' {
        $why = @()
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $why += 'установка компонентов Windows' }
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $why += 'Центр обновления' }
        $days = [math]::Floor($up.TotalDays)
        $fast = $isPC -and (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -ErrorAction SilentlyContinue).HiberbootEnabled -eq 1
        $fix = 'Перезагрузите компьютер.', $(if ($fast) { 'Нужна именно «Перезагрузка». Включён быстрый запуск, и «Завершение работы» систему не перезапускает.' })
        if ($why) {
            Found @{ key = 'reboot'; level = 'warn'; title = 'Windows ждёт перезагрузки'; seen = "Просит: $($why -join ', ')", "Работает без перезагрузки $days дн."; why = 'Обновления установлены наполовину: новые не ставятся, программы могут сбоить.'; fix = $fix }
        } elseif ($isPC -and $days -ge 14) {
            Found @{ key = 'uptime'; level = 'info'; title = "Компьютер не перезагружали $days дн."; seen = "Последняя загрузка $(When $os.LastBootUpTime)"; why = 'За это время копятся утечки памяти и зависшие процессы. Перезагрузка снимает многие жалобы на медленную работу.'; fix = $fix }
        }
    }

    Check 'Активация Windows' {
        $l = Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" | Select-Object -First 1
        $trial = "$($cv.EditionID)" -match 'Eval'; $full = if ($isPC) { 'Пробную Windows для ПК перевести в полную нельзя: переустановите её с обычного образа.' } elseif ($isDC) { 'Контроллер домена перевести из пробной версии в полную нельзя: поднимите новый на купленной Windows и передайте ему роли.' } else { "Переведите её в полную: ``DISM /Online /Set-Edition:$($cv.EditionID -replace 'Eval') /ProductKey:КЛЮЧ /AcceptEula``." }
        if ($l -and $l.LicenseStatus -ne 1) {
            Found @{ key = 'license'; level = 'warn'; title = 'Windows не активирована'; seen = "$($l.Name), причина 0x$('{0:X8}' -f $l.LicenseStatusReason)"
                why = "Ключ не подтверждён: не найден сервер KMS, сменилось железо или закончился пробный срок.$(if ($trial) { ' Пробная Windows после него выключается каждый час.' })"
                fix = 'Подробности: `slmgr /dlv`. Повторить активацию: `slmgr /ato`.', $(if ($trial) { $full; if ((Get-CimInstance SoftwareLicensingService).RemainingWindowsReArmCount) { 'Выиграть время: `slmgr /rearm` и перезагрузка начинают пробный срок заново.' } } else { 'KMS: проверьте запись `nslookup -type=srv _vlmcs._tcp` и порт 1688.' }) }
        } elseif ($trial) {
            $left = [math]::Floor($l.GracePeriodRemaining / 1440)
            Found @{ key = 'license'; level = $(if ($left -lt 60) { 'warn' } else { 'info' }); title = "Это пробная Windows, осталось $left дн."; seen = $l.Name; why = 'Когда срок выйдет, она начнёт выключаться каждый час.'; fix = $full }
        }
    }

    # ── Защита ──
    Check 'Антивирус' {
        $other = @(if ($isPC) {   # на ПК антивирусы сообщают о себе Центру безопасности: 0x1000 включён, 0x10 базы устарели
            Get-CimInstance -Namespace root\SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction SilentlyContinue | Where-Object { $_.displayName -notmatch 'Defender' } |
                ForEach-Object { [pscustomobject]@{ Name = $_.displayName; On = [bool]($_.productState -band 0x1000); Old = [bool]($_.productState -band 0x10) } }
        } else {
            $services | Where-Object { $_.State -eq 'Running' -and "$($_.DisplayName) $($_.PathName)" -match $Antivirus -and "$($_.Name) $($_.DisplayName)" -notmatch $NotAntivirus } | Select-Object -First 1 | ForEach-Object { [pscustomobject]@{ Name = $_.DisplayName; On = $true; Old = $false } }
        })
        $on = @($other | Where-Object On)
        $old = @($on | Where-Object Old | ForEach-Object { "$($_.Name): базы устарели" })
        if (-not $on) {
            try { $m = Get-MpComputerStatus } catch { $m = $null }
            if (-not $m.AMServiceEnabled -or -not $m.RealTimeProtectionEnabled) {
                Found @{ key = 'av'; level = 'warn'; title = 'Антивирус выключен'; seen = $(if ($m) { 'Защита Microsoft Defender в реальном времени выключена' } else { 'Microsoft Defender не установлен или не отвечает' }), 'Другого работающего антивируса не видно'
                    why = 'Компьютер не защищён от вредоносных программ.'; fix = 'Включите Defender: `Set-MpPreference -DisableRealtimeMonitoring $false`.', 'Не включается: проверьте групповые политики и защиту от подделки (Tamper Protection).', 'Стоит другой антивирус, которого скрипт не узнал: проверьте его в консоли управления.' }
            } elseif ($m.AntivirusSignatureAge -gt 7) { $old += "Microsoft Defender: базам $($m.AntivirusSignatureAge) дн." }
            $active = @(if ($m) { Get-MpThreat -ErrorAction SilentlyContinue | Where-Object IsActive })
            if ($active) {
                Found @{ key = 'virus'; level = 'crit'; title = 'На компьютере активна вредоносная программа'; seen = $active | ForEach-Object { "$($_.ThreatName): $(@($_.Resources)[0])" }; why = 'Defender нашёл угрозу, но она ещё не обезврежена.'
                    fix = 'Отключите компьютер от сети.', 'Удалите угрозу: `Remove-MpThreat`, затем `Start-MpScan -ScanType FullScan`.', 'Не удаляется: автономная проверка `Start-MpWDOScan`. Компьютер сразу перезагрузится.' }
            }
        }
        if ($old) { Found @{ key = 'av'; level = 'warn'; title = 'Антивирусные базы устарели'; seen = $old; why = 'Свежие угрозы антивирус не узнает.'; fix = 'Обновите базы. Для Defender: `Update-MpSignature`.', 'Не обновляются: проверьте прокси, сервер управления антивирусом или WSUS.' } }
    }

    Check 'App Control (WDAC)' {
        # Политики блокировки кода Windows (Windows Defender Application Control). Нет политик — нет и защиты, но и не ошибка.
        try { $pol = @(Get-CimInstance -Namespace root\Microsoft\Windows\DDAC -ClassName MSFT_WdacPolicy -ErrorAction Stop) } catch { return $NA }
        if (-not $pol) {
            Found @{ key = 'wdac'; level = $(if ($isPC) { 'info' } else { 'warn' }); title = 'App Control не настроен'; url = 'https://learn.microsoft.com/en-us/windows/security/threat-protection/windows-defender-application-control/app-control-for-business/app-control-for-business-design-guide'
                seen = 'Нет ни одной политики блокировки кода'; why = 'Без App Control вирусы без подтверждения запускают любую программу, даже если антивирус их не уловит. На серверах и контроллерах это обычно требование безопасности.'
                fix = 'Настройте политику App Control и внедрите её. Начните с «AuditOnly» (смотрю события `Microsoft-Windows-AppControl/EventLog`), чтобы не заблокировать работающие программы.', 'Не на серверах: защита стоит на уровнях групповых политик и Центра управления.' }
            return
        }
        $enf = @($pol | Where-Object { $_.EnforcementMode -eq 'Enforce' })
        $aud = @($pol | Where-Object { $_.EnforcementMode -eq 'AuditOnly' })
        $svc = @(Get-CimInstance Win32_Service -Filter "Name='AppIDSvc'" -ErrorAction SilentlyContinue) | Select-Object -First 1
        if ($enf -and $svc -and $svc.State -ne 'Running') {
            Found @{ key = 'wdac'; level = 'warn'; title = 'App Control включён, но служба не работает'; url = 'https://learn.microsoft.com/en-us/windows/security/threat-protection/windows-defender-application-control/app-control-for-business/app-control-for-business-design-guide'
                seen = "Политики: $($enf.Count) включенных, $($aud.Count) аудита. Служба AppIDSvc: $($svc.State)"; why = 'Служба AppIDSvc проверяет каждый запуск по политике. Без неё блокировки не выполняются.'
                fix = 'Запустите службу: `Set-Service AppIDSvc -StartupType Automatic; Start-Service AppIDSvc`. Не запускается: проверьте журнал «Система».' }
        } else {
            $st = if ($svc) { $svc.State } else { 'нет данных' }
            Found @{ key = 'wdac'; level = 'info'; title = 'App Control активен'; url = 'https://learn.microsoft.com/en-us/windows/security/threat-protection/windows-defender-application-control/app-control-for-business/app-control-for-business-design-guide'
                seen = "Политики: $($enf.Count) включенных, $($aud.Count) аудита. Служба AppIDSvc: $st";
                why = 'Программы запускаются только по подписанной политике: это сильная защита от неизвестов и вирусов.' }
        }
    }

    Check 'Файлы системы' {
        # Вирусы портят системные файлы или подменяют их копиями в папках пользователя. Чистая копия — только от Microsoft, с подписью.
        $broken = @(); $ghost = @()
        foreach ($d in "$env:SystemRoot\System32", "$env:SystemRoot\SysWOW64") {
            foreach ($n in Get-SystemFiles) {
                $f = "$d\$n"
                if (-not (Test-Path -LiteralPath $f)) { continue }
                try {
                    $sig = Get-AuthenticodeSignature -LiteralPath $f
                    if ("$($sig.Status)" -ne 'Valid' -or "$($sig.SignerCertificate.Subject)" -notmatch 'Microsoft') { $broken += "$($d -replace '^.*\\', '')\${n}: $(if ($sig.SignerCertificate) { 'подпись не Microsoft' } else { "подпись: $($sig.Status)" })" }
                } catch { }
            }
        }
        foreach ($d in "$env:TEMP", "$env:APPDATA", "$env:USERPROFILE\Downloads", "$env:USERPROFILE\Desktop") {
            foreach ($n in Get-SystemFiles) { if (Test-Path -LiteralPath "$d\$n") { $ghost += "$d\$n" } }
        }
        if ($broken -or $ghost) {
            Found @{ key = 'files'; level = $(if ($broken) { 'crit' } else { 'warn' }); title = $(if ($broken) { 'Файлы системы повреждены' } else { 'Подозрительные копии системных файлов' })
                why = $(if ($broken) { 'Системный файл перезаписан вредоносной программой или сбит: Windows начинает сбоить, а сама такое не чинит.' } else { 'То же имя системного файла стоит в папке пользователя: так вредоносные программы обманывают те, кто запускает их по имени.' })
                seen = @($broken) + @($ghost)
                fix = 'Починить: инструмент «Починить файлы системы» — скачает чистую копию для этой Windows и заменит повреждённую.', 'Сначала бескровная проверка: «Восстановить файлы Windows» (DISM и SFC) — она возьмёт файлы из хранилища компонентов.', 'Проверьте компьютер антивирусом полной проверки: сбитые файлы — часто часть вируса, и заменить их недостаточно.' } }
    }

    Check 'Сертификаты Secure Boot' {
        $k = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot'
        if ((Get-ItemProperty "$k\State" -ErrorAction SilentlyContinue).UEFISecureBootEnabled -ne 1) { return $NA }
        $st = "$((Get-ItemProperty "$k\Servicing" -ErrorAction SilentlyContinue).UEFICA2023Status)"
        $e = Get-Events 'System' "*[System[Provider[@Name='Microsoft-Windows-TPM-WMI'] and (EventID=1032 or EventID=1795 or EventID=1796 or EventID=1800 or EventID=1801 or EventID=1802 or EventID=1803 or EventID=1808)]]" 1
        if ($st -eq 'Updated' -or $e.Id -eq 1808) { return }
        $hint = @{ 1032 = 'Обновление остановлено, чтобы не сработал BitLocker. Проверьте, что ключ восстановления сохранён, и приостановите защиту на одну перезагрузку: `Suspend-BitLocker -MountPoint C: -RebootCount 1`.'
            1795 = 'Прошивка отказалась принять сертификаты.'; 1796 = 'Запись сертификатов не удалась.'; 1800 = 'Нужна перезагрузка.'; 1801 = 'Сертификаты готовы, но ещё не записаны в BIOS.'
            1802 = 'Для этой модели известна ошибка прошивки: не обновляйте сертификаты силой, пока не обновите BIOS.'; 1803 = 'Производитель ещё не дал подписанный ключ для этой модели.' }
        Found @{ key = 'secureboot'; level = 'warn'; title = 'Сертификаты Secure Boot устарели'; url = "$MS/windows-client/windows-security/update-secure-boot-certificates"
            seen = "Состояние: $(if ($st) { $st } else { 'нет данных' })$(if ($e) { ", событие $($e.Id) от $(When $e.TimeCreated)" })"
            why = 'Сертификаты 2011 года истекли в 2026. Компьютер загружается, но больше не получает исправлений загрузчика.'
            fix = $hint[[int]$e.Id], 'До работ с BIOS сохраните ключ BitLocker: `manage-bde -protectors -get C:`.', 'Обновите BIOS с сайта производителя, затем поставьте обновления Windows и перезагрузите дважды.' }
    }

    Check 'Сертификаты компьютера' {
        $used = @{}
        foreach ($b in Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services\HTTP\Parameters\SslBindingInfo', 'HKLM:\SYSTEM\CurrentControlSet\Services\HTTP\Parameters\SslSniBindingInfo' -ErrorAction SilentlyContinue) {
            $h = $b.GetValue('SslCertHash'); if ($h) { $used[-join ($h | ForEach-Object { $_.ToString('X2') })] = "HTTPS $($b.PSChildName)" }
        }
        $rdp = Get-CimInstance -Namespace root\cimv2\TerminalServices -ClassName Win32_TSGeneralSetting -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($rdp.SSLCertificateSHA1Hash) { $used["$($rdp.SSLCertificateSHA1Hash)"] = 'удалённый рабочий стол' }
        foreach ($c in Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Issuer -notmatch 'MS-Organization' }) {
            $left = ($c.NotAfter.Date - $now.Date).Days; $where = $used[$c.Thumbprint]; $over = $c.NotAfter -le $now
            if ($left -ge 20 -or ($c.NotAfter - $now).TotalDays -gt ($c.NotAfter - $c.NotBefore).TotalDays / 4 -or ($over -and -not $where)) { continue }   # короткоживущие продлеваются сами
            Found @{ key = 'cert'; level = $(if ($left -lt 7 -and $where) { 'crit' } else { 'warn' }); title = $(if ($over) { 'Сертификат просрочен' } elseif ($left) { "Сертификат истекает через $left дн." } else { 'Сертификат истекает сегодня' })
                seen = "$(if ($c.Subject) { $c.Subject } else { $c.Thumbprint }), до $(Day $c.NotAfter)", $(if ($where) { "Используется: $where" })
                why = $(if ($over) { 'Сайт, почта или подключение выдают ошибку безопасности.' } else { 'Когда срок выйдет, сайт, почта или подключение начнут выдавать ошибку безопасности.' })
                fix = 'Выпустите новый сертификат и привяжите его в той же программе.', 'Публичные сертификаты живут не дольше 200 дней, с марта 2027 — 100. Настройте автоматический выпуск (ACME).' }
        }
    }

    # ── Рабочее место ──
    Check 'Устройства и драйверы' {
        $d = @(Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode<>0' | Where-Object { $_.ConfigManagerErrorCode -notin 22, 24, 45 -and $_.PNPDeviceID -notmatch '^(VMBUS|ROOT\\VMBUS)' })
        if ($d) {
            $broken = @($d | Where-Object { $_.ConfigManagerErrorCode -ne 28 })
            Found @{ key = 'device'; level = $(if ($broken) { 'warn' } else { 'info' }); title = $(if ($broken) { 'Устройство не работает' } else { 'Не установлен драйвер' })
                seen = $d | Select-Object -First 6 | ForEach-Object { "$(if ($_.Name) { $_.Name } else { $_.PNPDeviceID }): код $($_.ConfigManagerErrorCode)$(if ($DeviceErrors[[int]$_.ConfigManagerErrorCode]) { ", $($DeviceErrors[[int]$_.ConfigManagerErrorCode])" })" }
                why = 'Windows не смогла запустить устройство или не нашла для него драйвер.'
                fix = 'Поставьте драйвер с сайта производителя ПК по серийному номеру.', $(if ($broken) { 'Код 43 или 10: отключите питание на минуту, переподключите устройство, проверьте на другом ПК.' }), $(if ($broken) { 'Началось после обновления: откатите драйвер в Диспетчере устройств.' }) }
        }
    }

    Check 'Принтеры и очередь печати' {
        $port = @{}; foreach ($p in Get-CimInstance Win32_TCPIPPrinterPort) { $port[$p.Name] = "$($p.HostAddress):$(if ($p.PortNumber) { $p.PortNumber } else { 9100 })" }
        $prn = @(Get-CimInstance Win32_Printer)
        $jobs = @(Get-CimInstance Win32_PrintJob | ForEach-Object { ($_.Name -replace ',\s*\d+$') })
        $dead = @(Get-DeadPorts ($prn | ForEach-Object { $port[$_.PortName] } | Where-Object { $_ }))
        $off = @($prn | Where-Object { $port[$_.PortName] -in $dead -and $port[$_.PortName] } | ForEach-Object { "$($_.Name): $($port[$_.PortName]) не отвечает" }) + @($prn | Where-Object WorkOffline | ForEach-Object { "$($_.Name): включён режим «Работать автономно»" })
        if ($off) {
            $waiting = $prn | Where-Object { ($port[$_.PortName] -in $dead -or $_.WorkOffline) -and $_.Name -in $jobs }
            Found @{ key = 'printer'; level = $(if ($waiting) { 'warn' } else { 'info' }); title = 'Принтер недоступен'; seen = $off | Select-Object -First 8
                why = 'Принтер выключен, сменил адрес или отключён от сети. Задания копятся в очереди и не печатаются.'
                fix = 'Напечатайте на самом принтере страницу настроек и сверьте его IP-адрес с портом в Windows.', 'Адрес сменился: закрепите его в DHCP резервированием и исправьте порт.', 'Режим «Работать автономно» снимается в окне очереди печати, меню «Принтер».' }
        }
        $dir = "$((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Printers' -ErrorAction SilentlyContinue).DefaultSpoolDirectory)"; if (-not $dir) { $dir = "$env:SystemRoot\System32\spool\PRINTERS" }
        $stuck = @(Get-ChildItem -LiteralPath $dir -Filter *.SPL -Force | Where-Object { $_.LastWriteTime -lt $now.AddHours(-1) } | Sort-Object LastWriteTime)
        if ($stuck) {
            Found @{ key = 'spool'; level = 'warn'; title = 'В очереди печати застряли задания'; seen = "$($stuck.Count) шт., самое старое от $(When $stuck[0].LastWriteTime), всего $(Format-Size ($stuck | Measure-Object Length -Sum).Sum)"
                url = 'https://winitpro.ru/index.php/2016/04/12/prinuditelnaya-ochistka-ocheredi-pechati-v-windows/'; why = 'Зависшее задание не пускает остальные: принтер исправен, но не печатает.'
                fix = "Очистите очередь: ``Stop-Service Spooler -Force; Remove-Item '$dir\*' -Force; Start-Service Spooler``. Пропадут все задания в очереди.", 'Застревает снова: переустановите драйвер принтера и проверьте его порт.' }
        }
    }

    Check 'Профили пользователей' {
        $bak = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList' | Where-Object PSChildName -like '*.bak')
        $tmp = @(Get-Events 'Application' "*[System[Provider[@Name='Microsoft-Windows-User Profiles Service'] and EventID=1511 and $since]]")
        if ($bak -or $tmp) {
            Found @{ key = 'profile'; level = 'warn'; title = 'Пользователь входит с временным профилем'; url = 'https://winitpro.ru/index.php/2020/04/08/sluzhbe-profilej-polzovatelej-ne-udalos-vojti-v-sistemu/'
                seen = @($bak | ForEach-Object { "$($_.GetValue('ProfileImagePath')), ветка $($_.PSChildName)" }) + $(if ($tmp) { "Вход с временным профилем: $(Often $tmp.Count $tmp[0].TimeCreated)" })
                why = 'Windows не смогла загрузить профиль. Рабочий стол пустой, и всё сохранённое в этом сеансе пропадёт.'
                fix = 'Попросите ничего не сохранять на рабочий стол и выйти из системы.', 'Войдите администратором, откройте `HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList` и сделайте экспорт ветки.',
                    'Две ветки с одним SID: ту, что без .bak, переименуйте в .old, у другой уберите .bak. Значения State и RefCount поставьте 0, проверьте ProfileImagePath.', 'Перезагрузите. Не помогло: проверьте NTUSER.DAT, диск и антивирус.' }
        }
    }

    if ($isPC) {
        Check 'Время загрузки' {
            $log = 'Microsoft-Windows-Diagnostics-Performance/Operational'
            $boots = @(Get-Events $log '*[System[EventID=100]]' 5 | ForEach-Object { $_.Properties[5].Value / 1000 } | Sort-Object)
            if (-not $boots) { return $NA }; if ($boots[[math]::Floor($boots.Count / 2)] -lt 120) { return }
            $slow = Get-Events $log "*[System[(EventID=101 or EventID=102 or EventID=103) and TimeCreated[timediff(@SystemTime) <= 2592000000]]]" 200 | ForEach-Object {
                [pscustomobject]@{ Name = (@("$($_.Properties[4].Value)", "$($_.Properties[2].Value)") -replace '\0' | Where-Object { $_.Trim() } | Select-Object -First 1); Sec = $_.Properties[8].Value / 1000 } } |
                Group-Object Name | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Sec = ($_.Group | Measure-Object Sec -Maximum).Maximum } } | Sort-Object Sec -Descending | Select-Object -First 4
            Found @{ key = 'slow-boot'; level = 'warn'; title = 'Компьютер долго загружается'; seen = "Обычно $([math]::Round($boots[[math]::Floor($boots.Count / 2)])) с, замеров: $($boots.Count)", $(if ($slow) { "Сильнее всего задерживают: $(($slow | ForEach-Object { "$($_.Name) (+$([math]::Round($_.Sec)) с)" }) -join ', ')" })
                why = 'Windows сама измеряет загрузку до готового рабочего стола. На SSD это обычно меньше минуты.'
                fix = 'Уберите лишнее из автозагрузки: Диспетчер задач → Автозагрузка.', 'Названные программы и драйверы обновите или удалите.', 'Система на жёстком диске: перенесите её на SSD.' }
        }
        if (Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue) {
            Check 'Батарея ноутбука' {
                $was = (Get-CimInstance -Namespace root\wmi -ClassName BatteryStaticData | Select-Object -First 1).DesignedCapacity
                $is = (Get-CimInstance -Namespace root\wmi -ClassName BatteryFullChargedCapacity | Select-Object -First 1).FullChargedCapacity
                if ($was -gt 0 -and $is -gt 0 -and $is / $was -lt 0.5) {
                    Found @{ key = 'battery'; level = 'info'; title = 'Батарея ноутбука изношена'; seen = "Держит $([math]::Round(100 * $is / $was))% от начальной ёмкости"; why = 'Ноутбук быстро садится и может выключаться без предупреждения.'; fix = 'Замените батарею. Подробный отчёт: `powercfg /batteryreport`.', 'Корпус вздулся: сразу отключите и не используйте.' }
                }
            }
        }
    }

    # ── Резервное копирование ──
    $backupCause = { param([string]$Text) if ($Text -match 'VSS|shadow|snapshot|тенев|снимк') { 'vss-writer', 'vss-lost' } elseif ($Text -match 'space|мест') { 'space', 'space-sys' } }   # причину берём из текста события
    foreach ($s in $services | Where-Object { $_.State -eq 'Running' -and $_.Name -match '^MSSQL(SERVER$|\$)' }) {
        $inst = if ($s.Name -eq 'MSSQLSERVER') { '.' } else { ".\$($s.Name.Substring(6))" }
        Check "Базы SQL Server: $($s.Name)" {
            $sql = "SELECT d.name, d.state_desc AS state, d.recovery_model_desc AS model, d.create_date AS made,
                (SELECT MAX(backup_finish_date) FROM msdb.dbo.backupset b WHERE b.database_name = d.name AND b.type IN ('D', 'I')) AS data,
                (SELECT MAX(backup_finish_date) FROM msdb.dbo.backupset b WHERE b.database_name = d.name AND b.type = 'L') AS log
                FROM sys.databases d WHERE d.database_id > 4 AND d.source_database_id IS NULL"
            $db = New-Object Data.DataTable
            [void](New-Object Data.SqlClient.SqlDataAdapter $sql, "Server=$inst;Integrated Security=true;Connect Timeout=5").Fill($db)
            $age = { param($d) if ($d -is [DBNull]) { 'никогда' } else { When $d } }
            $broken = @($db | Where-Object { $_.state -notin 'ONLINE', 'OFFLINE', 'RESTORING' }); $on = @($db | Where-Object { $_.state -eq 'ONLINE' -and $_.made -lt $now.AddDays(-2) })
            $noCopy = @($on | Where-Object { $_.data -is [DBNull] -or $_.data -lt $now.AddDays(-7) }); $noLog = @($on | Where-Object { $_.model -ne 'SIMPLE' -and ($_.log -is [DBNull] -or $_.log -lt $now.AddDays(-2)) })
            if ($broken) {
                Found @{ key = 'sql-disk'; level = 'crit'; title = 'База SQL Server не открывается'; seen = $broken | ForEach-Object { "$($_.name): $($_.state)" }; why = 'SQL Server не смог открыть или восстановить базу при запуске: нет файла, нет места или база повреждена.'
                    fix = 'Причина записана в журнале SQL Server сразу после запуска: `EXEC sp_readerrorlog`.', 'Проверьте, на месте ли диск и файлы базы и есть ли свободное место.', 'База повреждена: восстановите из последней копии. Не отсоединяйте её.' }
            }
            if ($noCopy) {
                Found @{ key = 'sql-backup'; level = 'crit'; title = 'У баз SQL Server нет свежей копии'; seen = $noCopy | Select-Object -First 10 | ForEach-Object { "$($_.name): последняя копия $(& $age $_.data)" }; why = 'При отказе диска или атаке шифровальщика базу будет не из чего восстановить.'
                    put = @{ 'БАЗА' = $noCopy | ForEach-Object { $_.name } }
                    fix = 'Сделайте копию сейчас: `BACKUP DATABASE [БАЗА] TO DISK = ''БАЗА.bak'' WITH CHECKSUM`. Файл ляжет в папку копий этого SQL Server.', 'Поставьте ежедневное копирование в расписание и раз в месяц проверяйте восстановление.', 'ВМ копируется целиком (Veeam и подобные): включите обработку приложений, иначе SQL Server о копии не знает.' }
            }
            if ($noLog) {
                Found @{ key = 'sql-nolog'; level = 'warn'; title = 'Журналы транзакций SQL Server не копируются'; seen = $noLog | Select-Object -First 10 | ForEach-Object { "$($_.name): модель $($_.model), копия журнала $(& $age $_.log)" }; why = 'В модели FULL журнал растёт, пока его не скопируют, и однажды займёт весь диск.'
                    put = @{ 'БАЗА' = $noLog | ForEach-Object { $_.name } }
                    fix = 'Добавьте копирование журнала каждые 15–60 минут.', 'Восстановление на момент времени не нужно: переключите базу в SIMPLE, `ALTER DATABASE [БАЗА] SET RECOVERY SIMPLE`.' }
            }
        }
    }
    if (-not $isPC) {
        Check 'Компоненты теневого копирования (VSS)' {
            $name = ''; $bad = @()
            foreach ($l in vssadmin list writers) { if ($l -match "['`"](.+)['`"]") { $name = $Matches[1] } elseif ($l -match '\[(\d+)\]' -and [int]$Matches[1] -ge 6) { $bad += $name } }   # состояния 6 и выше — ошибки
            if ($LASTEXITCODE) { throw "vssadmin вернул код $LASTEXITCODE" }
            if ($bad) {
                Found @{ key = 'vss-writer'; level = 'crit'; title = 'Сбой VSS: резервное копирование может не сработать'; seen = "В состоянии ошибки: $($bad -join ', ')"; url = 'https://www.veeam.com/kb2041'
                    why = 'Программа копирования просит Windows заморозить данные, а этот компонент не отвечает.'
                    fix = @($bad | ForEach-Object { if ($WriterService[$_]) { "${_}: ``Restart-Service $($WriterService[$_])``. Учтите, что служба прервётся." } else { "${_}: перезапустите службу этой программы." } }) +
                        'Проверьте: `vssadmin list writers`, у всех должно быть состояние [1]. Не помогло: перезагрузите сервер.' + 'Повторяется: смотрите нагрузку на диск во время копирования и события VSS в журнале «Приложение».' }
            }
        }
        Check 'Резервное копирование сервера' {
            $e = @(Get-Events 'Microsoft-Windows-Backup' '*[System[(EventID=4 or Level=2) and TimeCreated[timediff(@SystemTime) <= 2592000000]]]' 50)
            if (-not $e) {
                if ($services | Where-Object { "$($_.Name) $($_.DisplayName)" -match $BackupTools }) { return $NA }   # копирует другая программа, её итог отсюда не виден
                Found @{ key = 'no-backup'; level = $(if ($isVM) { 'info' } else { 'warn' }); title = 'Не видно, чтобы этот сервер копировали'; seen = 'Нет ни службы программы копирования, ни записей архивации Windows за месяц'
                    why = $(if ($isVM) { 'Виртуальную машину обычно копируют через гипервизор, изнутри этого не видно. Но если её забыли добавить в задание, восстанавливать будет не из чего.' } else { 'При отказе диска или атаке шифровальщика восстанавливать будет не из чего.' })
                    put = @{ 'ДИСК' = Get-Volume | Where-Object { $_.DriveLetter -and "$($_.DriveType)" -eq 'Fixed' -and "$($_.DriveLetter):" -ne $env:SystemDrive } | Sort-Object SizeRemaining | Select-Object -Last 1 | ForEach-Object { "$($_.DriveLetter):" } }
                    fix = 'Найдите этот сервер в заданиях копирования и проверьте дату последней копии.', 'Не нашли: сделайте копию сейчас, `Install-WindowsFeature Windows-Server-Backup`, затем `wbadmin start backup -backupTarget:ДИСК -allCritical -vssFull -quiet`, и добавьте сервер в задание. Внешний диск или сетевая папка надёжнее: копия переживёт отказ этого сервера.',
                        'Держите одну копию там, куда с сервера не попасть: шифровальщик портит и копии. Раз в квартал проверяйте восстановление.' }
                return
            }
            $good = $e | Where-Object Id -eq 4 | Select-Object -First 1
            if ($e[0].Level -eq 2 -or ($now - $e[0].TimeCreated).Days -gt 7) {
                Found @{ key = 'backup'; level = 'crit'; cause = & $backupCause (Get-EventText $e[0] 600); title = 'Резервная копия сервера не создаётся'; seen = "Последняя удачная: $(if ($good) { When $good.TimeCreated } else { 'не найдена за месяц' })", $(if ($e[0].Level -eq 2) { "$(When $e[0].TimeCreated), событие $($e[0].Id): $(Get-EventText $e[0])" })
                    why = 'При отказе диска или атаке шифровальщика восстанавливать будет не из чего.'; fix = 'Проверьте место и доступность диска или папки для копий.', 'Проверьте `wbadmin get versions` и `vssadmin list writers`.', 'Запустите копию вручную и проверьте восстановление одного файла.' }
            }
        }
        if (Get-Command Get-VMSnapshot -ErrorAction SilentlyContinue) {
            Check 'Снимки виртуальных машин' {
                $s = @(Get-VM | Get-VMSnapshot | Where-Object { $_.CreationTime -lt $now.AddDays(-7) } | Sort-Object CreationTime)
                if ($s) {
                    $cut = $s | Select-Object -First 5 | ForEach-Object { '`Remove-VMSnapshot -VMName {0} -Name {1}`' -f (Quote $_.VMName), (Quote $_.Name) }
                    Found @{ key = 'snapshot'; level = 'warn'; title = 'Старые снимки виртуальных машин'; seen = $s | Select-Object -First 8 | ForEach-Object { "$($_.VMName): «$($_.Name)» от $(Day $_.CreationTime)" }; why = 'Снимок растёт с каждой записью: ВМ тормозит, а место на хосте кончается.'
                        fix = "Удалите ненужные в спокойное время: $($cut -join ', '). Слияние нагрузит диск.", 'Не храните снимки вместо резервных копий.' }
                }
            }
        }
    }
    $logs = [Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.GetLogNames()
    foreach ($log in 'Veeam Backup', 'Veeam Agent' | Where-Object { $_ -in $logs }) {
        Check "Задания $log" {
            $jobs = @(Get-Events $log "*[System[EventID=190 and $since]]" 2000 | Group-Object { if ((Get-EventText $_) -match "'(.+?)'") { $Matches[1] } else { '' } } | ForEach-Object { $_.Group[0] } | Where-Object Level -eq 2)
            if ($jobs) {
                Found @{ key = 'backup'; level = 'crit'; cause = & $backupCause (($jobs | ForEach-Object { Get-EventText $_ 600 }) -join ' '); title = 'Задание Veeam завершилось ошибкой'; seen = $jobs | Select-Object -First 8 | ForEach-Object { "$(When $_.TimeCreated): $(Get-EventText $_)" }; why = 'Последний запуск задания неудачный, свежей копии нет.'
                    fix = 'Откройте статистику задания в консоли Veeam: там причина по каждой машине.', 'Частые причины: нет места в хранилище, сбой VSS на машине, сменился пароль учётной записи.', 'После исправления запустите задание вручную и дождитесь успеха.' }
            }
        }
    }

    Check 'Серверные службы' {
        # Exchange, Veeam, 1С и кластер — смотрим состояние ключевых служб и события, когда они есть. Без них — тихо.
        $down = @()
        $roles = [ordered]@{
            'Exchange'  = 'MSExchange'
            'Veeam'     = 'Veeam'
            '1С'        = '1C'
            'Кластер'   = 'ClusSvc'
        }
        foreach ($role in $roles.Keys) {
            $pat = $roles[$role]
            $ours = @($services | Where-Object { "$($_.Name) $($_.DisplayName)" -match $pat })
            if (-not $ours) { continue }
            foreach ($s in $ours) {
                if ($s.State -eq 'Running') { continue }
                $ev = Get-Events 'System' "*[System[Provider[@Name='Service Control Manager'] and TimeCreated[timediff(@SystemTime) <= 86400000] and (EventID=7034 or EventID=7031) and Data[0]='$($s.Name)']]]" 200
                $why = if ($ev) { " $(When $ev[0].TimeCreated), $($ev[0].Id): $(Get-EventText $ev[0])" } else { '' }
                $down += "«$($s.DisplayName)» ($($s.Name)): $($s.State)$why"
            }
        }
        if ($down) {
            Found @{ key = 'svc-server'; level = 'crit'; title = 'Ключевая серверная служба не работает'; url = 'https://learn.microsoft.com/en-us/troubleshoot/windows-server/'
                seen = $down | Select-Object -First 8; why = 'Серверная роль перестала отвечать: почта, копии или 1С пропадают для тех, кто на ней работает.'
                fix = 'Запустите службу: `Start-Service ИМЯ`. Не запускается: смотрите журнал «Система», событие службы.', 'После запуска проверьте саму роль: Exchange — `Get-ExchangeServer | Format-List Name, Services`, 1С — откройте базу, кластер — `Get-ClusterResource`.' }
        }
    }

    # ── Журналы событий по базе знаний ──
    $known = @{}
    foreach ($g in $Rules | Group-Object { $_.log } | Where-Object { $_.Name -in $logs }) {
        Check "Журнал «$($g.Name)» за $span" {
            $want = @{}; foreach ($r in $g.Group) { foreach ($s in $r.ev.Keys) { $want[$s] = @($want[$s]) + $r.ev[$s] | Where-Object { $_ } } }
            $xml = foreach ($s in $want.Keys) { "<Select Path='$($g.Name)'>*[System[$(if ($s -ne '*') { "Provider[@Name='$s'] and " })($(($want[$s] | ForEach-Object { "EventID=$_" }) -join ' or ')) and $($since.Replace('<', '&lt;'))]]</Select>" }
            $which = @{}; $hits = @{}
            foreach ($e in Get-Events '' "<QueryList><Query Id='0' Path='$($g.Name)'>$xml</Query></QueryList>") {
                $id = "$($e.ProviderName)|$($e.Id)"
                if (-not $which.ContainsKey($id)) {   # какие правила подходят, решаем один раз на пару «источник и номер»
                    $which[$id] = @(foreach ($r in $g.Group) { $ids = if ($r.ev[$e.ProviderName]) { $r.ev[$e.ProviderName] } elseif ($r.match -and $e.ProviderName -match $r.match) { $r.ev['*'] }; if ($e.Id -in $ids) { $r } })
                    if ($which[$id]) { $known[$id] = $true }
                }
                foreach ($r in $which[$id]) {
                    if ($r.bad -and $e.Level -notin 1, 2, 3) { continue }
                    $who = if ($r.who) { try { $r.who -f @($e.Properties | ForEach-Object { "$($_.Value)".Trim() }) } catch { '' } } elseif ($r.id) { "событие $($e.Id)" } else { '' }
                    if (-not $hits[$r.title]) { $hits[$r.title] = @{} }
                    if (-not $hits[$r.title][$who]) { $hits[$r.title][$who] = [pscustomobject]@{ Who = $who; Count = 0; Last = $e } }
                    $hits[$r.title][$who].Count++
                }
            }
            foreach ($r in $g.Group | Where-Object { $hits[$_.title] }) {
                $external = $true
                $shown = @($hits[$r.title].Values | Where-Object { $_.Count -ge [math]::Max(1, [int]$r.min) -and (-not $r.here -or ($_.Who -match 'Harddisk(\d+)' -and $diskName[[int]$Matches[1]] -and -not $removable[[int]$Matches[1]])) } | Sort-Object Count -Descending | Select-Object -First 5)
                $seen = @(foreach ($h in $shown) {
                    $label = $h.Who; $from = " ($($h.Last.ProviderName), событие $($h.Last.Id))"
                    if ($label -match 'Harddisk(\d+)') {
                        $n = [int]$Matches[1]; $label = if ($diskName[$n]) { $diskName[$n] } else { "диск $n (сейчас не подключён)" }
                        if ($diskName[$n] -and -not $removable[$n]) { $external = $false }
                    } else { $external = $false }
                    if ($r.id -or -not $label) { $label = (@($label, (Get-EventText $h.Last)) | Where-Object { $_ }) -join ': ' -replace '::', ':'; $from = '' }
                    "${label}$(if ($label -notmatch '[.:…]$') { ':' }) $(Often $h.Count $h.Last.TimeCreated)$from"
                })
                if (-not $seen) { continue }
                if ($r.put) {   # имена для команд — из этих же событий
                    $names = @{}
                    foreach ($w in $r.put.Keys) {
                        $names[$w] = foreach ($h in $shown) { $p = @($h.Last.Properties | ForEach-Object { "$($_.Value)".Trim() }); if ($r.put[$w] -is [int]) { $p[$r.put[$w]] } else { foreach ($v in $p) { if ($v -cmatch $r.put[$w]) { $Matches[0]; break } } } }
                    }
                    if ($names['СЛУЖБА']) { $names['СЛУЖБА'] = ($services | Where-Object DisplayName -in $names['СЛУЖБА']).Name }   # в событии имя для людей, а команде нужно короткое
                    if ($domain -and (-not $isDC -or $names['ДОМЕН'] -eq ($domain -split '\.')[0])) { $names.Remove('ДОМЕН') }   # свой домен впишет Found, полным именем. Чужой бывает только у контроллера: доверенный
                    $r = $r.Clone(); $r.put = $names
                }
                if ($external) {
                    Found @{ key = 'disk-usb'; level = 'info'; title = 'Ошибки на съёмном диске'; seen = $seen; why = 'Диск внешний или уже отключён. Чаще всего флешку вынули без извлечения, но она может и отказывать.'
                        fix = 'Проверьте флешку или внешний диск на другом ПК, важные данные скопируйте.', 'Это был внутренний диск: он пропадает из системы, проверьте кабель и питание.' }
                } else { Found ($r + @{ seen = $seen }) }
            }
        }
    }
    Check 'Прочие ошибки в журналах' {   # базе они не знакомы, но специалист должен их видеть
        $state.other = @(foreach ($log in 'System', 'Application') {
            Get-Events $log "*[System[(Level=1 or Level=2) and $since]]" 5000 | Where-Object { $id = "$($_.ProviderName)|$($_.Id)"; -not $known[$id] -and $id -notmatch $NoiseEvents -and $_.ProviderName -notin 'Microsoft-Windows-Kernel-Power', 'EventLog', 'Service Control Manager', 'Microsoft-Windows-WindowsUpdateClient' }
        }) | Group-Object { "$($_.ProviderName)|$($_.Id)" } | Where-Object Count -ge 5 | Sort-Object Count -Descending | Select-Object -First 6 |
            ForEach-Object { [pscustomobject]@{ Source = $_.Group[0].ProviderName; Id = $_.Group[0].Id; Count = $_.Count; Last = When $_.Group[0].TimeCreated; Text = Get-EventText $_.Group[0] 200 } }
    }

    # ── Итог ──
    $list = New-Object Collections.Generic.List[object]
    foreach ($f in $found | Sort-Object { $LevelRank[$_.Level] }, N) {   # одна проблема из двух источников — одна запись
        $same = $list | Where-Object { $_.Key -eq $f.Key -and $_.Title -eq $f.Title } | Select-Object -First 1
        if ($same) { $same.Seen = @(@($same.Seen) + @($f.Seen) | Select-Object -Unique) } else { $list.Add($f) }
    }
    foreach ($f in $list) {
        $root = @(foreach ($k in $f.After) { $list | Where-Object { $_.Key -eq $k -and $_.Level -ne 'info' } })
        $f.After = "$(if ($root) { $root[0].Title })"
    }
    $list = @($list | Sort-Object { $LevelRank[$_.Level] }, { [bool]$_.After }, { $i = [array]::IndexOf($First, $_.Key); if ($i -lt 0) { 99 } else { $i } }, N)   # причины раньше следствий
    $bios = Get-CimInstance Win32_BIOS; $l = $state.load
    $by = try { Get-Events 'System' "*[System[Provider[@Name='User32'] and EventID=1074]]" 1 } catch { $null }   # кто и чем перезагрузил или выключил в последний раз
    if ($by) {
        $who = Split-Path ("$($by.Properties[0].Value)" -replace '\s*\([^)]*\)\s*$') -Leaf; $note = "$($by.Properties[5].Value)".Trim()
        $by = "$(When $by.TimeCreated), $($by.Properties[6].Value), $who$(if ($note) { ": $note" })"
    }
    $facts = [ordered]@{
        'Модель' = "$($cs.Manufacturer) $($cs.Model)"; 'Серийный номер' = $bios.SerialNumber; 'BIOS' = "$($bios.SMBIOSBIOSVersion)$(if ($bios.ReleaseDate) { " от $(Day $bios.ReleaseDate)" })"
        'Процессор' = "$("$(@(Get-CimInstance Win32_Processor)[0].Name)".Trim()), логических ядер: $($cs.NumberOfLogicalProcessors)"; 'Память' = Format-Size ($os.TotalVisibleMemorySize * 1KB)
        'Диски' = ($diskName.Keys | Sort-Object | ForEach-Object { $diskName[$_] }) -join '; '
        'Адреса' = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=TRUE' | ForEach-Object { $_.IPAddress } | Where-Object { $_ -like '*.*' }) -join ', '
        'Домен' = $(if ($domain) { $domain } else { "рабочая группа $($cs.Workgroup)" }); 'Пользователь' = $cs.UserName; 'Работает без перезагрузки' = "$([math]::Floor($up.TotalDays)) дн. $($up.Hours) ч"; 'Последнее выключение по команде' = $by
    }
    [pscustomobject]@{
        Host = $env:COMPUTERNAME; OS = "$($os.Caption -replace '^(Microsoft|Майкрософт)\s+') $(if ($cv.DisplayVersion) { $cv.DisplayVersion } else { $cv.ReleaseId }) (сборка $($os.BuildNumber).$($cv.UBR))"
        When = '{0:dd.MM.yyyy HH:mm}' -f $now; Took = [math]::Round(((Get-Date) - $now).TotalSeconds)
        Facts = @($facts.Keys | Where-Object { "$($facts[$_])".Trim() } | ForEach-Object { [pscustomobject]@{ Name = $_; Value = "$($facts[$_])".Trim() } })
        Findings = $list
        Load = $(if ($l) { [pscustomobject]@{ Cpu = [math]::Round($l.Cpu); Seconds = $Seconds
            Disks = @($l.Disks | ForEach-Object { "$(if ($diskName[$_.Number]) { $diskName[$_.Number] } else { "диск $($_.Name)" }): ответ $(Format-Number $_.Ms) мс, занят на $([math]::Round($_.Busy))%" })
            Apps = @(@($l.Apps | Sort-Object Cpu -Descending | Select-Object -First 5) + @($l.Apps | Sort-Object Ram -Descending | Select-Object -First 5) | Sort-Object Name -Unique | Sort-Object Cpu, Ram -Descending |
                ForEach-Object { [pscustomobject]@{ Name = $_.Name; Count = $_.Count; Cpu = $_.Cpu; Ram = Format-Size $_.Ram; Io = "$(Format-Size $_.Io)/с" } }) } })
        Other = @($state.other | Where-Object { $_ }); Ok = @($ok); Skipped = @($skipped)
    }
}

# ═══ ОТЧЁТ ═══

function Get-Counts($Findings) { $n = @{ crit = 0; warn = 0; info = 0 }; foreach ($f in $Findings) { $n[$f.Level]++ }; $n }

function ConvertTo-Ticket($r) {
    # Текст для заявки: без разметки, вставляется в любую систему.
    $t = @("Диагностика $($r.Host), $($r.When)", $r.OS) + @($r.Facts | Where-Object Name -in 'Модель', 'Серийный номер' | ForEach-Object { "$($_.Name): $($_.Value)" })
    $i = 0
    foreach ($f in $r.Findings) {
        $i++; $t += '', "$i. $($LevelName[$f.Level]). $($f.Title)"; $t += $f.Seen | ForEach-Object { "   $_" }
        if ($f.After) { $t += "   Возможно, следствие проблемы «$($f.After)»." }
        $t += '   Что делать:'; $t += $f.Fix | ForEach-Object { "   - $($_ -replace '`')" }
    }
    if (-not $r.Findings) { $t += '', 'Сбоев не найдено.' }
    if ($r.Skipped) { $t += '', 'Не проверено:'; $t += $r.Skipped | ForEach-Object { "   - $_" } }
    $t -join "`r`n"
}

function Esc($s) { [Net.WebUtility]::HtmlEncode("$s") }
function Rich($s) { (Esc $s) -replace '`([^`]+)`', '<code>$1</code>' }   # команды в обратных кавычках
function Tags($n) {
    if (-not ($n.crit + $n.warn + $n.info)) { return "<span class='good'>Сбоев не найдено</span>" }
    ('crit', 'warn', 'info' | Where-Object { $n[$_] } | ForEach-Object { "<span class='tag $_'>$($LevelName[$_]): $($n[$_])</span>" }) -join ' '
}

function Format-Machine($r, [string]$Id) {
    if (@($r.Findings).Count -gt 5) { "<ol class='toc'>$(-join ($r.Findings | ForEach-Object { "<li class='l-$($_.Level)'><a href='#f$Id-$($_.N)'>$(Esc $_.Title)</a></li>" }))</ol>" }
    foreach ($f in $r.Findings) {
        "<div class='f' id='f$Id-$($f.N)'><div><span class='tag $($f.Level)'>$($LevelName[$f.Level])</span></div><div><h3>$(Esc $f.Title)</h3><ul class='seen'>$(-join ($f.Seen | ForEach-Object { "<li>$(Esc $_)</li>" }))</ul>"
        if ($f.After) { "<p class='after'>Возможно, это следствие. Сначала исправьте «$(Esc $f.After)».</p>" }
        "<p>$(Rich $f.Why)</p><ol>$(-join ($f.Fix | ForEach-Object { "<li>$(Rich $_)</li>" }))</ol>"
        if ($f.Url) { "<p class='src'><a href='$(Esc $f.Url)'>Источник</a></p>" }
        '</div></div>'
    }
    if ($r.Skipped) { "<h2>Не проверено</h2><ul>$(-join ($r.Skipped | ForEach-Object { "<li>$(Rich $_)</li>" }))</ul>" }
    if ($r.Findings) {
        "<h2>Текст для заявки</h2><textarea readonly id='t$Id'>$(Esc (ConvertTo-Ticket $r))</textarea>"
        "<p><button onclick=`"var t=document.getElementById('t$Id');t.select();document.execCommand('copy');this.textContent='Скопировано'`">Скопировать</button></p>"
    }
    '<h2>Подробности</h2>'
    if ($r.Other) {
        "<details><summary>Другие частые ошибки в журналах</summary><p class='sub'>Базе они не знакомы. Посмотрите сами или найдите в сети.</p><div class='wide'><table><tr><th>Источник</th><th class='n'>Раз</th><th>Последний</th><th>Текст</th></tr>"
        foreach ($o in $r.Other) {
            $q = if ($o.Id) { "$($o.Source) event id $($o.Id)" } else { "$($o.Source) $($o.Text)" }
            "<tr><td><a href='https://www.google.com/search?q=$([uri]::EscapeDataString($q))'>$(Esc $o.Source) $($o.Id)</a></td><td class='n'>$($o.Count)</td><td>$(Esc $o.Last)</td><td>$(Esc $o.Text)</td></tr>"
        }
        '</table></div></details>'
    }
    if ($r.Load) {
        "<details><summary>Нагрузка: процессор $($r.Load.Cpu)% за $($r.Load.Seconds) с</summary>$(-join ($r.Load.Disks | ForEach-Object { "<p>$(Esc $_)</p>" }))<div class='wide'><table><tr><th>Программа</th><th class='n'>Процессор, %</th><th class='n'>Память</th><th class='n'>Ввод-вывод</th></tr>"
        foreach ($a in $r.Load.Apps) { "<tr><td>$(Esc $a.Name)$(if ($a.Count -gt 1) { " ×$($a.Count)" })</td><td class='n'>$(Format-Number $a.Cpu)</td><td class='n'>$(Esc $a.Ram)</td><td class='n'>$(Esc $a.Io)</td></tr>" }
        '</table></div></details>'
    }
    if ($r.Facts) { "<details><summary>О компьютере</summary><div class='wide'><table>$(-join ($r.Facts | ForEach-Object { "<tr><td>$(Esc $_.Name)</td><td>$(Esc $_.Value)</td></tr>" }))</table></div></details>" }
    if ($r.Ok) { "<details><summary>В порядке: $(@($r.Ok).Count)</summary><ul>$(-join ($r.Ok | ForEach-Object { "<li>$(Esc $_)</li>" }))</ul></details>" }
}

function ConvertTo-Report($Results) {
    $many = $Results.Count -gt 1; $one = $Results[0]
    $sorted = @($Results | Sort-Object @{ e = { (Get-Counts $_.Findings).crit }; Descending = $true }, @{ e = { (Get-Counts $_.Findings).warn }; Descending = $true }, Host)
    $html = @("<!DOCTYPE html><html lang='ru'><head><meta charset='utf-8'><meta name='viewport' content='width=device-width, initial-scale=1'><title>$(if ($many) { "Диагностика: машин $($Results.Count)" } else { "$(Esc $one.Host): диагностика" })</title><style>", @'
body{margin:0 auto;max-width:900px;padding:28px 20px 60px;font:15px/1.5 "Segoe UI",system-ui,Roboto,Arial,sans-serif;color:#1d2125;background:#fff}
h1{font-size:28px;line-height:1.2;margin:0 0 4px;font-weight:600}h2{font-size:19px;margin:36px 0 8px;font-weight:600}
h3{font-size:18px;line-height:1.35;margin:0 0 6px;font-weight:600}p{margin:6px 0}a{color:#0b5cad}.sub{color:#56606b}.good{color:#1c6b36;font-weight:600}
.tag{display:inline-block;padding:1px 9px;border-radius:3px;color:#fff;font-size:13px;font-weight:600;white-space:nowrap}.crit{background:#b3261e}.warn{background:#8a5300}.info{background:#56606b}
.f{display:flex;padding:20px 0;border-top:1px solid #d9dee3}.f:first-of-type{margin-top:16px}.f>div:first-child{flex:0 0 112px}.f>div:last-child{flex:1;min-width:0}
.toc{columns:2 320px;column-gap:28px;margin:16px 0 0;padding-left:26px}.toc li{margin:0;padding:2px 0;break-inside:avoid}.l-crit::marker{color:#b3261e;font-weight:700}.l-warn::marker{color:#8a5300;font-weight:700}
.seen{margin:0 0 8px;padding:0;list-style:none}li,td{overflow-wrap:anywhere;word-wrap:break-word}ol{margin:4px 0;padding-left:22px}ol li{margin:4px 0}
code{font:13px/1.5 Consolas,"Cascadia Mono",monospace;background:#eef1f4;padding:1px 5px;border-radius:3px;-webkit-user-select:all;user-select:all}.after{color:#8a5300}.src{font-size:13px}.by{margin-top:36px;font-size:13px}
table{border-collapse:collapse;width:100%;margin:8px 0}th,td{text-align:left;padding:7px 12px 7px 0;border-bottom:1px solid #e3e7eb;vertical-align:top}th{font-weight:600;color:#56606b;font-size:13px}
td.n,th.n{text-align:right;white-space:nowrap;font-variant-numeric:tabular-nums}.wide{overflow-x:auto}td .tag{margin:1px 0}
details{border-top:1px solid #d9dee3;padding:10px 0}summary{cursor:pointer;font-weight:600}details details{margin-left:16px}
textarea{width:100%;height:190px;box-sizing:border-box;font:13px/1.45 Consolas,monospace;padding:10px;border:1px solid #c4cbd2;border-radius:4px}
button{font:inherit;padding:7px 16px;border:0;border-radius:4px;background:#0b5cad;color:#fff;cursor:pointer}button:hover{background:#084a8c}
@media(max-width:620px){.f{display:block}.f>div:first-child{margin-bottom:8px}}@media print{button,textarea{display:none}body{max-width:none}}
</style></head><body>
'@)
    if ($many) {
        $html += "<h1>Проверено машин: $($Results.Count)</h1><p class='sub'>$(Esc $one.When).</p>"
        $same = @($Results | ForEach-Object { $r = $_; $r.Findings | Where-Object { $_.Level -ne 'info' -and $_.Key -ne 'offline' } | ForEach-Object { $_.Title -replace '\d+(?= дн)|(?<=: )\d+$', '…' } | Select-Object -Unique | ForEach-Object { [pscustomobject]@{ Title = $_; Host = $r.Host } } } | Group-Object Title | Where-Object Count -ge 2 | Sort-Object Count -Descending)
        if ($same) {
            $html += "<h2>Повторяется на нескольких машинах</h2><p class='sub'>Ищите общую причину: обновление, политика, DNS, коммутатор, хранилище.</p><div class='wide'><table><tr><th>Проблема</th><th class='n'>Машин</th><th>Где</th></tr>"
            $html += $same | ForEach-Object { "<tr><td>$(Esc $_.Name)</td><td class='n'>$($_.Count)</td><td>$(Esc ($_.Group.Host -join ', '))</td></tr>" }
            $html += '</table></div>'
        }
        $html += "<h2>Все машины</h2><div class='wide'><table><tr><th>Машина</th><th>Итог</th><th>С чего начать</th></tr>"
        $i = 0; $html += foreach ($r in $sorted) { $i++; "<tr><td><a href='#m$i' onclick=`"document.getElementById('m$i').open=true`">$(Esc $r.Host)</a></td><td>$(Tags (Get-Counts $r.Findings))</td><td>$(Esc (@($r.Findings)[0].Title))</td></tr>" }
        $html += '</table></div><h2>Подробно</h2>'
        $i = 0; $html += foreach ($r in $sorted) { $i++; "<details id='m$i'><summary>$(Esc $r.Host)</summary><p class='sub'>$(Esc $r.OS)</p>"; Format-Machine $r $i; '</details>' }
    } else {
        $html += "<h1>$(Esc $one.Host)</h1><p class='sub'>$(Esc $one.OS)<br>Проверено $(Esc $one.When) за $($one.Took) с. Проверка только читала и ничего не меняла.</p><p>$(Tags (Get-Counts $one.Findings))</p>"
        $html += Format-Machine $one 1
    }
    if ((Get-Date) -gt $TablesChecked.AddMonths(6)) { $html += "<p class='sub'>Сроки поддержки и коды ошибок сверялись $('{0:dd.MM.yyyy}' -f $TablesChecked). Обновите diag.ps1.</p>" }
    $html += "<p class='sub by'>IT CSL Helper$(if ($Build) { ", сборка $Build" }). Разработчик: группа компаний «Компьютерная безопасность», <a href='https://csl.by'>csl.by</a>, +375 29 337 14 12.</p>"
    ($html + '</body></html>') -join "`n"
}

# ═══ НЕСКОЛЬКО МАШИН ═══

function New-Offline([string]$Name, [string[]]$Seen, [string[]]$Fix) {
    New-Blank $Name 'Нет связи' 'Не удалось подключиться' $Seen 'Проверка на этой машине не запускалась.' $Fix | Add-Member Target $Name -PassThru
}

function Invoke-Fleet {   # Target в результате — имя, по которому машину просили проверить: своё она может назвать иначе
    $self = if ($PSCommandPath) { $PSCommandPath } else { $env:DIAG_FILE }   # программа запускает скрипт и как текст, если политика запрещает файлы
    $ssh = @(foreach ($s in $Linux) {
        $sh = Join-Path (Split-Path $self) 'diag.sh'; if (-not (Test-Path -LiteralPath $sh)) { throw 'Рядом с diag.ps1 нужен diag.sh' }
        $o = [IO.Path]::GetTempFileName(); $e = [IO.Path]::GetTempFileName()
        $how = "--json --days $Days --seconds $Seconds"
        $run = '"if [ $(id -u) != 0 ] && sudo -n true 2>/dev/null; then sudo -n bash -s -- HOW; else bash -s -- HOW; fi"'.Replace('HOW', $how)
        $job = [pscustomobject]@{ Name = $s; Out = $o; Err = $e; Proc = $null; Why = '' }
        try { $job.Proc = Start-Process ssh -ArgumentList '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=10', '-o', 'StrictHostKeyChecking=accept-new', $s, $run -RedirectStandardInput $sh -RedirectStandardOutput $o -RedirectStandardError $e -NoNewWindow -PassThru -ErrorAction Stop }
        catch { $job.Why = "$($_.Exception.Message)" }   # нет клиента ssh или он сразу закрылся
        $job
    })
    if ($ComputerName) {
        $dead = @(Get-DeadPorts ($ComputerName | ForEach-Object { "${_}:5985" }) 5000 | ForEach-Object { $_ -replace ':5985$' })
        foreach ($c in $dead) {
            try { $null = [Net.Dns]::GetHostAddresses($c) } catch { New-Offline $c 'Имя не находится в DNS' "Проверьте имя и запись в DNS: ``nslookup $c``."; continue }
            $ping = try { "$((New-Object Net.NetworkInformation.Ping).Send($c, 1500).Status)" -eq 'Success' } catch { $false }
            if ($ping) { New-Offline $c 'Отвечает на ping, но удалённое управление закрыто (порт 5985)' 'Включите WinRM на той машине: `Enable-PSRemoting -Force`, в домене — групповой политикой.', 'Или запустите проверку прямо на ней.' }
            else { New-Offline $c 'Не отвечает ни на ping, ни на порт 5985' 'Проверьте, включена ли машина, питание и сеть.', 'Сервер: зайдите через iDRAC, iLO или консоль гипервизора.' }
        }
        $online = @($ComputerName | Where-Object { $_ -notin $dead })
        if ($online) {
            $text = Get-Content -LiteralPath $self -Raw -Encoding UTF8; try { $text = Set-Table $text (Get-Table).Text } catch { }   # у серверов часто нет интернета: таблицу уязвимостей везём с собой
            $code = [scriptblock]::Create("param(`$d, `$s) & {`n$text`n} -Json -Days `$d -Seconds `$s")
            $a = @{ ComputerName = $online; ScriptBlock = $code; ArgumentList = $Days, $Seconds; ErrorAction = 'SilentlyContinue'; ErrorVariable = 'bad' }
            if ($Credential) { $a.Credential = $Credential }
            $done = @{}
            Invoke-Command @a | ForEach-Object { $done[$_.PSComputerName] = $true; $r = "$_" | ConvertFrom-Json; $r | Add-Member Target "$($_.PSComputerName)"; $r }
            foreach ($c in $online | Where-Object { -not $done[$_] }) {
                $m = $bad | Where-Object { "$($_.TargetObject)" -eq $c -or "$($_.OriginInfo.PSComputerName)" -eq $c } | Select-Object -First 1
                $why = "$($m.Exception.Message)".Trim()
$other = "Другая учётная запись: $(if ($Live) { 'впишите её вместе с паролем на первой странице программы' } else { '`-Credential (Get-Credential)`' })."
                $fix = switch ([int]$m.Exception.ErrorCode) {
                    5 { "Нужны права администратора на той машине. $other", "Учётная запись её собственная, не доменная: Windows пускает так только встроенного администратора. Остальным администраторам разрешите вход, на той машине: ``reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System /v LocalAccountTokenFilterPolicy /t REG_DWORD /d 1 /f``."; break }
                    1326 { "Имя или пароль не подошли. Перед именем нужен домен, а у собственной учётной записи той машины — её имя, например ``$c\Администратор``."; break }
                    -2144108316 { "Машина не в домене: добавьте её в доверенные, ``Set-Item WSMan:\localhost\Client\TrustedHosts -Value $c -Concatenate``.", "Затем войдите под её администратором. $other"; break }   # 0x803380E4
                    default { "Нужны права администратора на той машине. $other", "Машина не в домене: добавьте её в доверенные, ``Set-Item WSMan:\localhost\Client\TrustedHosts -Value $c -Concatenate``." }
                }
                New-Offline $c 'Машина на связи, но проверку не запустила', $why $fix
            }
        }
    }
    foreach ($j in $ssh) {
        if ($j.Proc -and -not $j.Proc.WaitForExit(300000)) { $j.Proc.Kill(); $j.Why = 'Проверка не закончилась за 5 минут' }
        $r = try { Get-Content -LiteralPath $j.Out -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
        $why = "$(Get-Content -LiteralPath $j.Err -Raw)".Trim(); if (-not $why) { $why = $j.Why }
        if ($r.Host) { $r | Add-Member Target $j.Name; $r } else {
            $fix = if ($why -match 'Host key verification failed') { "Ключ у этого сервера не тот, что раньше. Систему на нём переустановили: забудьте старый, ``ssh-keygen -R $($j.Name -replace '^.*@')``.", 'Не переустанавливали: под его адресом отвечает другая машина. Разберитесь, прежде чем входить.' }
                elseif ($why -match 'Permission denied') { 'Сервер не принял ключ SSH, а пароль проверка не спрашивает. Нет ключа: создайте, `ssh-keygen -t ed25519`.', "Отдайте ключ серверу, пароль он спросит один раз: ``type `$env:USERPROFILE\.ssh\id_ed25519.pub | ssh $($j.Name) 'mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys'``.", "Ключ берётся у того, кто запустил проверку: сейчас это $env:USERNAME." }
                else { "Проверьте вход по ключу: ``ssh $($j.Name)``. Пароль проверка не спрашивает.", 'На сервере нужен bash, для полной проверки — root или sudo без пароля.' }
            New-Offline $j.Name 'Проверка по SSH не удалась', "$(@($why -split '\r?\n' | Where-Object { $_ -match '[^@\s]' }) | Select-Object -Last 3)" $fix
        }
        Remove-Item -LiteralPath $j.Out, $j.Err -ErrorAction SilentlyContinue
    }
}

# ═══ ЗАПУСК ═══

if ($env:DIAG_TEST) { return }   # тесты и tools.ps1 подключают скрипт ради функций и базы

if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {   # политика компании или некуда записать временный файл
    if ($Live) { '{"Error":"CLM"}' } else { Write-Host 'PowerShell работает в ограниченном режиме, проверка в нём невозможна. Причина — политика AppLocker или App Control либо временная папка, в которую нельзя писать. Запустите от имени администратора. Не помогло: проверьте место на диске и разрешите diag.ps1 в политике.' }
    exit 3
}

# Через powershell -File список приходит одной строкой: «SRV1,SRV2».
$ComputerName = @($ComputerName -split '[,;\s]+' | Where-Object { $_ } | Select-Object -Unique); $Linux = @($Linux -split '[,;\s]+' | Where-Object { $_ } | Select-Object -Unique)

function Start-Check { if ($ComputerName -or $Linux) { Invoke-Fleet } else { Invoke-Diagnosis $Days $Seconds } }

if ($Json) {   # одна машина — объект, несколько — массив
    $results = @(Start-Check)
    if ($PSCommandPath) { try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { } }
    ConvertTo-Json -InputObject $(if ($results.Count -eq 1) { $results[0] } else { $results }) -Depth 6 -Compress
} else {
    if ($Live) {
        try {
            if ($env:DIAG_USER) {   # пароль из окна программы, зашифрован для текущего пользователя
                $Credential = New-Object pscredential $env:DIAG_USER, (ConvertTo-SecureString $env:DIAG_PASSWORD); Remove-Item Env:DIAG_PASSWORD
            }
            $results = @(Start-Check | ForEach-Object { Send @{ Result = $_; Ticket = ConvertTo-Ticket $_ }; $_ })
        } catch { Send @{ Error = "$($_.Exception.Message)" }; exit 3 }
    } else {
        Write-Host $(if ($ComputerName -or $Linux) { "Проверяю машин: $($ComputerName.Count + $Linux.Count). Обычно до двух минут." } else { 'Проверяю этот компьютер. Обычно до минуты.' })
        $results = @(Start-Check)
        foreach ($r in $results) {
            Write-Host "`n$($r.Host)  $($r.OS)" -ForegroundColor White
            foreach ($f in $r.Findings) {
                Write-Host ('  {0,-11}' -f $LevelName[$f.Level]) -ForegroundColor @{ crit = 'Red'; warn = 'Yellow'; info = 'Gray' }[$f.Level] -NoNewline; Write-Host $f.Title
                foreach ($s in $f.Seen) { Write-Host "             $s" -ForegroundColor DarkGray }
            }
            if (-not $r.Findings) { Write-Host '  Сбоев не найдено' -ForegroundColor Green }
            foreach ($s in $r.Skipped) { Write-Host "  Не проверено: $s" -ForegroundColor DarkYellow }
        }
    }
    if (-not $Out) {
        $name = "diag-$(if ($results.Count -eq 1) { $results[0].Host } else { 'сводка' })-$('{0:yyyy-MM-dd_HHmm}' -f (Get-Date)).html"
        $Out = Join-Path $PSScriptRoot $name
        try { [IO.File]::OpenWrite($Out).Close() } catch { $Out = Join-Path ([IO.Path]::GetTempPath()) $name }   # папка только для чтения
    }
    $Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
    $began = Get-Date
    $saved = try { [IO.File]::WriteAllText($Out, (ConvertTo-Report $results), (New-Object Text.UTF8Encoding $true)); $true } catch {   # диск бывает полон
        if (-not $Live) { Write-Host "`nОтчёт не сохранился: $($_.Exception.InnerException.Message)" -ForegroundColor Red }
        Get-Item -LiteralPath $Out -ErrorAction SilentlyContinue | Where-Object LastWriteTime -ge $began | Remove-Item -ErrorAction SilentlyContinue   # обрывок. Прежний отчёт, который не удалось открыть, остаётся
    }
    if ($saved -and -not $Live) {
        Write-Host "`nОтчёт: $Out"
        if ([Environment]::UserInteractive -and -not $env:CI) { try { Invoke-Item -LiteralPath $Out } catch { } }
    }
}

if ($PSCommandPath) {
    $n = Get-Counts ($results | ForEach-Object { $_.Findings })
    exit $(if ($n.crit) { 2 } elseif ($n.warn) { 1 } else { 0 })
}
