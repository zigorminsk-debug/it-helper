nb = vm.Machine.all['def3'].start(); nb.ready(20); fresh(nb)
nb.run("""$null = New-Item C:\\share -ItemType Directory -Force; $null = New-SmbShare -Name 'Склад 1' -Path C:\\share
$utf = New-Object Text.UTF8Encoding $false
foreach ($c in 'net view \\\\localhost /all', 'quser', 'net user "Пётр" /add', 'net user') { foreach ($p in '', 'chcp 65001>nul & ') {
  $i = New-Object Diagnostics.ProcessStartInfo 'cmd.exe', "/d /c `"$p$c`""; $i.UseShellExecute = $false; $i.CreateNoWindow = $i.RedirectStandardOutput = $true; $i.StandardOutputEncoding = $utf
  $q = [Diagnostics.Process]::Start($i); "[$p$c] $($q.StandardOutput.ReadToEnd() -replace '\\s+', ' ')" } }
. C:\\it-helper\\tests\\use.ps1; $toolsFile = 'C:\\it-helper\\tools.ps1'; Use net-share @{ Name = '\\\\localhost\\none' }; Use info-users; Use info-shares""", 10); nb.stop()
