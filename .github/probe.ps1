$t = Get-Content "$PSScriptRoot\..\tests\app.ps1" -Raw -Encoding UTF8
$Exe = (Resolve-Path "$PSScriptRoot\..\dist\it-helper.exe").ProviderPath; $Shots = "$env:RUNNER_TEMP\shots"; $failed = 0; $ErrorActionPreference = 'Stop'
. ([scriptblock]::Create($t.Substring($t.IndexOf('Add-Type -AssemblyName'), $t.IndexOf("'── Подготовка'") - $t.IndexOf('Add-Type -AssemblyName'))))
wevtutil.exe el | ForEach-Object { wevtutil.exe cl "$_" 2>$null }
Part 'Этот компьютер' {
    Click 'local'; Start-Sleep 18; Shot 'a-progress'; $text = Wait-Result; Shot 'a-result'; $text
    Invoke-Page "document.getElementById('f1').scrollIntoView()"; Start-Sleep 1; Shot 'a-first'
    Invoke-Page "document.getElementById('f3').scrollIntoView()"; Start-Sleep 1; Shot 'a-third'
}
