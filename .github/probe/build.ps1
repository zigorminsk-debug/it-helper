$c = [Diagnostics.Stopwatch]::StartNew(); powershell -NoProfile -ExecutionPolicy Bypass -File C:\it-helper\build.ps1; "сборка: код $LASTEXITCODE, $([int]$c.Elapsed.TotalSeconds) с"; Get-ChildItem C:\it-helper\dist | ForEach-Object { "$($_.Name) $($_.Length)" }
exit 0
