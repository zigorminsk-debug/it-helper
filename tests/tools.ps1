# Проверяет tools.ps1 на настоящей Windows: ставит принтеры и драйвер, запускает каждый инструмент и смотрит, что изменилось на самом деле.
# Меняет настройки Windows, поэтому работает только на тестовой машине с CI=true.
if (-not $env:CI) { throw 'Тест меняет настройки Windows. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'; $failed = 0
trap { "::error::Тест прервался на строке $($_.InvocationInfo.ScriptLineNumber): $_" -replace '\r?\n', ' '; break }
$root = Split-Path $PSScriptRoot; $toolsFile = "$root\tools.ps1"; $arm = $env:PROCESSOR_ARCHITECTURE -eq 'ARM64'
function Want([string]$Name, $Ok, [string]$Detail) { if ($Ok) { "  ок    $Name" } else { $script:failed++; "СБОЙ    $Name$(if ($Detail) { ": $Detail" })"; if ($env:GITHUB_ACTIONS) { "::error::${Name}: $($Detail -replace '\s+', ' ')" } } }
function Use([string]$Name, $Arguments) {   # как программа: отдельный процесс, ответ строками JSON. В $said — весь текст, в $data — результат, в $bad — ошибка
    $script:said = ''; $script:data = $null; $script:bad = ''; $clock = [Diagnostics.Stopwatch]::StartNew()
    $env:DIAG_DO = $Name; $env:DIAG_FILE = $toolsFile; $env:DIAG_WITH = ConvertTo-Json -InputObject $(if ($Arguments) { $Arguments } else { @{} }) -Compress
    [Console]::OutputEncoding = [Text.Encoding]::UTF8; $ErrorActionPreference = 'Continue'   # иначе строка в потоке ошибок остановит тест
    $lines = @(powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command '$a = @{ Do = $env:DIAG_DO; With = $env:DIAG_WITH }; & $env:DIAG_FILE @a' 2>&1 | ForEach-Object { "$_" })
    foreach ($l in $lines) {
        if ($l -notmatch '^\{') { $script:bad += "$l "; continue }
        $m = ConvertFrom-Json $l; if ($null -ne $m.Text) { $script:said += "$($m.Text)`n" }; if ($m.Data) { $script:data = $m.Data }; if ($m.Error) { $script:bad += $m.Error }
    }
    "── $Name, $([math]::Round($clock.Elapsed.TotalSeconds)) с$(if ($bad) { ", ОШИБКА: $bad" })"; ($said.Trim() -split "`n" | Select-Object -First 40 | ForEach-Object { "        $_" })
}

'── Имена'
$page = Get-Content "$root\app\app.html" -Raw -Encoding UTF8; . $toolsFile
$need = @([regex]::Matches($page, "id: '([\w-]+)', title:|printing\('([\w-]+)'") | ForEach-Object { "$($_.Groups[1])$($_.Groups[2])" }) + 'print' | Select-Object -Unique
$odd = @($need | Where-Object { -not $Tools[$_] }) + @($Tools.Keys | Where-Object { $_ -notin $need }); Want 'инструменты на странице и в скрипте одни и те же' ($need.Count -gt 15 -and -not $odd) ($odd -join ', ')

'── Подготовка'
$w = "$env:TEMP\drv"; $null = New-Item $w -ItemType Directory -Force; $cpu = if ($arm) { 'arm64' } else { 'amd64' }
@"
[Version]
Signature="`$Windows NT`$"
Provider="CSL Test"
ClassGUID={4D36E979-E325-11CE-BFC1-08002BE10318}
Class=Printer
CatalogFile=csltest.cat
DriverVer=01/02/2020,1.0.0.1
[Manufacturer]
"CSL Test"=CSL,NT$cpu
[CSL.NT$cpu]
"CSL Test Printer" = CSLT.GPD.Install,LPTENUM\CSLTestPrinter,CSLTestPrinter
[CSLT.GPD.Install]
CopyFiles=@csltest.gpd
DriverFile=UNIDRV.DLL
ConfigFile=UNIDRVUI.DLL
HelpFile=UNIDRV.HLP
DataFile=csltest.gpd
Include=NTPRINT.INF
Needs=UNIDRV.OEM,TTY.OEM
[DestinationDirs]
DefaultDestDir=66000
[SourceDisksNames.$cpu]
1="CSL Test",,
[SourceDisksFiles]
csltest.gpd=1
"@ | Set-Content "$w\csltest.inf" -Encoding ASCII
'*GPDSpecVersion: "1.0"', '*GPDFileVersion: "1.0"', '*GPDFileName: "csltest.gpd"', '*Include: "tty.gpd"', '*ModelName: "CSL Test Printer"' | Set-Content "$w\csltest.gpd" -Encoding ASCII
$c = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=CSL Test Driver' -CertStoreLocation Cert:\LocalMachine\My
foreach ($s in 'Root', 'TrustedPublisher') { $st = New-Object Security.Cryptography.X509Certificates.X509Store $s, 'LocalMachine'; $st.Open('ReadWrite'); $st.Add($c); $st.Close() }
function Add-TestDriver { $null = New-FileCatalog -Path "$w\csltest.inf", "$w\csltest.gpd" -CatalogFilePath "$w\csltest.cat" -CatalogVersion 1 3>$null; $null = Set-AuthenticodeSignature "$w\csltest.cat" $c -HashAlgorithm SHA256; $null = pnputil /add-driver "$w\csltest.inf"; Add-PrinterDriver -Name 'CSL Test Printer' }
Add-TestDriver
# Сетевой принтер на 127.0.0.2: порт 9100 открыт, на вопросы SNMP отвечает, что тонера 12%.
$str = { param($t) ConvertTo-Ber 4 ([Text.Encoding]::UTF8.GetBytes($t)) }; $pair = { param($v) ConvertTo-Ber 0x30 ([byte[]](@(ConvertTo-Ber 6 ([byte[]](43, 6, 1))) + $v)) }
$vals = @(& $pair (ConvertTo-Ber 0x41 ([byte[]](1, 176, 64)))) + @(& $pair (& $str 'Black Toner')) + @(& $pair ([byte[]](2, 2, 11, 184))) + @(& $pair ([byte[]](2, 2, 1, 104)))
$ans = ConvertTo-Ber 0x30 ([byte[]](@(2, 1, 1) + @(& $str 'public') + @(ConvertTo-Ber 0xA2 ([byte[]](@(2, 1, 1, 2, 1, 0, 2, 1, 0) + @(ConvertTo-Ber 0x30 $vals))))))
Set-Content "$env:TEMP\printer.ps1" "`$l = New-Object Net.Sockets.TcpListener ([Net.IPAddress]'127.0.0.2'), 9100; `$l.Start(); `$u = New-Object Net.Sockets.UdpClient (New-Object Net.IPEndPoint ([Net.IPAddress]'127.0.0.2'), 161); `$b = [Convert]::FromBase64String('$([Convert]::ToBase64String([byte[]]$ans))'); while (1) { `$from = New-Object Net.IPEndPoint ([Net.IPAddress]::Any), 0; try { `$null = `$u.Receive([ref]`$from); `$null = `$u.Send(`$b, `$b.Length, `$from) } catch { } }"
$fake = Start-Process powershell -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$env:TEMP\printer.ps1" -WindowStyle Hidden -PassThru
Add-PrinterPort -Name net-live -PrinterHostAddress 127.0.0.2; Add-PrinterPort -Name net-dead -PrinterHostAddress 192.0.2.50; $driver = ''
foreach ($d in @('CSL Test Printer') + (Get-PrinterDriver).Name) { try { Add-Printer -Name 'Живой' -DriverName $d -PortName net-live; $driver = $d; break } catch { } }   # на ARM принтер с этим драйвером не создаётся, берём любой
Add-Printer -Name 'Молчит [2]' -DriverName $driver -PortName net-dead; Add-PrinterPort -Name 'nul:'; Add-Printer -Name 'Файл' -DriverName 'Microsoft Print To PDF' -PortName 'nul:'
$null = New-Item 'HKCU:\Printers\Connections\,,nohost,Склад' -Force; $dir = "$env:SystemRoot\System32\spool\PRINTERS"; Start-Sleep 3

'── Печать'
Use print; $p = @{}; foreach ($x in $data.Printers) { $p[$x.Name] = $x; "        $($x.Name) | $($x.Kind) | $($x.At) | $($x.State) | $($x.Pages) | $(($x.Supplies | ForEach-Object { "$($_.Name) $($_.Left)%" }) -join ', ')" }
Want 'служба и папка' ($data.State -eq 'Running' -and $data.Folder -eq $dir -and $data.Everyone -eq $false) "$($data | ConvertTo-Json -Depth 1 -Compress)"
Want 'принтер на связи, тонер и счётчик' ($p['Живой'].Level -eq 'ok' -and $p['Живой'].State -eq 'на связи' -and $p['Живой'].Pages -eq 110656 -and $p['Живой'].Supplies[0].Name -eq 'Black Toner' -and $p['Живой'].Supplies[0].Left -eq 12) "$($p['Живой'] | ConvertTo-Json -Depth 4 -Compress)"
Want 'молчащий принтер' ($p['Молчит [2]'].Level -eq 'crit' -and $p['Молчит [2]'].State -eq 'не отвечает') "$($p['Молчит [2]'] | ConvertTo-Json -Compress)"
Want 'печать в файл' ($p['Файл'].Kind -eq 'virtual') "$($p['Файл'] | ConvertTo-Json -Compress)"
Want 'принтер исчезнувшего сервера' ($p['\\nohost\Склад'].Kind -eq 'share' -and $p['\\nohost\Склад'].Level -eq 'crit') "$($p['\\nohost\Склад'] | ConvertTo-Json -Compress)"
$mine = $data.Drivers | Where-Object Name -eq 'CSL Test Printer'; $ms = $data.Drivers | Where-Object Name -eq 'Microsoft Print To PDF'
Want 'чужой драйвер отличается от драйверов Windows' ($mine.Maker -eq 'CSL Test' -and -not $mine.Own -and $ms.Own -and @($mine.Used).Count -eq $(if ($driver -eq 'CSL Test Printer') { 2 } else { 0 })) "$($data.Drivers | ConvertTo-Json -Compress)"
Want 'лишних драйверов на чистой Windows нет' (-not ($data.Drivers | Where-Object { -not $_.Own -and $_.Name -ne 'CSL Test Printer' })) "$(($data.Drivers | Where-Object { -not $_.Own }).Name -join ', ')"

Use 'print-test' @{ Printers = @('Живой') }; Want 'пробная страница' ($said -match 'отправлена на «Живой»') "$said $bad"
$w32 = Get-CimInstance Win32_Printer | Where-Object Name -eq 'Молчит [2]'; Set-CimInstance $w32 -Property @{ WorkOffline = $true }; $null = Invoke-CimMethod $w32 -MethodName Pause
Use print; $x = $data.Printers | Where-Object Name -eq 'Молчит [2]'; Want 'приостановленный принтер виден' ($x.Level -eq 'crit') "$($x | ConvertTo-Json -Compress)"
Use 'print-online' @{ Printers = @('Молчит [2]') }; $w32 = Get-CimInstance Win32_Printer | Where-Object Name -eq 'Молчит [2]'; Want 'принтер возвращён в работу' (-not $w32.WorkOffline -and "$((Get-Printer | Where-Object Name -eq 'Молчит [2]').PrinterStatus)" -notmatch 'Paused') "$($w32.WorkOffline) $((Get-Printer | Where-Object Name -eq 'Молчит [2]').PrinterStatus) $said $bad"

$was = (Get-Acl $dir).Sddl
Use 'spool-rights' @{ Everyone = $true }; $acl = (Get-Acl $dir).Sddl; Want 'полные права всем' ($data.Everyone -and $acl -match '\(A;OICI;FA;;;WD\)') "$acl $bad"
Set-Content "$dir\00077.SPL" 'x'; Set-Content "$dir\00077.SHD" 'x'; $inner = (Get-Acl "$dir\00077.SPL").Sddl; Want 'права действуют и на новые задания' ($inner -match 'FA;;;WD\)') $inner
Use 'spool-rights' @{ Everyone = $false }; $acl = (Get-Acl $dir).Sddl; Want 'обычные права вернулись' ($data.Everyone -eq $false -and $acl -eq $was) "было $was, стало $acl $bad"
Use 'spool-clean'; Want 'очередь очищена' (-not (Get-ChildItem $dir -Force) -and (Get-Service Spooler).Status -eq 'Running' -and $said -match 'Очередь пуста') "$said $bad $((Get-ChildItem $dir -Force).Name)"
Stop-Service Spooler -Force; Set-Service Spooler -StartupType Disabled
Use print; Want 'отключённая служба печати' ($data.Start -eq 'Disabled' -and $data.State -eq 'Stopped' -and -not $bad) "$($data | ConvertTo-Json -Depth 1 -Compress) $bad"
Use 'spool-restart'; Want 'служба печати включена' ((Get-Service Spooler).Status -eq 'Running' -and "$((Get-Service Spooler).StartType)" -eq 'Automatic' -and $data.State -eq 'Running') "$said $bad"

Use 'print-remove' @{ Printers = @('Живой', 'Молчит [2]', '\\nohost\Склад', 'Нет такого') }
Want 'принтеры удалены' (-not (Get-Printer | Where-Object Name -in 'Живой', 'Молчит [2]') -and -not (Get-PrinterPort | Where-Object Name -like 'net-*') -and -not (Test-Path -LiteralPath 'HKCU:\Printers\Connections\,,nohost,Склад') -and $said -match 'Не удалён принтер «Нет такого»') "$said $bad; порты: $((Get-PrinterPort).Name -join ', ')"
$mine = $data.Drivers | Where-Object Name -eq 'CSL Test Printer'; Want 'без принтеров драйвер стал лишним' ($mine -and -not @($mine.Used | Where-Object { $_ }).Count) "$($mine | ConvertTo-Json -Compress)"
Use 'print-remove' @{ Drivers = @('CSL Test Printer') }; $left = @(Get-WindowsDriver -Online | Where-Object ProviderName -eq 'CSL Test')
Want 'лишний драйвер удалён вместе с файлами' (-not (Get-PrinterDriver | Where-Object Name -eq 'CSL Test Printer') -and -not $left) "$said $bad; пакеты: $($left.Driver)"
Add-TestDriver; foreach ($i in 1..5) { try { Remove-PrinterDriver 'CSL Test Printer'; break } catch { Restart-Service Spooler -Force; Start-Sleep 3 } }
Use print; $box = @($data.Packages | Where-Object Maker -eq 'CSL Test'); Want 'файлы удалённого драйвера найдены' ($box.Count -eq 1 -and $box[0].File -eq 'csltest.inf') "$($data.Packages | ConvertTo-Json -Compress)"
Use 'print-remove' @{ Packages = @($box[0].Inf, 'oem1.inf /force') }; Want 'файлы удалённого драйвера удалены' (-not (Get-WindowsDriver -Online | Where-Object ProviderName -eq 'CSL Test') -and -not @($data.Packages | Where-Object Maker -eq 'CSL Test')) "$said $bad"
Stop-Process -Id $fake.Id -Force

'── Сеть'
Use 'net-host' @{ Name = 'https://github.com/zigorminsk-debug' }; Want 'сайт' ($said -match 'DNS: \d' -and $said -match 'Открыты порты: .*443 \(сайт HTTPS\)' -and $said -match 'Сертификат на порту 443: .*действует ещё \d+ дн') "$said $bad"
Use 'net-host' @{ Name = 'localhost:5985' }; Want 'порт' ($said -match 'Открыты порты: 5985 \(ваш порт\)|Порт 5985 закрыт') "$said $bad"
Use 'net-host' @{ Name = 'nohost.invalid' }; Want 'имени нет в DNS' ($said -match 'имени nohost.invalid нет' -and $said -match 'Серверы DNS') "$said $bad"
Use 'net-host' @{ Name = 'a b & calc' }; Want 'не имя' ($bad -match 'Впишите имя или адрес') "$said $bad"
Use 'net-flush'; Want 'кэш имён' ($said -match 'Готово' -and -not $bad) "$said $bad"
Use 'time-sync'; Want 'часы' ($said.Trim() -and -not $bad) "$said $bad"
Use 'gp-update'; Want 'групповые политики' ($said.Trim() -and -not $bad) "$said $bad"

'── Сведения'
Copy-Item "$env:windir\System32\where.exe" "$env:ProgramData\odd.exe"; [IO.File]::WriteAllBytes("$env:ProgramData\odd.exe", [byte[]](77, 90) + [byte[]]::new(500))
$run = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; if (-not (Test-Path $run)) { $null = New-Item $run -Force }; Set-ItemProperty $run 'Проверка' "`"$env:ProgramData\odd.exe`" -x"
Use 'info-autorun'; Want 'подозрительное в автозапуске' ($said -match '(?s)Подозрительно.*Автозапуск: Проверка — .*odd\.exe.*\(без подписи\)' -and -not $bad) "$said $bad"
Use 'info-apps'; Want 'программы' ($said -match '7-Zip' -and $said -match 'Всего: \d+' -and -not $bad) "$said $bad"
Use 'info-users'; Want 'администраторы' ($said -match "(?m)^    $env:USERNAME\b" -and $said -match 'Включённые локальные' -and -not $bad) "$said $bad"
New-SmbShare -Name 'Обмен' -Path $env:TEMP -FullAccess (New-Object Security.Principal.SecurityIdentifier 'S-1-1-0').Translate([Security.Principal.NTAccount]).Value | Out-Null
Use 'info-shares'; Want 'общие папки' ($said -match 'Обмен — .*полный\. Полный доступ для всех' -and $said -match 'Подключено: \d' -and -not $bad) "$said $bad"
Use 'info-keys'; Want 'ключи' ($said -match 'BIOS' -and -not $bad) "$said $bad"

'── Место и ремонт'
$null = fsutil file createnew C:\big-test.bin 900000000; Use 'disk-usage'; Want 'что занимает место' ($said -match 'Диск C:\\ занято' -and $said -match 'C:\\big-test\.bin' -and $said -match 'ГБ  C:\\Windows' -and -not $bad) "$said $bad"; Remove-Item C:\big-test.bin
$old = "$env:windir\Temp\old-test.tmp"; $new = "$env:windir\Temp\new-test.tmp"; $null = fsutil file createnew $old 5000000; $null = fsutil file createnew $new 5000000; $f = Get-Item $old; $f.CreationTime = $f.LastWriteTime = (Get-Date).AddDays(-10)
Use 'disk-clean'; Want 'старые временные файлы удалены, новые остались' (-not (Test-Path $old) -and (Test-Path $new) -and $said -match 'Освободилось' -and -not $bad) "$said $bad"
$mark = "$env:windir\SoftwareDistribution\mark.txt"; Set-Content $mark 'x'
Use 'wu-reset'; Want 'Центр обновления начат заново' (-not (Test-Path $mark) -and -not (Test-Path "$env:windir\SoftwareDistribution.old") -and "$((Get-Service cryptsvc).Status)" -eq 'Running' -and -not $bad) "$said $bad"

"`nСбоев: $failed"; exit [int]($failed -gt 0)
