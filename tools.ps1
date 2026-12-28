<#
.SYNOPSIS
  Инструменты программы IT CSL Helper: печать, сеть, ремонт Windows, сведения о компьютере.
.DESCRIPTION
  В отличие от diag.ps1 меняет настройки Windows. Запускает его программа: по кнопке и после подтверждения.
  Отвечает строками JSON: {Step} — что делается сейчас, {Part} — сделанная доля от 0 до 1, {Text} — строка для экрана, {Data} — результат, {Error} — почему не вышло.
.PARAMETER Do
  Имя инструмента из $Tools.
.PARAMETER With
  Его параметры в JSON.
#>
#requires -Version 4.0
param([string]$Do, [string]$With)
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') { '{"Error":"CLM"}'; exit 3 }   # политика компании, объяснение пишет страница

# Помощники и таблицы общие с diag.ps1. Он подключается как текст: политика может запрещать файлы скриптов.
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path $env:DIAG_FILE }
$env:DIAG_TEST = 1; . ([scriptblock]::Create([IO.File]::ReadAllText("$here\diag.ps1"))); Remove-Item Env:DIAG_TEST
$ErrorActionPreference = 'Stop'; $WarningPreference = 'SilentlyContinue'   # предупреждения вроде «ожидание остановки службы» ломают строки JSON
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072   # TLS 1.2, старые Windows сами его не предлагают

function Step([string]$Name, [double]$Part) { Send $(if ($PSBoundParameters.ContainsKey('Part')) { @{ Step = $Name; Part = $Part } } else { @{ Step = $Name } }) }
function Say([string]$Text) { Send @{ Text = $Text } }
function Get-Reason($e) { $x = $e.Exception; while (($x -is [Management.Automation.MethodInvocationException] -or $x -is [Security.Authentication.AuthenticationException]) -and $x.InnerException) { $x = $x.InnerException }; $r = "$($x.Message)".Trim() -replace '\s+', ' '; if (-not $r) { $r = ("$x" -replace '\s+', ' ').Trim() }; $r }   # без «Исключение при вызове…»; пустое сообщение заменяем на тип исключения

function Invoke-Program([string]$File, [string]$Arguments, [Text.Encoding]$Encoding = [Console]::OutputEncoding, [switch]$Quiet) {
    # Строки программы идут на экран по мере работы, проценты — в полосу. Возвращает код выхода.
    $i = New-Object Diagnostics.ProcessStartInfo $File, $Arguments
    $i.UseShellExecute = $false; $i.CreateNoWindow = $i.RedirectStandardOutput = $i.RedirectStandardError = $true; $i.StandardOutputEncoding = $Encoding
    $p = [Diagnostics.Process]::Start($i); $errors = $p.StandardError.ReadToEndAsync(); $last = -1
    while ($null -ne ($l = $p.StandardOutput.ReadLine())) {
        if ($l -match '(\d{1,3})(?:[.,]\d+)?\s*%') { if ([int]$Matches[1] -ne $last) { $last = [int]$Matches[1]; Send @{ Part = $last / 100 } } }
        elseif ($l.Trim() -and -not $Quiet) { Say $l.Trim() }
    }
    $p.WaitForExit(); if ($errors.Result.Trim() -and -not $Quiet) { Say $errors.Result.Trim() }
    $p.ExitCode
}

function Get-Person {
    # Кто сидит за компьютером. Программа может работать под другой учётной записью: Windows спросила пароль администратора.
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value; $session = (Get-Process -Id $PID).SessionId
    $sid = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | Where-Object SessionId -eq $session | ForEach-Object { (Invoke-CimMethod $_ -MethodName GetOwnerSid).Sid } | Select-Object -First 1
    if (-not $sid) { $sid = $me }
    [pscustomobject]@{ Sid = $sid; Me = $sid -eq $me; Hive = "Registry::HKEY_USERS\$sid"; Name = $(try { (New-Object Security.Principal.SecurityIdentifier $sid).Translate([Security.Principal.NTAccount]).Value } catch { $sid }) }
}

# ═══ ПЕЧАТЬ ═══

$PrinterStates = @{ Paused = 'приостановлен'; Error = 'ошибка'; PendingDeletion = 'удаляется'; PaperJam = 'застряла бумага'; PaperOut = 'нет бумаги'; ManualFeed = 'ждёт ручной подачи'; PaperProblem = 'неполадка с бумагой'; Offline = 'отключён'; OutputBinFull = 'полон выходной лоток'
    NotAvailable = 'недоступен'; TonerLow = 'мало тонера'; NoToner = 'нет тонера'; UserIntervention = 'нужен человек'; OutOfMemory = 'не хватает памяти'; DoorOpen = 'открыта крышка'; ServerUnknown = 'сервер печати не отвечает' }

function Get-SpoolFolder {
    $d = "$((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Print\Printers' -ErrorAction SilentlyContinue).DefaultSpoolDirectory)"
    if ($d) { $d } else { "$env:SystemRoot\System32\spool\PRINTERS" }
}
function Test-Everyone([string]$Folder) {   # S-1-1-0 — группа «Все», у неё полные права
    [bool]((Get-Acl -LiteralPath $Folder).GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | Where-Object { "$($_.IdentityReference)" -eq 'S-1-1-0' -and "$($_.AccessControlType)" -eq 'Allow' -and "$($_.FileSystemRights)" -match 'FullControl' })
}

function ConvertTo-Ber([int]$Tag, [byte[]]$Body) {
    $n = $Body.Length; $size = if ($n -lt 128) { , $n } elseif ($n -lt 256) { 0x81, $n } else { 0x82, ($n -shr 8), ($n -band 255) }
    [byte[]](@($Tag) + $size + $Body)
}
function Read-Ber([byte[]]$Raw) {   # ответ SNMP одним списком: версия, пароль, номер, ошибка, место ошибки, затем пары «имя, значение»
    $i = 0; $out = New-Object Collections.Generic.List[object]
    while ($i + 1 -lt $Raw.Length) {
        $tag = $Raw[$i++]; $n = [int]$Raw[$i++]
        if ($n -gt 128) { $k = $n - 128; $n = 0; while ($k-- -and $i -lt $Raw.Length) { $n = $n * 256 + $Raw[$i++] } }
        if ($tag -in 0x30, 0xA2) { continue }   # вложенное читаем тем же проходом
        $v = if ($n) { [byte[]]$Raw[$i..($i + $n - 1)] } else { [byte[]]@() }; $i += $n
        $out.Add($(if ($tag -in 2, 0x41, 0x42, 0x43) { $x = [long]$(if ($n -and $tag -eq 2 -and $v[0] -gt 127) { -1 }); foreach ($b in $v) { $x = $x * 256 + $b }; $x } elseif ($tag -eq 4) { [Text.Encoding]::UTF8.GetString($v).Trim("`0 ") } else { $null }))
    }
    , $out
}
function Get-Supplies([string[]]$Address) {
    # Тонер и счётчик страниц сетевых принтеров по SNMP, стандартная таблица Printer-MIB. Спрашиваем всех сразу.
    $ids = @('10.2.1.4.1.1') + @(foreach ($n in 1..6) { "11.1.1.6.1.$n", "11.1.1.8.1.$n", "11.1.1.9.1.$n" })
    $body = foreach ($id in $ids) { ConvertTo-Ber 0x30 ((ConvertTo-Ber 6 ([byte[]](43, 6, 1, 2, 1, 43) + [byte[]]$id.Split('.'))) + [byte[]](5, 0)) }
    $ask = ConvertTo-Ber 0x30 ([byte[]](2, 1, 1) + (ConvertTo-Ber 4 ([Text.Encoding]::ASCII.GetBytes('public'))) + (ConvertTo-Ber 0xA0 ([byte[]](2, 1, 1, 2, 1, 0, 2, 1, 0) + (ConvertTo-Ber 0x30 $body))))
    $all = foreach ($h in $Address | Select-Object -Unique) { $u = New-Object Net.Sockets.UdpClient; try { $u.Connect($h, 161); $null = $u.Send($ask, $ask.Length); [pscustomobject]@{ Name = $h; Client = $u; Wait = $u.ReceiveAsync() } } catch { $u.Close() } }
    $until = (Get-Date).AddMilliseconds(1500); $got = @{}
    foreach ($o in $all) {
        try {
            if ($o.Wait.Wait([int][math]::Max(0, ($until - (Get-Date)).TotalMilliseconds))) {
                $v = Read-Ber $o.Wait.Result.Buffer
                $got[$o.Name] = @{ Pages = $v[6]; Supplies = @(for ($i = 8; $i + 4 -lt $v.Count; $i += 6) { if ($v[$i] -and $v[$i + 2] -gt 0 -and $v[$i + 4] -ge 0) { @{ Name = $v[$i]; Left = [math]::Min(100, [math]::Round(100 * $v[$i + 4] / $v[$i + 2])) } } }) }
            }
        } catch { }   # порт закрыт или ответ не наш
        $o.Client.Close()
    }
    $got
}

