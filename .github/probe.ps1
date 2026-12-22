param([int]$Id, [string]$Shot, [switch]$Link)
$t = Get-Content "$PSScriptRoot\..\tests\app.ps1" -Raw -Encoding UTF8
Add-Type -AssemblyName System.Drawing
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition ([regex]::Match($t, "(?s)@'\r?\n(.*?)\r?\n'@").Groups[1].Value)
$null = New-Item (Split-Path $Shot) -ItemType Directory -Force
$h = (Get-Process -Id $Id).MainWindowHandle; "окно $h"
[Page]::Shot($h, $Shot)
$d = [Page]::Document($h); "страница: $([Page]::Call([Page]::Call($d, 'body'), 'innerText') -replace '\s+', ' ')"; "режим документа: $([Page]::Call($d, 'documentMode'))"
if ($Link) {
    Add-Type -Namespace N -Name M -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y); [DllImport("user32.dll")] public static extern void mouse_event(uint f, int x, int y, int d, IntPtr e); [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int t, uint flags);'
    function New-Ones($What) { Start-Sleep 8; "  ${What}:"; Get-Content "$env:TEMP\nav.txt" -EA 0; Remove-Item "$env:TEMP\nav.txt" -EA 0; Get-CimInstance Win32_Process | Where-Object { $_.CreationDate -gt $script:from -and $_.ProcessId -ne $PID -and $_.CommandLine -notmatch '--type=' } | ForEach-Object { "      процесс $($_.Name) $($_.CommandLine)" } }
    $w = [Page]::Call($d, 'parentWindow'); $script:from = Get-Date; New-Ones 'до щелчка'
    $script:from = Get-Date; $null = [Page]::Call($w, 'setTimeout', "document.getElementById('build').click()", 0); New-Ones 'click()'
    $script:from = Get-Date; $null = [Page]::Call($w, 'setTimeout', "location.href = 'https://example.com/b'", 0); New-Ones 'location'
    $null = [N.M]::SetWindowPos($h, [IntPtr]-1, 0, 0, 0, 0, 3); $null = [N.M]::SetCursorPos(960, 58); Start-Sleep 1; $script:from = Get-Date
    [N.M]::mouse_event(2, 0, 0, 0, [IntPtr]::Zero); [N.M]::mouse_event(4, 0, 0, 0, [IntPtr]::Zero); New-Ones 'мышь'
    [Page]::Shot($h, $Shot)
}
