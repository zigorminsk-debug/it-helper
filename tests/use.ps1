# Общее для тестов tools.ps1: итог проверки и запуск инструмента так, как его запускает программа.
function Want([string]$Name, $Ok, [string]$Detail) { if ($Ok) { "  ок    $Name" } else { $script:failed++; "СБОЙ    $Name$(if ($Detail) { ": $Detail" })"; if ($env:GITHUB_ACTIONS) { "::error::${Name}: $($Detail -replace '\s+', ' ')" } } }
function Use([string]$Name, $Arguments) {
    # Отдельный процесс со своей консолью: в ней кодировка Windows, на русской это 866. Ответ — строки JSON. В $said весь текст, в $data результат, в $bad ошибка.
    $script:said = ''; $script:data = $null; $script:bad = ''; $clock = [Diagnostics.Stopwatch]::StartNew()
    $i = New-Object Diagnostics.ProcessStartInfo "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe", '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$a = @{ Do = $env:DIAG_DO; With = $env:DIAG_WITH }; & $env:DIAG_FILE @a"'
    $i.UseShellExecute = $false; $i.CreateNoWindow = $i.RedirectStandardOutput = $i.RedirectStandardError = $true; $i.StandardOutputEncoding = [Text.Encoding]::UTF8
    $i.EnvironmentVariables['DIAG_DO'] = $Name; $i.EnvironmentVariables['DIAG_FILE'] = $toolsFile; $i.EnvironmentVariables['DIAG_WITH'] = ConvertTo-Json -InputObject $(if ($Arguments) { $Arguments } else { @{} }) -Compress
    $p = [Diagnostics.Process]::Start($i); $errors = $p.StandardError.ReadToEndAsync()
    while ($null -ne ($l = $p.StandardOutput.ReadLine())) {
        if ($l -notmatch '^\{') { $script:bad += "$l "; continue }
        $m = ConvertFrom-Json $l; if ($null -ne $m.Text) { $script:said += "$($m.Text)`n" }; if ($m.Data) { $script:data = $m.Data }; if ($m.Error) { $script:bad += $m.Error }
    }
    $p.WaitForExit(); $script:bad += $errors.Result.Trim()
    "── $Name, $([math]::Round($clock.Elapsed.TotalSeconds)) с$(if ($bad) { ", ОШИБКА: $bad" })"; ($said.Trim() -split "`n" | Select-Object -First 40 | ForEach-Object { "        $_" })
}