function Get-Print {
    # Всё для страницы «Печать»: служба, папка очереди, принтеры со связью, драйверы.
    $svc = Get-CimInstance Win32_Service -Filter "Name='Spooler'"; $dir = Get-SpoolFolder
    $wait = @(Get-ChildItem -LiteralPath $dir -File -Force -ErrorAction SilentlyContinue)
    $data = [ordered]@{ State = "$($svc.State)"; Start = "$($svc.StartMode)"; Folder = $dir; Files = @($wait | Where-Object Extension -eq '.SPL').Count; Size = Format-Size ($wait | Measure-Object Length -Sum).Sum
        Everyone = $(try { Test-Everyone $dir } catch { $null }); Printers = @(); Drivers = @(); Packages = @() }
    if ($data.State -ne 'Running') { return $data }

    Step 'Читаю принтеры'
    $ports = @{}; foreach ($p in Get-PrinterPort) { $ports[$p.Name] = $p }
    $cim = @{}; foreach ($p in Get-CimInstance Win32_Printer) { $cim[$p.Name] = $p }
    $who = Get-Person; $usual = "$((Get-ItemProperty "$($who.Hive)\Software\Microsoft\Windows NT\CurrentVersion\Windows" -ErrorAction SilentlyContinue).Device)" -replace ',[^,]*,[^,]*$'
    $rows = @(foreach ($p in Get-Printer) {
        $port = $ports[$p.PortName]; $url = $port.DeviceURL -as [uri]; $at = ''; $num = 9100; $kind = 'net'
        if ("$($p.Type)" -eq 'Connection') { $kind = 'share'; $num = 445; $at = "$($p.ComputerName)".Trim('\'); if (-not $at -and $p.Name -match '^\\\\([^\\]+)\\') { $at = $Matches[1] } }
        elseif ($port.PrinterHostAddress) { $at = $port.PrinterHostAddress; if ($port.PortNumber) { $num = $port.PortNumber } }
        elseif ($url.Host) { $at = $url.Host; $num = $url.Port }   # принтер, который Windows нашла сама
        elseif ($port.HostName) { $at = $port.HostName; $num = 515 }   # LPR
        elseif ($p.PortName -match '\b\d{1,3}(\.\d{1,3}){3}\b') { $at = $Matches[0] }   # порт программы производителя
        else { $kind = if ($p.PortName -match '^(USB|DOT4)') { 'usb' } elseif ($p.PortName -match '^(PORTPROMPT:|FILE:|nul:|SHRFAX:|XPSPort:)|OneNote' -or $p.DriverName -match 'PDF|XPS|OneNote|Fax') { 'virtual' } else { 'other' } }
        [pscustomobject]@{ Name = $p.Name; Driver = $p.DriverName; Port = $p.PortName; Kind = $kind; At = $at; Num = $num; Jobs = [int]$p.JobCount; Shared = [bool]$p.Shared; Default = $p.Name -eq $usual; Offline = [bool]$cim[$p.Name].WorkOffline; State = "$($p.PrinterStatus)" -split ',\s*' }
    })
    foreach ($k in Get-ChildItem "$($who.Hive)\Printers\Connections" -ErrorAction SilentlyContinue) {   # подключения того, кто сидит за компьютером, администратору не видны
        $n = $k.PSChildName -replace ',', '\'; if ($n -in $rows.Name -or $n -notmatch '^\\\\([^\\]+)\\') { continue }
        $rows += [pscustomobject]@{ Name = $n; Driver = ''; Port = ''; Kind = 'share'; At = $Matches[1]; Num = 445; Jobs = 0; Shared = $false; Default = $n -eq $usual; Offline = $false; State = @() }
    }
    Step 'Проверяю связь с принтерами'
    $dead = @(Get-DeadPorts ($rows | Where-Object At | ForEach-Object { "$($_.At):$($_.Num)" }))
    $ink = Get-Supplies @($rows | Where-Object { $_.Kind -eq 'net' -and "$($_.At):$($_.Num)" -notin $dead } | ForEach-Object At)
    $data.Printers = @(foreach ($r in $rows) {
        $say = @($r.State | ForEach-Object { $PrinterStates[$_] } | Where-Object { $_ }); $level = if ($say) { 'warn' } else { 'ok' }
        if ($r.At -and "$($r.At):$($r.Num)" -in $dead) {
            $level = 'crit'; $ping = try { "$((New-Object Net.NetworkInformation.Ping).Send($r.At, 1000).Status)" -eq 'Success' } catch { $false }
            $say = @(if ($ping) { "отвечает на ping, но порт $($r.Num) закрыт" } else { 'не отвечает' })
        } elseif ($r.Offline) { $level = 'crit'; $say = @(if ($r.Kind -eq 'usb') { 'отключён от компьютера или выключен' } else { 'включён режим «Работать автономно»' }) }
        elseif (-not $say) { $say = @(if ($r.At) { 'на связи' } elseif ($r.Kind -eq 'virtual') { 'печатает в файл' } elseif ($r.Kind -eq 'usb') { 'подключён' } else { 'связь проверить нельзя' }) }
        $s = $ink[$r.At]
        [ordered]@{ Name = $r.Name; Driver = $r.Driver; Port = $r.Port; Kind = $r.Kind; At = $(if ($r.At) { "$($r.At):$($r.Num)" }); Jobs = $r.Jobs; Shared = $r.Shared; Default = $r.Default; Level = $level; State = $say -join ', '
            Pages = $(if ($s) { $s.Pages }); Supplies = @(if ($s) { $s.Supplies }) }
    })

    Step 'Ищу лишние драйверы'
    $oem = @{}   # чужие пакеты в хранилище Windows
    try { foreach ($d in Get-WindowsDriver -Online | Where-Object ClassName -eq 'Printer') { $oem[$d.OriginalFileName] = $d } } catch { $data.Drivers = $null; return $data }   # нет прав администратора
    $drv = @(Get-PrinterDriver)
    $data.Drivers = @($drv | Group-Object Name | ForEach-Object {
        $g = $_; $d = $g.Group[0]; $box = $oem["$($d.InfPath)"]; $use = @($rows | Where-Object Driver -eq $g.Name)
        [ordered]@{ Name = $g.Name; Maker = $(if ($box) { $box.ProviderName } else { "$($d.Manufacturer)" }); Version = $(if ($box) { $box.Version }); Used = @($use | ForEach-Object Name)
            Own = $(if ($box) { $box.ProviderName -eq 'Microsoft' } else { "$($d.InfPath)" -like '*\FileRepository\*' -or "$($d.Manufacturer)" -like 'Microsoft*' }) }   # часть самой Windows: таких с десяток, и мусором их считать нельзя
    })
    $data.Packages = @($oem.Values | Where-Object { $_.OriginalFileName -notin $drv.InfPath -and $_.ProviderName -ne 'Microsoft' } | Sort-Object ProviderName, Driver | ForEach-Object { [ordered]@{ Inf = $_.Driver; File = Split-Path $_.OriginalFileName -Leaf; Maker = $_.ProviderName; Version = $_.Version; Date = '{0:dd.MM.yyyy}' -f $_.Date } })
    $data
}

function Restart-Spooler { Restart-Service Spooler -Force; $null = (Get-Service Spooler).WaitForStatus('Running', '0:0:20'); Start-Sleep 1 }

# ═══ ОБНОВЛЕНИЯ ═══

function Test-Restart { [bool](@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') | Where-Object { Test-Path $_ }) }
function Get-Code([int]$Code) { $x = '0x{0:x8}' -f $Code; "ошибка $x. $($UpdateFix[$x])".Trim() }

function Find-Updates([string]$From) {   # microsoft — спросить сайт Microsoft мимо сервера WSUS, иначе источник, который задан на компьютере
    $s = New-Object -ComObject Microsoft.Update.Session; $s.ClientApplicationID = 'IT CSL Helper'; $q = $s.CreateUpdateSearcher(); if ($From -eq 'microsoft') { $q.ServerSelection = 2 }
    try { $r = $q.Search('IsInstalled=0 and IsHidden=0') } catch { $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }; throw "Windows не смогла найти обновления: $(Get-Code $e.HResult)" }
    [pscustomobject]@{ Session = $s; List = @($r.Updates | ForEach-Object { $_ }) }
}

function Get-Size($Update) { if ($Update.MaxDownloadSize -lt 8GB) { Format-Size $Update.MaxDownloadSize } else { '' } }   # Server 2016 и 2019 складывают все части накопительного обновления, выходит 18 ГБ, а скачают несколько сотен мегабайт

function Save-Web([string]$Url, [string]$File, [double]$From, [double]$Share) {   # From и Share — какую часть полосы занимает этот файл
    $q = [Net.WebRequest]::CreateHttp($Url); $q.Timeout = $q.ReadWriteTimeout = 60000; $q.UserAgent = 'it-csl-helper'; if ($q.Proxy) { $q.Proxy.Credentials = [Net.CredentialCache]::DefaultNetworkCredentials }
    $r = $q.GetResponse(); $in = $r.GetResponseStream(); $out = [IO.File]::Create($File); $buffer = New-Object byte[] 1MB; $sum = 0; $last = -1
    try { while (($n = $in.Read($buffer, 0, $buffer.Length)) -gt 0) { $out.Write($buffer, 0, $n); $sum += $n; $now = [int](100 * $sum / [math]::Max(1, $r.ContentLength)); if ($now -ne $last) { $last = $now; Send @{ Part = $From + $Share * $now / 100 } } } } finally { $out.Close(); $r.Close() }
    if ($r.ContentLength -gt 0 -and $sum -ne $r.ContentLength) { throw "Файл скачался не весь: $(Format-Size $sum) из $(Format-Size $r.ContentLength)" }
}

function Find-Package([string]$Kb) {
    # Каталог Центра обновления: файлы одного обновления для всех Windows сразу. Выбираем тот, что для этой.
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; $cpu = switch -Regex ("$env:PROCESSOR_ARCHITEW6432 $env:PROCESSOR_ARCHITECTURE") { 'ARM64' { 'arm64'; break } '64' { 'x64'; break } default { 'x86' } }
    $mine = if ("$($cv.InstallationType)" -eq 'Client') { "Windows 1\d,? version $(if ($cv.DisplayVersion) { $cv.DisplayVersion } else { $cv.ReleaseId })\b" } else { switch ([int]$cv.CurrentBuildNumber) { 20348 { 'operating system,? version 21H2' } 25398 { 'operating system,? version 23H2' } 26100 { 'operating system,? version 24H2' } 17763 { 'Windows Server 2019' } 14393 { 'Windows Server 2016' } 9600 { 'Windows Server 2012 R2' } default { "$($cv.ProductName)" -replace '^.*?(Windows Server \d{4}).*$', '$1(?! R2)' } } }
    $all = @([regex]::Matches((Get-Web "https://www.catalog.update.microsoft.com/Search.aspx?q=$Kb"), "(?s)id=.?([0-9a-f-]{36})_link.*?>\s*(.*?)\s*</a>") | ForEach-Object { [pscustomobject]@{ Id = $_.Groups[1].Value; Title = [Net.WebUtility]::HtmlDecode($_.Groups[2].Value) } })
    if (-not $all) { throw "В Каталоге Центра обновления $Kb нет" }
    $one = $all | Where-Object { $_.Title -match $mine -and $_.Title -match "\b$cpu\b" } | Select-Object -First 1
    if (-not $one) { throw "В Каталоге нет $Kb для этой Windows. Есть: $(($all.Title | Select-Object -First 6) -join '; ')" }
    $ask = '[{"size":0,"languages":"","uidInfo":"GUID","updateID":"GUID"}]'.Replace('GUID', $one.Id); $page = Get-Web 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' "updateIDs=$([uri]::EscapeDataString($ask))"
    $files = @([regex]::Matches($page, "\.url\s*=\s*'(https?://[\w.-]+\.(?:microsoft|windowsupdate)\.com/[^']+\.(?:msu|cab))'") | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
    if (-not $files) { throw "Каталог не дал ссылок на файлы $Kb" }
    [pscustomobject]@{ Title = $one.Title; Files = @($files | Where-Object { $_ -notmatch "$($Kb.Substring(2))" }) + @($files | Where-Object { $_ -match "$($Kb.Substring(2))" }) }   # нужное — последним: перед ним в списке бывает обязательное промежуточное
}

# ═══ ГОСПОРТАЛЫ ═══ Сначала программы и настройки, потом портал за порталом: чего не хватает именно ему. Кому что нужно, перечислено в need, сами проверки — в Get-Portals.

$Portals = @'
host;name;need
lkfl.portal.nalog.gov.by;МНС, личный кабинет плательщика;client lna
vat.gov.by;ЭСЧФ, счета-фактуры;plugin zone ie boot
lk-portal2.ssf.gov.by;ФСЗН, личный кабинет;tunnel
e-respondent.belstat.gov.by;Белстат, е-Респондент;plugin zone ie
reporting.bgs.by:147;Белгосстрах, отчётность;bgs
account.gov.by;Е-Паслуга, единый портал;client lna hosts
egr.gov.by;ЕГР, регистрация бизнеса;client lna
gsz.gov.by;Служба занятости;client lna
cpd.by;Центр защиты персональных данных;client lna
securities.minfin.gov.by;Минфин, ценные бумаги;client lna
support.skno.by:1445;СКНО, кассовое оборудование;plugin zone ie
ilegal.raschet.by;ЕРИП «Расчёт», кабинет организации;tunnel
rvd.nbrb.by;Нацбанк, валютные договоры;tunnel
mail.npas.belpost.by;Белпочта, НПАС;tunnel
goszakupki.by;Госзакупки;ncm
zakupki.butb.by;БУТБ, закупки;butb
icetrade.by;Закупки, icetrade.by;zone
edo.bcse.by;Валютно-фондовая биржа, документы;zone ie
epfr.gov.by;Портал финансового рынка;avcrypt
'@ | ConvertFrom-Csv -Delimiter ';'
$ActiveX = '1001', '1004', '1200', '1201', '1208', '1209', '120A', '120B', '1405', '2000', '2201'   # все пункты «Элементы ActiveX и модули подключения», кроме фильтрации 2702
$Lists = 'kuc', 'kuc1', 'kuc2', 'ruc', 'ruc2', 'ruc3', 'cas_ruc', 'cas_ruc2', 'cas_ruc3'   # списки отозванных сертификатов ГосСУОК
$EdgeKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; $SiteFile = "$env:ProgramData\it-csl-helper\ie-mode.xml"

function Get-Hosts([string]$Need) { @($Portals | Where-Object { $Need -in ($_.need -split ' ') } | ForEach-Object { $_.host -replace ':.*' }) }
function Get-ZoneList([string]$Hive) {   # где записаны надёжные узлы. На серверах включена усиленная безопасность Internet Explorer, и Windows берёт их из второго списка
    $z = "$Hive\Software\Microsoft\Windows\CurrentVersion\Internet Settings\ZoneMap"; if ((Get-ItemProperty $z -ErrorAction SilentlyContinue).IEHarden -eq 1) { "$z\EscDomains" }; "$z\Domains"   # действует первый
}
function Test-Trusted([string]$Hive, [string]$Name) {   # адрес в зоне надёжных узлов этого пользователя
    $p = $Name.Split('.'); $set = @(Get-ZoneList $Hive)[0]
    foreach ($i in 0..($p.Count - 2)) {
        $d = $p[$i..($p.Count - 1)] -join '.'; $k = Get-Item "$set\$d" -ErrorAction SilentlyContinue; if ($k -and 2 -in @($k.GetValueNames() | ForEach-Object { $k.GetValue($_) })) { return $true }
        if ($i) { $k = Get-Item "$set\$d\$($p[0..($i - 1)] -join '.')" -ErrorAction SilentlyContinue; if ($k -and 2 -in @($k.GetValueNames() | ForEach-Object { $k.GetValue($_) })) { return $true } }
    }
    foreach ($r in 'HKLM:', $Hive) { $k = Get-Item "$r\Software\Policies\Microsoft\Windows\CurrentVersion\Internet Settings\ZoneMapKey" -ErrorAction SilentlyContinue; if ($k) { foreach ($n in $k.GetValueNames()) { if ("$($k.GetValue($n))" -eq '2' -and $Name -like "*$($n -replace '^\w+://' -replace '^\*\.' -replace '[:/].*')") { return $true } } } }
    $false
}
function Read-Store([string]$Hive, [string]$Store, [string]$Folder) {
    # Сертификаты и списки отзыва. Чужое хранилище Windows не покажет, а файлы и реестр читаются: личные сертификаты лежат в профиле, остальное в реестре.
    $blobs = @(foreach ($k in Get-ChildItem "$Hive\Software\Microsoft\SystemCertificates\$Store" -ErrorAction SilentlyContinue) {   # больше полумегабайта Windows делит на части. Нам хватит первой: издатель и сроки в начале
        $v = $k.GetValue('Blob'); if (-not $v) { $k = Get-Item -LiteralPath "$($k.PSPath)\Blob0" -ErrorAction SilentlyContinue; if ($k) { $v = $k.GetValue($k.GetValueNames()[0]) } }; if ($v) { , [byte[]]$v }
    }) + @(if ($Folder) { Get-ChildItem "$Folder\AppData\Roaming\Microsoft\SystemCertificates\$Store" -File -Force -ErrorAction SilentlyContinue | ForEach-Object { , [IO.File]::ReadAllBytes($_.FullName) } })
    foreach ($b in $blobs) {   # записи подряд: вид, флаги, длина, содержимое. Вид 32 — сертификат, 33 — список отзыва
        $i = 0
        while ($i + 12 -le $b.Length) {
            $n = [BitConverter]::ToInt32($b, $i + 8); if ($n -lt 0) { break }
            if ([BitConverter]::ToInt32($b, $i) -in 32, 33) { $x = New-Object byte[] ([math]::Min($n, $b.Length - $i - 12)); [Array]::Copy($b, $i + 12, $x, 0, $x.Length); , $x }
            $i += 12 + $n
        }
    }
}
function Read-CrlEnd([byte[]]$Raw) {   # до какого числа действует список отзыва: вторая дата в начале файла
    $m = [regex]::Matches([Text.Encoding]::GetEncoding(28591).GetString($Raw, 0, [math]::Min(1500, $Raw.Length)), '\x17\x0D(\d{12})Z')
    if ($m.Count -ge 2) { [datetime]::ParseExact($m[1].Groups[1].Value, 'yyMMddHHmmss', [Globalization.CultureInfo]::InvariantCulture) }
}
function Get-SiteList { "$((Get-ItemProperty $EdgeKey -ErrorAction SilentlyContinue).InternetExplorerIntegrationSiteList)" }

function Get-Portals {
    $who = Get-Person; $hive = $who.Hive; $rows = New-Object Collections.Generic.List[object]; $u = 'Microsoft\Windows\CurrentVersion\Uninstall\*'; $good = @{}
    # Ok: да, нет или $null, когда портал заработает и так. Do — инструмент, который это исправит.
    $add = { param($Id, $Name, $Ok, $Text, $Fix, $Url, $Do) $good[$Id] = $Ok; $rows.Add([ordered]@{ Id = $Id; Name = $Name; Ok = $Ok; Text = $Text; Fix = "$Fix"; Url = "$Url"; Do = "$Do" }) }
    $soft = 'https://nces.by/pki/info/software/'; $new = 'Удостоверяющий центр раздаёт программы одним архивом AvPKISetup.'

    Step 'Ищу программы для ЭЦП'
    $have = @(Get-ItemProperty "HKLM:\SOFTWARE\$u", "HKLM:\SOFTWARE\WOW6432Node\$u", "$hive\SOFTWARE\$u" -ErrorAction SilentlyContinue | Where-Object DisplayName)
    $app = { param($Id, $Name, $Key, $Match, $Least, $Last, $Fix)
        $x = $have | Where-Object { $_.PSChildName -match $Key -or $_.DisplayName -match $Match } | Sort-Object { if ("$($_.DisplayVersion)" -match '^\d+(\.\d+){1,3}$') { [version]$_.DisplayVersion } } | Select-Object -Last 1
        $v = if ($x -and "$($x.DisplayVersion)" -match '\d+(\.\d+){1,3}') { [version]$Matches[0] }; $old = $v -and $v -lt [version]$Least
        & $add $Id $Name ([bool]$x -and -not $old) $(if (-not $x) { 'не найден' } elseif ($old) { "версия $v, порталам нужна от $Least" } elseif ($v -and $v -lt [version]$Last) { "версия $v, есть новее: $Last" } else { "версия $v" }) $(if (-not $x -or $old) { $Fix }) $(if (-not $x -or $old) { $soft }) }
    & $app 'csp' 'Криптопровайдер Avest CSP' '^03243FCB-0CF4-4C45-A4B3-6D91DE89CF53' 'Avest CSP|AvCSP' '6.3.0.813' '6.3.0.842' "Без него ключ ЭЦП не прочитать. $new"
    & $app 'pcm' 'Менеджер сертификатов' '^AvPCM' 'Персональный менеджер сертификатов|AvPCM' '5.0.3' '6.1.0.1174' $new
    & $app 'plugin' 'Плагин браузера AvCMXWebP' '^AvCMXWebP' 'AvCMXWebP' '1.1.10' '1.1.20' "Через него сайт обращается к ключу. $new"

    Step 'Проверяю сертификаты'; $now = Get-Date
    $mine = @(foreach ($b in @(Read-Store $hive 'My\Certificates' "$((Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$($who.Sid)" -ErrorAction SilentlyContinue).ProfileImagePath)") + @(Read-Store 'HKLM:' 'My\Certificates')) { try { $c = New-Object Security.Cryptography.X509Certificates.X509Certificate2 (, $b); if ("$($c.Issuer) $($c.Subject)" -match 'ГосСУОК|НЦЭУ|удостоверяющий центр') { $c } } catch { } }) | Sort-Object NotAfter -Descending
    $c = $mine | Select-Object -First 1; $left = if ($c) { [int][math]::Floor(($c.NotAfter - $now).TotalDays) }
    & $add 'cert' 'Личный сертификат' ([bool]$c -and $left -ge 0) $(if (-not $c) { 'в Windows не импортирован' } elseif ($left -lt 0) { "просрочен $('{0:dd.MM.yyyy}' -f $c.NotAfter): $($c.GetNameInfo('SimpleName', $false))" } else { "$($c.GetNameInfo('SimpleName', $false)), до $('{0:dd.MM.yyyy}' -f $c.NotAfter)$(if ($left -lt 30) { ", осталось дней: $left. Продлите заранее, это можно сделать по сети, пока он действует" })" }) $(if (-not $c) { 'Откройте менеджер сертификатов и импортируйте файл .p7b, который выдали вместе с ключом. Ключ должен быть вставлен.' } elseif ($left -lt 0) { 'Получите новый сертификат в удостоверяющем центре: по просроченному ни один портал не пустит.' })
    $crl = @(foreach ($b in @(Read-Store $hive 'CA\CRLs') + @(Read-Store 'HKLM:' 'CA\CRLs')) { if ([Text.Encoding]::UTF8.GetString($b, 0, [math]::Min(1500, $b.Length)) -match 'Республиканский') { Read-CrlEnd $b } }) | Sort-Object | Select-Object -Last 1
    & $add 'crl' 'Списки отозванных сертификатов' ([bool]$crl -and $crl -gt $now) $(if (-not $crl) { 'не импортированы' } elseif ($crl -lt $now) { "просрочены $('{0:dd.MM.yyyy}' -f $crl)" } else { "действуют до $('{0:dd.MM.yyyy}' -f $crl)" }) $(if (-not $crl -or $crl -lt $now) { 'Их выпускают каждый месяц, без свежего списка подпись не проходит проверку. Программа скачает их с nces.by и импортирует.' }) '' 'portal-crl'

    Step 'Проверяю программы, которые связывают портал с ключом'
    $dead = @(Get-DeadPorts '127.0.0.1:8084', '127.0.0.1:10224' 700); $nt = @("$env:SystemDrive\NTClientSoftware", "$env:ProgramFiles\NTClientSoftware", "$env:SystemDrive\Users\*\AppData\Local\NTClientSoftware") | Where-Object { Test-Path $_ }
    & $add 'client' 'Клиентская программа НЦЭУ, NTClientSoftware' ('127.0.0.1:8084' -notin $dead) $(if ('127.0.0.1:8084' -notin $dead) { 'работает' } elseif ($nt) { 'стоит, но не запущена' } else { 'не найдена' }) $(if ('127.0.0.1:8084' -notin $dead) { } elseif ($nt) { 'Запустите её ярлыком на рабочем столе. После каждой перезагрузки её запускают снова.' } else { 'Скачайте её с сайта НЦЭУ и запускайте перед входом на портал.' }) $(if (-not $nt) { 'https://nces.by/service/po/' })
    $tun = $have | Where-Object { $_.PSChildName -match '30183B87-98B7-4862-9B12-7A5ACEE42F2F' -or $_.DisplayName -match 'AvTunProxy' } | Select-Object -First 1; $run = '127.0.0.1:10224' -notin $dead; $pac = "$((Get-ItemProperty "$hive\Software\Microsoft\Windows\CurrentVersion\Internet Settings" -ErrorAction SilentlyContinue).AutoConfigURL)"
    & $add 'tunnel' 'Защищённый канал AvTunProxy' ($run -and $pac -match '127\.0\.0\.1:10224') $(if ($run -and $pac -match '127\.0\.0\.1:10224') { "работает, версия $($tun.DisplayVersion)" } elseif ($run) { 'работает, но браузер о нём не знает' } elseif ($tun) { 'стоит, но не запущен' } else { 'не найден' }) $(if ($run -and $pac -match '127\.0\.0\.1:10224') { } elseif ($run) { 'Закройте AvTunProxy и откройте снова: он сам впишет себя в настройки прокси. Настройки прокси, заданные политикой, он изменить не может.' } elseif ($tun) { 'Запустите его раньше браузера.' } else { 'Поставьте его с сайта разработчика и запускайте раньше браузера.' }) $(if (-not $tun) { 'https://avtunproxy.by/' })

    Step 'Проверяю настройки браузера'
    $z = "$hive\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Zones\2"; $set = Get-ItemProperty $z -ErrorAction SilentlyContinue; $far = @(Get-Hosts zone | Where-Object { -not (Test-Trusted $hive $_) }); $shut = @($ActiveX | Where-Object { $null -eq $set.$_ -or $set.$_ -ne 0 })
    $why = @($(if ($far) { "не в надёжных узлах: $($far -join ', ')" }), $(if ([int]$set.Flags -band 4) { 'для надёжных узлов включена проверка https' }), $(if ($shut) { "для надёжных узлов ограничены элементы ActiveX: $($shut.Count) из $($ActiveX.Count)" }) | Where-Object { $_ })
    & $add 'zone' 'Надёжные узлы и ActiveX' (-not $why) $(if ($why) { $why -join '; ' } else { 'настроены' }) $(if ($why) { 'Программа добавит эти порталы в надёжные узлы, снимет проверку https и разрешит в этой зоне ActiveX. На остальные сайты это не действует.' }) '' 'portal-zone'
    $pol = Get-ItemProperty $EdgeKey -ErrorAction SilentlyContinue; $file = Get-SiteList; $text = ''; if ($file) { try { $text = if ($file -match '^https?:') { Get-Web $file } else { [IO.File]::ReadAllText(([uri]$file).LocalPath) } } catch { } }
    $own = @(foreach ($f in Get-ChildItem "$env:SystemDrive\Users\*\AppData\Local\Microsoft\Edge\User Data\*\Preferences" -ErrorAction SilentlyContinue) { try { ([IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json).dual_engine.user_list_data_1.PSObject.Properties.Name } catch { } }) -join ' '
    $far = @(Get-Hosts ie | Where-Object { -not ($pol.InternetExplorerIntegrationLevel -eq 1 -and $text -match [regex]::Escape($_)) }); $hand = @($far | Where-Object { $own -match [regex]::Escape($_) }); $far = @($far | Where-Object { $_ -notin $hand })
    $theirs = $file -and $file -notlike '*it-csl-helper*'
    $gone = -not (Test-Path "$env:ProgramFiles\Internet Explorer\iexplore.exe")
    if ($gone) { & $add 'ie' 'Режим Internet Explorer в Edge' $false 'в Windows нет компонента Internet Explorer 11' "Верните его и перезагрузите компьютер: ``DISM /Online $(if ([Environment]::OSVersion.Version.Build -ge 22000) { '/Add-Capability /CapabilityName:Browser.InternetExplorer~~~~0.0.11.0' } else { '/Enable-Feature /FeatureName:Internet-Explorer-Optional-amd64' })``." }
    else { & $add 'ie' 'Режим Internet Explorer в Edge' (-not $far) $(if ($far) { "не включён для $($far -join ', ')" } elseif ($hand) { 'включён вручную: через 30 дней Edge забудет адрес' } else { 'включён' }) $(if ($far -and $theirs) { "Список сайтов задан политикой компании, $file. Допишите эти адреса туда." } elseif ($far) { 'Программа включит его для этих порталов политикой: она не истекает. После этого Edge нужно закрыть и открыть снова.' }) '' $(if (-not $theirs) { 'portal-ie' }) }
    $ask = @(foreach ($k in $EdgeKey, 'HKLM:\SOFTWARE\Policies\Google\Chrome') { $i = Get-Item "$k\LocalNetworkAccessAllowedForUrls" -ErrorAction SilentlyContinue; if ($i) { $i.GetValueNames() | ForEach-Object { $i.GetValue($_) } } }) -join ' '; $far = @(Get-Hosts lna | Where-Object { $ask -notmatch [regex]::Escape($_) })
    & $add 'lna' 'Доступ порталов к программе на компьютере' $(if ($far) { $null } else { $true }) $(if ($far) { 'браузер спросит разрешения сам' } else { 'разрешён' }) $(if ($far) { 'На вопрос «Доступ к локальной сети» ответьте «Разрешить». Чтобы Edge и Chrome не спрашивали, программа разрешит это порталам политикой.' }) '' 'portal-lna'

    $zone = [TimeZoneInfo]::Local; & $add 'time' 'Часовой пояс' ($zone.BaseUtcOffset.TotalHours -eq 3) $zone.DisplayName $(if ($zone.BaseUtcOffset.TotalHours -ne 3) { 'Поставьте «(UTC+03:00) Минск»: `tzutil /s "Belarus Standard Time"`. Иначе время подписи неверное, и портал её не примет.' })
    $lines = @(Get-Content "$env:windir\System32\drivers\etc\hosts" -ErrorAction SilentlyContinue | Where-Object { $_ -match '^\s*[\d.:a-f]+\s+.*\.(gov|butb)\.by' }); $bad = @($lines | Where-Object { $_ -match 'esiful\.gov\.by' })
    if ($lines -match '127\.0\.0\.1.*\.gov\.by' -and (Get-DeadPorts '127.0.0.1:443' 700)) { $bad += @($lines | Where-Object { $_ -match '127\.0\.0\.1.*\.gov\.by' }) }   # строки программы GsecTLS: пока она не работает, портала для компьютера нет
    & $add 'hosts' 'Файл hosts' (-not $bad) $(if ($bad) { "мешает строка: $(($bad | Select-Object -Unique) -join '; ')" } else { 'лишних строк нет' }) $(if ($bad) { 'Запустите GsecTLS, если вы ей пользуетесь. Если нет, откройте `C:\Windows\System32\drivers\etc\hosts` от имени администратора и удалите эту строку.' })
    $safe = try { Confirm-SecureBootUEFI -ErrorAction Stop } catch { $false }
    & $add 'boot' 'Secure Boot и криптопровайдер' $(if ($safe) { $null } else { $true }) $(if ($safe) { 'Secure Boot включён' } else { 'не мешает' }) $(if ($safe) { 'Если ЭСЧФ не видит ключ, а остальное настроено, инструкция портала советует выключить Secure Boot в BIOS. Это ослабит защиту компьютера, решать вам.' })
    $own = Get-Process | ForEach-Object ProcessName
    & $add 'butb' 'Программа БУТБ, miniHttpServer' ('miniHttpServer' -in $own -or [bool]($own -like 'miniHttpServer*')) $(if ($own -like 'miniHttpServer*') { 'работает' } else { 'не запущена' }) $(if (-not ($own -like 'miniHttpServer*')) { 'Скачайте её на портале закупок и запускайте перед входом.' }) 'https://zakupki.butb.by/'
    $s = Get-Service '*AvCrypt*' -ErrorAction SilentlyContinue | Select-Object -First 1; & $add 'avcrypt' 'Служба AvCrypt' ("$($s.Status)" -eq 'Running') $(if (-not $s) { 'не установлена' } elseif ("$($s.Status)" -eq 'Running') { 'работает' } else { 'остановлена' }) $(if ("$($s.Status)" -ne 'Running') { 'Поставьте её с портала финансового рынка.' }) 'https://epfr.gov.by/'
    $x = $have | Where-Object DisplayName -match 'NCM|Crypto ?Plugin' | Select-Object -First 1; & $add 'ncm' 'Плагин NCM Crypto Plugin' ([bool]$x) $(if ($x) { "$($x.DisplayName) $($x.DisplayVersion)" } else { 'не найден' }) $(if (-not $x) { 'Портал сам проверит браузер и предложит плагин на своей странице.' }) 'https://goszakupki.by/browsertest'
    & $add 'bgs' 'Программа Белгосстраха' $null 'проверить отсюда нельзя' 'Отчёты сдают через программу, которую портал предлагает скачать после входа.' 'https://reporting.bgs.by:147/'

    Step 'Проверяю связь с порталами'
    $dead = @(Get-DeadPorts ($Portals | ForEach-Object { $h = $_.host; if ($h -match ':') { $h } else { "${h}:443" } }) 4000)
    $list = foreach ($p in $Portals) { $at = if ($p.host -match ':') { $p.host } else { "$($p.host):443" }; [ordered]@{ Name = $p.name; Url = "https://$($p.host)/"; Link = $at -notin $dead; Need = @('csp', 'pcm', 'cert', 'crl', 'time') + $p.need.Split(' ') } }
    [ordered]@{ Who = $who.Name; Me = $who.Me; List = @($list); Checks = $rows; Mode = $file -like '*it-csl-helper*' }
}

# ═══ ИНСТРУМЕНТЫ ═══ Имя, код. На странице они перечислены в app.html, в TOOLS: допишите и туда.

$Tools = @{
    'updates' = {
        Step 'Скачиваю таблицу уязвимостей с сайта Microsoft'; $t = Get-Table; Step 'Сверяю с этим компьютером'; $x = Get-Exposure $t.T; $os = Get-CimInstance Win32_OperatingSystem
        Send @{ Data = [ordered]@{ System = "$($os.Caption) $($cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; if ($cv.DisplayVersion) { $cv.DisplayVersion } else { $cv.ReleaseId })".Trim(); Fresh = $t.Fresh; Why = $t.Why; Open = $x; Restart = Test-Restart
            Wsus = "$((Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -ErrorAction SilentlyContinue).WUServer)" } }
    }
    'updates-find' = {   # From — см. Find-Updates, Enable — включить отключённую службу
        if ((Get-CimInstance Win32_Service -Filter "Name='wuauserv'").StartMode -eq 'Disabled') { if (-not $a.Enable) { Send @{ Data = @{ Off = $true; List = @() } }; return }; Set-Service wuauserv -StartupType Manual; Say 'Служба Центра обновления Windows включена.' }
        Step 'Спрашиваю Windows, какие обновления ей нужны. Обычно это минута, на старых компьютерах до десяти'
        $list = @(foreach ($u in (Find-Updates $a.From).List) { [ordered]@{ Id = $u.Identity.UpdateID; Title = $u.Title; Size = Get-Size $u; Driver = $u.Type -eq 2; On = $u.Type -ne 2 -and $u.AutoSelectOnWebSites; Level = "$($u.MsrcSeverity)" } })
        Send @{ Data = @{ List = $list } }
    }
    'updates-install' = {   # Ids, From
        Step 'Ищу выбранные обновления'; $f = Find-Updates $a.From; $mine = @($f.List | Where-Object { $_.Identity.UpdateID -in $a.Ids }); $n = 0; $done = @(); $again = $false
        if (-not $mine) { Say 'Этих обновлений Windows больше не предлагает: они уже стоят или их заменили новые. Поищите снова.' }
        foreach ($u in $mine) {
            $c = New-Object -ComObject Microsoft.Update.UpdateColl; if (-not $u.EulaAccepted) { $u.AcceptEula() }; $null = $c.Add($u); $n++
            try {
                Step "Скачиваю $n из $($mine.Count): $($u.Title)$(if (Get-Size $u) { ", $(Get-Size $u)" })" (($n - 1) / $mine.Count); $d = $f.Session.CreateUpdateDownloader(); $d.Updates = $c; $r = $d.Download(); if ($r.ResultCode -notin 2, 3) { throw "не скачалось, $(Get-Code $r.GetUpdateResult(0).HResult)" }
                Step "Ставлю $n из $($mine.Count): $($u.Title)" (($n - .5) / $mine.Count); $i = $f.Session.CreateUpdateInstaller(); $i.Updates = $c; $r = $i.Install(); if ($r.ResultCode -notin 2, 3) { throw "не поставилось, $(Get-Code $r.GetUpdateResult(0).HResult)" }
                $done += $u.Identity.UpdateID; $again = $again -or $r.RebootRequired; Say "Поставлено: $($u.Title)"
            } catch { $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }; Say "$($u.Title): $(if ($e -is [Runtime.InteropServices.COMException]) { Get-Code $e.HResult } else { $e.Message })" }
        }
        if ($again -or (Test-Restart)) { Say 'Перезагрузите компьютер: до перезагрузки защиты нет.' }
        Send @{ Data = @{ Done = $done; Restart = $again -or (Test-Restart) } }
    }
    'update-get' = {   # Name — номер KB: скачать с сайта Microsoft и поставить. Нужно, когда Центр обновления эту заплатку не предлагает
        if ("$($a.Name)" -notmatch '^\s*(?:KB)?(\d{6,8})\s*$') { throw 'Впишите номер обновления, например KB5143579.' }; $kb = "KB$($Matches[1])"
        $stack = try { Get-Stack @(Get-StackList) } catch { }   # Server 2016: без нового стека обслуживания накопительное не встанет, поэтому сначала он
        $build = [Environment]::OSVersion.Version.Build; $code = 0
        foreach ($one in @(@($stack, $kb) | Where-Object { $_ } | Select-Object -Unique)) {
            Step "Ищу $one в Каталоге Центра обновления"; $p = Find-Package $one; Say $p.Title
            Get-Item "$env:windir\Temp\it-csl-KB*" -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
            $dir = (New-Item "$env:windir\Temp\it-csl-$one-$([guid]::NewGuid().ToString('N'))" -ItemType Directory).FullName
            try {
                $n = 0; $files = @(foreach ($u in $p.Files) { $file = "$dir\$(($u -split '/')[-1])"; Step "Скачиваю $(($u -split '/')[-1])" ($n / $p.Files.Count); Save-Web $u $file ($n / $p.Files.Count) (1 / $p.Files.Count); $n++; $file })
                Say "Скачано: $(Format-Size (Get-Item $files | Measure-Object Length -Sum).Sum)"
                Step "Ставлю $one, это от минуты до часа" 0
                if ($build -ge 26100) { $code = Invoke-Program dism.exe "/online /add-package /packagepath:`"$($files[-1])`" /norestart" -Quiet }   # промежуточное DISM найдёт в той же папке
                else { foreach ($file in $files) { $code = if ($file -like '*.msu') { Invoke-Program wusa.exe "`"$file`" /quiet /norestart" -Quiet } else { Invoke-Program dism.exe "/online /add-package /packagepath:`"$file`" /norestart" -Quiet } } }
            } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
            $x = '0x{0:x8}' -f [int]$code; $all = $x -in '0x00240006', '0x800f0a82'
            if ($all) { Say "$one уже стоит." }
            elseif ($code -in 0, 3010) { Say "$one поставлено.$(if ($one -eq $kb) { ' Перезагрузите компьютер: до перезагрузки защиты нет.' })" }
            else {
                $esu = if ($build -eq 19045 -and -not (Test-Esu)) { ' На этом компьютере не видно платного продления ESU: без него Windows 10 берёт заплатки только до 14.10.2025.' }
                throw "$(if ($x -in '0x80240017', '0x800f081e') { "$one к этой Windows не подходит: оно для другой версии, или уже стоит более новое." } else { "$one не поставилось, $(Get-Code $code)" })$esu"
            }
        }
        Send @{ Data = @{ Restart = -not $all } }
    }
    'defender-update' = {
        $dir = (New-Item "$env:windir\Temp\it-csl-$([guid]::NewGuid().ToString('N'))" -ItemType Directory).FullName
        $take = { param($Id, $Name, $Keys)   # тот же файл с сайта Microsoft, мимо Центра обновления
            $cpu = switch -Regex ("$env:PROCESSOR_ARCHITEW6432 $env:PROCESSOR_ARCHITECTURE") { 'ARM64' { 'arm64'; break } '64' { 'x64'; break } default { 'x86' } }; $file = "$dir\$Name"
            Step "Скачиваю $Name с сайта Microsoft" 0; Save-Web "https://go.microsoft.com/fwlink/?LinkID=$Id&arch=$cpu" $file 0 1; Say "Скачано: $Name, $(Format-Size (Get-Item $file).Length)"
            $s = Get-AuthenticodeSignature $file; if ("$($s.Status)" -ne 'Valid' -or $s.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') { throw 'Скачался не тот файл: подписи Microsoft на нём нет. Проверьте прокси и антивирусный шлюз.' }
            Step "Ставлю $Name, это до 5 минут" 0; $code = Invoke-Program $file $Keys; if ($code) { throw "$Name не поставился, $(Get-Code $code)" }
        }
        $old = { $m = Get-MpComputerStatus; "$($m.AMProductVersion)" -notmatch '^4\.18\.(\d\d)(\d\d)' -or [datetime]"20$($Matches[1])-$($Matches[2])-01" -lt (Get-Date).AddDays(-120) }   # в номере версии стоят год и месяц
        try {
            Step 'Обновляю базы и ядро Защитника'
            try { Update-MpSignature -ErrorAction Stop } catch { Say "Обычным путём не вышло: $(Get-Reason $_)$(if ("$($_.FullyQualifiedErrorId)" -match '0x[0-9a-fA-F]{8}') { " Код $($Matches[0])." })"; try { & $take 121721 'mpam-fe.exe' '-q' } catch { Say "Сайт Microsoft не помог: $(Get-Reason $_)" } }
            if (& $old) { try { & $take 870379 'updateplatform.exe' '' } catch { Say "$_" }; for ($i = 0; $i -lt 30 -and (& $old); $i++) { Start-Sleep 2 } }   # сама программа, KB4052623: её дыры базы не закрывают
        } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
        $m = Get-MpComputerStatus; Say "Ядро $($m.AMEngineVersion), программа $($m.AMProductVersion), базы от $('{0:dd.MM.yyyy HH:mm}' -f $m.AntivirusSignatureLastUpdated)."
        if (& $old) { Say 'Сама программа осталась старой: ей сначала нужны обновления Windows и промежуточный пакет KB4052623. Нажмите «Найти обновления», поставьте его, перезагрузите компьютер и повторите.' }
    }
    'office-update' = {
        $f = "$env:CommonProgramFiles\microsoft shared\ClickToRun\OfficeC2RClient.exe"; if (-not (Test-Path $f)) { throw 'Программы обновления Office на этом компьютере нет.' }
        Start-Process $f '/update user displaylevel=true forceappshutdown=false'; Say 'Office обновляется, ход виден в его окне. Он попросит закрыть Word, Excel и Outlook.'
    }
    'restart' = { $null = Invoke-Program shutdown.exe '/r /t 60 /c "IT CSL Helper: через минуту компьютер перезагрузится. Сохраните документы."'; Say 'Компьютер перезагрузится через минуту. Передумали: выполните shutdown /a' }
    'portals' = { Send @{ Data = Get-Portals } }
    'portal-zone' = {   # настройки того, кто сидит за компьютером
        $s = "$((Get-Person).Hive)\Software\Microsoft\Windows\CurrentVersion\Internet Settings"
        foreach ($h in Get-Hosts zone) { if (-not (Test-Trusted (Get-Person).Hive $h)) { foreach ($z in Get-ZoneList (Get-Person).Hive) { $k = "$z\$h"; if (-not (Test-Path $k)) { $null = New-Item $k -Force }; Set-ItemProperty -LiteralPath $k -Name '*' -Value 2 -Type DWord }; Say "В надёжных узлах: $h" } }
        $k = "$s\Zones\2"; if (-not (Test-Path $k)) { $null = New-Item $k -Force }; $was = Get-ItemProperty $k; $f = if ($null -eq $was.Flags) { 71 } else { [int]$was.Flags }
        if ($f -band 4 -or $null -eq $was.Flags) { Set-ItemProperty $k Flags ($f -band -bnot 4) -Type DWord; Say 'Проверка https для надёжных узлов снята.' }
        $n = 0; foreach ($v in $ActiveX) { if ($null -eq $was.$v -or $was.$v -ne 0) { Set-ItemProperty $k $v 0 -Type DWord; $n++ } }; if ($n) { Say "Разрешены элементы ActiveX в надёжных узлах, пунктов: $n." }
        if ($was.'2702' -ne 3) { Set-ItemProperty $k '2702' 3 -Type DWord }; Send @{ Data = Get-Portals }
    }
    'portal-ie' = {   # On: включить или убрать за собой
        $file = Get-SiteList; if ($file -and $file -notlike '*it-csl-helper*') { throw "Список сайтов уже задан политикой компании: $file" }
        if ($a.On) {
            $null = New-Item (Split-Path $SiteFile) -ItemType Directory -Force; if (-not (Test-Path $EdgeKey)) { $null = New-Item $EdgeKey -Force }; $was = if (Test-Path $SiteFile) { [int]([xml][IO.File]::ReadAllText($SiteFile)).'site-list'.version } else { 0 }   # без нового номера Edge список не перечитает
            $day = (Get-Date).ToString('MM/dd/yyyy HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture); $sites = foreach ($h in Get-Hosts ie) { "<site url=`"$h`"><compat-mode>Default</compat-mode><open-in>IE11</open-in></site>" }
            [IO.File]::WriteAllText($SiteFile, "<site-list version=`"$($was + 1)`"><created-by><tool>EMIESiteListManager</tool><version>10.0.0.0</version><date-created>$day</date-created></created-by>$($sites -join '')</site-list>")
            Set-ItemProperty $EdgeKey InternetExplorerIntegrationLevel 1 -Type DWord; Set-ItemProperty $EdgeKey InternetExplorerIntegrationSiteList "file:///$($SiteFile -replace '\\', '/')"; Say 'Режим Internet Explorer включён. Закройте все окна Edge и откройте снова. Слева от адреса портала появится значок «e». Если его нет, через минуту откройте портал ещё раз: Edge читает список не сразу.'
        } else { Remove-ItemProperty $EdgeKey InternetExplorerIntegrationSiteList, InternetExplorerIntegrationLevel -ErrorAction SilentlyContinue; Remove-Item -LiteralPath $SiteFile -ErrorAction SilentlyContinue; Say 'Режим Internet Explorer, включённый этой программой, убран.' }
        Send @{ Data = Get-Portals }
    }
    'portal-lna' = {
        foreach ($k in "$EdgeKey\LocalNetworkAccessAllowedForUrls", 'HKLM:\SOFTWARE\Policies\Google\Chrome\LocalNetworkAccessAllowedForUrls') {
            if (-not (Test-Path $k)) { $null = New-Item $k -Force }; $i = Get-Item $k; $has = @($i.GetValueNames() | ForEach-Object { $i.GetValue($_) }); $n = [int](@($i.GetValueNames() -match '^\d+$' | ForEach-Object { [int]$_ }) | Measure-Object -Maximum).Maximum
            foreach ($h in Get-Hosts lna) { if ("https://$h" -notin $has) { $n++; Set-ItemProperty $k "$n" "https://$h" } }
        }
        Say 'Edge и Chrome больше не спросят разрешения у этих порталов. Закройте браузер и откройте снова.'; Send @{ Data = Get-Portals }
    }
    'portal-crl' = {
        $dir = (New-Item "$env:TEMP\crl-$PID" -ItemType Directory -Force).FullName; $bad = @()
        try {
            for ($n = 0; $n -lt $Lists.Count; $n++) {
                $l = $Lists[$n]; $at = $n / $Lists.Count; Step "Скачиваю списки отозванных сертификатов: $l" $at
                try { Save-Web "https://nces.by/wp-content/uploads/certificates/pki/$l.crl" "$dir\$l.crl" $at (1 / $Lists.Count); $end = Read-CrlEnd ([IO.File]::ReadAllBytes("$dir\$l.crl")) }
                catch {
                    $x = $_.Exception; while ($x -and $x -isnot [Net.WebException]) { $x = $x.InnerException }
                    if ($x -and -not $x.Response) { throw "сайт nces.by недоступен с этого компьютера. $(Get-Reason $_)" }   # не ответил вовсе — остальные списки ждать незачем
                    $bad += "${l}: $(Get-Reason $_)"; continue
                }
                if ($null -eq $end) { $bad += "${l}: это не список отзыва"; continue }
                $code = Invoke-Program certutil.exe "-addstore CA `"$dir\$l.crl`"" -Quiet   # хранилище компьютера: его видят все пользователи
                Say $(if ($code) { "$l.crl не импортирован, $(Get-Code $code)" } else { "$l.crl импортирован, действует до $('{0:dd.MM.yyyy}' -f $end)" })
            }
        } finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
        if ($bad) { Say "Не скачались: $($bad -join '; ')" }; if ($bad.Count -eq $Lists.Count) { throw 'на nces.by нет списков отозванных сертификатов: возможно, у них новый адрес' }
        Say 'Если портал по-прежнему жалуется на список, импортируйте его и в менеджере сертификатов Avest.'; Send @{ Data = Get-Portals }
    }
    'print' = { Send @{ Data = Get-Print } }
    'print-remove' = {   # Printers, Drivers — имена, Packages — имена вида oem12.inf
        foreach ($n in $a.Printers) {
            Step "Удаляю принтер «$n»"
            try {
                $p = @(Get-Printer | Where-Object Name -eq $n)[0]; $key = "$((Get-Person).Hive)\Printers\Connections\$($n -replace '\\', ',')"; $net = $n -like '\\*' -and (Test-Path -LiteralPath $key)
                if (-not $p -and -not $net) { throw 'такого принтера уже нет' }
                if ($p) { try { Remove-Printer -InputObject $p } catch { if (-not $net) { throw } } }
                if ($net -and (Test-Path -LiteralPath $key)) { Remove-Item -LiteralPath $key -Recurse; Restart-Spooler }   # сервера печати уже нет или принтер подключил другой пользователь
                Say "Удалён принтер «$n»."
                if ($p -and -not (Get-Printer | Where-Object PortName -eq $p.PortName)) { Get-PrinterPort | Where-Object { $_.Name -eq $p.PortName -and $_.PrinterHostAddress } | Remove-PrinterPort -ErrorAction SilentlyContinue }
            } catch { Say "Не удалён принтер «$n»: $(Get-Reason $_)" }
        }
        $box = @($a.Packages); $path = @()
        foreach ($n in $a.Drivers) {
            Step "Удаляю драйвер «$n»"
            $d = @(Get-PrinterDriver | Where-Object Name -eq $n); $path += @($d.InfPath); $why = if (-not $d) { 'такого драйвера уже нет' }
            foreach ($try in 1..3) {   # служба печати держит драйвер и после удаления принтера, поэтому перезапускаем её
                if (-not $d) { break }
                foreach ($x in $d) { try { Remove-PrinterDriver -InputObject $x } catch { $why = Get-Reason $_ } }
                $d = @(Get-PrinterDriver | Where-Object Name -eq $n); if ($d) { Restart-Spooler } else { $why = '' }
            }
            Say $(if ($why) { "Не удалён драйвер «$n»: $why" } else { "Удалён драйвер «$n»." })
        }
        if ($path) { $busy = @((Get-PrinterDriver).InfPath); $box += @(Get-WindowsDriver -Online | Where-Object { $_.OriginalFileName -in $path -and $_.OriginalFileName -notin $busy }).Driver }
        foreach ($i in $box | Where-Object { $_ -match '^oem\d+\.inf$' } | Select-Object -Unique) {
            Step "Удаляю файлы драйвера $i"
            foreach ($try in 1..3) { $code = Invoke-Program pnputil.exe "/delete-driver $i" -Quiet; if (-not $code) { break }; Restart-Spooler }   # без /force: занятый драйвер Windows не отдаст
            Say $(if ($code) { "Файлы драйвера $i остались: их держит другая программа. Перезагрузите компьютер и повторите." } else { "Файлы драйвера $i удалены из Windows." })
        }
        Send @{ Data = Get-Print }
    }
    'print-test' = {
        foreach ($n in $a.Printers) { $r = Get-CimInstance Win32_Printer | Where-Object Name -eq $n | Invoke-CimMethod -MethodName PrintTestPage; Say $(if ($r -and $r.ReturnValue -eq 0) { "Пробная страница отправлена на «$n»." } else { "«$n» пробную страницу не принял, код $($r.ReturnValue)." }) }
        Send @{ Data = Get-Print }
    }
    'print-online' = {   # снять «Работать автономно» и паузу
        foreach ($p in Get-CimInstance Win32_Printer | Where-Object Name -in $a.Printers) {
            try { if ($p.WorkOffline) { Set-CimInstance $p -Property @{ WorkOffline = $false } }; $null = Invoke-CimMethod $p -MethodName Resume; Say "«$($p.Name)» снова принимает задания." } catch { Say "«$($p.Name)»: $(Get-Reason $_)" }
        }
        Send @{ Data = Get-Print }
    }
    'spool-restart' = {
        Step 'Перезапускаю службу печати'
        if ("$((Get-Service Spooler).StartType)" -eq 'Disabled') { Set-Service Spooler -StartupType Automatic }
        Restart-Spooler; Say 'Служба печати перезапущена.'; Send @{ Data = Get-Print }
    }
    'spool-clean' = {
        Step 'Очищаю очередь печати'
        $more = @((Get-Service Spooler).DependentServices | Where-Object Status -eq 'Running'); Stop-Service Spooler -Force
        $files = @(Get-ChildItem -LiteralPath (Get-SpoolFolder) -File -Force); $rest = $files
        foreach ($i in 1..10) { Get-Process printfilterpipelinesvc, PrintIsolationHost -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep 1; $rest | Remove-Item -Force -ErrorAction SilentlyContinue; $rest = @($rest | Where-Object { Test-Path -LiteralPath $_.FullName }); if (-not $rest) { break } }   # помощники службы живут дольше неё и держат файлы
        Start-Service Spooler; $more | Start-Service -ErrorAction SilentlyContinue
        Say $(if ($rest) { "Удалено файлов: $($files.Count - $rest.Count), осталось $($rest.Count): их держит другая программа." } else { "Очередь пуста. Удалено заданий: $(@($files | Where-Object Extension -eq '.SPL').Count)." }); Send @{ Data = Get-Print }
    }
    'spool-rights' = {   # Everyone: дать группе «Все» полные права или забрать их
        $dir = Get-SpoolFolder
        $code = if ($a.Everyone) { Invoke-Program icacls.exe "`"$dir`" /grant *S-1-1-0:(OI)(CI)F /T /C /Q" -Quiet } else { Invoke-Program icacls.exe "`"$dir`" /remove:g *S-1-1-0 /T /C /Q" -Quiet }
        if ((Test-Everyone $dir) -ne [bool]$a.Everyone) { throw "Права на папку $dir не изменились, код icacls: $code" }
        Say $(if ($a.Everyone) { "Полные права на папку $dir есть у всех." } else { "Права на папку $dir снова обычные: полные только у системы и администраторов." }); Send @{ Data = Get-Print }
    }
}

# ═══ СЕТЬ, РЕМОНТ, СВЕДЕНИЯ ═══ Пишут на экран строками.

function Get-ServerShares([string]$Server) {   # папки, которые раздаёт сервер. Не net view: в английской Windows он портит русские имена
    Add-Type -Namespace Csl -Name Shares -MemberDefinition '[DllImport("netapi32.dll", CharSet = CharSet.Unicode)] public static extern int NetShareEnum(string server, int level, out IntPtr list, int max, out int read, out int total, IntPtr resume); [DllImport("netapi32.dll")] public static extern int NetApiBufferFree(IntPtr list);'
    $list = [IntPtr]::Zero; $n = $total = 0; if ([Csl.Shares]::NetShareEnum("\\$Server", 1, [ref]$list, -1, [ref]$n, [ref]$total, [IntPtr]::Zero)) { return }
    for ($i = 0; $i -lt $n; $i++) {   # имя, вид, примечание: 0 — папка, 0x80000000 — служебная
        $at = [IntPtr]::Add($list, $i * 3 * [IntPtr]::Size); if ([Runtime.InteropServices.Marshal]::ReadInt32($at, [IntPtr]::Size) -in 0, [int]::MinValue) { [Runtime.InteropServices.Marshal]::PtrToStringUni([Runtime.InteropServices.Marshal]::ReadIntPtr($at)) }
    }
    $null = [Csl.Shares]::NetApiBufferFree($list)
}

function Get-ShareAdvice([string]$Hex, [string]$Server) {   # почему не открылась сетевая папка. Hex — код ошибки восемью цифрами
    switch -regex ($Hex) {
        '^(c000|c007|d000)a000$' { "Сервер не подписывает SMB, а эта Windows без подписи не работает: так с Windows 11 24H2 и Server 2025. Включите на сервере подпись SMB и вход по паролю, обновите прошивку NAS. Временно, пока сервер не исправлен: Set-SmbClientConfiguration -RequireSecuritySignature `$false. Это ослабит защиту всех сетевых папок компьютера."; break }
        '^(c05d|c05f)000[0-9]$|^800704f8$' { 'Сервер пускает только гостем, а Windows гостевой вход запрещает. Заведите на сервере пользователя с паролем и подключайтесь под ним. Разрешать гостевой вход не стоит: так можно подсунуть чужой сервер.'; break }
        '^80070035$' { 'Порт открыт, а договориться не вышло. Обычно сервер умеет только SMB 1 или пускает только гостем: включите на нём SMB 2 или 3 и заведите пользователя с паролем.'; break }
        '^8007(0043|0003)$' { 'Такой папки на сервере нет, или её имя написано иначе.'; break }
        '^80070005$' { 'Сервер узнал вас, но прав нет. Права нужны и на общий доступ, и на саму папку (вкладка «Безопасность»). После добавления в группу выйдите из Windows и войдите снова.'; break }
        '^8007(052e|0056|0520)$' { 'Имя или пароль не подошли. Проверьте сохранённые пароли: rundll32 keymgr.dll,KRShowKeyMgr. Старый пароль для этого сервера удалите.'; break }
        '^800704c3$' { "С этим сервером уже есть соединение под другим именем. Закройте его: net use \\$Server\IPC`$ /delete, затем net use, чтобы увидеть остальные."; break }
        '^8007(0533|0775|0532|0773|0701)$' { 'Учётная запись отключена, заблокирована, просрочена или должна сменить пароль.'; break }
        '^80070574$' { "Имя сервера не совпало с его учётной записью в домене. Обычно так бывает, когда серверу дали второе имя в DNS: проверьте setspn -Q cifs/$Server."; break }
        '^8007(0040|003b|0079|04c9|04cf|04d0)$' { 'Сервер оборвал связь или не ответил вовремя. Проверьте кабель, VPN, антивирус с проверкой сети и журнал самого сервера.'; break }
    }
}

$Tools += @{
    'net-host' = {   # Name — имя, адрес, ссылка или имя:порт
        $h = "$($a.Name)".Trim() -replace '^\w+://' -replace '/.*$'; $own = if ($h -match '^([^:]+):(\d{1,5})$') { $h = $Matches[1]; [int]$Matches[2] }
        if ($h -notmatch '^[\w.:-]+$') { throw 'Впишите имя или адрес: srv1, 192.168.1.10, site.by или srv1:8080.' }
        Step "Ищу $h в DNS"
        $ip = try { @([Net.Dns]::GetHostAddresses($h)) } catch { Say "DNS: имени $h нет. $(Get-Reason $_)"; Say "Серверы DNS этого компьютера: $((Get-DnsClientServerAddress -AddressFamily IPv4 | ForEach-Object ServerAddresses | Select-Object -Unique) -join ', ')"; return }
        Say "DNS: $($ip -join ', ')"
        try { $back = [Net.Dns]::GetHostEntry($ip[0]).HostName; if ($back -ne $h -and $back -ne "$($ip[0])") { Say "Адрес $($ip[0]) называется $back" } } catch { }
        Step 'Проверяю связь'
        $ms = @(foreach ($i in 1..5) { $r = (New-Object Net.NetworkInformation.Ping).Send($ip[0], 1500); if ("$($r.Status)" -eq 'Success') { $r.RoundtripTime } })
        Say $(if ($ms) { $m = $ms | Measure-Object -Average -Maximum; "Ping: ответов $($ms.Count) из 5, в среднем $([math]::Round($m.Average)) мс, дольше всего $($m.Maximum) мс" } else { 'Ping: нет ответа. Некоторые машины и сайты на него не отвечают нарочно, смотрите порты.' })
        Step 'Проверяю порты'
        $ports = [ordered]@{ 22 = 'SSH'; 25 = 'почта SMTP'; 53 = 'DNS'; 80 = 'сайт'; 135 = 'RPC'; 389 = 'LDAP, контроллер домена'; 443 = 'сайт HTTPS'; 445 = 'общие папки'; 515 = 'печать LPD'; 631 = 'печать IPP'; 1433 = 'SQL Server'; 1541 = '1С'; 3389 = 'удалённый рабочий стол'; 5432 = 'PostgreSQL'; 5985 = 'WinRM'; 8080 = 'сайт'; 9100 = 'печать' }
        if ($own) { $ports = [ordered]@{ $own = 'ваш порт' } }
        $shut = @(Get-DeadPorts @($ports.Keys | ForEach-Object { "$($ip[0]):$_" }) 3000); $open = @($ports.Keys | Where-Object { "$($ip[0]):$_" -notin $shut })
        Say $(if ($open) { "Открыты порты: $(($open | ForEach-Object { "$_ ($($ports[[object]$_]))" }) -join ', ')" } elseif ($own) { "Порт $own закрыт: программа на той стороне не запущена или порт закрыл брандмауэр" } else { 'Открытых портов среди обычных нет' })
        foreach ($p in $open | Where-Object { $_ -eq 443 -or $_ -eq $own }) {
            try {
                $x = $bad = $null; $new = if ([Environment]::OSVersion.Version.Build -ge 20348) { 15360 } else { 3072 }   # TLS 1.2, а с Server 2022 и 1.3. Не указать — старые Windows предложат только TLS 1.0
                foreach ($tls in $new, 960) {   # не вышло — TLS 1.0 и 1.1, их ещё просят старые устройства
                    $c = New-Object Net.Sockets.TcpClient $h, $p
                    try {
                        $s = New-Object Net.Security.SslStream $c.GetStream(), $false, ({ $true } -as [Net.Security.RemoteCertificateValidationCallback]); $s.ReadTimeout = $s.WriteTimeout = 5000
                        $s.AuthenticateAsClient($h, $null, [Security.Authentication.SslProtocols]$tls, $false); $x = New-Object Security.Cryptography.X509Certificates.X509Certificate2 $s.RemoteCertificate; break
                    } catch { if (-not $bad) { $bad = $_ } } finally { $c.Close() }
                }
                if (-not $x) { throw $bad }; if ($tls -eq 960) { Say "Порт $p умеет только старое шифрование, TLS 1.0 или 1.1: новые браузеры его не откроют." }
                $left = [math]::Floor(($x.NotAfter - (Get-Date)).TotalDays)
                Say "Сертификат на порту ${p}: $($x.GetNameInfo('SimpleName', $false)), выдал $($x.GetNameInfo('SimpleName', $true)), $(if ($left -lt 0) { "истёк $('{0:dd.MM.yyyy}' -f $x.NotAfter)" } else { "действует ещё $left дн., до $('{0:dd.MM.yyyy}' -f $x.NotAfter)" })"
            } catch { if ($p -eq 443) { Say "Сертификат на порту ${p} не прочитан: $(Get-Reason $_)" } }
        }
        if (-not $ms -and -not $open) { Step 'Ищу, где обрывается путь'; $null = Invoke-Program tracert.exe "-d -w 700 -h 12 $($ip[0])" }
    }
    'net-share' = {   # Name — \\сервер\папка
        $p = "$($a.Name)".Trim().Trim('"').TrimEnd('\') -replace '^(smb|file):' -replace '/', '\' -replace '^\\{2,}', '\\'
        if ($p -notmatch '^\\\\([^\\]+)\\[^\\]') { throw 'Впишите путь целиком: \\сервер\папка.' }; $h = $Matches[1]
        Step "Ищу $h в DNS"
        $ip = try { @([Net.Dns]::GetHostAddresses($h) | Sort-Object { "$($_.AddressFamily)" -ne 'InterNetwork' }) } catch { Say "DNS: имени $h нет. $(Get-Reason $_)"; Say 'Проверьте имя. Если сервер новый или сменил адрес, выполните «Обновить кэш имён и адресов».'; return }
        Say "DNS: $($ip -join ', ')"
        Step 'Проверяю порт общих папок, 445'
        if (Get-DeadPorts @("$($ip[0]):445") 4000) {
            Say 'Порт 445 закрыт: до общих папок этого сервера связи нет. Windows пишет об этом «Не найден сетевой путь», 0x80070035.'
            if (-not (Get-DeadPorts @("$($ip[0]):139") 3000)) { Say 'Открыт только порт 139: устройство старое и умеет лишь SMB 1. Обновите его прошивку или замените: через SMB 1 расходятся шифровальщики.' }
            else { Say 'Проверьте, включён ли сервер, открыт ли порт 445 в его брандмауэре, общая ли там сеть («Частная» или доменная) и нужен ли VPN.' }
            return
        }
        Say 'Порт 445 открыт.'; Step "Открываю $p"
        $who = "$env:USERDOMAIN\$env:USERNAME"
        try {
            $n = @([IO.Directory]::EnumerateFileSystemEntries($p) | Select-Object -First 1001).Count; Say "Папка открывается от имени $who. Внутри: $(if ($n -gt 1000) { 'больше 1000' } else { $n })."
        } catch {
            $x = $_.Exception; while ($x.InnerException) { $x = $x.InnerException }; $code = '{0:x8}' -f $x.HResult
            Say "Папка не открылась от имени ${who}: $("$($x.Message)".Trim()) Код 0x$code."; $why = Get-ShareAdvice $code $h; if ($why) { Say $why }
            if ($code -eq '80070043') { $all = @(try { Get-ServerShares $h } catch { }); if ($all) { Say "Что раздаёт этот сервер: $($all -join ', ')" } }
        }
        foreach ($c in @(Get-SmbConnection -ServerName $h -ErrorAction SilentlyContinue | Sort-Object UserName, Dialect -Unique)) {
            Say "Соединение: SMB $($c.Dialect), вход как $($c.UserName)$(if ($null -ne $c.Signed) { ", подпись $(if ($c.Signed) { 'есть' } else { 'нет' })" })$(if ($null -ne $c.Encrypted) { ", шифрование $(if ($c.Encrypted) { 'есть' } else { 'нет' })" })"
            if ("$($c.Dialect)" -like '1.*') { Say 'SMB 1 устарел и опасен: включите на сервере SMB 2 или 3.' }
        }
    }
    'net-flush' = {
        Step 'Очищаю кэш имён и адресов'
        $null = Invoke-Program ipconfig.exe '/flushdns'; $null = Invoke-Program ipconfig.exe '/registerdns'; $null = Invoke-Program nbtstat.exe '-R'; $null = Invoke-Program netsh.exe 'interface ip delete arpcache' -Quiet
        Say 'Готово: Windows заново спросит имена и адреса.'
    }
    'net-reset' = {
        Step 'Записываю нынешние настройки'
        $null = Invoke-Program ipconfig.exe '/all'
        Step 'Сбрасываю сеть'
        $null = Invoke-Program netsh.exe 'winsock reset'; $null = Invoke-Program netsh.exe 'int ip reset'
        Say 'Перезагрузите компьютер. Если адрес был вписан вручную, впишите его снова: прежние настройки стоят выше.'
    }
    'time-sync' = {
        Step 'Сверяю часы'
        $s = Get-Service w32time; if ("$($s.StartType)" -eq 'Disabled') { Set-Service w32time -StartupType Manual }; if ("$($s.Status)" -ne 'Running') { Start-Service w32time }
        $code = Invoke-Program w32tm.exe '/resync /rediscover'; $null = Invoke-Program w32tm.exe '/query /status'
        if ($code) { Say 'Часы не сверились. В домене проверьте связь с контроллером, вне домена задайте источник: w32tm /config /manualpeerlist:by.pool.ntp.org /syncfromflags:manual /update' }
    }
    'gp-update' = { Step 'Применяю групповые политики'; $null = Invoke-Program gpupdate.exe '/force' }
    'win-repair' = {
        Step 'Проверяю хранилище компонентов Windows, это долго'; $code = Invoke-Program dism.exe '/online /cleanup-image /restorehealth'
        Step 'Проверяю системные файлы'; $null = Invoke-Program sfc.exe '/scannow' ([Text.Encoding]::Unicode)
        Say $(if ($code) { 'DISM закончил с ошибкой 0x{0:x8}. Подробности: C:\Windows\Logs\DISM\dism.log' -f $code } else { 'Готово. Подробности: C:\Windows\Logs\CBS\CBS.log' })
    }
    'files-repair' = {
        # Files — какие файлы чинить (без параметра — все из Get-SystemFiles); Repo — адрес репозитория чистых файлов.
        $repo = if ($a.Repo) { "$($a.Repo)" } else { 'https://github.com/zigorminsk-debug/it-helper-files/raw/main' }
        $tag = Get-RepoTag
        try {
            Step 'Скачиваю манифест чистых файлов'
            $text = if ($repo -match '^https?://') { Get-Web "$repo/manifest.json" } else { [IO.File]::ReadAllText((Join-Path $repo 'manifest.json')) }
            $manifest = $text | ConvertFrom-Json
            $one = $manifest.os.PSObject.Properties[$tag]
            if (-not $one) { throw "в репозитории нет манифеста для $tag" }
            $files = $one.Value.files
        } catch {
            Say "Репозиторий чистых файлов недоступен: $(Get-Reason $_). Скачивать чистые копии из него не получится."
            Step 'Падаю на стандартный ремонт Windows: DISM и SFC берут чистые файлы из хранилища компонентов, им репозиторий не нужен'
            $code = Invoke-Program dism.exe '/online /cleanup-image /restorehealth'
            Step 'Проверяю системные файлы'; $null = Invoke-Program sfc.exe '/scannow' ([Text.Encoding]::Unicode)
            Say $(if ($code) { "DISM закончил с ошибкой 0x{0:x8}. Подробности: C:\Windows\Logs\DISM\dism.log. Чтобы починить конкретные файлы вручную, составьте репозиторий чистых файлов по README и запустите make-repo.ps1 на чистой Windows." -f $code } else { 'Готово. Файлы системы восстановлены стандартным способом. Подробности: C:\Windows\Logs\CBS\CBS.log. Репозиторий чистых файлов для точечной замены файла всё равно нужен: составьте его по README и запустите make-repo.ps1 на чистой Windows.' })
            Send @{ Data = @{ Tag = $tag; Repo = $repo; Replaced = 0; Skipped = @(); Failed = @("repo: $(Get-Reason $_)") } }
            return
        }
        $dir = "$env:SystemRoot\System32"; $tmp = "$env:windir\Temp\it-csl-files"; $null = New-Item $tmp -ItemType Directory -Force -ErrorAction SilentlyContinue
        $names = @(if ($a.Files) { @($a.Files) } else { Get-SystemFiles })
        $done = 0; $skip = @(); $fail = @()
        foreach ($n in $names) {
            Step "Проверяю $n"; $f = if ([IO.Path]::IsPathRooted($n)) { $n } else { "$dir\$n" }
            if (-not (Test-Path -LiteralPath $f)) { Say "$n на компьютере нет: чинить нечего."; $skip += "${n}: файла нет"; continue }
            $entry = $files.PSObject.Properties[(Split-Path $n -Leaf)]
            if (-not $entry) { Say "$n нет в манифесте для ${tag}: из репозитория его не скачаем."; $fail += "${n}: нет в манифесте"; continue }
            $hash = (Get-FileHash -LiteralPath $f -Algorithm SHA256 -ErrorAction Stop).Hash.ToLower()
            $sig = Get-AuthenticodeSignature -LiteralPath $f
            if ("$($sig.Status)" -eq 'Valid' -and "$($entry.Value.sha256)" -eq $hash) { Say "$n в порядке."; $skip += "${n}: в порядке"; continue }
            Step "Скачиваю чистую копию $n"
            $old = "$f.bad-it-csl"
            try {
                $clean = Join-Path $tmp (Split-Path $n -Leaf)
                if ($repo -match '^https?://') { Save-Web "$repo/$tag/$(Split-Path $n -Leaf)" $clean 0 1 } else { Copy-Item -LiteralPath (Join-Path $repo "$tag\$(Split-Path $n -Leaf)") $clean -Force }
                $csig = Get-AuthenticodeSignature -LiteralPath $clean
                if ("$($csig.Status)" -ne 'Valid' -or "$($csig.SignerCertificate.Subject)" -notmatch 'Microsoft') { throw "скачанная копия не подписана Microsoft: $($csig.Status)" }
                $null = Invoke-Program takeown.exe "/f `"$f`" /A" -Quiet
                $null = Invoke-Program icacls.exe "/grant `"*S-1-5-32-544:F`" `"$f`"" -Quiet
                if (Test-Path -LiteralPath $old) { Remove-Item -LiteralPath $old -Force }
                Rename-Item -LiteralPath $f $old -ErrorAction SilentlyContinue
                try { Copy-Item -LiteralPath $clean $f -Force; if ((Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLower() -ne "$($entry.Value.sha256)") { throw 'хеш заменённого файла не совпадает с манифестом' } }
                catch { if (-not (Test-Path -LiteralPath $f)) { Copy-Item -LiteralPath $old $f -Force } ; throw }
                Say "Заменил $n."
                $done++
            } catch { Say "$n не починился: $(Get-Reason $_)"; $fail += "${n}: не починился" }
        }
        if ($fail) { Say "Заменено $done, не удалось: $($fail -join ', ')." } elseif ($done) { Say "Заменено $done файла. Остальные в порядке." } else { Say 'Все проверенные файлы в порядке.' }
        Send @{ Data = @{ Tag = $tag; Repo = $repo; Replaced = $done; Skipped = $skip; Failed = $fail } }
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
    'wu-reset' = {
        $names = 'wuauserv', 'usosvc', 'bits', 'cryptsvc'; Step 'Останавливаю службы обновления'
        foreach ($n in $names) { Stop-Service $n -Force -ErrorAction SilentlyContinue }
        try {
            Step 'Убираю повреждённый кэш'
            foreach ($d in "$env:windir\SoftwareDistribution", "$env:windir\System32\catroot2") {
                if (-not (Test-Path $d)) { continue }
                Remove-Item "$d.old" -Recurse -Force -ErrorAction SilentlyContinue
                foreach ($try in 1..5) { try { Rename-Item $d "$(Split-Path $d -Leaf).old"; Say "Папка $d начата заново."; break } catch { if ($try -eq 5) { Say "Папка $d занята: $(Get-Reason $_)" } else { Stop-Service $names -Force -ErrorAction SilentlyContinue; Start-Sleep 2 } } }
            }
        } finally { Step 'Запускаю службы'; foreach ($n in 'cryptsvc', 'bits', 'wuauserv') { Start-Service $n -ErrorAction SilentlyContinue } }
        Remove-Item "$env:windir\SoftwareDistribution.old", "$env:windir\System32\catroot2.old" -Recurse -Force -ErrorAction SilentlyContinue
        Say 'Готово. Запустите поиск обновлений ещё раз. Список прошлых обновлений в Параметрах станет пустым, сами они остались.'
    }
    'disk-usage' = {
        Add-Type -TypeDefinition @'
using System; using System.Collections.Generic; using System.Globalization; using System.IO; using System.Security; using System.Threading; using System.Threading.Tasks;
public class Tree {
    public string Path; public long Size; public List<Tree> Inside = new List<Tree>();
    public static List<FileInfo> Big = new List<FileInfo>(); public static long All, Seen, Last;   // All — занято на диске: по нему видно, сколько осталось
    public static Tree Walk(DirectoryInfo dir, int depth) {
        var t = new Tree { Path = dir.FullName }; var inside = new List<DirectoryInfo>();
        try {
            foreach (var e in dir.EnumerateFileSystemInfos()) {
                var f = e as FileInfo;
                if (f == null) { if ((e.Attributes & FileAttributes.ReparsePoint) == 0) inside.Add((DirectoryInfo)e); continue; }   // ссылка на другую папку: её размер посчитан там
                try { t.Size += f.Length; if (f.Length > 500L << 20) lock (Big) Big.Add(f); } catch (IOException) { }
            }
        } catch (UnauthorizedAccessException) { } catch (IOException) { } catch (SecurityException) { }
        var now = Math.Min(99, 100 * Interlocked.Add(ref Seen, t.Size) / Math.Max(1, All));
        if (now > Last) lock (Big) if (now > Last) { Last = now; Console.WriteLine("{\"Part\":" + (now / 100.0).ToString(CultureInfo.InvariantCulture) + "}"); }
        Action<DirectoryInfo> go = d => { var x = Walk(d, depth + 1); lock (t) { t.Size += x.Size; if (depth < 4) t.Inside.Add(x); } };
        if (depth < 2) Parallel.ForEach(inside, new ParallelOptions { MaxDegreeOfParallelism = 4 }, go); else inside.ForEach(go);
        t.Inside.Sort((a, b) => b.Size.CompareTo(a.Size)); return t;
    }
}
'@
        function Show($Node, [int]$Depth, [long]$Least) { foreach ($x in $Node.Inside | Where-Object Size -ge $Least | Select-Object -First 8) { Say "$('    ' * $Depth)$(Format-Size $x.Size)  $($x.Path)"; Show $x ($Depth + 1) ([math]::Max([double]$Least, $x.Size / 5)) } }
        foreach ($d in [IO.DriveInfo]::GetDrives() | Where-Object { "$($_.DriveType)" -eq 'Fixed' -and $_.IsReady }) {
            Step "Считаю папки на диске $($d.Name.TrimEnd('\')), на большом сервере это несколько минут"; [Tree]::Big.Clear(); [Tree]::Seen = [Tree]::Last = 0; [Tree]::All = $d.TotalSize - $d.TotalFreeSpace
            $t = [Tree]::Walk($d.RootDirectory, 0); Say "Диск $($d.Name) занято $(Format-Size ($d.TotalSize - $d.TotalFreeSpace)) из $(Format-Size $d.TotalSize), свободно $(Format-Size $d.TotalFreeSpace)"
            Show $t 1 ([math]::Max([double]100MB, $t.Size / 50))
            $big = @([Tree]::Big | Sort-Object Length -Descending | Select-Object -First 8); if ($big) { Say 'Самые большие файлы:'; foreach ($f in $big) { Say "    $(Format-Size $f.Length)  $($f.FullName)" } }
        }
    }
    'disk-clean' = {
        $free = { (New-Object IO.DriveInfo $env:SystemDrive).AvailableFreeSpace }; $before = & $free; $old = (Get-Date).AddDays(-3); $done = @{ Size = 0 }
        $drop = { param($Name, $Files) Step $Name; $sum = 0; foreach ($f in $Files) { $n = $f.Length; try { $f.Delete(); $sum += $n } catch { } }; $done.Size += $sum; if ($sum -gt 1MB) { Say "${Name}: $(Format-Size $sum)" } }
        & $drop 'Временные файлы старше 3 дней' @(Get-ChildItem "$env:windir\Temp", "$env:SystemDrive\Users\*\AppData\Local\Temp" -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $old -and $_.CreationTime -lt $old })
        & $drop 'Отчёты об ошибках программ' @(Get-ChildItem "$env:ProgramData\Microsoft\Windows\WER\ReportQueue", "$env:ProgramData\Microsoft\Windows\WER\ReportArchive", "$env:SystemDrive\Users\*\AppData\Local\Microsoft\Windows\WER", "$env:SystemDrive\Users\*\AppData\Local\CrashDumps" -Recurse -File -Force -ErrorAction SilentlyContinue)
        & $drop 'Старые журналы установки' @(Get-ChildItem "$env:windir\Logs\CBS" -File -Force -ErrorAction SilentlyContinue | Where-Object LastWriteTime -lt $old)
        if (-not (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')) {   # иначе файлы ещё нужны установке
            Stop-Service wuauserv, bits -Force -ErrorAction SilentlyContinue
            & $drop 'Скачанные установщики обновлений' @(Get-ChildItem "$env:windir\SoftwareDistribution\Download" -Recurse -File -Force -ErrorAction SilentlyContinue)
        }
        $null = Invoke-Program powershell.exe '-NoProfile -Command "Delete-DeliveryOptimizationCache -Force"' -Quiet   # отдельно: на Windows 10 пишет прямо в консоль, посреди наших строк
        Step 'Убираю замещённые компоненты Windows, это несколько минут'; $code = Invoke-Program dism.exe '/online /cleanup-image /startcomponentcleanup' -Quiet
        if ($code -notin 0, 3010) { Say "Замещённые компоненты Windows остались: $(if (Test-Restart) { 'сначала перезагрузите компьютер' } else { Get-Code $code })" }
        $after = & $free; Say "Освободилось $(Format-Size ([math]::Max([double]$done.Size, $after - $before))), теперь свободно $(Format-Size $after)."
        $bin = Get-PathSize "$env:SystemDrive\`$Recycle.Bin"; if ($bin -gt 100MB) { Say "В корзинах пользователей ещё $(Format-Size $bin): их программа не трогает." }
    }
    'disk-check' = {
        # Проверка дисков по принципу HD Sentinel: SMART, температура, наработка, скорость чтения, оценка здоровья.
        # Name — номер диска, «поверхность» (поверхностная проверка секторов) или пусто — все диски.
        $sel = if ($a.Name) { "$($a.Name)" } else { '' }
        $scan = $sel -match 'поверхность|scan'
        $only = if ($sel -match '^\d+$') { [int]$sel } else { -1 }
        try { $disks = @(Get-PhysicalDisk | Where-Object { "$($_.OperationalStatus)" -notmatch 'Lost Communication' }) } catch { $disks = @() }
        if ($only -ge 0) { $disks = @($disks | Where-Object { $_.DiskNumber -eq $only }) }
        if (-not $disks) { Say "Диска $(if ($only -ge 0) { $only } else { 'ни одного' }) нет: проверить нечего."; return }
        $drives = @(Get-CimInstance Win32_DiskDrive -ErrorAction SilentlyContinue)
        $smart = @{}; $pred = @{}
        foreach ($s in Get-CimInstance -Namespace root\wmi -ClassName MSStorageDriver_FailurePredictData -ErrorAction SilentlyContinue) {
            $d = $drives | Where-Object { $s.InstanceName.StartsWith($_.PNPDeviceID, 'OrdinalIgnoreCase') } | Select-Object -First 1
            if ($d) { $smart[[int]$d.Index] = $s }
        }
        foreach ($s in Get-CimInstance -Namespace root\wmi -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction SilentlyContinue) {
            $d = $drives | Where-Object { $s.InstanceName.StartsWith($_.PNPDeviceID, 'OrdinalIgnoreCase') } | Select-Object -First 1
            if ($d) { $pred[[int]$d.Index] = [bool]$s.PredictFailure }
        }
        $names = @{ 9 = 'наработка, ч'; 5 = 'переназначено секторов'; 187 = 'неисправимые ошибки'; 194 = 'температура'; 197 = 'секторы на замене'; 198 = 'секторы не читаются'; 179 = 'запас секторов' }
        $rows = New-Object Collections.Generic.List[object]
        foreach ($p in $disks) {
            $idx = if ("$($p.DiskNumber)" -match '^\d+$') { [int]$p.DiskNumber } else { $null }   # на виртуальных машинах DiskNumber бывает пуст
            if ($null -eq $idx) {   # нумерацию берём из Win32_DiskDrive по PNP-ному или серийному номеру
                $d = $drives | Where-Object { $_.PNPDeviceID -and $_.PNPDeviceID -eq "$($p.DeviceId)" } | Select-Object -First 1
                if (-not $d) { $d = $drives | Where-Object { $_.SerialNumber -and $_.SerialNumber -eq "$($p.SerialNumber)" } | Select-Object -First 1 }
                if ($d) { $idx = [int]$d.Index }
            }
            $name = "диск $(if ($idx -ge 0) { $idx } else { "$($p.DeviceId)" })"; $model = "$($p.FriendlyName)"; $kind = "$($p.MediaType)"; $size = Format-Size $p.Size
            $notes = @(); $level = 'ok'
            $s = if ($null -ne $idx) { $smart[$idx] } else { $null }; $at = @{}
            if ($s) {
                $at = Read-Smart $s.VendorSpecific
                $parts = @(foreach ($k in 9, 5, 187, 194, 197, 198, 179) { if ($at[$k]) { "$($names[$k]): $($at[$k])" } })
                Say "$name ($model, $kind, $size): $(if ($parts.Count) { $parts -join ', ' } else { 'SMART не пришёл' })"
                if ($pred[$idx]) { $level = 'crit'; $notes += 'диск предсказывает отказ' }
                foreach ($k in 187, 198) { if ($at[$k]) { $level = 'crit'; $notes += "$($names[$k]): $($at[$k])" } }
                if ($at[197]) { $level = $(if ($level -eq 'ok') { 'warn' } else { $level }); $notes += "секторов на замене: $($at[197])" }
                if ($at[5]) { $level = $(if ($level -in 'ok', 'warn') { 'warn' } else { $level }); $notes += "переназначено секторов: $($at[5])" }
                if ($at[194] -and $at[194] -ge 60) { $level = $(if ($level -in 'ok', 'warn') { 'warn' } else { $level }); $notes += "температура $($at[194])" }
                if ($at[9] -gt 43800) { $level = $(if ($level -in 'ok', 'warn') { 'warn' } else { $level }); $notes += "наработка $($at[9]) ч" }
            } else { Say "$name ($model, $kind, $size): SMART не пришёл" }
            $c = $p | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
            if ($c -and $null -ne $c.Wear) {
                if ($c.Wear -ge 95) { $level = 'crit'; $notes += "ресурс SSD на $($c.Wear)%" }
                elseif ($c.Wear -ge 80) { $level = $(if ($level -in 'ok', 'warn') { 'warn' } else { $level }); $notes += "ресурс SSD на $($c.Wear)%" }
                if ($c.ReadErrorsUncorrected) { $level = 'crit'; $notes += "неисправимые ошибки чтения: $($c.ReadErrorsUncorrected)" }
            }
            Step "Проверяю скорость чтения $name"
            $speed = $null; $sw = [Diagnostics.Stopwatch]::StartNew()
            try {
                $h = [IO.File]::OpenRead("\\\\.\\PhysicalDrive$idx"); $buf = New-Object byte[] 256MB; $read = 0
                try { while ($read -lt $buf.Length) { $n = $h.Read($buf, $read, $buf.Length - $read); if ($n -le 0) { break }; $read += $n } } finally { $h.Close() }
                $sw.Stop(); $speed = [math]::Round($read / 1MB / [math]::Max(0.001, $sw.Elapsed.TotalSeconds))
                Say "${name}: читается $speed МБ/с"
            } catch { Say "${name}: скорость не получить: $(Get-Reason $_)" }
            if ($scan) {
                if ($kind -ne 'HDD') { Say "${name}: поверхностная проверка для SSD не нужна." }
                else {
                    Step "Проверяю поверхность $name, это долго"; $errs = 0; $got = 0L; $last = 0L
                    try {
                        $h = [IO.File]::OpenRead("\\\\.\\PhysicalDrive$idx"); $buf = New-Object byte[] 64MB
                        try {
                            while ($true) {
                                try { $n = $h.Read($buf, 0, $buf.Length) } catch { $errs++; try { $h.Position = $h.Position + 1 } catch { break }; continue }
                                if ($n -le 0) { break }; $got += $n
                                if ($got -ge $last + 1GB) { $last = $got; Send @{ Part = [math]::Min(0.99, $got / [math]::Max(1, $p.Size)) } }
                            }
                        } finally { $h.Close() }
                        Say "${name}: проверено $([math]::Round($got / 1GB, 1)) ГБ, ошибок чтения: $errs"
                    } catch { Say "${name}: поверхностная проверка не получить: $(Get-Reason $_)" }
                }
            }
            $rows.Add([pscustomobject]@{ Disk = $(if ($idx -ge 0) { $idx } else { "$($p.DeviceId)" }); Name = $model; Kind = $kind; Size = $size; Level = $level; Notes = @($notes); Speed = $speed })
        }
        foreach ($r in $rows) {
            $word = switch ($r.Level) { 'crit' { 'Сбой' } 'warn' { 'Следить' } default { 'Хорошо' } }
            Say "$($r.Disk): $($r.Name), $($r.Kind) — $word$(if ($r.Notes.Count) { ": $($r.Notes -join '; ')" })"
        }
        Send @{ Data = @{ Disks = @($rows.ToArray()) } }
    }
    'info-apps' = {
        Step 'Читаю список программ'; $u = 'Microsoft\Windows\CurrentVersion\Uninstall\*'
        $list = @(Get-ItemProperty "HKLM:\SOFTWARE\$u", "HKLM:\SOFTWARE\WOW6432Node\$u", "$((Get-Person).Hive)\SOFTWARE\$u" -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -and -not $_.SystemComponent -and -not $_.ParentKeyName } | Sort-Object DisplayName, DisplayVersion -Unique)
        foreach ($x in $list) { Say "$($x.DisplayName)$(if ($x.DisplayVersion) { ", $($x.DisplayVersion)" })$(if ("$($x.InstallDate)" -match '^(\d{4})(\d\d)(\d\d)$') { ", поставлена $($Matches[3]).$($Matches[2]).$($Matches[1])" })" }
        Say "Всего: $($list.Count)"
    }
    'info-autorun' = {
        Step 'Ищу, что запускается само'; $who = Get-Person; $rows = New-Object Collections.Generic.List[object]
        $add = { param($Where, $Name, $Line)
            $l = [Environment]::ExpandEnvironmentVariables("$Line"); $f = if ($l -match '^\s*"([^"]+)"') { $Matches[1] } elseif ($l -match '^\s*(.+?\.(exe|dll|cmd|bat|vbs|js|ps1|scr|com))\b') { $Matches[1] } else { ($l -split '\s')[0] }
            if ($f -and -not (Split-Path $f)) { $f = "$((Get-Command $f -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source)" }
            $mark = if (-not $f -or -not (Test-Path -LiteralPath $f)) { 'файла нет' } else { $s = Get-AuthenticodeSignature -LiteralPath $f; if ("$($s.Status)" -eq 'Valid') { "$($s.SignerCertificate.GetNameInfo('SimpleName', $false))" } else { 'без подписи' } }
            $odd = $mark -eq 'без подписи' -and $f -match '\\(AppData|Temp|ProgramData|Users\\Public)\\|^[A-Z]:\\[^\\]+$'
            $rows.Add([pscustomobject]@{ Odd = $odd; Text = "${Where}: $Name — $l ($mark)" }) }
        foreach ($k in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce', "$($who.Hive)\SOFTWARE\Microsoft\Windows\CurrentVersion\Run", "$($who.Hive)\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce") { $i = Get-Item $k -ErrorAction SilentlyContinue; if ($i) { foreach ($n in $i.GetValueNames()) { & $add 'Автозапуск' $n $i.GetValue($n) } } }
        $shell = New-Object -ComObject WScript.Shell
        foreach ($f in Get-ChildItem "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\Startup", "$env:SystemDrive\Users\*\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup" -File -Force -ErrorAction SilentlyContinue | Where-Object Name -ne 'desktop.ini') { & $add 'Папка «Автозагрузка»' $f.BaseName $(if ($f.Extension -eq '.lnk') { $x = $shell.CreateShortcut($f.FullName); "`"$($x.TargetPath)`" $($x.Arguments)" } else { "`"$($f.FullName)`"" }) }
        Step 'Проверяю задания Планировщика'
        foreach ($t in Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' -and "$($_.State)" -ne 'Disabled' }) { foreach ($x in $t.Actions | Where-Object Execute) { & $add 'Задание' "$($t.TaskPath)$($t.TaskName)" ('"' + $x.Execute.Trim('"') + '" ' + $x.Arguments) } }
        Step 'Проверяю службы'
        foreach ($s in Get-CimInstance Win32_Service -Filter "StartMode='Auto'" | Where-Object { $_.PathName -and $_.PathName -notmatch '^"?C:\\Windows\\' }) { & $add 'Служба' $s.DisplayName $s.PathName }
        $odd = @($rows | Where-Object Odd); if ($odd) { Say 'Подозрительно: файл без подписи лежит там, куда может писать обычная программа.'; foreach ($r in $odd) { Say "    $($r.Text)" }; Say '' }
        foreach ($r in $rows | Where-Object { -not $_.Odd }) { Say $r.Text }
        if (-not $rows.Count) { Say 'Кроме самой Windows, ничего.' }
    }
    'info-users' = {
        Step 'Читаю учётные записи'; $g = (Get-CimInstance Win32_Group -Filter "SID='S-1-5-32-544' AND LocalAccount=TRUE").Name
        if (-not $g) { $g = (New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544').Translate([Security.Principal.NTAccount]).Value -replace '^.*\\' }
        Say 'Администраторы этого компьютера:'
        foreach ($m in ([ADSI]"WinNT://$env:COMPUTERNAME/$g,group").Invoke('Members')) { $p = "$($m.GetType().InvokeMember('ADsPath', 'GetProperty', $null, $m, $null))"; Say "    $($p -replace '^WinNT://' -replace '/', '\' -replace "^.*\\$env:COMPUTERNAME\\")$(if ($p -match 'S-1-5-21-') { ' (учётная запись удалена, запись можно убрать)' })" }
        if ((Get-CimInstance Win32_OperatingSystem).ProductType -ne 2) {
            Say 'Включённые локальные учётные записи:'
            foreach ($u in @(try { Get-LocalUser -ErrorAction Stop } catch { Get-WmiObject Win32_LocalUser }) | Where-Object Enabled) { Say "    $($u.Name): $(if ($u.LastLogon) { "последний вход $('{0:dd.MM.yyyy}' -f $u.LastLogon)" } else { 'ни разу не входил' })$(if ($u.PasswordLastSet) { ", пароль от $('{0:dd.MM.yyyy}' -f $u.PasswordLastSet)" })$(if (-not $u.PasswordRequired) { ', ВХОД БЕЗ ПАРОЛЯ РАЗРЕШЁН' })" }
        }
        if (Get-Command quser.exe -ErrorAction SilentlyContinue) { Say 'Сейчас вошли:'; $null = Invoke-Program quser.exe '' }
    }
    'info-shares' = {
        Step 'Читаю общие папки'
        foreach ($s in Get-SmbShare | Where-Object { -not $_.Special -or $_.Name -in 'NETLOGON', 'SYSVOL' }) {
            $all = @(Get-SmbShareAccess $s.Name | Where-Object { "$($_.AccessControlType)" -eq 'Allow' }); $wide = $all | Where-Object { "$($_.AccessRight)" -eq 'Full' -and $(try { (New-Object Security.Principal.NTAccount $_.AccountName).Translate([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-1-0' } catch { $false }) }
            Say "\\$env:COMPUTERNAME\$($s.Name) — $($s.Path): $(($all | ForEach-Object { "$($_.AccountName) $(@{ Full = 'полный'; Change = 'изменение'; Read = 'чтение' }["$($_.AccessRight)"])" }) -join ', ')$(if ($wide) { '. Полный доступ для всех: проверьте права на самой папке' })"
        }
        $on = @(Get-SmbSession -ErrorAction SilentlyContinue); Say "Подключено: $($on.Count)"
        foreach ($s in $on | Sort-Object NumOpens -Descending | Select-Object -First 30) { Say "    $($s.ClientUserName) с $($s.ClientComputerName), открыто файлов: $($s.NumOpens)" }
        $old = Get-SmbServerConfiguration; if ($old.EnableSMB1Protocol) { Say 'Включён SMB 1: через него расходятся шифровальщики. Отключить: Set-SmbServerConfiguration -EnableSMB1Protocol $false' }
    }
    'info-keys' = {
        Step 'Ищу ключи'; $k = "$((Get-CimInstance SoftwareLicensingService).OA3xOriginalProductKey)"
        Say $(if ($k) { "Ключ Windows из BIOS: $k" } else { 'Ключа Windows в BIOS нет: она активирована по-другому.' })
        foreach ($l in Get-CimInstance SoftwareLicensingProduct -Filter 'PartialProductKey IS NOT NULL') { Say "$($l.Name): ключ заканчивается на $($l.PartialProductKey), $(if ($l.LicenseStatus -eq 1) { 'активирован' } else { 'НЕ активирован' })" }
        $v = @(try { Get-BitLockerVolume -ErrorAction Stop } catch { })
        foreach ($x in $v | Where-Object { "$($_.VolumeStatus)" -ne 'FullyDecrypted' }) { $p = @($x.KeyProtector | Where-Object RecoveryPassword); Say "Диск $($x.MountPoint) зашифрован BitLocker. $(if ($p) { ($p | ForEach-Object { "Ключ восстановления $($_.RecoveryPassword), номер $($_.KeyProtectorId)" }) -join '; ' } else { 'Ключа восстановления нет: добавьте его, manage-bde -protectors -add ' + $x.MountPoint + ' -rp' })" }
        if (-not ($v | Where-Object { "$($_.VolumeStatus)" -ne 'FullyDecrypted' })) { Say 'Диски BitLocker не зашифрованы.' }
        Say 'Не оставляйте эти ключи в заявке: по ним читают диск.'
    }
}

# ═══ ЗАПУСК ═══

if (-not $Do) { return }   # тест подключает файл ради функций
$a = if ($With) { ConvertFrom-Json $With } else { [pscustomobject]@{} }
try { if (-not $Tools[$Do]) { throw "Инструмента $Do нет" }; & $Tools[$Do] } catch { Send @{ Error = Get-Reason $_ }; exit 1 }
