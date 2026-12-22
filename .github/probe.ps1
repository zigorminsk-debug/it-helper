$t = Get-Content "$PSScriptRoot\..\tests\app.ps1" -Raw -Encoding UTF8
$Exe = (Resolve-Path "$PSScriptRoot\..\dist\it-helper.exe").ProviderPath; $Shots = "$env:RUNNER_TEMP\shots"; $failed = 0; $ErrorActionPreference = 'Stop'
. ([scriptblock]::Create($t.Substring($t.IndexOf('Add-Type -AssemblyName'), $t.IndexOf("'── Подготовка'") - $t.IndexOf('Add-Type -AssemblyName'))))
Part 'Этот компьютер' {
    Click 'local'; Start-Sleep 12; Shot 'a-progress'; $text = Wait-Result; Shot 'a-result'; $text
    Invoke-Page "[].forEach.call(document.querySelectorAll('.fold > button'), function (b) { b.click(); }); document.getElementById('scroll').scrollTop = 99999"; Start-Sleep 1; Shot 'a-folds'
}
Part 'SSH' {
    Type-In 'names' "localhost\nnohost.invalid\n$env:USERNAME@localhost\nroot@nohost.invalid"
    Click 'fleet'; Start-Sleep 12; Shot 'b-progress'; $text = Wait-Result; Shot 'b-summary'; $text
    Click-Text "$env:USERNAME@localhost"; $null = Wait-For 'страница машины' { Test-Part 'back' }; Shot 'b-linux'; Read-Page
    Click 'console'; Start-Sleep 3; Get-Child 'ssh ' | ForEach-Object { "SSH: $($_.CommandLine)" }
    Get-Process cmd, ssh -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}
Part 'История' { Invoke-Page "document.getElementById('history').scrollIntoView()"; Start-Sleep 1; Shot 'c-history' }
