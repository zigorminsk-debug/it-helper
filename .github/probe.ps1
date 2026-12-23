[Console]::OutputEncoding = [Text.Encoding]::UTF8; $ErrorActionPreference = 'Continue'
'--- DISM: что остаётся во временной папке после остановки'
foreach ($wait in 3, 8, 20) {
    $dir = "$env:RUNNER_TEMP\it-csl-helper-$wait"; $null = New-Item $dir -ItemType Directory -Force; $env:TEMP = $env:TMP = $dir
    $p = Start-Process dism.exe '/online /cleanup-image /restorehealth' -PassThru -WindowStyle Hidden; Start-Sleep $wait
    "== через $wait с: DismHost $((Get-CimInstance Win32_Process -Filter "Name='DismHost.exe'" | ForEach-Object { "$($_.ProcessId) от $($_.ParentProcessId) $($_.ExecutablePath)" }) -join '; ')"
    $all = @(Get-ChildItem $dir -Recurse -Force); "   файлов: $($all.Count), виды: $(($all | Group-Object Attributes | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join '; ')"
    $all | Where-Object { "$($_.Attributes)" -match 'ReadOnly' } | Select-Object -First 5 | ForEach-Object { "   только чтение: $($_.FullName)" }
    if (-not $p.HasExited) { $p.Kill() }; $clock = [Diagnostics.Stopwatch]::StartNew(); $said = ''
    Start-Sleep -Milliseconds 300; "   после остановки: $((Get-Process DismHost -EA 0 | ForEach-Object Path) -join '; ')"
    Get-Process DismHost -EA 0 | Where-Object Path -like "$dir*" | Stop-Process -Force
    foreach ($i in 1..240) {
        try { [IO.Directory]::Delete($dir, $true); "   удалена через $([math]::Round($clock.Elapsed.TotalSeconds, 1)) с"; break }
        catch { $m = "$($_.Exception.InnerException.GetType().Name): $($_.Exception.InnerException.Message)"; if ($m -ne $said) { $said = $m; "   $([math]::Round($clock.Elapsed.TotalSeconds, 1)) с: $m" }; Start-Sleep -Milliseconds 250 }
    }
    if (Test-Path $dir) { "   ОСТАЛАСЬ: $((Get-ChildItem $dir -Recurse -Force | Select-Object -First 8 | ForEach-Object { "$($_.FullName) $($_.Attributes)" }) -join '; ')" }
}
