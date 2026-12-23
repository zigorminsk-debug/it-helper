[Console]::OutputEncoding = [Text.Encoding]::UTF8; $env:DIAG_TEST = 1; . "$PSScriptRoot\..\tools.ps1"; $ErrorActionPreference = 'Continue'
'--- списки отозванных сертификатов'
foreach ($l in 'kuc', 'ruc', 'cas_ruc') {
    $f = "$env:RUNNER_TEMP\$l.crl"; try { Save-Web "https://nces.by/wp-content/uploads/certificates/pki/$l.crl" $f 0 0 } catch { "$l не скачался: $(Get-Reason $_)"; continue }
    $b = [IO.File]::ReadAllBytes($f); "$l $($b.Length) байт, до $(Read-CrlEnd $b)"; "   " + (($b[0..259] | ForEach-Object { '{0:x2}' -f $_ }) -join '')
    $c = certutil.exe -addstore CA $f 2>&1 | Out-String; $LASTEXITCODE; $c.Trim()
}
foreach ($k in 'HKLM:\SOFTWARE\Microsoft\SystemCertificates\CA\CRLs', 'HKLM:\SOFTWARE\Microsoft\SystemCertificates\CA\Certificates', 'HKCU:\SOFTWARE\Microsoft\SystemCertificates\CA\CRLs') { "$k"; Get-ChildItem $k -EA 0 | ForEach-Object { $v = [byte[]]$_.GetValue('Blob'); "   $($_.PSChildName) $($v.Length): $((($v | Select-Object -First 90) | ForEach-Object { '{0:x2}' -f $_ }) -join '')" } }
$r = @(Read-Store 'HKLM:' 'CA\CRLs'); "Read-Store: $($r.Count)"; foreach ($x in $r) { "   $($x.GetType().Name) $($x.Length)  utf8: $([Text.Encoding]::UTF8.GetString($x, 0, [math]::Min(600, $x.Length)) -match 'Республиканский') до $(Read-CrlEnd $x)" }
'--- время запуска'
$env:DIAG_TEST = $null; $env:DIAG_FILE = "$PSScriptRoot\..\tools.ps1"; $env:DIAG_WITH = '{"Name":"a b"}'
function Clock($What) { $s = [Diagnostics.Stopwatch]::StartNew(); $null = powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command '$a = @{ Do = "net-host"; With = $env:DIAG_WITH }; & $env:DIAG_FILE @a' 2>&1; "   $([math]::Round($s.Elapsed.TotalSeconds, 1)) с  $What" }
Clock 'до изменений'; Clock 'ещё раз'
$u = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\x1'; $null = New-Item $u -Force; Set-ItemProperty $u DisplayName 'x'; Clock 'запись о программе'
$ca = New-SelfSignedCertificate -Subject 'CN=Республиканский удостоверяющий центр ГосСУОК' -KeyUsage CertSign, CRLSign -CertStoreLocation Cert:\CurrentUser\My; Clock 'сертификат'
Add-Content "$env:windir\System32\drivers\etc\hosts" "`r`n127.0.0.1 esiful.gov.by"; Clock 'hosts'
$null = tzutil /s 'Belarus Standard Time'; Clock 'часовой пояс'; Clock 'ещё раз'
$port = New-Object Net.Sockets.TcpListener ([Net.IPAddress]'127.0.0.1'), 8084; $port.Start(); Clock 'порт 8084'; $port.Stop()
'--- время частей портала'
$s = [Diagnostics.Stopwatch]::StartNew(); $env:DIAG_WITH = '{}'
powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command '$a = @{ Do = "portals"; With = $env:DIAG_WITH }; & $env:DIAG_FILE @a' 2>&1 | ForEach-Object { "   $([math]::Round($s.Elapsed.TotalSeconds, 1)) с $("$_".Substring(0, [math]::Min(100, "$_".Length)))" }; "   $([math]::Round($s.Elapsed.TotalSeconds, 1)) с конец"
