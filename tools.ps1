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
#requires -Version 5.1
param([string]$Do, [string]$With)
if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') { '{"Error":"CLM"}'; exit 3 }   # политика компании, объяснение пишет страница

# Помощники и таблицы общие с diag.ps1. Он подключается как текст: политика может запрещать файлы скриптов.
$here = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path $env:DIAG_FILE }
$env:DIAG_TEST = 1; . ([scriptblock]::Create([IO.File]::ReadAllText("$here\diag.ps1"))); Remove-Item Env:DIAG_TEST
$ErrorActionPreference = 'Stop'

function Step([string]$Name, [double]$Part) { Send $(if ($PSBoundParameters.ContainsKey('Part')) { @{ Step = $Name; Part = $Part } } else { @{ Step = $Name } }) }
function Say([string]$Text) { Send @{ Text = $Text } }
function Get-Reason($e) { $x = $e.Exception; while ($x -is [Management.Automation.MethodInvocationException] -and $x.InnerException) { $x = $x.InnerException }; "$($x.Message)".Trim() -replace '\s+', ' ' }   # без «Исключение при вызове…»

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

# ═══ ИНСТРУМЕНТЫ ═══ Имя, код. На странице они перечислены в app.html, в TOOLS: допишите и туда.

$Tools = @{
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
        $more = @((Get-Service Spooler).DependentServices | Where-Object Status -eq 'Running'); Stop-Service Spooler -Force; Start-Sleep 1
        $files = @(Get-ChildItem -LiteralPath (Get-SpoolFolder) -File -Force); $files | Remove-Item -Force -ErrorAction SilentlyContinue
        Start-Service Spooler; $more | Start-Service -ErrorAction SilentlyContinue
        $rest = @($files | Where-Object { Test-Path -LiteralPath $_.FullName }).Count
        Say $(if ($rest) { "Удалено файлов: $($files.Count - $rest), осталось ${rest}: их держит другая программа." } else { "Очередь пуста. Удалено заданий: $(@($files | Where-Object Extension -eq '.SPL').Count)." }); Send @{ Data = Get-Print }
    }
    'spool-rights' = {   # Everyone: дать группе «Все» полные права или забрать их
        $dir = Get-SpoolFolder
        $code = if ($a.Everyone) { Invoke-Program icacls.exe "`"$dir`" /grant *S-1-1-0:(OI)(CI)F /T /C /Q" -Quiet } else { Invoke-Program icacls.exe "`"$dir`" /remove:g *S-1-1-0 /T /C /Q" -Quiet }
        if ((Test-Everyone $dir) -ne [bool]$a.Everyone) { throw "Права на папку $dir не изменились, код icacls: $code" }
        Say $(if ($a.Everyone) { "Полные права на папку $dir есть у всех." } else { "Права на папку $dir снова обычные: полные только у системы и администраторов." }); Send @{ Data = Get-Print }
    }
}

