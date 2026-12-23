[Console]::OutputEncoding = [Text.Encoding]::UTF8; $env:DIAG_TEST = 1; . "$PSScriptRoot\..\diag.ps1"; $ErrorActionPreference = 'Stop'
$c = [Diagnostics.Stopwatch]::StartNew(); $t = Get-Threats; "таблица: $($t.Length) знаков, $([math]::Round($c.Elapsed.TotalSeconds, 1)) с"
[IO.File]::WriteAllText("$env:RUNNER_TEMP\table.json", $t)
$c.Restart(); $x = Get-Exposure ($t | ConvertFrom-Json); "разбор: $([math]::Round($c.Elapsed.TotalSeconds, 1)) с"; $x | ConvertTo-Json -Depth 5
$c.Restart(); $y = Get-Table; "повторно: fresh=$($y.Fresh) $($y.Why) $([math]::Round($c.Elapsed.TotalSeconds, 1)) с"
"Test-Fixed: $(@((Test-Fixed '7.12.0' '7.13'), (Test-Fixed '26.06' '24.09'), (Test-Fixed '8.3.10' '8.2.35 8.3.36 8.4.27 8.5.12'), (Test-Fixed '8.1.30' '8.2.35 8.3.36 8.4.27 8.5.12'), (Test-Fixed '128.9' '115.16.1 128.3.1 131.0.2'), (Test-Fixed '12.6.0' '12.5.4 13.0.5'), (Test-Fixed '130.0' '115.16.1 128.3.1 131.0.2'), (Test-Fixed '24.001.30300' '24.001.30362 26.001.21411')) -join ' ') (ждём False True False False True True False False)"
# Поддельные Exchange, SharePoint, Office и старые программы
$null = New-Item 'HKLM:\SOFTWARE\Microsoft\ExchangeServer\v15\Setup' -Force; Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\ExchangeServer\v15\Setup' MsiInstallPath 'C:\ex'; $null = New-Item C:\ex\bin -ItemType Directory -Force
$sp = "$env:CommonProgramFiles\Microsoft Shared\Web Server Extensions\16\ISAPI"; $null = New-Item $sp -ItemType Directory -Force
Add-Type -TypeDefinition '[assembly: System.Reflection.AssemblyFileVersion("15.2.2562.20")] public class E1 { public static void Main() {} }' -OutputAssembly C:\ex\bin\ExSetup.exe -OutputType ConsoleApplication
Add-Type -TypeDefinition '[assembly: System.Reflection.AssemblyFileVersion("16.0.10417.20128")] public class S1 { }' -OutputAssembly "$sp\Microsoft.SharePoint.dll"
$ck = 'HKLM:\SOFTWARE\Microsoft\Office\ClickToRun\Configuration'; $null = New-Item $ck -Force; Set-ItemProperty $ck VersionToReport '16.0.20326.20100'; Set-ItemProperty $ck UpdateChannel 'http://officecdn.microsoft.com/pr/492350f6-3a01-4f97-b9c0-c7c6ddf67d60'
foreach ($o in @('WinRAR 7.10 (64-bit)', '7.10.0'), @('Mozilla Firefox (x64 ru)', '130.0'), @('Mozilla Firefox ESR (x64 ru)', '140.6.0'), @('Notepad++ (64-bit x64)', '8.8.9'), @('Adobe Acrobat Reader - Russian', '24.001.30300')) { $k = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\t$($o[1])"; $null = New-Item $k -Force; Set-ItemProperty $k DisplayName $o[0]; Set-ItemProperty $k DisplayVersion $o[1] }
$cv = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; $was = (Get-ItemProperty $cv).UBR; Set-ItemProperty $cv UBR 1000 -Type DWord
try { $o = Invoke-Diagnosis 1 1; $o.Findings | Where-Object Key -like 'cve*' | ConvertTo-Json -Depth 4; "пропущено: $($o.Skipped -join ' | ')" } finally { Set-ItemProperty $cv UBR $was -Type DWord }
