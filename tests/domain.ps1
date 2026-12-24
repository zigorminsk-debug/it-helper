# Испытывает программу в настоящем домене. tests/vm.py ведёт две машины, контроллер DC1 и компьютер PC1, и по очереди просит каждую сделать свою часть.
# Поломки здесь настоящие, а чинит их тест командами из отчёта: заодно видно, что советы помогают.
param([Parameter(Mandatory)][string]$Part)
if (-not $env:CI) { throw 'Тест меняет Windows и домен. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'; $failed = 0; $root = Split-Path $PSScriptRoot; $toolsFile = "$root\tools.ps1"; . "$PSScriptRoot\use.ps1"
trap { "СБОЙ    $Part прервалась на строке $($_.InvocationInfo.ScriptLineNumber): $_"; exit 1 }
$pass = ConvertTo-SecureString 'Vm-2026-pass' -AsPlainText -Force; $admin = New-Object pscredential 'CORP\Администратор', $pass
$zone = 'corp.test'; $dc = '10.0.2.10'; $card = (Get-NetAdapter | Where-Object Status -eq 'Up' | Select-Object -First 1).ifIndex

function Set-Logon([string]$Domain, [string]$User) {   # под кем Windows войдёт после перезагрузки
    $w = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'; Set-ItemProperty $w DefaultDomainName $Domain; Set-ItemProperty $w DefaultUserName $User; Set-ItemProperty $w AutoAdminLogon '1'; Set-ItemProperty $w DefaultPassword 'Vm-2026-pass'
}
function Set-Address([string]$Ip) {   # постоянный адрес вместо выданного
    $null = Set-NetIPInterface -InterfaceIndex $card -Dhcp Disabled; Get-NetIPAddress -InterfaceIndex $card -AddressFamily IPv4 -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false; Get-NetRoute -InterfaceIndex $card -DestinationPrefix 0.0.0.0/0 -ErrorAction SilentlyContinue | Remove-NetRoute -Confirm:$false
    $null = New-NetIPAddress -InterfaceIndex $card -IPAddress $Ip -PrefixLength 24 -DefaultGateway 10.0.2.2
}
function Set-Dns([string[]]$To) { Set-DnsClientServerAddress -InterfaceIndex $card -ServerAddresses $To; Clear-DnsClientCache; Start-Sleep 3 }

switch ($Part) {

'dc-make' {   # новый лес: адрес постоянный, DNS на самом контроллере, внешние имена он спрашивает у сети
    Set-Address $dc; Set-Dns 10.0.2.3
    $null = Install-WindowsFeature AD-Domain-Services, DNS -IncludeManagementTools; Set-Logon CORP $env:USERNAME
    Import-Module ADDSDeployment; $x = Install-ADDSForest -DomainName $zone -DomainNetbiosName CORP -InstallDns -SafeModeAdministratorPassword $pass -NoRebootOnCompletion -Force 3>$null
    "$($x.Status) $($x.Message)"; Set-Dns $dc; shutdown.exe /r /t 3 /f
}

'dc-fresh' {   # только что поднятый контроллер
    foreach ($i in 1..60) { try { $null = Get-ADDomain; if (Get-SmbShare SYSVOL -ErrorAction SilentlyContinue) { break } } catch { }; Start-Sleep 5 }
    Set-DnsServerForwarder -IPAddress 10.0.2.3; Start-Sleep 60
    Test-Here; Want 'исправный контроллер' (-not ($keys | Where-Object { $_ -in 'sysvol', 'ad-repl', 'dns', 'trust', 'lockout' })) ($keys -join ', ')
    if ($keys -contains 'net-profile') { Invoke-Advice net-profile 'Restart-NetAdapter'; Start-Sleep 30; Test-Here; Want 'совет о профиле сети помогает' ($keys -notcontains 'net-profile') "$($r.Findings | Where-Object Key -eq 'net-profile' | ConvertTo-Json -Compress)" }
    Want 'проверки контроллера прошли' (@($r.Ok | Where-Object { $_ -in 'Репликация Active Directory', 'Папки SYSVOL и NETLOGON', 'Блокировки учётных записей', 'DNS' }).Count -eq 4) "$($r.Ok -join '; ') / $($r.Skipped -join '; ')"
    if ($keys -contains 'time') { Invoke-Advice time 'PDC'; Start-Sleep 20; w32tm.exe /resync /force | ForEach-Object { "          $_" }; Test-Here; Want 'совет о часах контроллера помогает' ($keys -notcontains 'time') "$(w32tm.exe /query /status)" }
    Set-ADDefaultDomainPasswordPolicy $zone -LockoutThreshold 3 -LockoutDuration 0:30 -LockoutObservationWindow 0:30; if (-not (Get-ADUser -Filter "SamAccountName -eq 'ivan'")) { New-ADUser ivan -AccountPassword $pass -Enabled $true -PasswordNeverExpires $true }
    Use 'info-users'; Want 'кто администратор контроллера' ($said -match 'Администратор' -and -not $bad) "$said $bad"
    Use 'gp-update'; Want 'групповые политики' ($said.Trim() -and -not $bad) "$said $bad"
}

'pc-join' {
    Set-Dns $dc
    try { Add-Computer -DomainName $zone -Credential $admin } catch { "        $_"; "        $(nltest.exe /dsgetdc:$zone)"; Get-Content "$env:windir\debug\NetSetup.LOG" -Tail 25 | ForEach-Object { "        $_" }; throw }
    Set-Logon CORP 'Администратор'; shutdown.exe /r /t 3 /f
}

'pc-fresh' {
    Start-Sleep 60; Test-Here; Want 'исправный компьютер в домене' (-not ($keys | Where-Object { $_ -in 'dns', 'net-profile', 'trust', 'trust-dc', 'time' })) ($keys -join ', ')
    Want 'домен в отчёте' (($r.Facts | Where-Object Name -eq 'Домен').Value -eq $zone -and $r.Ok -contains 'Доверие с доменом') "$($r.Facts | ConvertTo-Json -Compress)"
    Use 'net-share' @{ Name = "\\dc1.$zone\SYSVOL" }; Want 'папка контроллера' ($said -match 'Папка открывается от имени CORP\\' -and $said -match 'SMB 3\.' -and $said -match "Внутри: \d" -and -not $bad) "$said $bad"
    Use 'net-share' @{ Name = '\\dc1\ADMIN$' }; Want 'скрытая папка' ($said -match 'Папка открывается' -and -not $bad) "$said $bad"
    Use 'gp-update'; Want 'групповые политики' ($said.Trim() -and -not $bad) "$said $bad"
    Use 'info-users'; Want 'администраторы домена названы' ($said -match 'CORP\\' -and -not $bad) "$said $bad"
    Use 'time-sync'; Want 'часы' ($said.Trim() -and -not $bad) "$said $bad"
    Test-Here '-ComputerName', "dc1.$zone"; Want 'контроллер проверен по сети, без пароля и доверенных адресов' ($r.Host -eq 'DC1' -and $r.Ok -contains 'Репликация Active Directory') "$($r.Findings[0].Seen)"
}

'pc-dns' {
    Set-Dns $dc, 10.0.2.3; Test-Here; $f = $r.Findings | Where-Object Key -eq 'dns'; Want 'чужой DNS рядом с доменным' ($f.Title -match 'чужой DNS' -and "$($f.Seen)" -match '10\.0\.2\.3 не знает') "$($f | ConvertTo-Json -Compress)"
    Set-Dns 10.0.2.3; Test-Here; $f = $r.Findings | Where-Object Key -eq 'dns'; Want 'домена не видно' ($f.Title -match 'не видит свой домен' -and $keys -notcontains 'trust') "$($f | ConvertTo-Json -Compress)"
    Set-Dns $dc, 192.0.2.53; Test-Here; $f = $r.Findings | Where-Object Key -eq 'dns'; Want 'один DNS молчит' ($f.Title -match 'не отвечает' -and "$($f.Seen)" -match '192\.0\.2\.53') "$($f | ConvertTo-Json -Compress)"; Set-Dns $dc
}

'pc-time' {
    Set-Date (Get-Date).AddMinutes(10) | Out-Null; Test-Here; $f = $r.Findings | Where-Object Key -eq 'time'; Want 'часы ушли на 10 минут' ($f.Level -eq 'crit' -and "$($f.Seen)" -match "Расхождение с $([regex]::Escape($zone)): (59|60)\d с") "$($f | ConvertTo-Json -Compress) $($r.Skipped -join '; ')"
    Invoke-Advice time 'resync'; Start-Sleep 5; Test-Here; Want 'совет о часах помогает' ($keys -notcontains 'time') "$($r.Findings | Where-Object Key -eq 'time' | ConvertTo-Json -Compress)"
}

'pc-lock' { foreach ($i in 1..5) { "$(cmd.exe /c "net use \\dc1.$zone\netlogon /user:CORP\ivan wrong$i 2>&1")".Trim() } }
'dc-unlock' { "заблокирован: $((Get-ADUser ivan -Properties LockedOut).LockedOut)"; Unlock-ADAccount ivan }
'dc-lock' {
    Test-Here; $f = $r.Findings | Where-Object Key -eq 'lockout'; Want 'блокировки: кто и откуда' ("$($f.Seen)" -match 'ivan с компьютера \\*PC1: 2 раза') "$($f | ConvertTo-Json -Compress)"
    Invoke-Advice lockout 'Unlock-ADAccount'; Want 'учётная запись разблокирована советом' (-not (Get-ADUser ivan -Properties LockedOut).LockedOut)
}

'dc-trust' { Set-ADAccountPassword (Get-ADComputer PC1).DistinguishedName -Reset -NewPassword (ConvertTo-SecureString 'Other-2026-pass' -AsPlainText -Force); 'пароль компьютера PC1 в домене другой' }
'pc-trust' {
    Restart-Service Netlogon -Force; Start-Sleep 20; $null = cmd.exe /c "nltest /sc_reset:$zone 2>&1"; Start-Sleep 10
    Get-WinEvent @{ LogName = 'System'; ProviderName = 'NETLOGON' } -MaxEvents 5 -ErrorAction SilentlyContinue | ForEach-Object { "        событие $($_.Id): $(($_.Properties | ForEach-Object Value) -join ' | ')" }
    Test-Here; $f = $r.Findings | Where-Object Key -eq 'trust'; Want 'доверие потеряно' ($f.Level -eq 'crit') "$($keys -join ', ')"
    Invoke-Advice trust 'Repair'; Start-Sleep 5; Test-Here; Want 'доверие восстановлено советом' ($keys -notcontains 'trust' -and $r.Ok -contains 'Доверие с доменом') "$($keys -join ', ') $($r.Skipped -join '; ')"
}

'dc-sysvol' {
    Stop-Service Netlogon -Force; $null = net.exe share SYSVOL /delete /y; Test-Here; $f = $r.Findings | Where-Object Key -eq 'sysvol'; Want 'контроллер не раздаёт SYSVOL' ($f.Level -eq 'crit' -and "$($f.Seen)" -match 'Нет общих папок: SYSVOL') "$($f | ConvertTo-Json -Compress)"
    Start-Service Netlogon; Start-Sleep 15; Test-Here; Want 'папки вернулись' ($keys -notcontains 'sysvol') ($keys -join ', ')
}

'dc2-make' {   # второй контроллер в том же домене
    Set-Address 10.0.2.11; Set-Dns $dc; $null = Install-WindowsFeature AD-Domain-Services, DNS -IncludeManagementTools; Set-Logon CORP 'Администратор'
    Import-Module ADDSDeployment; $x = Install-ADDSDomainController -DomainName $zone -Credential $admin -InstallDns -SafeModeAdministratorPassword $pass -NoRebootOnCompletion -Force 3>$null; "$($x.Status) $($x.Message)"; shutdown.exe /r /t 3 /f
}
'dc2-fresh' {
    foreach ($i in 1..60) { if (Get-SmbShare SYSVOL -ErrorAction SilentlyContinue) { break }; Start-Sleep 10 }; $null = repadmin.exe /syncall /AdeP; Start-Sleep 30; Test-Here   # первая копия SYSVOL приходит не сразу
    Want 'второй контроллер исправен' (-not ($keys | Where-Object { $_ -in 'ad-repl', 'sysvol', 'dfsr', 'trust' }) -and @($r.Ok | Where-Object { $_ -in 'Репликация Active Directory', 'Папки SYSVOL и NETLOGON' }).Count -eq 2) "$($keys -join ', ') $($r.Skipped -join '; ')"
}
'dc-cut' { $null = New-NetFirewallRule -DisplayName cut -Direction Inbound -RemoteAddress 10.0.2.11 -Action Block; 'первый контроллер не отвечает второму' }
'dc2-cut' {
    foreach ($i in 1, 2) { repadmin.exe /syncall /A 2>&1 | Select-Object -Last 2 | ForEach-Object { "        $_" } }; Test-Here; $f = $r.Findings | Where-Object Key -eq 'ad-repl'
    Want 'репликация стоит, причина по коду' ("$($f.Seen)" -match 'DC1.*ошибка 1722' -and "$($f.Fix)" -match '1722: нет связи') "$($f | ConvertTo-Json -Compress) $($r.Skipped -join '; ')"
}
'dc-uncut' { Remove-NetFirewallRule -DisplayName cut; 'первый контроллер снова отвечает' }
'dc2-heal' { repadmin.exe /syncall /A 2>&1 | Select-Object -Last 2 | ForEach-Object { "        $_" }; Start-Sleep 10; Test-Here; Want 'репликация восстановилась' ($keys -notcontains 'ad-repl' -and $r.Ok -contains 'Репликация Active Directory') ($keys -join ', ') }

'pc-smb' {   # на 10.0.2.2 порт 445 закрыт: настоящие события 30803
    foreach ($i in 1..45) { $null = cmd.exe /c 'dir \\10.0.2.2\docs 2>&1'; Start-Sleep 8 }; $e = @(Get-WinEvent Microsoft-Windows-SmbClient/Connectivity -MaxEvents 200 | Where-Object Id -eq 30803)
    "        событий: $($e.Count), поля: $(($e[0].Properties | ForEach-Object { if ($_.Value -is [byte[]]) { [BitConverter]::ToString($_.Value) } else { $_.Value } }) -join ' | ')"
    Test-Here; $f = $r.Findings | Where-Object Key -eq 'smb-net'; Want 'сервер с папками не отвечает' ("$($f.Seen)" -match '10\.0\.2\.2' -and "$($f.Fix)" -match 'Test-NetConnection 10\.0\.2\.2 -Port 445') "$($f | ConvertTo-Json -Compress)"
}

'dc-helpdesk' { if (-not (Get-ADUser -Filter "SamAccountName -eq 'helpdesk'")) { New-ADUser helpdesk -AccountPassword $pass -Enabled $true -PasswordNeverExpires $true; Add-ADGroupMember "$((Get-ADDomain).DomainSID)-512" helpdesk }; (Get-ADPrincipalGroupMembership helpdesk).Name }
'pc-ivan' { Set-Logon CORP ivan; shutdown.exe /r /t 3 /f }
'ivan-open' {   # за компьютером обычный пользователь, программу открывает специалист. Имя и пароль Windows спросит на защищённом экране, их набирает tests/vm.py
    $me = [Security.Principal.WindowsIdentity]::GetCurrent(); Want 'Иван не администратор' ($me.Name -eq 'CORP\ivan' -and -not (New-Object Security.Principal.WindowsPrincipal $me).IsInRole([Security.Principal.WindowsBuiltInRole]'Administrator')) $me.Name
    $ask = 'Start-Process powershell.exe ''-NoProfile -ExecutionPolicy Bypass -Command "& C:\it-helper\tests\domain.ps1 ivan-admin *> C:\vm\admin.txt"'' -Verb RunAs'
    Start-Process powershell.exe "-NoProfile -WindowStyle Hidden -EncodedCommand $([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($ask)))"
}
'ivan-admin' {   # права администратора домена, рабочий стол Ивана
    "$([Security.Principal.WindowsIdentity]::GetCurrent().Name)"; Use portals; Want 'настройки берутся у того, кто за компьютером' ($data.Who -eq 'CORP\ivan' -and -not $data.Me) "$($data.Who) $($data.Me)"
    Use 'portal-zone'; Want 'надёжные узлы записаны' ($said -match 'В надёжных узлах: vat\.gov\.by' -and -not $bad) "$said $bad"; Start-Process C:\it-helper\dist\it-csl-helper.exe
}
'ivan-see' {
    foreach ($i in 1..60) { if ((Get-Content C:\vm\admin.txt -ErrorAction SilentlyContinue) -match '^Сбоев: ') { break }; Start-Sleep 5 }; Get-Content C:\vm\admin.txt | ForEach-Object { "        | $_" }
    Want 'специалист вошёл под своим именем, все его проверки прошли' ((Get-Content C:\vm\admin.txt) -contains 'CORP\helpdesk' -and (Get-Content C:\vm\admin.txt) -contains 'Сбоев: 0')
    $zone = powershell.exe -NoProfile -Command '[Security.Policy.Zone]::CreateFromUrl(''https://www.vat.gov.by/'').SecurityZone'; Want 'у Ивана портал в надёжных узлах' ("$zone" -eq 'Trusted') "$zone"
    Start-Sleep 5; Want 'программа открыта на его рабочем столе' ((Get-Process it-csl-helper -ErrorAction SilentlyContinue).SessionId -eq (Get-Process -Id $PID).SessionId)
}

default { throw "нет части $Part" }
}
"Сбоев: $failed"; exit [int]($failed -gt 0)
