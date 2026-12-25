# Проверяет tools.ps1 на настоящей Windows: ставит принтеры и драйвер, запускает каждый инструмент и смотрит, что изменилось на самом деле.
# Меняет настройки Windows, поэтому работает только на тестовой машине с CI=true.
if (-not $env:CI) { throw 'Тест меняет настройки Windows. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'; $failed = 0
trap { "::error::Тест прервался на строке $($_.InvocationInfo.ScriptLineNumber): $_" -replace '\r?\n', ' '; break }
$root = Split-Path $PSScriptRoot; $toolsFile = "$root\tools.ps1"; $arm = $env:PROCESSOR_ARCHITECTURE -eq 'ARM64'
. "$PSScriptRoot\use.ps1"

'── Имена'
$page = Get-Content "$root\app\app.html" -Raw -Encoding UTF8; . $toolsFile
$need = @([regex]::Matches($page, "id: '([\w-]+)', title:|\b(?:tool|printing|portals)\((?:name \|\| )?'([\w-]+)'|'(portal-[\w-]+)': \[") | ForEach-Object { "$($_.Groups[1])$($_.Groups[2])$($_.Groups[3])" }) + 'print' | Select-Object -Unique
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
foreach ($i in 1..60) { try { (New-Object Net.Sockets.TcpClient '127.0.0.2', 9100).Close(); break } catch { Start-Sleep 1 } }   # PowerShell запускается не сразу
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

'── Обновления'
$cv = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; $ubr = (Get-ItemProperty $cv).UBR
Use updates; $x = $data.Open; Want 'настоящая Windows' ($data.Fresh -and $x.Known -and [bool]$x.End -eq ([Environment]::OSVersion.Version.Build -eq 19045) -and $x.Last.Kb -match '^KB\d+$' -and @($x.Cve).Count -gt 5 -and $x.Net.Need -and $x.Net.Kb -match '^KB\d+$' -and -not $bad) "$($data | ConvertTo-Json -Depth 3 -Compress)"; $net = $x.Net.Kb
# Старая Windows, Exchange, SharePoint, Office и программы: настоящих на тестовой машине нет
Set-ItemProperty $cv UBR 1000 -Type DWord; $setup = 'HKLM:\SOFTWARE\Microsoft\ExchangeServer\v15\Setup'; $null = New-Item $setup -Force; Set-ItemProperty $setup MsiInstallPath 'C:\ex'; $null = New-Item C:\ex\bin -ItemType Directory -Force
$sp = "$env:CommonProgramFiles\Microsoft Shared\Web Server Extensions\16"; $null = New-Item "$sp\ISAPI" -ItemType Directory -Force
Add-Type -TypeDefinition '[assembly: System.Reflection.AssemblyFileVersion("15.2.2562.20")] public class E1 { public static void Main() {} }' -OutputAssembly C:\ex\bin\ExSetup.exe -OutputType ConsoleApplication
Add-Type -TypeDefinition '[assembly: System.Reflection.AssemblyFileVersion("16.0.10417.20128")] public class S1 { }' -OutputAssembly "$sp\ISAPI\Microsoft.SharePoint.dll"
$office = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration'; $null = New-Item $office -Force; Set-ItemProperty $office VersionToReport '16.0.20326.20100'; Set-ItemProperty $office UpdateChannel 'http://officecdn.microsoft.com/pr/492350f6-3a01-4f97-b9c0-c7c6ddf67d60'
$apps = @('WinRAR 7.10 (64-bit)', '7.10.0', '7.13'), @('Mozilla Firefox ESR (x64 ru)', '128.2.0', '128.3.1'), @('Notepad++ (64-bit x64)', '8.8.9', ''), @('Adobe Acrobat Reader - Russian', '24.001.30300', '24.001.30362'), @('Microsoft Visual C++ 2015-2022', '14.1', ''), @('MongoDB 7.0.14 2008R2Plus SSL (64 bit)', '7.0.14', '7.0.28'), @('Serv-U 15.5.1', '15.5.1.150', '15.5.4.109')
foreach ($o in $apps) { $k = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\t$($o[1])"; $null = New-Item $k -Force; Set-ItemProperty $k DisplayName $o[0]; Set-ItemProperty $k DisplayVersion $o[1] }
$ms = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server'; $null = New-Item "$ms\Instance Names\SQL", "$ms\MSSQL16.BUH\Setup" -Force; Set-ItemProperty "$ms\Instance Names\SQL" BUH 'MSSQL16.BUH'; Set-ItemProperty "$ms\MSSQL16.BUH\Setup" PatchLevel '16.0.4105.2'
Use updates; $x = $data.Open; Set-ItemProperty $cv UBR $ubr -Type DWord; $cve = @($x.Cve | Where-Object Open); "        открыто: $($cve.Id -join ', ')"
Want 'открытые уязвимости Windows и внеплановая заплатка' ($cve.Count -gt 5 -and ($cve | Where-Object Odd) -and $cve[0].By -match '^KB' -and -not $x.Last.Have) "$($x | ConvertTo-Json -Depth 3 -Compress)"
Want 'Exchange и SharePoint' ($x.Exchange.Open -and $x.Exchange.Kb -and $x.SharePoint.Open -and $x.SharePoint.Need -like '16.0.10417.*' -and @($x.SharePoint.Cve).Count) "$($x.Exchange, $x.SharePoint | ConvertTo-Json -Depth 3 -Compress)"
Want 'программы' (-not ($apps | Where-Object { $o = $_; $r = $x.Apps | Where-Object Name -eq $o[0]; if ($o[2]) { -not $r.Open -or $r.Need -ne $o[2] } else { $r.Open } }) -and $x.Office.Since) "$($x.Apps, $x.Office | ConvertTo-Json -Depth 3 -Compress)"
$sql = $x.Sql | Where-Object Name -eq 'SQL Server 2022, экземпляр BUH'; Want 'SQL Server' ($sql.Late -and $sql.Need -match '^16\.0\.4\d{3}\.\d+$' -and $sql.Kb -match '^KB\d+$') "$($x.Sql | ConvertTo-Json -Compress)"
$mp = try { Get-MpComputerStatus -ErrorAction Stop } catch { $null }; "        Защитник: $($x.Defender | ConvertTo-Json -Compress)"; Want 'Защитник' (-not $mp.AMServiceEnabled -or $mp.AMProductVersion -notmatch '^4\.' -or ($x.Defender.Have -match '^4\.\d.*ядро 1\.\d' -and $x.Defender.Need -match '4\.18\.\d+\.\d+.*ядро 1\.1\.\d+\.\d+')) "$($mp.AMServiceEnabled) $($mp.AMProductVersion) $($x.Defender | ConvertTo-Json -Compress)"
# Windows 10: заплатки для неё выходят, но без продления ESU не ставятся. Последнее обновление для всех — KB5066791, сборка 6456
$was = Get-ItemProperty $cv; Set-ItemProperty $cv CurrentBuildNumber '19045'; Set-ItemProperty $cv InstallationType 'Client'; Set-ItemProperty $cv EditionID 'Professional'
$esu = "$cv\SoftwareProtectionPlatform\ESU"; $had = Test-Path $esu; $ten = @{}
try {
    foreach ($n in 2006, 6456) { Set-ItemProperty $cv UBR $n -Type DWord; Use updates; $ten[$n] = $data.Open; if ($bad) { "        $bad" } }
    $null = New-Item $esu -Force; Set-ItemProperty $esu Win10CommercialW365ESUEligible 1 -Type DWord; Set-ItemProperty $cv UBR 2006 -Type DWord; Use updates; $ten.esu = $data.Open; Remove-ItemProperty $esu Win10CommercialW365ESUEligible; Set-ItemProperty $cv UBR 7807 -Type DWord; Use updates; $ten.got = $data.Open
} finally { foreach ($n in 'CurrentBuildNumber', 'InstallationType', 'EditionID') { Set-ItemProperty $cv $n $was.$n }; Set-ItemProperty $cv UBR $ubr -Type DWord; if ($had) { Remove-ItemProperty $esu Win10CommercialW365ESUEligible -ErrorAction SilentlyContinue } else { Remove-Item $esu -Recurse -ErrorAction SilentlyContinue } }
$show = ($ten.Values | ForEach-Object { "$($_.System) $($_.End, $_.Last | ConvertTo-Json -Depth 4 -Compress)" }) -join ' '
Want 'Windows 10 без продления: сначала последнее обновление для всех' ($ten[2006].Known -and $ten[2006].End.Paid -and $ten[2006].End.Day -eq '2025-10-14' -and $ten[2006].End.Free.Kb -eq 'KB5066791' -and -not $ten[2006].Last.Have) $show
Want 'Windows 10 без продления: больше ставить нечего' ($ten[6456].End.Paid -and -not $ten[6456].End.Free -and -not $ten[6456].Last.Have) $show
Want 'Windows 10 с продлением' (-not $ten.esu.End -and $ten.esu.Last.Before -eq 'KB5066791') $show
Want 'Windows 10, куда заплатки с продлением уже ставились' (-not $ten.got.End -and -not $ten.got.Last.Before) $show
Remove-Item C:\ex, $sp, $setup, $office, "$ms\MSSQL16.BUH" -Recurse -Force; Remove-ItemProperty "$ms\Instance Names\SQL" BUH; foreach ($o in $apps) { Remove-Item "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\t$($o[1])" }

Set-Service wuauserv -StartupType Disabled -ErrorAction SilentlyContinue; Use 'updates-find'; Want 'отключённая служба обновления' ($data.Off -and -not $bad) "$said $bad"
Use 'updates-find' @{ Enable = $true }; $data.List | ForEach-Object { "        $($_.Title) | $($_.Size) | драйвер: $($_.Driver) | отмечено: $($_.On)" }; Want 'поиск обновлений' ($null -ne $data.List -and -not $data.Off -and -not $bad) "$said $bad"
$one = @($data.List | Where-Object { -not $_.Driver -and $_.Title -match 'KB4052623|KB2267602|KB890830' })[0]; if ($one) { Use 'updates-install' @{ Ids = @($one.Id) }; Want 'обновление поставлено' ($said -match 'Поставлено: ' -and @($data.Done).Count -eq 1) "$said $bad" }
Use 'defender-update'; Want 'базы и программа Защитника' (($said -match 'Ядро 1\.\d.*программа 4\.18\..*базы от \d\d\.\d\d\.20' -and $said -notmatch 'осталась старой') -or ([Environment]::OSVersion.Version.Build -eq 14393 -and $said -match 'осталась старой') -or -not $mp.AMServiceEnabled -or $bad -match '0x8') "$said $bad"
Use 'updates-install' @{ Ids = @([guid]::NewGuid().ToString()) }; Want 'обновления больше нет' ($said -match 'больше не предлагает' -and -not $bad) "$said $bad"
if ($net -and $net -ne $x.Last.Kb) { Use 'update-get' @{ Name = $net }; Want 'заплатка с сайта Microsoft' ($said -match '\.NET Framework' -and $said -match 'Скачано: ' -and $said -match 'уже стоит|поставлено' -and -not (Test-Path "$env:windir\Temp\it-csl-KB*")) "$said $bad" }
$other = if ([Environment]::OSVersion.Version.Build -eq 19045) { '5143584' } else { '5143583' }; Use 'update-get' @{ Name = $other }; Want 'заплатка для другой Windows' ($bad -match "нет KB$other для этой Windows") "$said $bad"
Use 'update-get' @{ Name = 'KB1 & calc' }; Want 'не номер' ($bad -match 'Впишите номер') "$said $bad"

'── Госпорталы'
Use portals; $by = @{}; foreach ($c in $data.Checks) { $by[$c.Id] = $c; "        $($c.Id): $($c.Ok) | $($c.Text)" }; $data.List | ForEach-Object { "        $($_.Name) | отвечает: $($_.Link) | $($_.Need -join ' ')" }
Want 'пустой компьютер' (@($data.List).Count -gt 15 -and -not ('csp', 'pcm', 'plugin', 'cert', 'crl', 'client', 'tunnel', 'zone', 'ie', 'time' | Where-Object { $by[$_].Ok -ne $false }) -and $by.hosts.Ok -and -not ($data.List.Need | Where-Object { -not $by[$_] })) "$said $bad"
$u = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'; foreach ($o in @('03243FCB-0CF4-4C45-A4B3-6D91DE89CF53_is1', 'Avest CSP Bel', '6.3.0.842'), @('AvPCM_nces_is1', 'Персональный менеджер сертификатов', '4.0.6'), @('AvCMXWebP_is1', 'AvCMXWebP', '1.1.12')) { $null = New-Item "$u\$($o[0])" -Force; Set-ItemProperty "$u\$($o[0])" DisplayName $o[1]; Set-ItemProperty "$u\$($o[0])" DisplayVersion $o[2] }
$ca = New-SelfSignedCertificate -Subject 'CN=Республиканский удостоверяющий центр ГосСУОК' -KeyUsage CertSign, CRLSign -CertStoreLocation Cert:\CurrentUser\My; $null = New-SelfSignedCertificate -Subject 'CN=Иванов Иван Иванович' -Signer $ca -NotAfter (Get-Date).AddDays(20) -CertStoreLocation Cert:\CurrentUser\My; Remove-Item "Cert:\CurrentUser\My\$($ca.Thumbprint)"
Add-Content "$env:windir\System32\drivers\etc\hosts" "`r`n127.0.0.1 esiful.gov.by"; $null = tzutil /s 'Belarus Standard Time'
$null = powershell -NoProfile -Command 'ConvertTo-Json 1; Start-Sleep 40'   # после смены пояса PowerShell разбирает все модули заново, а итог записывает, только если проживёт подольше: иначе каждый запуск ниже ждал бы по 20 секунд
$port = New-Object Net.Sockets.TcpListener ([Net.IPAddress]'127.0.0.1'), 8084; $port.Start(); Use portals; $port.Stop(); $by = @{}; foreach ($c in $data.Checks) { $by[$c.Id] = $c; "        $($c.Id): $($c.Ok) | $($c.Text)" }
Want 'программы для ЭЦП и их версии' ($by.csp.Ok -and $by.csp.Text -match '6\.3\.0\.842' -and $by.pcm.Ok -eq $false -and $by.pcm.Text -match '4\.0\.6' -and $by.plugin.Ok -and $by.plugin.Text -match 'есть новее' -and $by.client.Ok) "$($data.Checks | ConvertTo-Json -Compress)"
Want 'сертификат, пояс и hosts' ($by.cert.Ok -and $by.cert.Text -match 'Иванов.*осталось дней: \d+' -and $by.time.Ok -and $by.hosts.Ok -eq $false) "$($data.Checks | ConvertTo-Json -Compress)"
Use 'portal-zone'; $by = @{}; foreach ($c in $data.Checks) { $by[$c.Id] = $c }; $zone = powershell -NoProfile -Command '[Security.Policy.Zone]::CreateFromUrl(''https://www.vat.gov.by/'').SecurityZone, [Security.Policy.Zone]::CreateFromUrl(''http://e-respondent.belstat.gov.by/'').SecurityZone, [Security.Policy.Zone]::CreateFromUrl(''https://example.com/'').SecurityZone'; Want 'надёжные узлы' ($by.zone.Ok -and "$zone" -eq 'Trusted Trusted Internet') "$zone $said $bad"
Use 'portal-ie' @{ On = $true }; $by = @{}; foreach ($c in $data.Checks) { $by[$c.Id] = $c }; Want 'режим IE включён' ($by.ie.Ok -and $data.Mode) "$($by.ie | ConvertTo-Json -Compress) $said $bad"
Use 'portal-ie' @{ On = $false }; $by = @{}; foreach ($c in $data.Checks) { $by[$c.Id] = $c }; Want 'режим IE убран' ($by.ie.Ok -eq $false -and -not $data.Mode -and -not (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' -ErrorAction SilentlyContinue).InternetExplorerIntegrationSiteList) "$said $bad"
$edge = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; if (-not (Test-Path $edge)) { $null = New-Item $edge -Force }; Set-ItemProperty $edge InternetExplorerIntegrationSiteList 'file:///C:/company.xml'; Use 'portal-ie' @{ On = $true }; Want 'список компании не тронут' ($bad -match 'задан политикой компании' -and (Get-ItemProperty $edge).InternetExplorerIntegrationSiteList -eq 'file:///C:/company.xml') "$said $bad"; Remove-ItemProperty $edge InternetExplorerIntegrationSiteList
Use 'portal-lna'; Use 'portal-lna'; $i = Get-Item "$edge\LocalNetworkAccessAllowedForUrls"; $list = @($i.GetValueNames() | ForEach-Object { $i.GetValue($_) }); Want 'доступ к локальной сети' ('https://account.gov.by' -in $list -and @($list | Select-Object -Unique).Count -eq $list.Count) "$($list -join ' ') $said $bad"
Use 'portal-crl'; $by = @{}; foreach ($c in $data.Checks) { $by[$c.Id] = $c }; Want 'списки отозванных сертификатов' ($bad -match 'nces\.by недоступен' -or ($said -match 'ruc\.crl импортирован, действует до' -and $by.crl.Ok)) "$($by.crl | ConvertTo-Json -Compress) $said $bad"

'── Сеть'
Use 'net-host' @{ Name = 'https://github.com/zigorminsk-debug' }; Want 'сайт' ($said -match 'DNS: \d' -and $said -match 'Открыты порты: .*443 \(сайт HTTPS\)' -and $said -match 'Сертификат на порту 443: .*действует ещё \d+ дн') "$said $bad"
Use 'net-host' @{ Name = 'localhost:5985' }; Want 'порт' ($said -match 'Открыты порты: 5985 \(ваш порт\)|Порт 5985 закрыт') "$said $bad"
Use 'net-host' @{ Name = 'nohost.invalid' }; Want 'имени нет в DNS' ($said -match 'имени nohost.invalid нет' -and $said -match 'Серверы DNS') "$said $bad"
Use 'net-host' @{ Name = 'a b & calc' }; Want 'не имя' ($bad -match 'Впишите имя или адрес') "$said $bad"
$null = New-Item C:\share -ItemType Directory -Force; Set-Content C:\share\1.txt x; $null = New-SmbShare -Name 'Склад 1' -Path C:\share -ReadAccess (New-Object Security.Principal.SecurityIdentifier 'S-1-1-0').Translate([Security.Principal.NTAccount]).Value
Use 'net-share' @{ Name = '//localhost/Склад 1/' }; Want 'сетевая папка' ($said -match 'Порт 445 открыт' -and $said -match 'Папка открывается от имени \S.*Внутри: 1\.' -and $said -match 'Соединение: SMB 3\.\S+, вход как \S') "$said $bad"
Use 'net-share' @{ Name = '\\localhost\нет такой' }; Want 'сетевой папки нет' ($said -match 'Код 0x80070043' -and $said -match 'Такой папки на сервере нет' -and $said -match 'Склад 1') "$said $bad"
$null = New-Item C:\share\closed -ItemType Directory; $acl = (Get-Item C:\share\closed).GetAccessControl(); $acl.SetAccessRuleProtection($true, $false); $null = $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule([Security.Principal.SecurityIdentifier]'S-1-5-18', 'FullControl', 'Allow'))); (Get-Item C:\share\closed).SetAccessControl($acl)
$prot = (Get-Item C:\share\closed).GetAccessControl()
$open = @($prot.Access | Where-Object { $_.IdentityReference -eq ([Security.Principal.WindowsIdentity]::GetCurrent().User) -or $_.IdentityReference -eq 'Everyone' }); if ($open) { throw "закрытая папка разрешает доступ $((($open | ForEach-Object { "$($_.IdentityReference):$($_.FileSystemRights)" }) -join ', ')): $(icacls C:\share\closed)" }   # читать как админ нельзя: у токена администратора включён SeBackupPrivilege, он игнорирует ACL, поэтому смотрим на ACL напрямую
$ea = $ErrorActionPreference; $ErrorActionPreference = 'SilentlyContinue'   # у net.exe stderr при Stop падает в PS 5.1 даже через 2>&1
net.exe user csltest /delete 2>$null; $nu = net.exe user csltest 'Csl-Test-Pw26!' /add 2>&1; if ($LASTEXITCODE -ne 0) { throw "не создал пользователя csltest: $nu" }; $ErrorActionPreference = $ea   # обычный пользователь: админ с SeBackupPrivilege читает всё, он — нет; удаление в начале на случай, если предыдущий прогон пал раньше
icacls.exe "$root" /grant:r "csltest:(OI)(CI)R" 2>$null   # дать ему читать скрипты в рабочей директории
Write-Output ("DIAG_WITH_DEBUG: " + (ConvertTo-Json -InputObject @{ Name = '\\localhost\\Склад 1\\closed' } -Compress))
Use 'net-share' @{ Name = '\\localhost\\Склад 1\\closed' } 'csltest'; Want 'сетевая папка без прав' ($said -match 'Код 0x80070005' -and $said -match 'прав нет') "$said $bad"
net.exe user csltest /delete 2>$null
Use 'net-share' @{ Name = '\\192.0.2.50\docs' }; Want 'до сервера нет связи' ($said -match 'Порт 445 закрыт' -and -not $bad) "$said $bad"
Use 'net-share' @{ Name = '\\nohost.invalid\docs' }; Want 'сервера нет в DNS' ($said -match 'имени nohost.invalid нет' -and -not $bad) "$said $bad"
Use 'net-share' @{ Name = 'docs' }; Want 'не путь' ($bad -match 'Впишите путь целиком') "$said $bad"
$known = @(foreach ($c in -1073700864, 0x4F8, -1067646973, 53, 67, 5, 1326, 1219, 1331, 1396, 64) { Get-ShareAdvice ('{0:x8}' -f (0x80070000 -bor $c)) srv1 }); Want 'коды сетевых папок знакомы' ($known.Count -eq 11 -and $known[0] -match 'не подписывает SMB' -and $known[2] -match 'гостем') "$($known.Count): $($known -join ' / ')"
Use 'net-flush'; Want 'кэш имён' ($said -match 'Готово' -and -not $bad) "$said $bad"
Use 'time-sync'; Want 'часы' ($said.Trim() -and -not $bad) "$said $bad"
Use 'gp-update'; Want 'групповые политики' ($said.Trim() -and -not $bad) "$said $bad"

'── Сведения'
Copy-Item "$env:windir\System32\where.exe" "$env:ProgramData\odd.exe"; [IO.File]::WriteAllBytes("$env:ProgramData\odd.exe", [byte[]](77, 90) + [byte[]]::new(500))
$run = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; if (-not (Test-Path $run)) { $null = New-Item $run -Force }; Set-ItemProperty $run 'Проверка' "`"$env:ProgramData\odd.exe`" -x"
Use 'info-autorun'; Want 'подозрительное в автозапуске' ($said -match '(?s)Подозрительно.*Автозапуск: Проверка — .*odd\.exe.*\(без подписи\)' -and -not $bad) "$said $bad"
$k = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\csl-test'; $null = New-Item $k -Force; Set-ItemProperty $k DisplayName 'Склад и касса'; Set-ItemProperty $k DisplayVersion '2.5'; Set-ItemProperty $k InstallDate '20260131'
Use 'info-apps'; Want 'программы' ($said -match 'Склад и касса, 2\.5, поставлена 31\.01\.2026' -and $said -match 'Всего: \d+' -and -not $bad) "$said $bad"
Use 'info-users'; Want 'администраторы' ($said -match "(?m)^    $env:USERNAME\b" -and $said -match 'Включённые локальные' -and -not $bad) "$said $bad"
New-SmbShare -Name 'Обмен' -Path $env:TEMP -FullAccess (New-Object Security.Principal.SecurityIdentifier 'S-1-1-0').Translate([Security.Principal.NTAccount]).Value | Out-Null
Use 'info-shares'; Want 'общие папки' ($said -match 'Обмен — .*полный\. Полный доступ для всех' -and $said -match 'Подключено: \d' -and -not $bad) "$said $bad"
Use 'info-keys'; Want 'ключи' ($said -match 'BIOS' -and -not $bad) "$said $bad"

'── Файлы системы'
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$arch = switch -Regex ("$env:PROCESSOR_ARCHITEW6432 $env:PROCESSOR_ARCHITECTURE") { 'ARM64' { 'arm64'; break } '64' { 'x64'; break } default { 'x86' } }
$tag = "win$($cv.CurrentBuildNumber)-$arch"
$repo = 'C:\repo-test'; $null = New-Item $repo, "$repo\$tag" -ItemType Directory -Force
$clean = "$env:SystemRoot\System32\where.exe"   # малый файл с подписью Microsoft: для проверки замены
Copy-Item $clean "$repo\$tag\where.exe"
$one = [ordered]@{ sha256 = (Get-FileHash "$repo\$tag\where.exe" -Algorithm SHA256).Hash.ToLower(); size = (Get-Item "$repo\$tag\where.exe").Length }
$man = [ordered]@{ os = [ordered]@{ } }; $man.os[$tag] = [ordered]@{ files = [ordered]@{ 'where.exe' = $one } }
[IO.File]::WriteAllText("$repo\manifest.json", ($man | ConvertTo-Json -Depth 5))
$test = 'C:\repair-test\where.exe'; $null = New-Item 'C:\repair-test' -ItemType Directory -Force
Copy-Item $clean $test
[IO.File]::WriteAllBytes($test, [byte[]]::new(500))   # портим: хеш и подпись больше не совпадают
Use 'files-repair' @{ Files = @($test); Repo = $repo }
Want 'файл системы заменён чистой копией' ($said -match 'Заменил .*where\.exe' -and -not $bad -and ((Get-AuthenticodeSignature $test).Status -eq 'Valid')) "$said $bad"
Use 'files-repair' @{ Files = @($test); Repo = $repo }
Want 'уже в порядке' ($said -match 'в порядке' -and -not $bad) "$said $bad"
Use 'files-repair' @{ Files = @('C:\repair-test\none.exe'); Repo = $repo }
Want 'нет такого файла' ($said -match 'нет: чинить нечего' -and -not $bad) "$said $bad"
if (Test-Path "$env:SystemRoot\System32\calc.exe") { Copy-Item "$env:SystemRoot\System32\calc.exe" 'C:\repair-test\calc.exe'; Use 'files-repair' @{ Files = @('C:\repair-test\calc.exe'); Repo = $repo }; Want 'нет в манифесте' ($said -match 'нет в манифесте' -and -not $bad) "$said $bad" }
Use 'files-repair' @{ Files = @($test); Repo = 'C:\нет такого репозитория' }
Want 'репозиторий недоступен' ($said -match 'Репозиторий чистых файлов недоступен' -and -not $bad) "$said $bad"
Remove-Item C:\repair-test, C:\repo-test -Recurse -Force

'── Место и ремонт'
$null = fsutil file createnew C:\big-test.bin 900000000; Use 'disk-usage'; Want 'что занимает место' ($said -match 'Диск C:\\ занято' -and $said -match 'C:\\big-test\.bin' -and $said -match 'ГБ  C:\\Windows' -and -not $bad) "$said $bad"; Remove-Item C:\big-test.bin
$old = "$env:windir\Temp\old-test.tmp"; $new = "$env:windir\Temp\new-test.tmp"; $null = fsutil file createnew $old 5000000; $null = fsutil file createnew $new 5000000; $f = Get-Item $old; $f.CreationTime = $f.LastWriteTime = (Get-Date).AddDays(-10)
Use 'disk-clean'; Want 'старые временные файлы удалены, новые остались' (-not (Test-Path $old) -and (Test-Path $new) -and $said -match 'Освободилось' -and -not $bad) "$said $bad"
Use 'disk-check'; Want 'проверка всех дисков без сбоя' ($said -match 'диск' -and -not $bad) "$said $bad"
Use 'disk-check' @{ Name = '99' }; Want 'нет диска 99' ($said -match 'Диска 99 нет' -and -not $bad) "$said $bad"
$mark = "$env:windir\SoftwareDistribution\mark.txt"; Set-Content $mark 'x'
Use 'wu-reset'; Want 'Центр обновления начат заново' (-not (Test-Path $mark) -and -not (Test-Path "$env:windir\SoftwareDistribution.old") -and "$((Get-Service cryptsvc).Status)" -eq 'Running' -and -not $bad) "$said $bad"

"`nСбоев: $failed"; exit [int]($failed -gt 0)
