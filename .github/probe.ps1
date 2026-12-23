[Console]::OutputEncoding = [Text.Encoding]::UTF8; $env:DIAG_TEST = 1; . "$PSScriptRoot\..\diag.ps1"
$ProgressPreference = 'SilentlyContinue'; $arm = $env:PROCESSOR_ARCHITECTURE -eq 'ARM64'; $w = "$env:RUNNER_TEMP\p"; $null = New-Item $w, "$env:RUNNER_TEMP\shots" -ItemType Directory -Force
function Part($pn, [scriptblock]$do) { "`n===== $pn"; $pt = Get-Date; try { & $do | Out-String -Width 260 } catch { "ОШИБКА: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" }; "($([math]::Round(((Get-Date) - $pt).TotalSeconds, 1)) с)" }
function Shot($n) { Add-Type -A System.Windows.Forms, System.Drawing; $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = New-Object Drawing.Bitmap $b.Width, $b.Height; ([Drawing.Graphics]::FromImage($i)).CopyFromScreen(0, 0, 0, 0, $b.Size); $i.Save("$env:RUNNER_TEMP\shots\$n.png") }
Part 'threats' { $script:th = Get-Threats; "cve $($th.Cve.Count), win $($th.Win.Count), net $($th.Net.Count), exch $($th.Exch.Count)"; $j = $th | ConvertTo-Json -Depth 6 -Compress; "JSON $($j.Length)"
  $ms = New-Object IO.MemoryStream; $gz = New-Object IO.Compression.GZipStream $ms, ([IO.Compression.CompressionMode]::Compress); $bb = [Text.Encoding]::UTF8.GetBytes($j); $gz.Write($bb, 0, $bb.Length); $gz.Close(); "gzip+base64 $([Convert]::ToBase64String($ms.ToArray()).Length)"
  if ($env:OS -ne 'windows-2025') { return }
  $th.Cve.Keys | ForEach-Object { "$_ $($th.Cve[$_].S) $($th.Cve[$_].D) $($th.Cve[$_].T)" }
  $th.Win | Sort-Object { $_.B }, { $_.Srv }, { $_.U } | ForEach-Object { "$($_.B) srv=$($_.Srv) .$($_.U) $($_.K) $($_.D) hot=$($_.Hot) $($_.C.Count)" }
  $th.Net | ForEach-Object { "$($_.P) | $($_.V) | $($_.F) | $($_.K) | $($_.C)" }; $th.Exch | ForEach-Object { "$($_.P) | $($_.F) | $($_.K) | $($_.C)" } }
if ($env:OS -eq 'windows-2025') { Part 'nvd' {
  foreach ($c in 'google:chrome', 'mozilla:firefox', 'mozilla:thunderbird', 'rarlab:winrar', '7-zip:7-zip', 'adobe:acrobat_reader_dc', 'adobe:acrobat_reader', 'trueconf:trueconf', 'trueconf:server', 'connectwise:screenconnect', 'vmware:tools', 'veeam:veeam_backup_\&_replication', 'acronis:cyber_protect', 'acronis:backup', 'papercut:papercut_ng', 'oracle:jre', 'apache:tomcat', 'git-scm:git', 'teamviewer:teamviewer', 'openvpn:openvpn', 'microsoft:edge_chromium', 'libreoffice:libreoffice', 'trendmicro:apex_one', 'zabbix:zabbix', 'php:php', 'apache:http_server', 'vmware:workstation', 'oracle:virtualbox') {
    try { $r = Get-Web "https://services.nvd.nist.gov/rest/json/cves/2.0?hasKev&noRejected&virtualMatchString=$([uri]::EscapeDataString("cpe:2.3:a:$c"))" | ConvertFrom-Json } catch { "$c ОШИБКА $($_.Exception.Message)"; Start-Sleep 7; continue }
    "$c всего $($r.totalResults)"; $r.vulnerabilities.cve | Sort-Object cisaExploitAdd -Descending | Select-Object -First 3 | ForEach-Object { $v = $_; "  $($v.id) $($v.cisaExploitAdd): " + (@($v.configurations.nodes.cpeMatch | Where-Object { $_.criteria -like "*:$($c -replace '\\','\' -replace '&','&'):*" } | ForEach-Object { "$($_.versionStartIncluding)..$($_.versionEndExcluding)$(if ($_.versionEndIncluding) { "=$($_.versionEndIncluding)" })[$(($_.criteria -split ':')[5..12] -join ':')]" }) -join ' ; ') }
    Start-Sleep 7 } } }
