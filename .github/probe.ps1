[Console]::OutputEncoding = [Text.Encoding]::UTF8; $env:DIAG_TEST = 1; . "$PSScriptRoot\..\diag.ps1"
$ProgressPreference = 'SilentlyContinue'; $arm = $env:PROCESSOR_ARCHITECTURE -eq 'ARM64'; $w = "$env:RUNNER_TEMP\p"; $null = New-Item $w, "$env:RUNNER_TEMP\shots" -ItemType Directory -Force
function Part($pn, [scriptblock]$do) { "`n===== $pn"; $pt = Get-Date; try { & $do | Out-String -Width 260 } catch { "ОШИБКА: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" }; "($([math]::Round(((Get-Date) - $pt).TotalSeconds, 1)) с)" }
function Shot($n) { Add-Type -A System.Windows.Forms, System.Drawing; $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = New-Object Drawing.Bitmap $b.Width, $b.Height; ([Drawing.Graphics]::FromImage($i)).CopyFromScreen(0, 0, 0, 0, $b.Size); $i.Save("$env:RUNNER_TEMP\shots\$n.png") }
Part 'threats' { $th = Get-Threats; $j = $th | ConvertTo-Json -Depth 6 -Compress; "JSON $($j.Length)"; $o = $j | ConvertFrom-Json; "win $($o.Win.Count) $($o.Win[0].C.GetType().Name) net $($o.Net.Count)"
  if ($env:OS -eq 'windows-2025') { $o.Win | Where-Object { $_.B -in 14393, 19045, 9200, 9600, 22631 } | Sort-Object B, Srv, U | ForEach-Object { "$($_.B) srv=$($_.Srv) .$($_.U) $($_.K) $($_.D) hot=$($_.Hot) $($_.C.Count)" }; "сборки: $(($o.Win.B | Sort-Object -Unique) -join ', ')" } }
Part 'user' { "explorer: " + ((Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | ForEach-Object { "$((Invoke-CimMethod $_ -MethodName GetOwnerSid).Sid) сеанс $($_.SessionId)" }) -join '; '); "мы: $([Security.Principal.WindowsIdentity]::GetCurrent().User.Value) сеанс $((Get-Process -Id $PID).SessionId)"; "cs: $((Get-CimInstance Win32_ComputerSystem).UserName)"; "HKU: " + ((Get-ChildItem Registry::HKEY_USERS).PSChildName -join ' '); "TZ $([TimeZoneInfo]::Local.Id)" }
Part 'programs' { Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -EA 0 | Where-Object { $_.DisplayName -match 'Chrome|Edge|Firefox|7-Zip|Git|Tomcat|MySQL|Notepad|WinRAR|OpenSSL|PHP|Java|JDK|VMware|TeamViewer|Python 3|PostgreSQL' } | ForEach-Object { "$($_.DisplayName) | $($_.DisplayVersion) | $($_.Publisher)" } | Sort-Object -Unique | Select-Object -First 40 }
Part 'ie mode' { $e = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"; $p = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'; $null = New-Item $p -Force; $x = "$env:ProgramData\csl-ie.xml"
  '<site-list version="1"><created-by><tool>EMIESiteListManager</tool><version>10.0.0.0</version><date-created>12/23/2026 10:00:00</date-created></created-by><site url="info.cern.ch"><compat-mode>Default</compat-mode><open-in>IE11</open-in></site></site-list>' | Set-Content $x -Encoding UTF8
  $look = { param($n) Start-Process $e '--no-first-run', '--disable-fre', 'http://info.cern.ch/'; Start-Sleep 20; Shot $n; Get-CimInstance Win32_Process -Filter "Name='iexplore.exe'" | ForEach-Object { "$n : $($_.CommandLine)" }; Get-Process msedge, iexplore -EA 0 | Stop-Process -Force -EA 0; Start-Sleep 3 }
  & $look 'без политики'; Set-ItemProperty $p InternetExplorerIntegrationLevel 1 -Type DWord; Set-ItemProperty $p InternetExplorerIntegrationSiteList ([uri]$x).AbsoluteUri; ([uri]$x).AbsoluteUri; & $look 'с политикой'; & $look 'с политикой 2' }
