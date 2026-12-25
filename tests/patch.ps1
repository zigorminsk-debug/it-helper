# Ставит на давно не обновлявшуюся Windows заплатки, которые назвала программа, и смотрит, закрылись ли уязвимости.
# На машинах GitHub все обновления уже стоят, поэтому тест работает в виртуальной машине: get, перезагрузка, after. У Windows 10 ещё paid, перезагрузка, rolled: заплатка, на которую нет продления ESU.
param([Parameter(Mandatory)][ValidateSet('get', 'after', 'paid', 'rolled')][string]$Part)
if (-not $env:CI) { throw 'Тест обновляет Windows. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'; $failed = 0; $toolsFile = "$(Split-Path $PSScriptRoot)\tools.ps1"; . "$PSScriptRoot\use.ps1"
trap { "СБОЙ    $Part прервалась на строке $($_.InvocationInfo.ScriptLineNumber): $_"; exit 1 }
function Show-State {
    Use updates; $script:x = $data.Open; $script:holes = @($x.Cve | Where-Object Open); if (-not $x) { throw "сверки нет: $said $bad" }
    "        $($data.System), сборка $($x.System), открыто $($holes.Count) из $(@($x.Cve).Count): $((@($holes.Id) | Select-Object -First 12) -join ', ')"
    "        Windows: $($x.Last | ConvertTo-Json -Compress); конец поддержки: $($x.End | ConvertTo-Json -Compress); .NET: $($x.Net | ConvertTo-Json -Compress); ждёт перезагрузки: $($data.Restart); таблица свежая: $($data.Fresh) $($data.Why)"
}
$note = 'C:\vm\patch.txt'; $build = [Environment]::OSVersion.Version.Build; $old = $build -eq 19045
if ($Part -in 'after', 'rolled') {   # после перезагрузки Windows ещё минуты ставит то, что поставила: ждём, пока доделает
    for ($i = 0; $i -lt 20; $i++) { Use updates; if (-not $data.Restart) { break }; Start-Sleep 30 }
}
Show-State

switch ($Part) {
    'get' {
        Want 'видно, чего не хватает' ($x.Known -and -not $x.Last.Have -and $holes.Count -gt 5) "открыто $($holes.Count)"
        Want 'отдельный стек обслуживания нужен только Server 2016' ([bool]$x.Last.Stack -eq ($build -eq 14393)) "$($x.Last.Stack)"
        Want 'Windows 10: названа последняя заплатка для всех' (-not $old -or $x.End.Free.Kb -eq 'KB5066791') "$($x.End | ConvertTo-Json -Compress)"
        $kb = if ($old) { $x.End.Free.Kb } else { $x.Last.Kb }; $net = if ($x.Net.Open -and -not $old) { $x.Net.Kb }; Set-Content $note "$($holes.Count)"
        Use 'update-get' @{ Name = $kb }; "        $said $bad"; Want "заплатка Windows, $kb" ($said -match "$kb поставлено\. Перезагрузите" -and -not $bad) "$said $bad"
        if ($net) { Use 'update-get' @{ Name = $net }; "        $said $bad"; Want "заплатка .NET Framework, $net" ($said -match "$net (поставлено|уже стоит)" -and -not $bad) "$said $bad" }
        Show-State; Want 'до перезагрузки сказано, что она нужна' $data.Restart
    }
    'after' {
        "        загрузилась $((Get-CimInstance Win32_OperatingSystem).LastBootUpTime)"; Get-HotFix | ForEach-Object { "        $($_.HotFixID) от $($_.InstalledOn)" }
        if ($old) { Want 'Windows 10: последняя заплатка для всех стоит' ($x.System -eq '19045.6456' -and -not $x.End.Free) "$($x.System) $($x.End | ConvertTo-Json -Compress)" }
        else {
            Want 'все уязвимости Windows закрыты' ($x.Last.Have -and -not $holes) "было $(Get-Content $note), осталось $($holes.Count): $($holes.Id -join ', ')"; Want 'уязвимости .NET Framework закрыты' (-not $x.Net.Open) "$($x.Net | ConvertTo-Json -Compress)"
            Use 'update-get' @{ Name = $x.Last.Kb }; Want 'второй раз не ставит' ("$said $bad" -match 'уже стоит') "$said $bad"
        }
        Want 'перезагрузка больше не нужна' (-not $data.Restart) "$($data.Restart)"
    }
    'paid' { Use 'update-get' @{ Name = $x.Last.Kb }; "        $said $bad"; Want 'без продления ESU заплатку Windows либо не берёт, либо просит перезагрузку' ($bad -match 'ESU' -or $said -match 'Перезагрузите') "$said $bad" }
    'rolled' {   # обычная Windows 10 её отменяет, а пробная Enterprise оставила. Программа должна верно понять и то, и другое
        Want 'откатила — продления нет, оставила — значит, заплатки сюда ставятся' ($(if ($x.System -eq '19045.6456') { $x.End.Paid } else { $x.Last.Have -and -not $x.End })) "$($x.System) $($x.End | ConvertTo-Json -Compress)"
    }
}
Get-WinEvent -LogName Setup -MaxEvents 14 -ErrorAction SilentlyContinue | ForEach-Object { "        $($_.TimeCreated.ToString('HH:mm:ss')) $($_.Id) $($_.Message)" }
"Сбоев: $failed"; exit [int]($failed -gt 0)
