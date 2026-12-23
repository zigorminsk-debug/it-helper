[Console]::OutputEncoding = [Text.Encoding]::UTF8; $root = "$PSScriptRoot\.."
powershell -NoProfile -ExecutionPolicy Bypass -File "$root\build.ps1" -Number 4
# Снимки для README: сервер сломан нарочно
$t = [IO.File]::ReadAllText("$root\tests\test.ps1"); $i = $t.IndexOf('Set-Content "$env:TEMP\dp.txt" "create vdisk'); $j = $t.IndexOf('} catch { "        Storage Spaces:', $i); $j = $t.IndexOf("`n", $j)
$ErrorActionPreference = 'Stop'; $isPC = $false; . ([scriptblock]::Create($t.Substring($i, $j - $i))); $ErrorActionPreference = 'Continue'
Get-VirtualDisk | Format-Table FriendlyName, HealthStatus, OperationalStatus | Out-String
$cv = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; Set-ItemProperty $cv UBR 32690 -Type DWord
$x = 'C:\Windows\System32\drivers\etc\hosts'; Add-Content $x "`r`n10.0.0.5 portal.corp.local"
$a = [IO.File]::ReadAllText("$root\tests\app.ps1"); $i = $a.IndexOf("'── Подготовка'")
$param = @{ Exe = "$root\dist\it-csl-helper.exe"; Shots = "$env:RUNNER_TEMP\shots" }
. ([scriptblock]::Create($a.Substring(0, $i).Replace('trap {', 'if ($false) {').Replace('$PSScriptRoot\..', $root))) @param
$null = sc.exe create diagtest binPath= C:\none.exe start= auto DisplayName= 'Учёт рабочего времени'
$ErrorActionPreference = 'Continue'
Part 'Снимки' {
    Click 'local'; $text = Wait-Result; Shot 'readme-1-result'; $text
    Click 'tab-updates'; $null = Wait-For 'сверка' { (Read-Page) -match 'Чем закрыть' } 90; Shot 'readme-2-updates'; Read-Page
    Click 'tab-print'; $null = Wait-For 'страница печати' { Test-Part 'printers-drop' } 90; Shot 'readme-3-print'
    Click 'tab-portals'; $null = Wait-For 'порталы' { (Read-Page) -match 'Что проверено' } 120; Shot 'readme-4-portals'
}