Part 'driver' { $d = "$w\drv"; $null = New-Item $d -ItemType Directory -Force; $a = if ($arm) { 'arm64' } else { 'amd64' }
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
  $null = New-FileCatalog -Path "$d\csltest.inf", "$d\csltest.gpd" -CatalogFilePath "$d\csltest.cat" -CatalogVersion 1 3>$null; $null = Set-AuthenticodeSignature "$d\csltest.cat" $c -HashAlgorithm SHA256
  $null = pnputil /add-driver "$d\csltest.inf"; Add-PrinterDriver -Name 'CSL Test Printer'; Add-PrinterPort -Name 'IP_192.0.2.77' -PrinterHostAddress 192.0.2.77; try { Add-Printer -Name 'Пробный' -DriverName 'CSL Test Printer' -PortName 'IP_192.0.2.77' -EA Stop; 'принтер есть' } catch { "Add-Printer: $($_.Exception.Message)" }
  Remove-Printer 'Пробный' -EA 0; Remove-PrinterPort 'IP_192.0.2.77'
  foreach ($i in 1..3) { try { Remove-PrinterDriver 'CSL Test Printer' -RemoveFromDriverStore -EA Stop; "попытка ${i}: удалён с пакетом"; break } catch { "попытка ${i}: $($_.Exception.Message) $('0x{0:x8}' -f $_.Exception.HResult) $($_.FullyQualifiedErrorId)" }
    try { Remove-PrinterDriver 'CSL Test Printer' -EA Stop; "попытка ${i}: удалён без пакета"; break } catch { "  без пакета: $($_.FullyQualifiedErrorId)" }; if ($i -eq 1) { Start-Sleep 5 } else { Restart-Service Spooler -Force; Start-Sleep 3 } }
  "драйвер: $(@(Get-PrinterDriver 'CSL Test Printer' -EA 0).Count), пакет: $(@(Get-WindowsDriver -Online | Where-Object ProviderName -eq 'CSL Test').Driver)"; $o = (Get-WindowsDriver -Online | Where-Object ProviderName -eq 'CSL Test').Driver; if ($o) { pnputil /delete-driver $o; "код $LASTEXITCODE" } }
