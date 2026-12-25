# Часть испытаний в виртуальной машине, которая работает внутри неё: берёт у tests/vm.py задания и отдаёт ему всё, что они напечатали.
# С ключом -Disk первый раз готовит Windows: так её запускает установщик.
param([string]$Disk)
$ErrorActionPreference = 'Stop'
if ($Disk) {
    $null = New-Item C:\vm, C:\it-helper -ItemType Directory -Force; Copy-Item "$Disk\vm.ps1" C:\vm; Copy-Item "$Disk\repo\*" C:\it-helper -Recurse; Get-ChildItem C:\it-helper -Recurse -File | ForEach-Object { $_.IsReadOnly = $false }
    [Environment]::SetEnvironmentVariable('CI', 'true', 'Machine')
    Set-ItemProperty HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run vm 'powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File C:\vm\vm.ps1'   # после каждого входа
    $au = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; $null = New-Item $au -Force; Set-ItemProperty $au NoAutoUpdate 1 -Type DWord   # сама Windows обновляться не должна: испытываем, как это делает программа
    powercfg.exe /change standby-timeout-ac 0; powercfg.exe /change monitor-timeout-ac 0; powercfg.exe /hibernate off
    Start-Process powershell.exe '-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File C:\vm\vm.ps1'; return
}
[Net.ServicePointManager]::Expect100Continue = $false; $utf = New-Object Text.UTF8Encoding $false; $web = New-Object Net.WebClient; $web.Proxy = $null; $web.Encoding = $utf
do { Start-Sleep 1; $me = try { (Get-WmiObject Win32_BIOS).SerialNumber } catch { } } until ($me)
function Tell([string]$What, [byte[]]$Body) { for ($i = 0; $i -lt 30; $i++) { try { $null = $web.UploadData("http://10.0.2.2:8000/$me/$What", $Body); return } catch { Start-Sleep 1 } } }
Tell hello $utf.GetBytes("$env:USERDOMAIN\$env:USERNAME, $([Environment]::OSVersion.Version)")
while ($true) {
    $job = try { $web.DownloadString("http://10.0.2.2:8000/$me/job") } catch { }; if (-not $job) { Start-Sleep 1; continue }
    [IO.File]::WriteAllText('C:\vm\job.ps1', $job, (New-Object Text.UTF8Encoding $true)); Remove-Item C:\vm\files -Recurse -Force -ErrorAction SilentlyContinue; $null = New-Item C:\vm\files -ItemType Directory
    $i = New-Object Diagnostics.ProcessStartInfo 'powershell.exe', '-NoProfile -ExecutionPolicy Bypass -Command "[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false; & C:\vm\job.ps1 *>&1 | ForEach-Object { \"$_\" }; exit $LASTEXITCODE"'
    $i.UseShellExecute = $false; $i.RedirectStandardOutput = $true; $i.StandardOutputEncoding = $utf; $i.WorkingDirectory = 'C:\it-helper'
    $p = [Diagnostics.Process]::Start($i); while ($null -ne ($l = $p.StandardOutput.ReadLine())) { Tell out $utf.GetBytes("$l`n") }; $p.WaitForExit()
    foreach ($f in Get-ChildItem C:\vm\files -File) { Tell "file/$($f.Name)" ([IO.File]::ReadAllBytes($f.FullName)) }   # что задание хочет показать: снимки экрана, отчёты
    Tell end $utf.GetBytes("$($p.ExitCode)")
}
