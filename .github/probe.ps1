$root = Split-Path $PSScriptRoot; $t = Get-Content "$root\tests\app.ps1" -Raw -Encoding UTF8
$Exe = "$root\dist\it-helper.exe"; $Shots = "$env:RUNNER_TEMP\shots"; $failed = 0; $ErrorActionPreference = 'Stop'
. ([scriptblock]::Create($t.Substring($t.IndexOf('Add-Type -AssemblyName'), $t.IndexOf("'── Подготовка'") - $t.IndexOf('Add-Type -AssemblyName'))))
wevtutil.exe el | ForEach-Object { $null = cmd /c "wevtutil.exe cl ""$_"" 2>nul" }; "журналы очищены"
Part 'Этот компьютер' {
    Click 'local'; Start-Sleep 8; Shot 'a-progress8'; Start-Sleep 12; Shot 'a-progress20'; $text = Wait-Result; Shot 'a-result'; $text
    Invoke-Page "document.getElementById('f1').scrollIntoView()"; Start-Sleep 1; Shot 'a-first'
}
$cs = "$root\app\app.cs"; [IO.File]::WriteAllText($cs, [IO.File]::ReadAllText($cs).Replace('scale = g.DpiX / 96', 'scale = 1.5f'))
powershell -NoProfile -ExecutionPolicy Bypass -File "$root\build.ps1" -Number 1 -Out "$root\dist150"; $Exe = "$root\dist150\it-helper.exe"
Part 'Масштаб 150%' {
    Invoke-Page "document.querySelectorAll('.history button')[0].click()"; $null = Wait-Result; Shot 'b-zoom'
    [Page]::Call([Page]::Call([Page]::Document($main), 'parentWindow'), 'eval', "'ширина ' + document.documentElement.clientWidth + ', шапка ' + document.getElementsByTagName('header')[0].offsetHeight + ', IE ' + document.documentMode")
}
"Сбоев: $failed"