if (-not $arm) { Part 'avest' {
  function Snap { $s = @{}; $s.uninst = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -EA 0 | ForEach-Object { "$($_.PSPath -replace '^.*::') | $($_.DisplayName) | $($_.DisplayVersion) | $($_.Publisher) | $($_.InstallLocation) | $($_.UninstallString)" }); $s.svc = @(Get-CimInstance Win32_Service | ForEach-Object { "$($_.Name) | $($_.DisplayName) | $($_.StartMode) | $($_.PathName)" }); $s.csp = @(Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Cryptography\Defaults\Provider', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Cryptography\Defaults\Provider' -EA 0 | ForEach-Object { "$($_.Name) | $($_.GetValue('Image Path')) | $($_.GetValue('Type'))" }); $s.run = @(foreach ($k in 'HKLM:', 'HKCU:') { foreach ($q in 'SOFTWARE', 'SOFTWARE\WOW6432Node') { $i = Get-Item "$k\$q\Microsoft\Windows\CurrentVersion\Run" -EA 0; if ($i) { $i.GetValueNames() | ForEach-Object { "$k $_ = $($i.GetValue($_))" } } } }); $s.start = @(Get-ChildItem "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup", "$env:ProgramData\Microsoft\Windows\Start Menu" -Recurse -File -EA 0 | ForEach-Object FullName); $s.files = @(Get-ChildItem "$env:windir\System32\av*.*", "$env:windir\SysWOW64\av*.*" -EA 0 | ForEach-Object { "$($_.FullName) $($_.VersionInfo.FileVersion)" }); $s.prog = @(Get-ChildItem 'Registry::HKEY_CLASSES_ROOT' -EA 0 | Where-Object PSChildName -match '^(Av|NCM)' | ForEach-Object PSChildName); $s.crl = @(foreach ($r in 'HKCU:\Software', 'HKLM:\SOFTWARE') { foreach ($m in 'CA', 'Root', 'My') { Get-ChildItem "$r\Microsoft\SystemCertificates\$m\CRLs", "$r\Microsoft\SystemCertificates\$m\Certificates" -EA 0 | ForEach-Object Name } }); $s }
  function News($a, $b) { foreach ($k in 'uninst', 'svc', 'csp', 'run', 'start', 'files', 'prog', 'crl') { $b[$k] | Where-Object { $_ -notin $a[$k] } | ForEach-Object { "  $k + $_" } } }
  $s0 = Snap
  foreach ($u in 'https://avtunproxy.by/download/AvTunProxy-latest.exe', 'https://nces.by/wp-content/uploads/gossuok/2026/AvPKISetup(bel).zip') { Invoke-WebRequest $u -OutFile "$w\$(($u -split '/')[-1])" -UseBasicParsing -TimeoutSec 240 }
  Expand-Archive "$w\AvPKISetup(bel).zip" "$w\pki" -Force; $dir = (Get-ChildItem "$w\pki" -Recurse -Filter AvPKISetup2.exe).DirectoryName; Get-Content "$dir\AvPkiSetup.cfg" -Encoding Default | Select-Object -First 60
  $list = @(Get-Item "$w\AvTunProxy-latest.exe") + @(Get-ChildItem "$dir\data" -Filter 'AvCMXWebP*.exe') + @(Get-ChildItem "$dir\data" -Filter 'AvPCMEx_setup.exe') + @(Get-ChildItem "$dir\data" -Filter 'setupAvCSP*.exe')
  foreach ($e in $list) { "=== $($e.Name)"; $q = Start-Process $e.FullName '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-' -PassThru -WorkingDirectory $e.DirectoryName; if ($q.WaitForExit(40000)) { "код $($q.ExitCode)" } else { 'не закончил'; Get-Process rundll32 -EA 0 | Stop-Process -Force; $null = $q.WaitForExit(20000); "код $($q.ExitCode)" }; $s1 = Snap; News $s0 $s1; $s0 = $s1 }
  '=== СОС'; foreach ($n in 'kuc2', 'ruc3', 'cas_ruc3', 'ruc2', 'cas_ruc2') { try { Invoke-WebRequest "https://nces.by/wp-content/uploads/certificates/pki/$n.crl" -OutFile "$w\$n.crl" -UseBasicParsing -TimeoutSec 60; $l = [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes("$w\$n.crl")); "$n $((Get-Item "$w\$n.crl").Length) сроки: $(([regex]::Matches($l, '\x17\x0D(\d{12})Z') | Select-Object -First 2 | ForEach-Object { $_.Groups[1].Value }) -join ' ')" } catch { "$n $($_.Exception.Message)" } }
  $ut = 'C:\Program Files (x86)\Avest\AvPCM_nces\AvCmUt6.exe'; if (Test-Path $ut) { $q = Start-Process $ut '-C', "$w\ruc3.crl" -PassThru; if (-not $q.WaitForExit(20000)) { Shot 'avcmut'; $q.Kill() }; "AvCmUt6 код $($q.ExitCode)"; $s1 = Snap; News $s0 $s1; $s0 = $s1; $q = Start-Process 'C:\Program Files (x86)\Avest\AvPCM_nces\MngCert.exe' "`"$w\kuc2.crl`"", '/importcrl', '/silentrun' -PassThru; if (-not $q.WaitForExit(20000)) { Shot 'mngcert'; $q.Kill() }; "MngCert код $($q.ExitCode)"; $s1 = Snap; News $s0 $s1; $s0 = $s1 }
  certutil -user -addstore CA "$w\cas_ruc3.crl"; $s1 = Snap; News $s0 $s1; foreach ($c in Get-ChildItem "$dir\data\*.cer") { $x = New-Object Security.Cryptography.X509Certificates.X509Certificate2 $c.FullName; "$($c.Name) | $($x.Subject) | издал $($x.Issuer) | $($x.NotBefore) .. $($x.NotAfter) | $($x.SignatureAlgorithm.Value)" }
  foreach ($k in $s1.crl | Where-Object { $_ -match 'CRLs' }) { $l = [Text.Encoding]::GetEncoding(28591).GetString((Get-Item "Registry::$k").GetValue('Blob')); "$k $($l.Length) $(([regex]::Matches($l, '\x17\x0D(\d{12})Z') | Select-Object -First 2 | ForEach-Object { $_.Groups[1].Value }) -join ' ')" } } }
