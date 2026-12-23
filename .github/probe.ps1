[Console]::OutputEncoding = [Text.Encoding]::UTF8; $env:DIAG_TEST = 1; . "$PSScriptRoot\..\diag.ps1"; $ErrorActionPreference = 'Stop'
$c = [Diagnostics.Stopwatch]::StartNew(); $t = Get-Threats; "таблица: $($t.Length) знаков, $([math]::Round($c.Elapsed.TotalSeconds, 1)) с"
[IO.File]::WriteAllText("$env:RUNNER_TEMP\table.json", $t)
$c.Restart(); $x = Get-Exposure ($t | ConvertFrom-Json); "разбор: $([math]::Round($c.Elapsed.TotalSeconds, 1)) с"; $x | ConvertTo-Json -Depth 5
$c.Restart(); $y = Get-Table; "повторно: fresh=$($y.Fresh) $($y.Why) $([math]::Round($c.Elapsed.TotalSeconds, 1)) с"
"Test-Fixed: $(@((Test-Fixed '7.12.0' '7.13'), (Test-Fixed '26.06' '24.09'), (Test-Fixed '8.3.10' '8.2.35 8.3.36 8.4.27 8.5.12'), (Test-Fixed '8.1.30' '8.2.35 8.3.36 8.4.27 8.5.12'), (Test-Fixed '128.9' '115.16.1 128.3.1 131.0.2'), (Test-Fixed '12.6.0' '12.5.4 13.0.5'), (Test-Fixed '130.0' '115.16.1 128.3.1 131.0.2'), (Test-Fixed '24.001.30300' '24.001.30362 26.001.21411')) -join ' ') (ждём False True False False True True False False)"
$cv = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; $was = (Get-ItemProperty $cv).UBR; Set-ItemProperty $cv UBR 1000 -Type DWord
try { $o = Invoke-Diagnosis 1 1; $o.Findings | Where-Object Key -like 'cve*' | ConvertTo-Json -Depth 4; "пропущено: $($o.Skipped -join ' | ')" } finally { Set-ItemProperty $cv UBR $was -Type DWord }
