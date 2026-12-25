# Общее для тестов: итог проверки, запуск инструмента так, как его запускает программа, проверка этого компьютера и ремонт командами из отчёта.
function Want([string]$Name, $Ok, [string]$Detail) { if ($Ok) { "  ок    $Name" } else { $script:failed++; "СБОЙ    $Name$(if ($Detail) { ": $Detail" })"; if ($env:GITHUB_ACTIONS) { "::error::${Name}: $($Detail -replace '\s+', ' ')" } } }
function Use([string]$Name, $Arguments, [string]$As) {
    # Отдельный процесс со своей консолью: в ней кодировка Windows, на русской это 866. Ответ — строки JSON. В $said весь текст, в $data результат, в $bad ошибка.
    # $As — запустить процесс под другой учётной записью: для проверки прав, которые есть у администратора, но не у обычного пользователя.
    $script:said = ''; $script:data = $null; $script:bad = ''; $clock = [Diagnostics.Stopwatch]::StartNew()
    $i = New-Object Diagnostics.ProcessStartInfo "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe", '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$a = @{ Do = $env:DIAG_DO; With = $env:DIAG_WITH }; & $env:DIAG_FILE @a"'
    if ($As) { $i.UserName = $As; $i.Password = (ConvertTo-SecureString 'Csl-Test-Pw26!' -AsPlainText -Force); $i.WorkingDirectory = "$env:SystemDrive\" }   # у другой учётной записи нет переменных родителя и доступа к рабочей директории родителя: передаём параметры прямо в команду
    $i.UseShellExecute = $false; $i.CreateNoWindow = $i.RedirectStandardOutput = $i.RedirectStandardError = $true; $i.StandardOutputEncoding = [Text.Encoding]::UTF8
    $with = ConvertTo-Json -InputObject $(if ($Arguments) { $Arguments } else { @{} }) -Compress
    $i.EnvironmentVariables['DIAG_DO'] = $Name; $i.EnvironmentVariables['DIAG_FILE'] = $toolsFile; $i.EnvironmentVariables['DIAG_WITH'] = $with
    if ($As) {
        $bDo = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Name))
        $bWith = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($with))
        $i.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "$a = @{ Do = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(''$bDo'')); With = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(''$bWith'')) }; & "' + $toolsFile + '" @a"'
    }
    $p = [Diagnostics.Process]::Start($i); $errors = $p.StandardError.ReadToEndAsync()
    while ($null -ne ($l = $p.StandardOutput.ReadLine())) {
        if ($l -notmatch '^\{') { $script:bad += "$l "; continue }
        $m = ConvertFrom-Json $l; if ($null -ne $m.Text) { $script:said += "$($m.Text)`n" }; if ($m.Data) { $script:data = $m.Data }; if ($m.Error) { $script:bad += $m.Error }
    }
    $p.WaitForExit(); $script:bad += $errors.Result.Trim()
    "── $Name, $([math]::Round($clock.Elapsed.TotalSeconds)) с$(if ($bad) { ", ОШИБКА: $bad" })"; ($said.Trim() -split "`n" | Select-Object -First 40 | ForEach-Object { "        $_" })
}
function Test-Here([string[]]$More) {   # проверка, как её запускает специалист. Итог в $r, ключи находок в $keys
    $script:r = "$(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(Split-Path $toolsFile)\diag.ps1" -Json -Seconds 2 @More)" | ConvertFrom-Json; $script:keys = @($r.Findings.Key)
    "        $($r.Host), $($r.OS), $($r.Took) с"
    foreach ($f in $r.Findings) { "        [$($f.Level)] $($f.Key): $($f.Title)$(if ($f.After) { " <- $($f.After)" })"; $f.Seen | ForEach-Object { "            $_" } }
    $r.Skipped | ForEach-Object { "        не проверено: $_" }
}
function Get-Advice([string]$Key, [string]$Like) {   # команды из того шага ремонта, где есть это слово
    foreach ($s in ($r.Findings | Where-Object Key -eq $Key).Fix | Where-Object { $_ -match $Like } | Select-Object -First 1) { ([regex]::Matches($s, '`([^`]+)`') | ForEach-Object { $_.Groups[1].Value }) }
}
function Invoke-Advice([string]$Key, [string]$Like) {
    $all = @(Get-Advice $Key $Like); if (-not $all) { throw "нет совета «$Like» для $Key" }
    foreach ($c in $all) { "        > $c"; $c = $c -replace '\(Get-Credential\)', '$admin'; try { & ([scriptblock]::Create($c)) 2>&1 | ForEach-Object { "          $_" } } catch { "          ОШИБКА $_" } }
}
