param([int]$Id, [string]$Shot, [switch]$Link)
$t = Get-Content "$PSScriptRoot\..\tests\app.ps1" -Raw -Encoding UTF8
Add-Type -AssemblyName System.Drawing
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition ([regex]::Match($t, "(?s)@'\r?\n(.*?)\r?\n'@").Groups[1].Value)
$null = New-Item (Split-Path $Shot) -ItemType Directory -Force
$h = (Get-Process -Id $Id).MainWindowHandle; "окно $h"
[Page]::Shot($h, $Shot)
$d = [Page]::Document($h); "страница: $([Page]::Call([Page]::Call($d, 'body'), 'innerText') -replace '\s+', ' ')"; "режим документа: $([Page]::Call($d, 'documentMode'))"
if ($Link) {
    $w = [Page]::Call($d, 'parentWindow'); $null = [Page]::Call($w, 'setTimeout', "document.getElementById('build').click()", 0); Start-Sleep 10
    Get-CimInstance Win32_Process | Where-Object { $_.CreationDate -gt (Get-Date).AddSeconds(-11) } | ForEach-Object { "новый процесс: $($_.Name) $($_.CommandLine)" }
    Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -match 'it-helper/releases' } | ForEach-Object { $o = Invoke-CimMethod $_ GetOwner; "ссылка: $($_.Name) (родитель $((Get-Process -Id $_.ParentProcessId -EA 0).Name)): $($_.CommandLine)" }
}
