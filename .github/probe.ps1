[Console]::OutputEncoding = [Text.Encoding]::UTF8; $env:DIAG_TEST = 1; . "$PSScriptRoot\..\tools.ps1"; $ErrorActionPreference = 'Continue'; $null = New-Item "$env:RUNNER_TEMP\shots" -ItemType Directory -Force
function Shot($n) { Add-Type -A System.Windows.Forms, System.Drawing; $b = [Windows.Forms.Screen]::PrimaryScreen.Bounds; $i = New-Object Drawing.Bitmap $b.Width, $b.Height; ([Drawing.Graphics]::FromImage($i)).CopyFromScreen(0, 0, 0, 0, $b.Size); $i.Save("$env:RUNNER_TEMP\shots\$n.png") }
'--- .NET'; (Get-Exposure ((Get-Threats) | ConvertFrom-Json)).Net | ConvertTo-Json
'--- режим IE'; $a = [pscustomobject]@{ On = $true }; & $Tools['portal-ie'] | Out-Null
$x = [IO.File]::ReadAllText($SiteFile) -replace 'edo\.bcse\.by', 'example.com' -replace 'version="\d+"', 'version="77"'; [IO.File]::WriteAllText($SiteFile, $x)
$e = "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"; Get-Process msedge -EA 0 | Stop-Process -Force
function Who { "    IE: $((Get-CimInstance Win32_Process | Where-Object Name -match 'iexplore|ielowutil' | ForEach-Object { "$($_.Name) $("$($_.CommandLine)".Substring(0, [math]::Min(200, "$($_.CommandLine)".Length)))" }) -join ' || ')" }
Start-Process $e '--no-first-run', '--no-default-browser-check', '--start-maximized', 'edge://compat/enterprise'; Start-Sleep 25; Shot 'ie-1-list'; Who
Start-Process $e 'https://example.com/'; Start-Sleep 12; Shot 'ie-2-page'; Who
Start-Process $e 'edge://compat/iediagnostic'; Start-Sleep 10; Shot 'ie-3-diag'; Who
Start-Process $e 'edge://policy'; Start-Sleep 8; Shot 'ie-4-policy'
Get-Process msedge | Group-Object SessionId | ForEach-Object { "Edge: сеанс $($_.Name), процессов $($_.Count)" }; "$(whoami /groups | Select-String 'Mandatory Label')"