Part 'zones' { $k = Get-Item 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Zones\2'; foreach ($h in 'HKLM:', 'HKCU:') { $k = Get-Item "$h\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Zones\2"; "$h " + (($k.GetValueNames() | ForEach-Object { "$_=$($k.GetValue($_))" }) -join ' ') }
  $f = "$w\z.ps1"; 'foreach ($u in "https://vat.gov.by/", "http://www.vat.gov.by/", "https://a.b.vat.gov.by/", "https://e-respondent.belstat.gov.by/", "https://belstat.gov.by/", "https://support.skno.by:1445/", "http://support.skno.by/", "https://portal.nalog.gov.by/") { "$u $([Security.Policy.Zone]::CreateFromUrl($u).SecurityZone)" }' | Set-Content $f
  powershell -NoProfile -File $f; $z = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\ZoneMap'
  foreach ($p in @("$z\Domains\vat.gov.by", '*'), @("$z\Domains\belstat.gov.by\e-respondent", '*'), @("$z\Domains\skno.by\support", 'https'), @("$z\EscDomains\nalog.gov.by\portal", 'https')) { $null = New-Item $p[0] -Force; $null = New-ItemProperty -LiteralPath $p[0] -Name $p[1] -Value 2 -PropertyType DWord -Force }
  '--- после'; powershell -NoProfile -File $f; "Esc: $((Get-ItemProperty $z).IEHarden)" }
Part 'edge' { $p = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; $null = New-Item $p -Force; '<site-list version="1"><created-by><tool>EMIESiteListManager</tool><version>10.0.0.0</version><date-created>12/23/2026 10:00:00</date-created></created-by><site url="example.com"><compat-mode>Default</compat-mode><open-in>IE11</open-in></site></site-list>' | Set-Content "$w\ie.xml" -Encoding UTF8
  Set-ItemProperty $p InternetExplorerIntegrationLevel 1 -Type DWord; Set-ItemProperty $p InternetExplorerIntegrationSiteList "file:///$($w -replace '\\','/')/ie.xml"; Set-ItemProperty $p PopupsAllowedForUrls 'x' ; $e = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"; (Get-Item $e).VersionInfo.FileVersion
  $o = "$w\pol.html"; $q = Start-Process $e '--headless=new', '--disable-gpu', '--dump-dom', '--virtual-time-budget=8000', "--user-data-dir=$w\prof", 'edge://policy' -RedirectStandardOutput $o -RedirectStandardError "$w\pol.err" -PassThru; if (-not $q.WaitForExit(60000)) { $q.Kill() }; $t = (Get-Content $o -Raw) -replace '<style[\s\S]*?</style>' -replace '<script[\s\S]*?</script>'; "len $($t.Length)"; [regex]::Matches($t, '(?s).{0,300}InternetExplorerIntegration.{0,500}') | ForEach-Object { ($_.Value -replace '<[^>]+>', ' ' -replace '\s+', ' ') }; ($t -replace '<[^>]+>', ' ' -replace '\s+', ' ').Substring(0, 600) }
