# Ставит на давно не обновлявшуюся Windows заплатки, которые назвала программа, и смотрит, закрылись ли уязвимости.
# На машинах GitHub все обновления уже стоят, поэтому тест работает в виртуальной машине: get, перезагрузка, after.
param([Parameter(Mandatory)][ValidateSet('get', 'after')][string]$Part)
if (-not $env:CI) { throw 'Тест обновляет Windows. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'; $failed = 0; $toolsFile = "$(Split-Path $PSScriptRoot)\tools.ps1"; . "$PSScriptRoot\use.ps1"
trap { "СБОЙ    $Part прервалась на строке $($_.InvocationInfo.ScriptLineNumber): $_"; exit 1 }
function Show-State {
    Use updates; $script:x = $data.Open; $script:holes = @($x.Cve | Where-Object Open); if (-not $x) { throw "сверки нет: $said $bad" }
    "        $($data.System), сборка $($x.System), нужна $($x.Last.Kb) ($($x.Last.Build)) от $($x.Last.Day), стоит: $($x.Last.Have), поддержка кончилась: $($x.End.Day), таблица свежая: $($data.Fresh) $($data.Why)"
    "        открыто $($holes.Count) из $(@($x.Cve).Count): $((@($holes.Id) | Select-Object -First 12) -join ', '); .NET: $($x.Net | ConvertTo-Json -Compress); ждёт перезагрузки: $($data.Restart)"
}
$note = 'C:\vm\patch.txt'; $old = [Environment]::OSVersion.Version.Build -eq 19045   # Windows 10 без продления ESU: заплатка должна откатиться, и программа говорит об этом заранее

if ($Part -eq 'get') {
    Show-State; Want 'видно, чего не хватает' ($x.Known -and -not $x.Last.Have -and $holes.Count -gt 20 -and [bool]$x.End -eq $old) "открыто $($holes.Count), конец поддержки $($x.End.Day)"
    $cve = $holes.Count; $win = $x.Last.Kb; $net = if ($x.Net.Open) { $x.Net.Kb }; Set-Content $note "$cve"
    Use 'update-get' @{ Name = $win }; $asked = $said -match 'поставлено\. Перезагрузите'; "        Windows: $said $bad"
    if ($old) { Want 'без ESU заплатку либо не берёт сразу, либо просит перезагрузку' ($asked -or $bad -match '0x8') "$said $bad" } else { Want "заплатка Windows, $win" ($asked -and -not $bad) "$said $bad" }
    if ($net) { Use 'update-get' @{ Name = $net }; Want "заплатка .NET Framework, $net" ($said -match 'поставлено' -and -not $bad) "$said $bad" }
    Show-State; Want 'до перезагрузки сказано, что она нужна' $data.Restart
} else {
    Show-State; "        загрузилась $((Get-CimInstance Win32_OperatingSystem).LastBootUpTime)"; Get-HotFix | ForEach-Object { "        $($_.HotFixID) от $($_.InstalledOn)" }
    if ($old) { Want 'без ESU Windows откатила заплатку, и это предсказано' (-not $x.Last.Have -and $x.End.Paid) "$($x.Last | ConvertTo-Json -Compress) $($x.End | ConvertTo-Json -Compress)" }
    else { Want 'все уязвимости Windows закрыты' ($x.Last.Have -and -not $holes) "было $(Get-Content $note), осталось $($holes.Count): $($holes.Id -join ', '); $($x.Last | ConvertTo-Json -Compress)"; Want 'перезагрузка больше не нужна' (-not $data.Restart) }
    Want 'уязвимости .NET Framework закрыты' (-not $x.Net.Open) "$($x.Net | ConvertTo-Json -Compress)"
    if (-not $old) { Use 'update-get' @{ Name = $x.Last.Kb }; Want 'второй раз не ставит' ($said -match 'уже стоит' -or $bad -match 'уже стоит') "$said $bad" }
}
Get-WinEvent -LogName Setup -MaxEvents 14 -ErrorAction SilentlyContinue | ForEach-Object { "        $($_.TimeCreated.ToString('HH:mm:ss')) $($_.Id) $($_.Message)" }
"Сбоев: $failed"; exit [int]($failed -gt 0)
