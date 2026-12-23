# Испытывает программу на настоящих серверных ролях: SQL Server, IIS, терминальный сервер, архивация Windows, Linux по SSH, сброс сети.
# Роли и поломки остаются на машине, поэтому работает в виртуальной: tests/vm.py запускает части по очереди и сам её перезагружает.
param([Parameter(Mandatory)][string]$Part)
if (-not $env:CI) { throw 'Тест ставит серверные роли и ломает их. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'; $failed = 0; $toolsFile = "$(Split-Path $PSScriptRoot)\tools.ps1"; . "$PSScriptRoot\use.ps1"
trap { "СБОЙ    $Part прервалась на строке $($_.InvocationInfo.ScriptLineNumber): $_"; exit 1 }
function Get-Found([string]$Key, [string]$Like) { $r.Findings | Where-Object { $_.Key -eq $Key -and "$($_.Title) $($_.Seen) $($_.Fix)" -match $Like } }
function Get-Reason($e) { $x = $e.Exception; while ($x.InnerException) { $x = $x.InnerException }; "$($x.Message)" -replace '\s+', ' ' }
function Show($What) { $What | ConvertTo-Json -Depth 4 -Compress }
function Invoke-Sql([string]$Text, [string]$Base = 'master') {
    $c = New-Object Data.SqlClient.SqlConnection "Server=.\SQLEXPRESS;Integrated Security=true;Database=$Base;Connect Timeout=30"; $c.Open()
    try { $q = $c.CreateCommand(); $q.CommandText = $Text; $q.CommandTimeout = 600; $t = New-Object Data.DataTable; [void](New-Object Data.SqlClient.SqlDataAdapter $q).Fill($t); $t } finally { $c.Close(); [Data.SqlClient.SqlConnection]::ClearAllPools() }
}

switch ($Part) {

'sql' {   # SQL Server Express: журнал и файл заполнены, копия не удалась, страница испорчена, копий нет
    [Net.ServicePointManager]::SecurityProtocol = 3072; $web = New-Object Net.WebClient; $null = New-Item C:\sql -ItemType Directory -Force
    $web.DownloadFile('https://download.microsoft.com/download/3/8/d/38de7036-2433-4207-8eae-06e247e17b25/SQLEXPR_x64_ENU.exe', 'C:\sql\setup.exe')
    $group = (New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-544').Translate([Security.Principal.NTAccount]).Value
    $p = Start-Process C:\sql\setup.exe "/Q /X:C:\sql\files /ACTION=Install /FEATURES=SQLEngine /INSTANCENAME=SQLEXPRESS /SQLSYSADMINACCOUNTS=`"$group`" /IACCEPTSQLSERVERLICENSETERMS" -Wait -PassThru; "        установка: код $($p.ExitCode)"
    "        $((Invoke-Sql 'SELECT @@VERSION AS v').v -split "`n" | Select-Object -First 1)"
    icacls.exe C:\sql /grant '*S-1-1-0:(OI)(CI)F' | Out-Null
    Invoke-Sql "CREATE DATABASE [Склад 1С] ON (NAME = d, FILENAME = 'C:\sql\stock.mdf', SIZE = 16MB, FILEGROWTH = 0) LOG ON (NAME = l, FILENAME = 'C:\sql\stock.ldf', SIZE = 8MB, MAXSIZE = 8MB)"
    Invoke-Sql 'CREATE DATABASE [Без копии]'
    foreach ($m in 'SIMPLE', 'FULL') {   # сначала кончается файл данных, 1101, потом журнал, 9002
        Invoke-Sql "ALTER DATABASE [Склад 1С] SET RECOVERY $m; BACKUP DATABASE [Склад 1С] TO DISK = 'stock.bak'"
        try { Invoke-Sql 'DROP TABLE IF EXISTS big; SELECT TOP 1000000 REPLICATE(''x'', 4000) AS t INTO big FROM sys.all_columns a CROSS JOIN sys.all_columns b' 'Склад 1С' } catch { "        $(Get-Reason $_)" }
    }
    try { Invoke-Sql "BACKUP DATABASE [Склад 1С] TO DISK = 'Z:\none\stock.bak'" } catch { "        $(Get-Reason $_)" }
    Invoke-Sql "CREATE TABLE t (a char(8000)); INSERT t VALUES (REPLICATE('Q', 8000)); CHECKPOINT" 'Без копии'; $file = (Invoke-Sql 'SELECT physical_name AS f FROM sys.database_files WHERE type = 0' 'Без копии').f
    Invoke-Sql 'ALTER DATABASE [Без копии] SET OFFLINE WITH ROLLBACK IMMEDIATE'; $b = [IO.File]::ReadAllBytes($file); for ($i = 8192 * 100; $i -lt $b.Length -and -not ($b[$i + 4000] -eq 81 -and $b[$i + 4001] -eq 81); $i += 8192) { }
    $b[$i + 4000] = 0; [IO.File]::WriteAllBytes($file, $b); Invoke-Sql 'ALTER DATABASE [Без копии] SET ONLINE'; try { Invoke-Sql 'SELECT COUNT(*) FROM t WHERE a > ''''' 'Без копии' } catch { "        $(Get-Reason $_)" }   # 824
    Get-WinEvent @{ LogName = 'Application'; ProviderName = 'MSSQL$SQLEXPRESS'; Id = 823, 824, 1101, 1105, 3041, 9002 } | ForEach-Object { "        событие $($_.Id): $(($_.Properties | Select-Object -First 4 | ForEach-Object Value) -join ' | ')" }
    Set-Date (Get-Date).AddDays(3) | Out-Null   # свежим базам программа даёт два дня
    Test-Here
    $f = Get-Found sql-backup 'нет свежей копии'; Want 'база без копии' ("$($f.Seen)" -match 'Без копии: последняя копия никогда' -and "$($f.Fix)" -match 'BACKUP DATABASE \[Без копии\]') (Show $f)
    $f = Get-Found sql-nolog 'Склад 1С'; Want 'журнал не копируется' ("$($f.Fix)" -match 'ALTER DATABASE \[Склад 1С\] SET RECOVERY SIMPLE') (Show $f)
    $f = Get-Found sql-log '.'; Want 'журнал и файл базы полны' ("$($f.Seen)" -match 'событие 9002' -and "$($f.Seen)" -match 'событие 1101') (Show $f)
    $f = Get-Found sql-backup 'завершалось ошибкой'; Want 'копия завершилась ошибкой, имя базы в команде' ("$($f.Fix)" -match 'BACKUP DATABASE \[Склад 1С\]') (Show $f)
    $f = Get-Found sql-disk 'испорченные'; Want 'страница испорчена, файл в команде' ("$($f.Fix)" -match [regex]::Escape("physical_name = '$file'")) (Show $f)
    $f = Get-Found sql-patch '.'; Want 'SQL Server без последнего обновления безопасности' ("$($f.Seen)" -match '16\.0\.1000') (Show $f)
    foreach ($k in @('sql-disk', 'CHECKDB'), @('sql-backup', 'BACKUP DATABASE \[Без копии\]'), @('sql-nolog', 'SET RECOVERY')) {   # команды из отчёта SQL Server понимает
        $c = @(Get-Advice $k[0] $k[1])[-1]; $e = try { $null = Invoke-Sql $c; '' } catch { Get-Reason $_ }; Want "команда выполняется: $c" ($c -and ($e -notmatch 'syntax|синтакс|не удается найти|could not find|does not exist')) $e
    }
}

'iis' {   # пул, у которого неверный пароль: сайт отвечает 503
    $null = Install-WindowsFeature Web-Server, Web-Asp-Net45 -IncludeManagementTools; Import-Module WebAdministration
    net.exe user pooluser 'Vm-2026-pass' /add | Out-Null; $null = New-WebAppPool 'Сайт 1С'; Set-ItemProperty 'IIS:\AppPools\Сайт 1С' processModel @{ identityType = 3; userName = 'pooluser'; password = 'wrong' }
    Set-ItemProperty 'IIS:\Sites\Default Web Site' applicationPool 'Сайт 1С'; Restart-WebAppPool 'Сайт 1С'; foreach ($i in 1..8) { try { $null = Invoke-WebRequest http://localhost/ -UseBasicParsing } catch { $code = [int]$_.Exception.Response.StatusCode }; Start-Sleep 1 }
    "        сайт отвечает $code, пул: $((Get-WebAppPoolState 'Сайт 1С').Value)"; Get-WinEvent @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WAS' } -MaxEvents 8 | ForEach-Object { "        событие $($_.Id): $(($_.Properties | ForEach-Object Value) -join ' | ')" }
    Test-Here; $f = Get-Found iis-pool '.'; Want 'пул отключён, имя в команде' ("$($f.Fix)" -match "Start-WebAppPool -Name 'Сайт 1С'") (Show $f)
    $f = Get-Found cve 'Internet Information Services'; Want 'уязвимость IIS здесь важна' ($f -and "$($f.Seen)" -notmatch 'IIS здесь не установлен') (Show $f)
    Set-ItemProperty 'IIS:\AppPools\Сайт 1С' processModel @{ identityType = 3; userName = 'pooluser'; password = 'Vm-2026-pass' }; Invoke-Advice iis-pool 'Start-WebAppPool'; Start-Sleep 3
    $code = try { [int](Invoke-WebRequest http://localhost/ -UseBasicParsing).StatusCode } catch { "$_" }; Want 'пул запущен командой из отчёта' ($code -eq 200) "$code"
}

'backup' {   # архивация Windows: одна копия удалась, вторая нет
    $null = Install-WindowsFeature Windows-Server-Backup; Set-Content C:\dp.txt 'create vdisk file=C:\b.vhdx maximum=8000 type=expandable', 'select vdisk file=C:\b.vhdx', 'attach vdisk', 'create partition primary', 'format fs=ntfs quick label=Backup', 'assign letter=B' -Encoding ASCII; $null = diskpart.exe /s C:\dp.txt; Start-Sleep 5
    wbadmin.exe start backup -backupTarget:B: -include:C:\it-helper -quiet | Select-Object -Last 3 | ForEach-Object { "        $_" }; Test-Here
    Want 'удачная копия видна' ($r.Ok -contains 'Резервное копирование сервера') ($keys -join ', ')
    Set-Content C:\dp.txt 'create vdisk file=C:\s.vhdx maximum=400 type=expandable', 'select vdisk file=C:\s.vhdx', 'attach vdisk', 'create partition primary', 'format fs=ntfs quick label=Small', 'assign letter=S' -Encoding ASCII; $null = diskpart.exe /s C:\dp.txt; Start-Sleep 5
    wbadmin.exe start backup -backupTarget:S: -include:C:\Windows\System32 -quiet | Select-Object -Last 3 | ForEach-Object { "        $_" }   # столько туда не войдёт
    Get-WinEvent Microsoft-Windows-Backup -MaxEvents 4 | ForEach-Object { "        событие $($_.Id), уровень $($_.Level): $($_.Message)" }
    Test-Here; $f = Get-Found backup '.'; Want 'неудачная копия названа, причина — место' ($f.Level -eq 'crit' -and "$($f.Seen)" -match 'Последняя удачная: сегодня' -and "$($f.Seen)" -match 'событие \d+') (Show $f)
}

'rds-add' { $x = Install-WindowsFeature RDS-RD-Server; "$($x.ExitCode)"; shutdown.exe /r /t 3 /f }
'rds' {   # терминальный сервер без сервера лицензий
    Start-Sleep 60; Test-Here; $f = Get-Found rds 'не указан сервер лицензий'; Want 'нет сервера лицензий, дни льготного периода' ("$($f.Seen)" -match 'осталось 1[012]\d дн') (Show $f)
    change.exe logon /disable | Out-Null; Test-Here; $f = Get-Found rds-drain '.'; Want 'вход запрещён' ($f) ($keys -join ', '); Invoke-Advice rds-drain 'change logon'; Test-Here; Want 'вход разрешён командой из отчёта' ($keys -notcontains 'rds-drain') ($keys -join ', ')
    $k = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'; $null = New-Item $k -Force; Set-ItemProperty $k LicenseServers '10.0.2.77'; Set-ItemProperty $k LicensingMode 4 -Type DWord; Restart-Service TermService -Force; Start-Sleep 10
    Test-Here; $f = Get-Found rds 'недоступен'; Want 'сервер лицензий недоступен' ("$($f.Seen)" -match '10\.0\.2\.77') (Show $f)
}

'net-reset' { Use net-reset; Want 'сброс сети прошёл' ($said.Trim() -and -not $bad) "$said $bad"; shutdown.exe /r /t 3 /f }
'net-after' { Test-Here; Want 'после сброса и перезагрузки сеть работает' (-not ($keys | Where-Object { $_ -in 'no-net', 'dns' })) ($keys -join ', '); Use net-host @{ Name = 'github.com' }; Want 'интернет есть' ($said -match 'Сертификат на порту 443: ') "$said $bad" }

'key' { $null = New-Item "$env:USERPROFILE\.ssh" -ItemType Directory -Force; if (-not (Test-Path "$env:USERPROFILE\.ssh\id_ed25519")) { cmd.exe /c "ssh-keygen -q -t ed25519 -N `"`" -f `"$env:USERPROFILE\.ssh\id_ed25519`"" }; "ключ: $(Get-Content "$env:USERPROFILE\.ssh\id_ed25519.pub")" }
{ $_ -like 'linux=*' } {   # настоящий Linux по SSH, как из программы. Сначала сервер незнаком, потом его ключ другой, потом не подходит наш
    $to = $Part.Substring(6); $address = $to -replace '^.*@'; $known = "$env:USERPROFILE\.ssh\known_hosts"; Remove-Item $known -ErrorAction SilentlyContinue
    function Test-Linux([string]$Name) { $script:r = @("$(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$(Split-Path $toolsFile)\diag.ps1" -Json -Seconds 2 -Linux $Name)" | ConvertFrom-Json)[0]; "        $($r.Host), $($r.OS), $($r.Took) с: $(($r.Findings | ForEach-Object { "[$($_.Level)] $($_.Title) $(if ($_.Key -eq 'offline') { "$($_.Seen) $($_.Fix)" })" }) -join '; ')" }
    Test-Linux $to; Want 'Linux проверен с Windows, хотя вход туда первый' ($r.OS -match 'Ubuntu' -and @($r.Ok).Count -gt 5 -and "$($r.Findings.Key)" -notmatch 'offline') (Show $r)
    Set-Content $known "$address ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHutSdZtK93TC2NmCbtwHjkMGLERs0tIy0d0/hQnYZ60" -Encoding ASCII; Test-Linux $to; Want 'ключ сервера сменился' ("$($r.Findings.Fix)" -match "ssh-keygen -R $([regex]::Escape($address))") (Show $r)
    Invoke-Advice offline 'ssh-keygen -R'; Test-Linux $to; Want 'команда из отчёта помогает' ($r.OS -match 'Ubuntu') (Show $r)
    Test-Linux "nobody@$address"; Want 'сервер не принял ключ' ("$($r.Findings.Fix)" -match "ssh nobody@$([regex]::Escape($address)) 'mkdir") (Show $r)
}

default { throw "нет части $Part" }
}
"Сбоев: $failed"; exit [int]($failed -gt 0)