# ═══ СЕТЬ, РЕМОНТ, СВЕДЕНИЯ ═══ Пишут на экран строками.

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
                $c = New-Object Net.Sockets.TcpClient $h, $p; $s = New-Object Net.Security.SslStream $c.GetStream(), $false, ({ $true } -as [Net.Security.RemoteCertificateValidationCallback]); $s.ReadTimeout = $s.WriteTimeout = 5000; $s.AuthenticateAsClient($h)
                $x = New-Object Security.Cryptography.X509Certificates.X509Certificate2 $s.RemoteCertificate; $c.Close(); $left = [math]::Floor(($x.NotAfter - (Get-Date)).TotalDays)
                Say "Сертификат на порту ${p}: $($x.GetNameInfo('SimpleName', $false)), выдал $($x.GetNameInfo('SimpleName', $true)), $(if ($left -lt 0) { "истёк $('{0:dd.MM.yyyy}' -f $x.NotAfter)" } else { "действует ещё $left дн., до $('{0:dd.MM.yyyy}' -f $x.NotAfter)" })"
            } catch { if ($p -eq 443) { Say "Сертификат на порту ${p} не прочитан: $(Get-Reason $_)" } }
        }
        if (-not $ms -and -not $open) { Step 'Ищу, где обрывается путь'; $null = Invoke-Program tracert.exe "-d -w 700 -h 12 $($ip[0])" }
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
using System; using System.Collections.Generic; using System.IO;
public class Tree {
    public string Path; public long Size; public List<Tree> Inside = new List<Tree>();
    public static List<FileInfo> Big = new List<FileInfo>();
    public static Tree Walk(DirectoryInfo dir, int depth) {
        var t = new Tree { Path = dir.FullName };
        try {
            foreach (var e in dir.EnumerateFileSystemInfos()) {
                var f = e as FileInfo;
                if (f != null) { try { t.Size += f.Length; if (f.Length > 500L << 20) Big.Add(f); } catch (IOException) { } continue; }
                if ((e.Attributes & FileAttributes.ReparsePoint) != 0) continue;   // ссылка на другую папку: её размер посчитан там
                var x = Walk((DirectoryInfo)e, depth + 1); t.Size += x.Size; if (depth < 4) t.Inside.Add(x);
            }
        } catch (UnauthorizedAccessException) { } catch (IOException) { } catch (System.Security.SecurityException) { }
        t.Inside.Sort((a, b) => b.Size.CompareTo(a.Size)); return t;
    }
}
'@
        function Show($Node, [int]$Depth, [long]$Least) { foreach ($x in $Node.Inside | Where-Object Size -ge $Least | Select-Object -First 8) { Say "$('    ' * $Depth)$(Format-Size $x.Size)  $($x.Path)"; Show $x ($Depth + 1) ([math]::Max($Least, $x.Size / 5)) } }
        foreach ($d in [IO.DriveInfo]::GetDrives() | Where-Object { "$($_.DriveType)" -eq 'Fixed' -and $_.IsReady }) {
            Step "Считаю папки на диске $($d.Name)"; [Tree]::Big.Clear()
            $t = [Tree]::Walk($d.RootDirectory, 0); Say "Диск $($d.Name) занято $(Format-Size ($d.TotalSize - $d.TotalFreeSpace)) из $(Format-Size $d.TotalSize), свободно $(Format-Size $d.TotalFreeSpace)"
            Show $t 1 ([math]::Max(100MB, $t.Size / 50))
            $big = @([Tree]::Big | Sort-Object Length -Descending | Select-Object -First 8); if ($big) { Say 'Самые большие файлы:'; foreach ($f in $big) { Say "    $(Format-Size $f.Length)  $($f.FullName)" } }
        }
    }
    'disk-clean' = {
        $free = { (New-Object IO.DriveInfo $env:SystemDrive).AvailableFreeSpace }; $before = & $free; $old = (Get-Date).AddDays(-3)
        $drop = { param($Name, $Files) Step $Name; $sum = 0; foreach ($f in $Files) { $n = $f.Length; try { $f.Delete(); $sum += $n } catch { } }; if ($sum -gt 1MB) { Say "${Name}: $(Format-Size $sum)" } }
        & $drop 'Временные файлы старше 3 дней' @(Get-ChildItem "$env:windir\Temp", "$env:SystemDrive\Users\*\AppData\Local\Temp" -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $old -and $_.CreationTime -lt $old })
        & $drop 'Отчёты об ошибках программ' @(Get-ChildItem "$env:ProgramData\Microsoft\Windows\WER\ReportQueue", "$env:ProgramData\Microsoft\Windows\WER\ReportArchive", "$env:SystemDrive\Users\*\AppData\Local\Microsoft\Windows\WER", "$env:SystemDrive\Users\*\AppData\Local\CrashDumps" -Recurse -File -Force -ErrorAction SilentlyContinue)
        & $drop 'Старые журналы установки' @(Get-ChildItem "$env:windir\Logs\CBS" -File -Force -ErrorAction SilentlyContinue | Where-Object LastWriteTime -lt $old)
        if (-not (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')) {   # иначе файлы ещё нужны установке
            Stop-Service wuauserv, bits -Force -ErrorAction SilentlyContinue
            & $drop 'Скачанные установщики обновлений' @(Get-ChildItem "$env:windir\SoftwareDistribution\Download" -Recurse -File -Force -ErrorAction SilentlyContinue)
        }
        try { Delete-DeliveryOptimizationCache -Force -ErrorAction Stop } catch { }
        Step 'Убираю замещённые компоненты Windows, это несколько минут'; $null = Invoke-Program dism.exe '/online /cleanup-image /startcomponentcleanup' -Quiet
        $after = & $free; Say "Освободилось $(Format-Size ([math]::Max(0, $after - $before))), теперь свободно $(Format-Size $after)."
        $bin = Get-PathSize "$env:SystemDrive\`$Recycle.Bin"; if ($bin -gt 100MB) { Say "В корзинах пользователей ещё $(Format-Size $bin): их программа не трогает." }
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
            foreach ($u in Get-LocalUser | Where-Object Enabled) { Say "    $($u.Name): $(if ($u.LastLogon) { "последний вход $('{0:dd.MM.yyyy}' -f $u.LastLogon)" } else { 'ни разу не входил' })$(if ($u.PasswordLastSet) { ", пароль от $('{0:dd.MM.yyyy}' -f $u.PasswordLastSet)" })$(if (-not $u.PasswordRequired) { ', ВХОД БЕЗ ПАРОЛЯ РАЗРЕШЁН' })" }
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
