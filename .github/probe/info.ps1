$ErrorActionPreference = 'Continue'
$cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; "$($cv.ProductName) | $($cv.EditionID) | $($cv.InstallationType) | $($cv.DisplayVersion) $($cv.ReleaseId) | $($cv.CurrentBuildNumber).$($cv.UBR)"
"культура $((Get-Culture).Name), язык $((Get-UICulture).Name), OEM $([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage), PowerShell $($PSVersionTable.PSVersion), .NET $((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full').Release), TLS $([Net.ServicePointManager]::SecurityProtocol)"
"Диск C: $([math]::Round((Get-PSDrive C).Used / 1GB, 1)) ГБ занято, $([math]::Round((Get-PSDrive C).Free / 1GB, 1)) ГБ свободно"
Get-HotFix | ForEach-Object { "$($_.HotFixID) $($_.InstalledOn)" }
Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -EA 0 | Where-Object DisplayName | ForEach-Object { "программа: $($_.DisplayName) $($_.DisplayVersion)" }
Get-Printer | ForEach-Object { "принтер: $($_.Name) | $($_.DriverName) | $($_.PortName) | $($_.PrinterStatus)" }
"сеть: $((Get-NetConnectionProfile | ForEach-Object { "$($_.Name) $($_.NetworkCategory) $($_.IPv4Connectivity)" }) -join '; ')"
[Console]::OutputEncoding = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
foreach ($c in 'w32tm /query /source', 'w32tm /query /status', 'w32tm /stripchart /computer:time.windows.com /samples:2 /dataonly', 'nltest /dsgetdc:nohost.invalid', 'vssadmin list writers', 'quser', 'gpupdate /target:computer', 'ipconfig /all', 'nbtstat -R', 'net user', 'sc.exe qc Spooler', 'certutil -store CA', 'pnputil /enum-drivers', 'wevtutil gp disk /ge:true /gm:false', 'icacls C:\Windows\System32\spool\PRINTERS') { "--- $c"; @(cmd /c "$c 2>&1") | Where-Object { "$_".Trim() } | Select-Object -First 14 | ForEach-Object { "    $_" } }
exit 0