Part 'edge prefs' { $g = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\Edge\User Data\*\Preferences" -EA 0; foreach ($f in $g) { $j = Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json; "$f keys: $($j.PSObject.Properties.Name -join ',')"; $j.dual_engine | ConvertTo-Json -Depth 6 } }
Part 'wua' { $s = New-Object -ComObject Microsoft.Update.Session; $q = $s.CreateUpdateSearcher(); "источники: " + (@((New-Object -ComObject Microsoft.Update.ServiceManager).Services | ForEach-Object { "$($_.Name)[$($_.ServiceID)] def=$($_.IsDefaultAUService) wsus=$($_.IsManaged)" }) -join '; '); if ((Get-Service wuauserv).StartType -eq 'Disabled') { Set-Service wuauserv -StartupType Manual }; $q.ServerSelection = 2; $r = $q.Search('IsInstalled=0 and IsHidden=0'); "код $($r.ResultCode), найдено $($r.Updates.Count)"; $c = New-Object -ComObject Microsoft.Update.UpdateColl; foreach ($u in $r.Updates) { "$($u.Title) $($u.MaxDownloadSize) eula=$($u.EulaAccepted) reboot=$($u.InstallationBehavior.RebootBehavior) auto=$($u.AutoSelectOnWebSites)"; if ($u.Title -match 'KB4052623') { $null = $c.Add($u) } }
  if ($c.Count) { $d = $s.CreateUpdateDownloader(); $d.Updates = $c; $x = $d.Download(); "загрузка $($x.ResultCode) 0x$('{0:x8}' -f $x.HResult)"; $n = $s.CreateUpdateInstaller(); $n.Updates = $c; $x = $n.Install(); "установка $($x.ResultCode) 0x$('{0:x8}' -f $x.HResult) перезагрузка $($x.RebootRequired) строка: $($x.GetUpdateResult(0).ResultCode) 0x$('{0:x8}' -f $x.GetUpdateResult(0).HResult)" }
  $h = $q.QueryHistory(0, 5); $h | ForEach-Object { "$($_.Date) $($_.ResultCode) 0x$('{0:x8}' -f $_.HResult) $($_.Title)" } }
Part 'test driver' { $d = "$w\drv"; $null = New-Item $d -ItemType Directory -Force; $a = if ($arm) { 'arm64' } else { 'amd64' }
@"
[Version]
Signature="`$Windows NT`$"
Provider="CSL Test"
ClassGUID={4D36E979-E325-11CE-BFC1-08002BE10318}
Class=Printer
CatalogFile=csltest.cat
DriverVer=01/02/2020,1.0.0.1
[Manufacturer]
"CSL Test"=CSL,NT$a
[CSL.NT$a]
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
[SourceDisksNames.$a]
1="CSL Test",,
[SourceDisksFiles]
csltest.gpd=1
"@ | Set-Content "$d\csltest.inf" -Encoding ASCII
@'
*GPDSpecVersion: "1.0"
*GPDFileVersion: "1.0"
*GPDFileName: "csltest.gpd"
*Include: "tty.gpd"
*ModelName: "CSL Test Printer"
'@ | Set-Content "$d\csltest.gpd" -Encoding ASCII
  $c = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=CSL Test Driver' -CertStoreLocation Cert:\LocalMachine\My; foreach ($s in 'Root', 'TrustedPublisher') { $st = New-Object Security.Cryptography.X509Certificates.X509Store $s, 'LocalMachine'; $st.Open('ReadWrite'); $st.Add($c); $st.Close() }
  $null = New-FileCatalog -Path "$d\csltest.inf", "$d\csltest.gpd" -CatalogFilePath "$d\csltest.cat" -CatalogVersion 1; (Set-AuthenticodeSignature "$d\csltest.cat" $c -HashAlgorithm SHA256).Status
  pnputil /add-driver "$d\csltest.inf"; try { Add-PrinterDriver -Name 'CSL Test Printer' -EA Stop; 'драйвер добавлен' } catch { "Add-PrinterDriver: $($_.Exception.Message)" }
  try { Add-PrinterDriver -Name 'Generic / Text Only' -EA Stop } catch { "Generic: $($_.Exception.Message)" }
  Get-PrinterDriver | ForEach-Object { "$($_.Name) | $($_.Manufacturer) | $($_.PrinterEnvironment) | $($_.MajorVersion) | $($_.InfPath)" }
  $m = Measure-Command { $script:wd = @(Get-WindowsDriver -Online) }; "Get-WindowsDriver $($m.TotalSeconds) с, $($wd.Count)"; $wd | Where-Object ClassName -eq 'Printer' | ForEach-Object { "$($_.Driver) | $($_.OriginalFileName) | $($_.ClassName) | $($_.ProviderName) | $($_.Date) | $($_.Version) | $($_.BootCritical)" }
  $m = Measure-Command { $script:pn = pnputil /enum-drivers }; "pnputil $($m.TotalSeconds) с"; ($pn | Select-Object -First 24) -join "`n"
  if (Get-PrinterDriver 'CSL Test Printer' -EA 0) { Add-PrinterPort -Name 'IP_192.0.2.77' -PrinterHostAddress 192.0.2.77; Add-Printer -Name 'Пробный' -DriverName 'CSL Test Printer' -PortName 'IP_192.0.2.77'; Remove-Printer 'Пробный'; try { Remove-PrinterDriver 'CSL Test Printer' -RemoveFromDriverStore -EA Stop; 'удалён с пакетом' } catch { "удаление: $($_.Exception.Message)" }; @(Get-WindowsDriver -Online | Where-Object ProviderName -eq 'CSL Test').Count } }
Part 'offline flag' { $n = (Get-Printer | Select-Object -First 1).Name; $p = Get-CimInstance Win32_Printer -Filter "Name='$n'"; "$n $($p.WorkOffline)"; try { Set-CimInstance $p -Property @{ WorkOffline = $true } -EA Stop; (Get-CimInstance Win32_Printer -Filter "Name='$n'").WorkOffline; Set-CimInstance $p -Property @{ WorkOffline = $false } -EA Stop; (Get-CimInstance Win32_Printer -Filter "Name='$n'").WorkOffline } catch { $_.Exception.Message } }
if (-not $arm) { Part 'avest' {
  function Snap { $s = @{}; $s.uninst = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -EA 0 | ForEach-Object { "$($_.PSPath -replace '^.*::') | $($_.DisplayName) | $($_.DisplayVersion) | $($_.Publisher) | $($_.InstallLocation) | $($_.UninstallString)" }); $s.svc = @(Get-CimInstance Win32_Service | ForEach-Object { "$($_.Name) | $($_.DisplayName) | $($_.StartMode) | $($_.PathName)" }); $s.csp = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Cryptography\Defaults\Provider', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Cryptography\Defaults\Provider' -EA 0 | ForEach-Object { "$($_.Name) | $($_.GetValue('Image Path')) | $($_.GetValue('Type'))" }); $s.run = @(foreach ($k in 'HKLM:', 'HKCU:') { foreach ($q in 'SOFTWARE', 'SOFTWARE\WOW6432Node') { $i = Get-Item "$k\$q\Microsoft\Windows\CurrentVersion\Run" -EA 0; if ($i) { $i.GetValueNames() | ForEach-Object { "$k $_ = $($i.GetValue($_))" } } } }); $s.start = @(Get-ChildItem "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup", "$env:ProgramData\Microsoft\Windows\Start Menu" -Recurse -File -EA 0 | ForEach-Object FullName); $s.soft = @(Get-ChildItem 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node', 'HKCU:\SOFTWARE' -EA 0 | ForEach-Object Name); $s.files = @(Get-ChildItem 'C:\Program Files', 'C:\Program Files (x86)', 'C:\' -Directory -EA 0 | ForEach-Object FullName) + @(Get-ChildItem "$env:windir\System32\av*.dll", "$env:windir\SysWOW64\av*.dll" -EA 0 | ForEach-Object { "$($_.FullName) $($_.VersionInfo.FileVersion)" }); $s.prog = @(Get-ChildItem 'Registry::HKEY_CLASSES_ROOT' -EA 0 | Where-Object PSChildName -match '^(Av|NCM|Ncm)' | ForEach-Object PSChildName); $s.proc = @(Get-Process | ForEach-Object Name | Select-Object -Unique); $s }
  function Diff($a, $b) { foreach ($k in 'uninst', 'svc', 'csp', 'run', 'start', 'soft', 'files', 'prog', 'proc') { $b[$k] | Where-Object { $_ -notin $a[$k] } | ForEach-Object { "  $k + $_" } } }
  $s0 = Snap
  foreach ($u in 'https://avtunproxy.by/', 'https://avtunproxy.by/download/windows/', 'https://avtunproxy.by/windows/') { try { $r = Invoke-WebRequest $u -UseBasicParsing -TimeoutSec 30; "$u $($r.StatusCode)"; ($r.Links.href | Select-Object -Unique) -join ' ' } catch { "$u $($_.Exception.Message)" } }
  $links = @('https://avtunproxy.by/files/AvTunProxy-latest.exe', 'https://avtunproxy.by/download/AvTunProxy-latest.exe', 'https://nces.by/wp-content/uploads/gossuok/2026/AvPKISetup(bel).zip', 'https://nces.by/wp-content/uploads/gossuok/2026/setupAvCSPBel6.3.0.842.zip', 'https://zakupki.butb.by/auctions/download/miniHttpServer_av.zip', 'https://nces.by/wp-content/uploads/requiresai_dll.zip', 'https://nces.by/wp-content/uploads/obnovlenie-sos.zip')
  foreach ($u in $links) { $f = "$w\$(($u -split '/')[-1])"; try { Invoke-WebRequest $u -OutFile $f -UseBasicParsing -TimeoutSec 240; "$u -> $((Get-Item $f).Length)" } catch { "$u : $($_.Exception.Message)" } }
  foreach ($z in Get-ChildItem "$w\*.zip") { try { Expand-Archive $z "$w\$($z.BaseName)" -Force; "--- $($z.Name)"; Get-ChildItem "$w\$($z.BaseName)" -Recurse -File | ForEach-Object { "  $($_.FullName.Substring($w.Length)) $($_.Length) $($_.VersionInfo.FileVersion) $($_.VersionInfo.FileDescription)" }; Get-ChildItem "$w\$($z.BaseName)" -Recurse -Include *.bat, *.cmd, *.ini, *.txt, *.reg, *.ps1, *.vbs | Where-Object Length -lt 6000 | ForEach-Object { "  >>> $($_.Name)"; [IO.File]::ReadAllText($_.FullName, [Text.Encoding]::GetEncoding(866)) } } catch { "$z $($_.Exception.Message)" } }
  $run = @(Get-ChildItem "$w\AvTunProxy*.exe" -EA 0) + @(Get-ChildItem "$w\setupAvCSP*" -Recurse -Include *.exe -EA 0) + @(Get-ChildItem "$w\AvPKISetup*" -Recurse -Include *.exe, *.msi -EA 0 | Where-Object Name -notmatch 'AvPKISetup2?|vcredist|CSP' | Sort-Object Length)
  foreach ($e in $run | Select-Object -First 9) { "=== $($e.Name)"; $q = if ($e.Extension -eq '.msi') { Start-Process msiexec "/i `"$($e.FullName)`" /qn /norestart" -PassThru } else { Start-Process $e.FullName '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-' -PassThru -WorkingDirectory $e.DirectoryName }; if ($q.WaitForExit(75000)) { "код $($q.ExitCode)" } else { 'не закончил, снимок'; Shot "inst-$($e.BaseName)"; Get-Process | Where-Object MainWindowTitle | ForEach-Object { "$($_.Name): $($_.MainWindowTitle)" }; Get-Process | Where-Object { $_.Path -like "$w*" -or $_.Name -match '\.tmp$' } | Stop-Process -Force }; $s1 = Snap; Diff $s0 $s1; $s0 = $s1 }
  foreach ($r in 'HKLM:\SOFTWARE\Avest', 'HKLM:\SOFTWARE\WOW6432Node\Avest', 'HKCU:\SOFTWARE\Avest') { if (Test-Path $r) { @(Get-Item $r) + @(Get-ChildItem $r -Recurse) | Select-Object -First 60 | ForEach-Object { $k = $_; "$($k.Name): " + (($k.GetValueNames() | Select-Object -First 8 | ForEach-Object { $v = "$($k.GetValue($_))"; "$_=$($v.Substring(0, [math]::Min(80, $v.Length)))" }) -join '; ') } } }
  Get-ChildItem 'C:\Program Files\Avest', 'C:\Program Files (x86)\Avest' -Recurse -File -Include *.exe, *.dll, *.ocx, *.ini, *.crl, *.p7b -EA 0 | Select-Object -First 90 | ForEach-Object { "$($_.FullName) $($_.VersionInfo.FileVersion)" }
  $x = Get-ChildItem 'C:\Program Files\Avest\AvTunProxy\avtunproxy.exe' -EA 0; if ($x) { Start-Process $x.FullName; Start-Sleep 12; Get-NetTCPConnection -State Listen -EA 0 | Where-Object { (Get-Process -Id $_.OwningProcess).Name -match 'avtun' } | ForEach-Object { "$($_.LocalAddress):$($_.LocalPort)" }; $i = Get-Item 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'; 'AutoConfigURL', 'ProxyEnable', 'ProxyServer' | ForEach-Object { "$_=$($i.GetValue($_))" }; try { (Get-Web 'http://127.0.0.1:10224/proxy.pac').Substring(0, 1500) } catch { $_.Exception.Message } }
  "корни: " + ((Get-ChildItem Cert:\LocalMachine\Root, Cert:\CurrentUser\Root, Cert:\LocalMachine\CA, Cert:\CurrentUser\CA | Where-Object Subject -match 'НЦЭУ|ГосСУОК|Национальный|Avest|BY' | ForEach-Object { "$($_.PSParentPath -replace '^.*::') $($_.Subject) до $($_.NotAfter)" } | Select-Object -Unique) -join "`n") } }
