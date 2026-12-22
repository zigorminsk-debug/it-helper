param([int]$Id, [string]$Shot, [switch]$Link)
$t = Get-Content "$PSScriptRoot\..\tests\app.ps1" -Raw -Encoding UTF8
Add-Type -AssemblyName System.Drawing
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition ([regex]::Match($t, "(?s)@'\r?\n(.*?)\r?\n'@").Groups[1].Value)
$null = New-Item (Split-Path $Shot) -ItemType Directory -Force
$h = (Get-Process -Id $Id).MainWindowHandle; "окно $h"
[Page]::Shot($h, $Shot)
$d = [Page]::Document($h); "страница: $([Page]::Call([Page]::Call($d, 'body'), 'innerText') -replace '\s+', ' ')"; "режим документа: $([Page]::Call($d, 'documentMode'))"
if ($Link) {
    function New-Ones($What) { Start-Sleep 8; Get-CimInstance Win32_Process | Where-Object { $_.CreationDate -gt $script:from -and $_.ProcessId -ne $PID } | ForEach-Object { "  $What -> $($_.Name) $("$($_.CommandLine)".Substring(0, [math]::Min(200, "$($_.CommandLine)".Length)))" } }
    $w = [Page]::Call($d, 'parentWindow')
    $script:from = Get-Date; $null = [Page]::Call($w, 'setTimeout', "document.getElementById('build').click()", 0); New-Ones 'щелчок'
    $script:from = Get-Date; Start-Process explorer.exe '"https://example.com/?a=1&b=2,3"'; New-Ones 'explorer'
    $script:from = Get-Date; try { Start-Process 'https://example.com/direct' } catch { "$_" }; New-Ones 'напрямую'
    "https: $((Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice' -EA 0).ProgId)"
}
