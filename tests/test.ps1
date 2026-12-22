# Проверяет diag.ps1 на настоящей Windows: пишет в журналы образцы событий, ломает службу, принтер и диск
# и смотрит, всё ли нашлось. Портит журналы, поэтому работает только на тестовой машине с CI=true.
if (-not $env:CI) { throw 'Тест пишет в журналы Windows. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot; $diag = "$root\diag.ps1"; $failed = 0
function Want([string]$Name, $Ok, [string]$Detail) { if ($Ok) { "  ок    $Name" } else { $script:failed++; "СБОЙ    $Name$(if ($Detail) { ": $Detail" })" } }

'── База знаний'
$bad = $null; $null = [Management.Automation.Language.Parser]::ParseFile($diag, [ref]$null, [ref]$bad)
Want 'синтаксис' (-not $bad) (($bad | Select-Object -First 5 | ForEach-Object { "строка $($_.Extent.StartLineNumber): $($_.Message)" }) -join '; ')
if ($bad) { exit 1 }
$env:DIAG_TEST = 1; . $diag; Remove-Item Env:DIAG_TEST
$text = Get-Content $diag -Raw -Encoding UTF8
foreach ($r in $Rules) {
    $miss = 'key', 'level', 'log', 'ev', 'title', 'why', 'fix' | Where-Object { -not $r[$_] }
    if ($miss -or $r.level -notin 'crit', 'warn', 'info') { Want "правило «$($r.title)»" $false "нет полей: $($miss -join ', '), уровень $($r.level)" }
}
$twice = $Rules | Group-Object { $_.title } | Where-Object Count -gt 1
Want 'заголовки правил не повторяются' (-not $twice) "$($twice.Name)"
$lost = @($CausedBy.Keys) + @($CausedBy.Values | ForEach-Object { $_ }) | Select-Object -Unique | Where-Object { $text -notmatch "key = '$_'" }
Want 'ключи в таблице причин существуют' (-not $lost) ($lost -join ', ')

'── Образцы событий'
function Write-Typed([string]$Source, [int]$Id, [hashtable]$Set = @{}) {
    # Поля берём из описания события. Текстовые заполняем их же именами: в отчёте видно, то ли поле показано.
    $e = (Get-WinEvent -ListProvider $Source).Events | Where-Object { $_.Id -eq $Id -and $_.Template } | Sort-Object Version | Select-Object -Last 1
    $data = New-Object Collections.Generic.List[object]
    foreach ($d in ([xml]$e.Template).template.data) {
        $v = $Set[$data.Count]
        $data.Add($(switch -regex ($d.inType) {
            'String' { "$(if ($null -ne $v) { $v } else { $d.name })" } 'GUID' { [guid]::NewGuid() } 'Int8|Boolean' { if ($_ -match 'Boolean') { [int]1 } else { [byte]1 } } 'UInt16' { [uint16]1 } 'Int16' { [int16]1 }
            'Int32' { if ($_ -match 'U|Hex') { [uint32]$(if ($null -ne $v) { $v } else { 1 }) } else { [int]1 } } 'Int64|FILETIME|Pointer' { if ($null -ne $v) { [uint64]$v } else { [uint64]1 } } 'Float' { [single]1 } 'Double' { [double]1 }
            'SYSTEMTIME' { , [byte[]]::new(16) } 'SID' { , [byte[]](1, 1, 0, 0, 0, 0, 0, 5, 18, 0, 0, 0) } default { , [byte[]](1) }
        }))
    }
    New-WinEvent -ProviderName $Source -Id $Id -Version $e.Version -Payload $data.ToArray()
}
function Write-Classic([string]$Log, [string]$Source, [int]$Id, [object[]]$Text) {
    if (-not [Diagnostics.EventLog]::SourceExists($Source)) { New-EventLog -LogName $Log -Source $Source }
    [Diagnostics.EventLog]::WriteEvent($Source, (New-Object Diagnostics.EventInstance $Id, 0, 'Error'), $Text)
}
$star = @{ 'disk-timeout' = 'storahci'; rc4 = 'Kdcsvc' }   # чем заменить «любой источник»
$plain = 0..24 | ForEach-Object { "поле$_" }
foreach ($r in $Rules) {
    foreach ($s in $r.ev.Keys) {
        $source = if ($s -ne '*') { $s } elseif ($star[$r.key]) { $star[$r.key] } else { 'MSSQLSERVER' }
        foreach ($id in $r.ev[$s]) {
            try {
                $typed = (Get-WinEvent -ListProvider $source -ErrorAction SilentlyContinue).Events | Where-Object { $_.Id -eq $id -and $_.Template -match '<data' }
                foreach ($n in 1..[math]::Max(1, [int]$r.min)) {
                    if ($typed) { Write-Typed $source $id } else { Write-Classic $r.log $source $id $(if ($source -in 'disk', 'storahci') { '\Device\Harddisk0\DR0', '1' } else { $plain }) }
                }
            } catch { Want "запись $source $id" $false $_.Exception.Message }
        }
    }
}
Write-Typed 'Microsoft-Windows-Kernel-Power' 41 @{ 0 = 0x133; 6 = 0 }
Write-Typed 'Microsoft-Windows-Kernel-Power' 41 @{ 0 = 0; 6 = 0 }
Write-Typed 'Microsoft-Windows-WindowsUpdateClient' 20 @{ 0 = 0x800f081f; 1 = 'Накопительное обновление (KB0000001)' }
Write-Classic 'Application' 'Microsoft-Windows-User Profiles Service' 1511 @()
Write-Classic 'Veeam Backup' 'Veeam MP' 190 @("Backup job 'Ночная копия' finished with Failed.")

'── Поломки'
$null = sc.exe create diagtest binPath= C:\none.exe start= auto DisplayName= 'Проверочная служба'; $null = sc.exe start diagtest
Add-Content "$env:SystemRoot\System32\drivers\etc\hosts" "`r`n192.0.2.10 oldserver"
Add-PrinterDriver -Name 'Generic / Text Only'; Add-PrinterPort -Name testport -PrinterHostAddress 192.0.2.50; Add-Printer -Name 'Бухгалтерия' -DriverName 'Generic / Text Only' -PortName testport
Set-Content "$env:TEMP\dp.txt" "create vdisk file=`"$env:TEMP\t.vhd`" maximum=3000 type=expandable`r`nselect vdisk file=`"$env:TEMP\t.vhd`"`r`nattach vdisk`r`ncreate partition primary`r`nformat fs=ntfs quick`r`nassign letter=T" -Encoding ASCII
$null = diskpart /s "$env:TEMP\dp.txt"; $null = fsutil file createnew T:\big.bin 2950000000
Start-Sleep 3

$expect = [ordered]@{ 'svc-down' = 'служба не запускается'; hosts = 'запись в hosts'; printer = 'принтер выключен'; space = 'диск заполнен'; bsod = 'синий экран'; power = 'выключение без завершения'; update = 'обновление не встало'; profile = 'временный профиль'; backup = 'задание Veeam' }
$json = "$(& powershell -NoProfile -ExecutionPolicy Bypass -File $diag -Json -Seconds 2 -Days 1)"; $code = $LASTEXITCODE
$one = $json | ConvertFrom-Json
foreach ($r in $Rules) { Want "$($r.key): $($r.title)" ($one.Findings.Title -contains $r.title) }
foreach ($k in $expect.Keys) { Want "${k}: $($expect[$k])" ($one.Findings.Key -contains $k) }
Want 'код выхода 2' ($code -eq 2) "$code"
$one.Skipped | ForEach-Object { "        не проверено: $_" }
if ($env:SHOW) { $one.Findings | ForEach-Object { "        [$($_.Level)] $($_.Title)$(if ($_.After) { " <- $($_.After)" })"; $_.Seen | ForEach-Object { "            $_" } } }

'── Домен, SMART, нагрузка: вместо настоящих данных образцы'
$real = ${function:Get-Events}
function Get-Events([string]$Log, [string]$Query, [int]$Max = 20000) {
    if ($Log -eq 'Security') { 1..3 | ForEach-Object { [pscustomobject]@{ Properties = @(@{ Value = 'ivanov' }, @{ Value = 'PC-17' }) } } } else { & $real $Log $Query $Max }
}
function Get-CimInstance {
    [CmdletBinding()] param([Parameter(Position = 0)]$ClassName, $Namespace, $Filter)
    switch ($ClassName) {
        MSStorageDriver_FailurePredictStatus { [pscustomobject]@{ InstanceName = 'SCSI\DISK&VEN_X\1&2_0'; PredictFailure = $false }; return }
        MSStorageDriver_FailurePredictData { [pscustomobject]@{ InstanceName = 'SCSI\DISK&VEN_X\1&2_0'; VendorSpecific = [byte[]](16, 0, 5, 51, 0, 100, 100, 24, 0, 0, 0, 0, 0, 0, 197, 18, 0, 100, 100, 8, 0, 0, 0, 0, 0, 0) }; return }
        Win32_DiskDrive { [pscustomobject]@{ PNPDeviceID = 'SCSI\DISK&VEN_X\1&2'; Index = 0 }; return }
    }
    $r = CimCmdlets\Get-CimInstance @PSBoundParameters
    switch ($ClassName) {
        Win32_OperatingSystem { $r = $r | Select-Object *; $r.ProductType = $role }
        Win32_ComputerSystem { $r = $r | Select-Object *; $r.PartOfDomain = $true; $r.Domain = 'corp.local' }
        Win32_NetworkAdapterConfiguration { $r = $r | Select-Object -First 1 *; $r.DNSServerSearchOrder = '10.0.0.1', '10.0.0.2', '8.8.8.8' }
    }
    $r
}
function Resolve-DnsName { param($Name, $Type, $Server, [switch]$DnsOnly, [switch]$NoHostsFile, [switch]$QuickTimeout) if ($Server -eq '8.8.8.8') { throw (New-Object ComponentModel.Win32Exception 9003) } elseif ($Server -eq '10.0.0.2') { throw (New-Object ComponentModel.Win32Exception 1460) } }
function w32tm { if ("$args" -match 'source') { 'Local CMOS Clock' } else { '12:00:00, +412.1234567s' } }
function powershell.exe { 'False' }
function Get-SmbShare { }
function Measure-Load { [pscustomobject]@{ Cpu = 97; Apps = @([pscustomobject]@{ Name = 'sqlservr'; Count = 1; Id = 4; Cpu = 90; Ram = 9GB; Io = 5MB }); Disks = @([pscustomobject]@{ Name = '0 C:'; Number = 0; Count = 900; Ms = 80; Busy = 99 }) } }
$member = 'cpu', 'slow-disk', 'disk', 'dns', 'net-profile', 'time', 'trust'
foreach ($case in @{ role = 1; name = 'ПК в домене'; keys = $member }, @{ role = 3; name = 'сервер в домене'; keys = $member }, @{ role = 2; name = 'контроллер домена'; keys = 'cpu', 'slow-disk', 'disk', 'dns', 'net-profile', 'time', 'sysvol', 'lockout' }) {
    $role = $case.role; $m = Invoke-Diagnosis 1 1
    foreach ($k in $case.keys) { Want "$($case.name): $k" ($m.Findings.Key -contains $k) }
    $m.Skipped | ForEach-Object { "        не проверено: $_" }
    if ($env:SHOW) { $m.Findings | Where-Object { $_.Key -in $case.keys } | ForEach-Object { "        [$($_.Level)] $($_.Title)"; $_.Seen | ForEach-Object { "            $_" } } }
}
'Get-Events', 'Get-CimInstance', 'Resolve-DnsName', 'w32tm', 'powershell.exe', 'Get-SmbShare', 'Measure-Load' | ForEach-Object { Remove-Item "function:$_" }

'── Несколько машин и запуск двойным щелчком'
Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
$null = & powershell -NoProfile -ExecutionPolicy Bypass -File $diag -ComputerName 'localhost,nohost.invalid' -Seconds 2 -Out "$env:TEMP\fleet.html"
$html = Get-Content "$env:TEMP\fleet.html" -Raw -Encoding UTF8
Want 'удалённая проверка через WinRM' ($html -match [regex]::Escape($env:COMPUTERNAME) -and $html -match 'Заканчивается место на диске T:') ([regex]::Match($html, 'проверку не запустила.{0,300}').Value)
Want 'недоступная машина в сводке' ($html -match 'Имя не находится в DNS')
$null = cmd /c "`"$root\diag.cmd`" -Seconds 2 -Out `"$env:TEMP\cmd.html`""
Want 'diag.cmd' ($LASTEXITCODE -eq 2 -and (Test-Path "$env:TEMP\cmd.html")) "код $LASTEXITCODE"

"`nСбоев: $failed"; exit [int]($failed -gt 0)
