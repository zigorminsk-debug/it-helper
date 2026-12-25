# Проверяет diag.ps1 на настоящей Windows: пишет в журналы образцы событий, ломает службу, принтер и диск
# и смотрит, всё ли нашлось. Портит журналы, поэтому работает только на тестовой машине с CI=true.
if (-not $env:CI) { throw 'Тест пишет в журналы Windows. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'
trap { "::error::Тест прервался на строке $($_.InvocationInfo.ScriptLineNumber): $_" -replace '\r?\n', ' '; break }
$root = Split-Path $PSScriptRoot; $diag = "$root\diag.ps1"; $failed = 0
function Want([string]$Name, $Ok, [string]$Detail) { if ($Ok) { "  ок    $Name" } else { $script:failed++; "СБОЙ    $Name$(if ($Detail) { ": $Detail" })"; if ($env:GITHUB_ACTIONS) { "::error::${Name}: $Detail" } } }   # на GitHub сбой виден и на странице запуска
function Show($Findings) { if ($env:SHOW) { $Findings | ForEach-Object { "        [$($_.Level)] $($_.Title)$(if ($_.After) { " <- $($_.After)" })"; $_.Seen | ForEach-Object { "            $_" } } } }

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
# Переменные проверки видны и функциям, которые она вызывает, а регистр PowerShell не различает: $live в проверке подменила бы им ключ -Live.
$ast = [Management.Automation.Language.Parser]::ParseFile($diag, [ref]$null, [ref]$null)
function Find($In, [string[]]$Types) { $In.FindAll({ $args[0].GetType().Name -replace 'Ast$' -in $Types }, $true) }
function Get-Own($In) { Find $In 'AssignmentStatement', 'ForEachStatement', 'Parameter' | ForEach-Object { if ($_.Left) { if ($_.Left.GetType().Name -notmatch '^(Index|Member)') { Find $_.Left 'VariableExpression' } } elseif ($_.Variable) { $_.Variable } else { $_.Name } } | ForEach-Object { "$($_.VariablePath)" } }
$shared = Find $ast 'FunctionDefinition' | Where-Object Name -in 'Found', 'Check', 'When', 'Day', 'Often', 'Times' | ForEach-Object { $own = Get-Own $_; Find $_ 'VariableExpression' | ForEach-Object { "$($_.VariablePath)" } | Where-Object { $_ -ne '_' -and $_ -notin $own } } | Select-Object -Unique
$clash = Find $ast 'Command' | Where-Object { $_.GetCommandName() -eq 'Check' } | ForEach-Object { $c = $_; Get-Own $c | Where-Object { $_ -in $shared } | ForEach-Object { "$($c.CommandElements[1]): `$$_" } }
Want 'проверки не подменяют общие переменные' ($shared -contains 'Live' -and -not $clash) "$($clash -join ', '); общие: $($shared -join ', ')"
$base = @($ast.EndBlock.Statements | Where-Object Left | ForEach-Object { "$($_.Left.VariablePath)" })   # так же $first внутри функции подменила бы список $First
$taken = Find $ast 'FunctionDefinition' | ForEach-Object { $f = $_; Get-Own $f | Where-Object { $_ -in $base } | ForEach-Object { "$($f.Name): `$$_" } }
Want 'имена из базы знаний внутри функций не заняты' ($base -contains 'First' -and -not $taken) "$($taken -join ', ')"

$put = @(Set-Names 'Запустите: `sc.exe qc СЛУЖБА`.', 'СЛУЖБА без команды, `df`, СЛУЖБА, `ls`', 'Копия: `BACKUP DATABASE [СЛУЖБА] TO DISK = ''СЛУЖБА.bak''`' @{ 'СЛУЖБА' = 'MSSQL$1C', ' MSSQL$1C ', '', 'Bob''s]', 'a&calc', '-x', '`x', 'Spooler' })
$same = @("Запустите: ``sc.exe qc 'MSSQL`$1C'``, ``sc.exe qc 'Bob''s]'``, ``sc.exe qc Spooler``.", 'СЛУЖБА без команды, `df`, СЛУЖБА, `ls`', 'Копия: `BACKUP DATABASE [MSSQL$1C] TO DISK = ''MSSQL$1C.bak''`, `BACKUP DATABASE [Bob''s]]] TO DISK = ''Bob''''s].bak''`, `BACKUP DATABASE [Spooler] TO DISK = ''Spooler.bak''`')
Want 'имена в командах: простое, со знаками, опасные' (($put -join "`n") -ceq ($same -join "`n")) ($put -join ' / ')
Want 'имени нет: слово остаётся' ((Set-Names 'Запустите: `sc.exe qc СЛУЖБА`.' @{ 'СЛУЖБА' = $null }) -ceq 'Запустите: `sc.exe qc СЛУЖБА`.')

'── Поломки'
$null = sc.exe create diagtest binPath= C:\none.exe start= auto DisplayName= 'Проверочная служба'; $null = sc.exe start diagtest
Add-Type -TypeDefinition 'public class S : System.ServiceProcess.ServiceBase { protected override void OnStart(string[] a) { ExitCode = unchecked((int)0x80004005); Stop(); } public static void Main() { Run(new S()); } }' -ReferencedAssemblies System.ServiceProcess -OutputAssembly C:\diagtest2.exe -OutputType ConsoleApplication
$null = sc.exe create diagtest2 binPath= C:\diagtest2.exe start= auto DisplayName= 'Служба с кодом HRESULT'; $null = sc.exe start diagtest2   # код 0x80004005 в знаковое число не помещается
Add-Content "$env:SystemRoot\System32\drivers\etc\hosts" "`r`n192.0.2.10 oldserver"
Add-PrinterPort -Name testport -PrinterHostAddress 192.0.2.50; try { Add-PrinterDriver -Name 'Generic / Text Only' } catch { }   # на ARM его нет, подойдёт любой другой
foreach ($d in (Get-PrinterDriver).Name) { try { Add-Printer -Name 'Бухгалтерия' -DriverName $d -PortName testport; break } catch { } }
Set-Content "$env:TEMP\dp.txt" "create vdisk file=`"$env:TEMP\t.vhd`" maximum=3000 type=expandable`r`nselect vdisk file=`"$env:TEMP\t.vhd`"`r`nattach vdisk`r`ncreate partition primary`r`nformat fs=ntfs quick`r`nassign letter=T" -Encoding ASCII
$null = diskpart /s "$env:TEMP\dp.txt"; $null = fsutil file createnew T:\big.bin 2950000000
try {   # зеркало Storage Spaces из двух виртуальных дисков, затем один диск пропадает
    $dp = { param($Lines) Set-Content "$env:TEMP\dp.txt" $Lines -Encoding ASCII; diskpart /s "$env:TEMP\dp.txt" }
    foreach ($i in 1, 2) { $null = & $dp "create vdisk file=`"$env:TEMP\s$i.vhdx`" maximum=12000 type=expandable", "select vdisk file=`"$env:TEMP\s$i.vhdx`"", 'attach vdisk' }
    Start-Sleep 5
    $null = New-StoragePool -FriendlyName lab -StorageSubSystemFriendlyName 'Windows Storage*' -PhysicalDisks (Get-PhysicalDisk -CanPool $true | Where-Object { "$($_.BusType)" -eq 'File Backed Virtual' })
    $null = New-VirtualDisk -StoragePoolFriendlyName lab -FriendlyName 'Зеркало' -ResiliencySettingName Mirror -NumberOfDataCopies 2 -Size 2GB -ProvisioningType Fixed
    $null = Dismount-DiskImage -ImagePath "$env:TEMP\s2.vhdx"; Start-Sleep 5
    Get-VirtualDisk | ForEach-Object { "        массив: $($_.FriendlyName), $($_.HealthStatus), $($_.OperationalStatus -join '+'), $($_.DetachedReason)" }
} catch { "        Storage Spaces: $($_.Exception.Message)" }
$old = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Office14.PROPLUS'; $null = New-Item $old -Force; Set-ItemProperty $old DisplayName 'Microsoft Office профессиональный плюс 2010'
$rest = 190 - ((Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime).TotalSeconds; Start-Sleep ([math]::Max(5, $rest))   # в первые 3 минуты службы не проверяются

$null = & powershell -NoProfile -ExecutionPolicy Bypass -File $diag -Seconds 5 -Out "$env:TEMP\example.html"   # отчёт об одних настоящих поломках

'── Образцы событий в настоящих журналах'
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Etw {
    [StructLayout(LayoutKind.Sequential)] struct Desc { public ushort Id; public byte Version, Channel, Level, Opcode; public ushort Task; public ulong Keyword; }
    [StructLayout(LayoutKind.Sequential)] struct Data { public ulong Ptr; public uint Size, Reserved; }
    [DllImport("advapi32.dll")] static extern uint EventRegister(ref Guid id, IntPtr callback, IntPtr context, out long handle);
    [DllImport("advapi32.dll")] static extern uint EventWrite(long handle, ref Desc d, uint n, [In] Data[] data);
    [DllImport("advapi32.dll")] static extern uint EventUnregister(long handle);
    public static uint Write(Guid provider, ushort id, byte version, byte channel, byte level, byte opcode, ushort task, ulong keyword, byte[][] fields) {
        long h; uint r = EventRegister(ref provider, IntPtr.Zero, IntPtr.Zero, out h); if (r != 0) return r;
        var d = new Desc { Id = id, Version = version, Channel = channel, Level = level, Opcode = opcode, Task = task, Keyword = keyword };
        var data = new Data[fields.Length]; var pins = new GCHandle[fields.Length];
        for (int i = 0; i < fields.Length; i++) { pins[i] = GCHandle.Alloc(fields[i], GCHandleType.Pinned); data[i].Ptr = (ulong)pins[i].AddrOfPinnedObject().ToInt64(); data[i].Size = (uint)fields[i].Length; }
        r = EventWrite(h, ref d, (uint)data.Length, data); foreach (var p in pins) p.Free(); EventUnregister(h); return r;
    }
}
'@
$about = @{}
function Write-Typed([string]$Source, [int]$Id, [hashtable]$Set = @{}, [int]$Level) {   # Level — если он не такой, как в описании события
    # Поля берём из описания события. Текстовые заполняем их же именами: в отчёте видно, то ли поле показано.
    if (-not $about[$Source]) { $about[$Source] = @{ p = Get-WinEvent -ListProvider $Source; t = (wevtutil gp $Source /ge:true /gm:false) -join "`n" } }
    $e = $about[$Source].p.Events | Where-Object { ($_.Id -band 0xFFFF) -eq $Id -and $_.Template } | Sort-Object Version | Select-Object -Last 1
    $d = [regex]::Matches($about[$Source].t, 'value: (\d+)\s+version: (\d+)\s+opcode: (\d+)\s+channel: (\d+)\s+level: (\d+)\s+task: (\d+)\s+keywords: (0x[0-9a-fA-F]+)') | Where-Object { [uint32]$_.Groups[1].Value -eq [uint32]$e.Id -and $_.Groups[2].Value -eq "$($e.Version)" } | Select-Object -First 1
    if (-not $d) { throw "нет описания события, wevtutil ответил: $($about[$Source].t.Substring(0, [math]::Min(300, $about[$Source].t.Length)))" }
    $i = 0; $sizes = @{}   # длина строки бывает отдельным полем, тогда у самой строки нет нуля в конце
    $list = @(foreach ($f in ([xml]$e.Template).SelectNodes('//*[local-name()="data"]')) {
        $v = $Set[$i++]; $size = $f.GetAttribute('length')
        if ($f.inType -match 'UnicodeString') { $v = "$(if ($null -ne $v) { $v } else { $f.name })"; if ($size) { $sizes[$size] = $v.Length } }
        [pscustomobject]@{ Name = $f.name; Type = $f.inType; Value = $v; End = $(if (-not $size) { "`0" }) }
    })
    $fields = foreach ($f in $list) {
        $v = if ($sizes.ContainsKey($f.Name)) { $sizes[$f.Name] } else { $f.Value }; $n = if ($null -ne $v -and $v -isnot [string]) { [uint64]$v } else { [uint64]1 }; $b = [BitConverter]::GetBytes($n)
        , [byte[]]$(switch -regex ($f.Type) {
            'UnicodeString' { [Text.Encoding]::Unicode.GetBytes("$v$($f.End)"); break } 'AnsiString' { [Text.Encoding]::ASCII.GetBytes("$($f.name)`0"); break }
            'Int8' { $b[0]; break } 'Int16' { $b[0..1]; break } 'Int32|Boolean|Float' { $b[0..3]; break } 'Int64|FILETIME|Pointer|Double' { $b; break }
            'GUID' { [guid]::NewGuid().ToByteArray(); break } 'SYSTEMTIME' { [byte[]]::new(16); break } 'SID' { 1, 1, 0, 0, 0, 0, 0, 5, 18, 0, 0, 0; break } default { 1 }
        })
    }
    $g = $d.Groups; $code = [Etw]::Write($about[$Source].p.Id, [uint16]$Id, $e.Version, $g[4].Value, $(if ($Level) { $Level } else { $g[5].Value }), $g[3].Value, $g[6].Value, [Convert]::ToUInt64($g[7].Value, 16), [byte[][]]@($fields))
    if ($code) { throw (New-Object ComponentModel.Win32Exception ([int]$code)) }
}
function Write-Classic([string]$Log, [string]$Source, [int]$Id, [object[]]$Text) {
    if (-not [Diagnostics.EventLog]::SourceExists($Source)) { New-EventLog -LogName $Log -Source $Source }
    [Diagnostics.EventLog]::WriteEvent($Source, (New-Object Diagnostics.EventInstance $Id, 0, 'Error'), $Text)
}
$star = @{ 'disk-timeout' = 'storahci'; rc4 = 'Kdcsvc' }   # чем заменить «любой источник»
$plain = 0..24 | ForEach-Object { "поле$_" }
$real = @{   # что в этих полях стоит на самом деле: по ним видно, те ли имена попали в команды
    netlogon = @{ 0 = 'FILIAL' }; 'svc-crash' = @{ 0 = 'Проверочная служба' }; 'iis-pool' = @{ 0 = 'Сайт 1С' }; ntfs = @{ 0 = 'E:' }; 'vss-lost' = @{ 1 = 'F:' }; 'krb-spn' = @{ 0 = 'fs1$'; 2 = 'cifs/fs1.corp.local' }
    'dns-client' = @{ 0 = 'portal.corp.local' }; 'smb-guest' = @{ 3 = '\\NAS' }; 'sql-backup' = @{ 0 = 'BACKUP DATABASE Buh' }; 'sql-disk' = @{ 4 = 'D:\Bases\Торговля 11.mdf' }
    'smb-net' = @{ 3 = 'srv1.corp.local' }; 'trust-dc' = @{ 0 = 'CORP'; 1 = '\\DC2' }
}
$logs = [Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.GetLogNames()
$samples = @(foreach ($r in $Rules) {
    foreach ($s in $r.ev.Keys) {
        $source = if ($s -ne '*') { $s } elseif ($star[$r.key]) { $star[$r.key] } else { 'MSSQLSERVER' }
        foreach ($id in $r.ev[$s]) { [pscustomobject]@{ Rule = $r; Source = $source; Id = $id; Min = [math]::Max(1, [int]$r.min); Data = $(if ($source -in 'disk', 'storahci') { '\Device\Harddisk0\DR0', '1' } else { $n = $plain.Clone(); foreach ($i in $real[$r.key].Keys) { $n[$i] = $real[$r.key][$i] }; $n }); Why = 'не записалось' } }
    }
})
function Test-Written { Start-Sleep 3; foreach ($x in $samples | Where-Object Why) { if (@(Get-Events $x.Rule.log "*[System[Provider[@Name='$($x.Source)'] and EventID=$($x.Id) and TimeCreated[timediff(@SystemTime) <= 600000]]]").Count -ge $x.Min) { $x.Why = '' } } }
foreach ($x in $samples) {   # по описанию события, если оно есть
    try {
        $typed = (Get-WinEvent -ListProvider $x.Source -ErrorAction SilentlyContinue).Events | Where-Object { ($_.Id -band 0xFFFF) -eq $x.Id -and $_.Template -match '<data' }
        foreach ($n in 1..$x.Min) { if ($typed) { Write-Typed $x.Source $x.Id $(if ($real[$x.Rule.key]) { $real[$x.Rule.key] } else { @{} }) $(if ($x.Rule.bad) { 2 }) } else { Write-Classic $x.Rule.log $x.Source $x.Id $x.Data } }
    } catch { $x.Why = "$($_.Exception.Message)".Trim() }
}
Test-Written
foreach ($x in $samples | Where-Object Why) { try { foreach ($n in 1..$x.Min) { Write-Classic $x.Rule.log $x.Source $x.Id $x.Data } } catch { $x.Why += "; $("$($_.Exception.Message)".Trim())" } }   # иначе просто текстом
Test-Written
$fake = @($samples | Where-Object Why | ForEach-Object {   # что Windows не дала записать, проверим ниже на поддельных событиях
    "        $($_.Source) $($_.Id): $($_.Why)"
    [pscustomobject]@{ Rule = $_.Rule; Log = $_.Rule.log; ProviderName = $_.Source; Id = $_.Id; TimeCreated = Get-Date; Level = 2; Properties = @($_.Data | ForEach-Object { @{ Value = $_ } }) }
})
$fake | Where-Object { $_ -is [string] }; $fake = @($fake | Where-Object { $_ -isnot [string] })
Write-Typed 'Microsoft-Windows-Kernel-Power' 41 @{ 0 = 0x133; 6 = 0 }
Write-Typed 'Microsoft-Windows-Kernel-Power' 41 @{ 0 = 3221226010; 6 = 0 }   # 0xC000021A
Write-Typed 'Microsoft-Windows-Kernel-Power' 41 @{ 0 = 0; 6 = 0 }
Write-Typed 'Microsoft-Windows-WindowsUpdateClient' 20 @{ 0 = 2148468767; 1 = 'Накопительное обновление (KB0000001)' }   # 0x800f081f
Write-Classic 'Application' 'Microsoft-Windows-User Profiles Service' 1511 @()
Write-Typed 'Microsoft-Windows-Ntfs' 98 @{ 0 = 'Q:' } 4   # «том исправен»: в отчёт не попадает
Write-Classic 'System' 'disk' 157 '\Device\Harddisk77\DR77', '77'   # образ, который отпустила программа копирования
Write-Classic 'Veeam Backup' 'Veeam MP' 190 @("Backup job 'Ночная копия' finished with Failed.")

$task = "$env:SystemRoot\System32\taskmgr.exe"   # диспетчер задач не лежит в памяти: файл можно безопасно портить
if (Test-Path $task) { $null = takeown.exe /f $task /A; $null = icacls.exe $task /grant "*S-1-5-32-544:F"; [IO.File]::WriteAllBytes($task, [byte[]]::new(400)); "        портил $task" }
$expect = [ordered]@{ 'svc-down' = 'служба не запускается'; hosts = 'запись в hosts'; printer = 'принтер выключен'; space = 'диск заполнен'; bsod = 'синий экран'; power = 'выключение без завершения'; update = 'обновление не встало'; profile = 'временный профиль'; 'eol-office' = 'Office 2010 из дистрибутива'; backup = 'задание Veeam'; files = 'Файлы системы повреждены' }
if (-not (Get-Printer -Name 'Бухгалтерия' -ErrorAction SilentlyContinue)) { $expect.Remove('printer'); '        принтер: нет подходящего драйвера' }
$raw = "$(& powershell -NoProfile -ExecutionPolicy Bypass -File $diag -Json -Seconds 2 -Days 1)"; $code = $LASTEXITCODE
$one = $raw | ConvertFrom-Json
foreach ($r in $Rules | Where-Object { $_ -notin $fake.Rule }) { Want "$($r.key): $($r.title)" ($one.Findings.Title -contains $r.title) }
foreach ($k in $expect.Keys) { Want "${k}: $($expect[$k])" ($one.Findings.Key -contains $k) }
Want 'код выхода 2' ($code -eq 2) "$code"
Want 'коды ошибок больше 0x7FFFFFFF' ("$($one.Findings.Seen)" -match '0xC000021A STATUS_SYSTEM_PROCESS' -and "$($one.Findings.Title)" -match 'Служба с кодом HRESULT') "$($one.Skipped -join '; ')"
Want 'исправный том и отпущенный образ — не поломка' (-not ($one.Findings.Seen -match 'Q:|диск 77')) (($one.Findings.Seen -match 'Q:|диск 77') -join '; ')
if (Get-VirtualDisk | Where-Object { "$($_.HealthStatus)" -ne 'Healthy' }) { Want 'raid: зеркало Storage Spaces без диска' ("$($one.Findings.Title)" -match 'Storage Spaces «Зеркало»') }
Want 'пропавший диск не принят за исправный' (-not ($one.Findings.Seen | Where-Object { $_ -match '^диск \d.*Lost Communication' }))
Want 'сверху угроза данным' ($one.Findings[0].Key -in $First) $one.Findings[0].Title
$blamed = @($one.Findings | Where-Object { $_.Key -in 'backup', 'update', 'svc-down' -and $_.After })
Want 'чужая причина не названа' (-not $blamed) (($blamed | ForEach-Object { "$($_.Title) <- $($_.After)" }) -join '; ')
$one.Skipped | ForEach-Object { "        не проверено: $_" }
Show $one.Findings
$was = (Get-Culture).Name; Set-Culture $(if ($was -eq 'ru-RU') { 'en-US' } else { 'ru-RU' })   # запятая в числах и другой порядок в датах, как в русской Windows. В русской — наоборот
$ru = "$(& powershell -NoProfile -ExecutionPolicy Bypass -File $diag -Json -Seconds 2 -Days 1)" | ConvertFrom-Json; Set-Culture $was
$names = { param($r) $r.Skipped; $r.Findings | Where-Object Key -notin 'av', 'cpu' | ForEach-Object Title }   # Defender на свежей машине ещё запускается и обновляется, а загрузка процессора меняется от прогона к прогону
$diff = @(Compare-Object @(& $names $one) @(& $names $ru))
Want 'с другими числами и датами находки те же' (-not $diff) (($diff | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" }) -join '; ')

'── Домен, SMART, нагрузка: вместо настоящих данных образцы'
$events = ${function:Get-Events}
if ($fake) { $fake | Add-Member ScriptMethod FormatDescription { "Образец события $($this.Id)" } }
function Get-Events([string]$Log, [string]$Query, [int]$Max = 20000) {
    if ($Log -like '*TaskScheduler*') { return 1..60 | ForEach-Object { [pscustomobject]@{ Properties = @(@{ Value = '\Microsoft\Windows\CertificateServicesClient\KeyPreGenTask' }) } } }
    if ($Log -eq 'Security') { return 1..3 | ForEach-Object { [pscustomobject]@{ Properties = @(@{ Value = 'ivanov' }, @{ Value = 'PC-17' }) } } }
    & $events $Log $Query $Max
    if (-not $Log) { foreach ($f in $fake | Where-Object { $Query -match "Path='$([regex]::Escape($_.Log))'" }) { 1..[math]::Max(1, [int]$f.Rule.min) | ForEach-Object { $f } } }
}
function Get-CimInstance {
    [CmdletBinding()] param([Parameter(Position = 0)]$ClassName, $Namespace, $Filter)
    switch ($ClassName) {
        MSStorageDriver_FailurePredictStatus { [pscustomobject]@{ InstanceName = 'SCSI\DISK&VEN_X\1&2_0'; PredictFailure = $false }; return }
        MSStorageDriver_FailurePredictData { [pscustomobject]@{ InstanceName = 'SCSI\DISK&VEN_X\1&2_0'; VendorSpecific = [byte[]](16, 0, 5, 51, 0, 100, 100, 24, 0, 0, 0, 0, 0, 0, 197, 18, 0, 100, 100, 8, 0, 0, 0, 0, 0, 0) }; return }
        Win32_TerminalServiceSetting { [pscustomobject]@{ TerminalServerMode = 1; Logons = 1; SessionBrokerDrainMode = 0 }; return }
        Win32_DeviceGuard { [pscustomobject]@{ VirtualizationBasedSecurityStatus = 2 }; return }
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
function Invoke-CimMethod { param($InputObject, $MethodName) if ($MethodName -eq 'GetGracePeriodDays') { [pscustomobject]@{ DaysLeft = 9 } } }
function w32tm { if ("$args" -match 'source') { 'Local CMOS Clock' } else { '12:00:00, +412.1234567s' } }
function powershell.exe { 'False' }
function Get-SmbShare { }
function Get-Table { [pscustomobject]@{ Fresh = $false; Why = 'Нет связи.'; T = [pscustomobject]@{ Date = '2026-12-01'; Cve = [pscustomobject]@{ 'CVE-2026-2' = [pscustomobject]@{ D = '2026-11-10'; T = '.NET Framework: удалённый запуск кода' } } } } }
function Get-Exposure {   # открыто всё, что бывает
    [pscustomobject]@{ System = '26100.1'; Known = $true; Last = [pscustomobject]@{ Kb = 'KB5143580'; Build = '26100.34034'; Day = '2026-12-10'; Odd = $true; Have = $false }; End = [pscustomobject]@{ Day = '2025-10-14'; Paid = $true }; Cve = @([pscustomobject]@{ Id = 'CVE-2026-1'; Name = 'Windows HTTP.sys: утечка данных'; Score = '7.5'; Day = '2026-12-10'; Open = $true; By = 'KB5143580'; Odd = $true; Note = '' })
        Net = [pscustomobject]@{ Name = '.NET Framework 4.8.1'; Have = '4.8.1'; Need = '4.8.9366'; Kb = 'KB5137282'; Day = '2026-12-08'; Open = $true; Cve = @('CVE-2026-2') }; Exchange = [pscustomobject]@{ Have = '15.2.1'; Kb = 'KB5094139'; Day = '2026-05-14'; Open = $true; Cve = @('CVE-2026-3'); Bare = @('CVE-2026-4'); Guard = $false }
        SharePoint = [pscustomobject]@{ Have = '16.0.1'; Need = '16.0.2'; Kb = 'KB5002894, KB5002896'; Day = '2026-08-11'; Open = $true; Cve = @('CVE-2026-5') }; Office = [pscustomobject]@{ Name = 'Office Current'; Have = '1.1'; Last = '2.2'; Since = '2026-01-01' }
        Defender = [pscustomobject]@{ Have = '4.18.1, ядро 1.1.1'; Need = '4.18.26040.7, ядро 1.1.26040.8'; Open = $true; Engine = $true; Platform = $true; Cve = @('CVE-2026-7', 'CVE-2026-8') }; Sql = @([pscustomobject]@{ Name = 'SQL Server 2022, экземпляр BUH'; Have = '16.0.4003.1'; Need = '16.0.4335.5'; Kb = 'KB5133578'; Day = '2026-12-08'; Late = $true }, [pscustomobject]@{ Name = 'SQL Server 2019'; Have = '15.0.9999.1'; Need = '15.0.4430.1'; Kb = 'KB1'; Day = '2026-12-08'; Late = $false })
        Apps = @([pscustomobject]@{ Name = 'WinRAR'; Have = '7.1'; Need = '7.13'; Cve = 'CVE-2025-8088'; Url = 'https://www.rarlab.com/'; Open = $true; New = @() }, [pscustomobject]@{ Name = '7-Zip'; Have = '26.06'; Need = '24.09'; Cve = 'CVE-2025-0411'; Url = 'https://www.7-zip.org/'; Open = $false; New = @('CVE-2026-6') }) }
}
function Get-VirtualDisk {   # состояния из документации Storage Spaces
    [pscustomobject]@{ FriendlyName = 'Volume2'; HealthStatus = 'Warning'; OperationalStatus = 'Degraded', 'Incomplete'; DetachedReason = 'None' }
    [pscustomobject]@{ FriendlyName = 'Volume1'; HealthStatus = 'Unknown'; OperationalStatus = 'Detached'; DetachedReason = 'Majority Disks Unhealthy' }
}
function Measure-Load { [pscustomobject]@{ Cpu = 97; Apps = @([pscustomobject]@{ Name = 'sqlservr'; Count = 1; Id = 4; Cpu = 90; Ram = 9GB; Io = 5MB }); Disks = @([pscustomobject]@{ Name = '0 C:'; Number = 0; Count = 900; Ms = 80; Busy = 99 }) } }
function Get-ScheduledTask { param($TaskPath, $TaskName, $ErrorAction) [pscustomobject]@{ State = 'Ready' } }
function Get-ScheduledTaskInfo { process { [pscustomobject]@{ LastTaskResult = [uint32]2148073488 } } }   # 0x80090010
$bin = "$env:TEMP\raid"; $null = New-Item $bin -ItemType Directory -Force; $env:PATH += ";$bin"   # утилиты RAID-контроллеров, вывод по документации Broadcom, Huawei и HPE
Set-Content "$bin\storcli64.cmd", "$bin\storcli2.cmd", "$bin\ssacli.cmd" '@type "%~dpn0.txt"' -Encoding ASCII
Set-Content "$bin\storcli64.txt" -Encoding ASCII @'
Controller = 0
DG/VD TYPE  State Access Consist Cache Cac sCC     Size Name
0/0   RAID1 Optl  RW     Yes     RWBD  -   ON  1.745 TB main
1/1   RAID5 Dgrd  RW     No      RWBD  -   ON  5.236 TB data
2/2   RAID1 Dgrd  RW     No      RWBD  -   ON  1.745 TB logs
EID:Slt DID State DG     Size Intf Med SED PI SeSz Model            Sp Type
252:0    48 Onln   0 1.745 TB SAS  HDD N   N  512B ST9146853SS      U  -
252:3    51 Offln  1 3.637 TB SATA HDD N   N  512B ST4000NM000B     U  -
252:4    52 Rbld   2 1.745 TB SAS  HDD N   N  512B ST9146853SS      U  -
Cachevault_Info :
CVPM02 Failed 28C  -    2016/11/04
Drive /c0/e252/s0 State :
Media Error Count = 12
Predictive Failure Count = 3
S.M.A.R.T alert flagged by drive = No
'@
Set-Content "$bin\ssacli.txt" -Encoding ASCII @'
Smart Array P440ar in Slot 3 (Embedded)   (sn: PDNLH0BRH0C0AB)
      logicaldrive 1 (931.5 GB, RAID 1, OK)
      physicaldrive 1I:1:1 (port 1I:box 1:bay 1, SATA HDD, 1 TB, OK)
      physicaldrive 1I:1:2 (port 1I:box 1:bay 2, SATA HDD, 1 TB, Predictive Failure)
      physicaldrive 1I:1:3 (port 1I:box 1:bay 3, SATA HDD, 1 TB, OK, spare)
   Controller Status: OK
   Cache Status: Temporarily Disabled
   Battery/Capacitor Status: Recharging
'@
Set-Content "$bin\storcli2.txt" -Encoding ASCII @'
Controller = 0
TOPOLOGY :
 0 0    0   326:14   297 DRIVE  Conf  Online  N  558.406 GiB dflt N       -
 0 1    2   326:7    290 DRIVE  Conf  Rebuild N  558.406 GiB dflt N       -
 1 0    1   -        -   DRIVE  Conf  Missing -  558.406 GiB -    -       -
VD LIST :
DG/VD TYPE   State Access CurrentCache DefaultCache      Size Name
0/2   RAID50 Dgrd  RW     NR,WB        NR,WB        1.817 TiB
1/3   RAID1  Dgrd  RW     NR,WB        NR,WB      558.406 GiB sys
2/4   RAID1  Optl  RW     NR,WB        NR,WB      558.406 GiB base
PD LIST :
EID:Slt PID State Status  DG        Size Intf Med SED_Type SeSz Model            Sp LU/NS Count Alt-EID
326:7   290 Conf  Rebuild  0 558.406 GiB SAS  HDD -        512B ST600MM0009      U            1 -
326:14  297 Conf  Online   0 558.406 GiB SAS  HDD -        512B ST600MM0009      U            1 -
326:15  298 UConf Bad      - 558.406 GiB SAS  HDD -        512B ST600MM0009      U            1 -
326:16  299 JBOD  Good     -   7.277 TiB SATA HDD -        512B ST8000AS0002     U            1 -
Energy Pack Info :
Type    SubType Voltage(mV) Temperature(C) Status
Battery None           3896             27 Failed
Drive /c0/e326/s14 :
LU/NS 0/- Properties for Drive /c0/e326/s14  :
Predictive Failure Count = 4
Last Predictive Failure Event Sequence Number = 17
'@
$raid = @(Read-Raid -Tool утилита (Get-Content "$bin\storcli2.txt"))
Want 'разбор storcli2' ((($raid | ForEach-Object { "$($_.Level) $($_.Text)" }) -join "`n") -eq (@('warn том 0/2, RAID50, 1.817 TiB: Dgrd, идёт перестройка', 'crit том 1/3, RAID1, 558.406 GiB: Dgrd, работает без одного из дисков', 'ok том 2/4, RAID1, 558.406 GiB: Optl', 'crit диск 1 группы 1, 558.406 GiB: Missing, пропал',
    'warn диск /c0/e326/s7, 558.406 GiB: Rebuild, идёт перестройка', 'crit диск /c0/e326/s15, 558.406 GiB: Bad, неисправен', 'cache батарея Battery: Failed', 'warn диск /c0/e326/s14 предсказывает свой отказ', 'led утилита /c0/e326/s15 start locate', 'led утилита /c0/e326/s14 start locate') -join "`n")) (($raid | ForEach-Object { "$($_.Level) $($_.Text)" }) -join '; ')
$raid = @(Read-Raid -Tool утилита ((Get-Content "$bin\storcli64.txt") + (Get-Content "$bin\ssacli.txt")))
Want 'разбор storcli и ssacli' ((($raid | ForEach-Object { "$($_.Level) $($_.Text)" }) -join "`n") -eq (@('ok том 0/0, RAID1, 1.745 TB: Optl', 'crit том 1/1, RAID5, 5.236 TB: Dgrd, работает без одного из дисков', 'warn том 2/2, RAID1, 1.745 TB: Dgrd, идёт перестройка', 'crit диск /c0/e252/s3, 3.637 TB: Offln, отключён',
    'warn диск /c0/e252/s4, 1.745 TB: Rbld, идёт перестройка', 'cache батарея CVPM02: Failed', 'warn диск /c0/e252/s0 предсказывает свой отказ', 'ok том 1 (931.5 GB, RAID 1, OK)', 'ok диск 1I:1:1 (port 1I:box 1:bay 1, SATA HDD, 1 TB, OK)', 'warn диск 1I:1:2 (port 1I:box 1:bay 2, SATA HDD, 1 TB, Predictive Failure)', 'ok диск 1I:1:3 (port 1I:box 1:bay 3, SATA HDD, 1 TB, OK, spare)', 'cache Cache Status: Temporarily Disabled',
    'led утилита /c0/e252/s3 start locate', 'led утилита /c0/e252/s0 start locate', 'led утилита ctrl slot=3 pd 1I:1:2 modify led=on') -join "`n")) (($raid | ForEach-Object { "$($_.Level) $($_.Text)" }) -join '; ')
$member = 'cpu', 'slow-disk', 'disk', 'raid', 'raid-cache', 'dns', 'net-profile', 'time', 'trust', 'cve', 'cve-net', 'cve-exchange', 'cve-sharepoint', 'cve-guard', 'cve-defender', 'sql-patch', 'cve-app', 'cve-new', 'cve-office'; $role = 3
$say = @('nltest /dsgetdc:corp.local /force', '\\corp.local\SYSVOL', 'nslookup portal.corp.local 10.0.0.1', 'nslookup portal.corp.local 8.8.8.8', "sc.exe failure diagtest reset= 86400 actions= restart/60000", "Start-WebAppPool -Name 'Сайт 1С'", 'chkdsk E: /scan',
    'vssadmin resize shadowstorage /for=F: /on=F: /maxsize=20%', 'setspn -Q cifs/fs1.corp.local', 'net use \\NAS\ПАПКА /user:NAS\ПОЛЬЗОВАТЕЛЬ', "BACKUP DATABASE [Buh] TO DISK = 'Buh.bak' WITH CHECKSUM; RESTORE VERIFYONLY FROM DISK = 'Buh.bak'",
    "DECLARE @db sysname = (SELECT DB_NAME(database_id) FROM sys.master_files WHERE physical_name = 'D:\Bases\Торговля 11.mdf'); DBCC CHECKDB (@db) WITH NO_INFOMSGS", 'storcli64 /c0/e252/s3 start locate', 'storcli64 /c0/e252/s0 start locate', 'storcli2 /c0/e326/s15 start locate',
    'chkdsk E: /spotfix', 'Test-NetConnection srv1.corp.local -Port 445', 'ping -n 100 srv1.corp.local', 'nltest /sc_verify:corp.local')
$cv = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'; $ubr = (Get-ItemProperty $cv).UBR; $fresh = [int](Get-ItemProperty $cv).CurrentBuildNumber -ge 26100   # известные ошибки обновлений: только Windows 11 от 24H2
if ($fresh) { Add-Type -TypeDefinition '[assembly: System.Reflection.AssemblyFileVersion("3.0.56.0")] public class Px1 { }' -OutputAssembly "$env:TEMP\px.dll"; Copy-Item "$env:TEMP\px.dll" "$env:SystemRoot\System32\drivers\PxHlpa64.sys"; Set-ItemProperty $cv UBR 2000 -Type DWord }
foreach ($case in @{ role = 1; name = 'ПК в домене'; keys = $member + $(if ($fresh) { 'tpm-task', 'pxhlp' }); say = $say }, @{ role = 3; name = 'сервер в домене'; keys = $member + 'rds' + 'rds-drain' }, @{ role = 2; name = 'контроллер домена'; keys = 'cpu', 'slow-disk', 'disk', 'dns', 'net-profile', 'time', 'sysvol', 'lockout'; say = 'Unlock-ADAccount ivanov', 'nltest /dsgetdc:FILIAL /force', '\\corp.local\SYSVOL' }) {
    $role = $case.role; $m = Invoke-Diagnosis 1 1
    foreach ($k in $case.keys) { Want "$($case.name): $k" ($m.Findings.Key -contains $k) }
    Want "$($case.name): Storage Spaces" (@($m.Findings.Title -match 'Storage Spaces «Volume2» работает без|Storage Spaces «Volume1» недоступен').Count -eq 2)
    Want "$($case.name): без повторов" (-not ($m.Findings | Group-Object Title | Where-Object Count -gt 1)) (($m.Findings | Group-Object Title | Where-Object Count -gt 1).Name -join '; ')
    if ($role -eq 1) {
        foreach ($r in $fake.Rule | Select-Object -Unique) { if ($r.log -in $logs) { Want "$($r.key): $($r.title) (образец)" ($m.Findings.Title -contains $r.title) } else { "        $($r.key): журнала «$($r.log)» здесь нет" } }
        Show ($m.Findings | Where-Object { $_.Title -in $fake.Rule.title })
    }
    $commands = @([regex]::Matches(($m.Findings.Fix -join "`n"), '`([^`]+)`') | ForEach-Object { $_.Groups[1].Value })   # известные имена уже стоят в командах
    foreach ($c in $case.say) { Want "$($case.name): команда $c" ($commands -contains $c) "$(($commands | Where-Object { $_ -like "$(($c -split ' ')[0])*" }) -join ' / ')" }
    $empty = @($commands | Where-Object { ($_ -replace 'ПАПКА|ПОЛЬЗОВАТЕЛЬ|УЧЁТКА|КЛЮЧ|\\\\СЕРВЕР\\C\$') -cmatch '[А-ЯЁ]{3,}' } | Select-Object -Unique)   # этого программа знать не может
    Want "$($case.name): в командах нет слов вместо известных имён" (-not $empty) ($empty -join ' / ')
    Want "$($case.name): заплатка только с продлением ESU" ("$(($m.Findings | Where-Object Key -eq 'cve').Fix)" -match 'закончилась 14\.10\.2025.*получают только .*ESU') "$(($m.Findings | Where-Object Key -eq 'cve').Fix)"
    Want "$($case.name): старая таблица уязвимостей названа" (@($m.Skipped) -match 'таблица от 01\.12\.2026.*Нет связи') ($m.Skipped -join ' / ')
    $m.Skipped | ForEach-Object { "        не проверено: $_" }
    Show ($m.Findings | Where-Object { $_.Key -in $case.keys })
}
Set-ItemProperty $cv UBR $ubr -Type DWord; Remove-Item "$env:SystemRoot\System32\drivers\PxHlpa64.sys", $old -Recurse -ErrorAction SilentlyContinue
'Get-Events', 'Get-ScheduledTask', 'Get-ScheduledTaskInfo', 'Get-CimInstance', 'Invoke-CimMethod', 'Resolve-DnsName', 'w32tm', 'powershell.exe', 'Get-SmbShare', 'Get-VirtualDisk', 'Measure-Load', 'Get-Table', 'Get-Exposure' | ForEach-Object { Remove-Item "function:$_" }

'── Запуск разными способами'
$run = '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $diag, '-Seconds', 2, '-Days', 1
Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
$null = & powershell $run -ComputerName 'localhost,nohost.invalid' -Out "$env:TEMP\fleet.html"
$html = Get-Content "$env:TEMP\fleet.html" -Raw -Encoding UTF8
Want 'удалённая проверка через WinRM' ($html -match [regex]::Escape($env:COMPUTERNAME) -and $html -match 'Заканчивается место на диске T:') ([regex]::Match($html, 'проверку не запустила.{0,300}').Value)
Want 'недоступная машина в сводке' ($html -match 'Имя не находится в DNS')
$both = "$(& powershell $run -ComputerName 'localhost,nohost.invalid' -Json)" | ConvertFrom-Json
Want 'JSON для нескольких машин' (@($both).Count -eq 2 -and @($both).Host -contains 'nohost.invalid')

$null = cmd /c "`"$root\diag.cmd`" -Seconds 2 -Out `"$env:TEMP\cmd.html`""
Want 'diag.cmd' ($LASTEXITCODE -eq 2 -and (Test-Path "$env:TEMP\cmd.html")) "код $LASTEXITCODE"

# Без прав администратора diag.cmd просит их и запускает себя снова. Вместо fltmc ставим программу, которая сначала отвечает «прав нет».
Add-Type -OutputType ConsoleApplication -OutputAssembly "$bin\fltmc.exe" -TypeDefinition 'using System.IO; class P { static int Main() { var f = Path.Combine(Path.GetTempPath(), "uac.txt"); if (File.Exists(f)) return 0; File.WriteAllText(f, ""); return 1; } }'
$path = $env:PATH; $env:PATH = "$bin;$path"
$null = cmd /c "`"$root\diag.cmd`" -Seconds 2 -Out `"$env:TEMP\uac.html`""; $env:PATH = $path
for ($i = 0; $i -lt 60 -and -not (Test-Path "$env:TEMP\uac.html"); $i++) { Start-Sleep 2 }
Want 'diag.cmd: перезапуск с правами администратора' ((Test-Path "$env:TEMP\uac.txt") -and (Test-Path "$env:TEMP\uac.html")) "проверка прав: $(Test-Path "$env:TEMP\uac.txt"), отчёт: $(Test-Path "$env:TEMP\uac.html")"

$sys = "$env:SystemRoot\Temp\sys.html"   # так запускают планировщик, SCCM, Intune и RMM
$copy = "$env:SystemRoot\Temp\diag.ps1"; $crlf = $text.Contains("`r`n")   # и с другими окончаниями строк: в ZIP и после git clone они разные
[IO.File]::WriteAllText($copy, $(if ($crlf) { $text.Replace("`r`n", "`n") } else { $text.Replace("`n", "`r`n") }), (New-Object Text.UTF8Encoding $true))
$null = Register-ScheduledTask diagtest -User SYSTEM -RunLevel Highest -Force -Action (New-ScheduledTaskAction -Execute powershell.exe -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$copy`" -Seconds 2 -Out `"$sys`"")
Start-ScheduledTask diagtest; for ($i = 0; $i -lt 90 -and -not (Test-Path $sys); $i++) { Start-Sleep 2 }
Want "запуск от имени SYSTEM, строки $(if ($crlf) { 'LF' } else { 'CRLF' })" (Test-Path $sys)

# Так diag.ps1 запускает программа. Срок — 9 секунд: образцы событий старше, в отчёт они попасть не должны.
$lines = @(& powershell $run[0..6] -Days 0.0001 -Live -Out "$env:TEMP\live.html" | Where-Object { $_ -like '{*' } | ForEach-Object { $_ | ConvertFrom-Json }); $end = $lines[-1]
$steps = @($lines | Where-Object Step).Count; $differ = Compare-Object @($lines | Where-Object Found | ForEach-Object Found | Select-Object -Unique) @($end.Result.Findings.Title | Select-Object -Unique)
Want 'строки для программы' ($steps -ge 30 -and -not $differ -and $end.Ticket -match $env:COMPUTERNAME -and (Test-Path "$env:TEMP\live.html")) "проверок: $steps, разошлось: $($differ.InputObject -join '; ')"
$local = @($both | Where-Object Host -eq $env:COMPUTERNAME).Findings
Want 'дробный срок отсекает старые события' ($local.Key -contains 'ntfs' -and $end.Result.Findings.Key -notcontains 'ntfs' -and $end.Result.Findings.Key -contains 'space') "за сутки: $($local.Key -join ', '); за 9 с: $($end.Result.Findings.Key -join ', ')"
$said = & powershell -NoProfile -ExecutionPolicy Bypass -File $copy -Live -Linux root@localhost   # рядом нет diag.sh
Want 'сбой самой проверки программа узнает' ($LASTEXITCODE -eq 3 -and "$said" -match '"Error":.*diag\.sh') "код ${LASTEXITCODE}: $said"

if (Get-Service sshd -ErrorAction SilentlyContinue) {   # Linux под рукой нет, на другом конце SSH отвечает bash из Git
    $null = New-Item HKLM:\SOFTWARE\OpenSSH -Force; Set-ItemProperty HKLM:\SOFTWARE\OpenSSH DefaultShell "$env:ProgramFiles\Git\bin\bash.exe"
    $dot = "$env:USERPROFILE\.ssh"; $null = New-Item $dot -ItemType Directory -Force; $null = cmd /c "ssh-keygen -q -t ed25519 -N `"`" -f `"$dot\id_ed25519`" 2>&1"
    $keys = "$env:ProgramData\ssh\administrators_authorized_keys"; $null = New-Item (Split-Path $keys) -ItemType Directory -Force
    Copy-Item "$dot\id_ed25519.pub" $keys -Force; $null = icacls $keys /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F'
    Start-Service sshd; cmd /c "ssh-keyscan localhost > `"$dot\known_hosts`" 2>nul"
    $ssh = "$(& powershell $run -Linux "$env:USERNAME@localhost,nobody@localhost" -Json)" | ConvertFrom-Json; $ssh = @($ssh)
    Want 'проверка по SSH' ($ssh.Count -eq 2 -and @($ssh | Where-Object { $_.Load }).Count -eq 1) (($ssh | ForEach-Object { "$($_.Host): $($_.OS), $($_.Findings[0].Seen -join '; ')" }) -join ' / ')
    Want 'отказ SSH назван в сводке' (@($ssh | Where-Object Host -eq 'nobody@localhost').Findings.Seen -match 'denied|refused')
}

'── Сломано то, на чём держится сама проверка'
foreach ($i in 1..30) { $rest = (New-Object IO.DriveInfo T).AvailableFreeSpace; if ($rest -lt 24KB) { break }; $null = fsutil file createnew "T:\$i.bin" ([math]::Floor($rest / 8192) * 4096) }   # каждый раз половина остатка
$said = "$(& powershell $run -Out T:\full.html)"; $code = $LASTEXITCODE
Want 'диск полон: проверка проходит, обрывка отчёта нет' ($code -eq 2 -and $said -match 'Отчёт не сохранился: \S' -and -not (Test-Path T:\full.html)) "код $code, свободно $rest. $($said.Substring([math]::Max(0, $said.Length - 200)))"

$lock = '__PSLockdownPolicy'; [Environment]::SetEnvironmentVariable($lock, '4', 'Machine')   # ограниченный режим PowerShell без настоящей политики
$said = "$(& powershell $run)"; $code = $LASTEXITCODE; [Environment]::SetEnvironmentVariable($lock, $null, 'Machine')
Want 'ограниченный режим PowerShell назван' ($code -eq 3 -and $said -match 'ограниченном режиме') "код ${code}: $said"

$id = (Get-CimInstance Win32_Service -Filter "Name='Winmgmt'").ProcessId; [Diagnostics.Process]::EnterDebugMode()
Set-Service Winmgmt -StartupType Disabled; try { Stop-Service Winmgmt -Force } catch { "        $_"; Stop-Process -Id $id -Force }
$off = "$(& powershell $run -Json)"; $code = $LASTEXITCODE
Set-Service Winmgmt -StartupType Automatic; Start-Service Winmgmt   # ремонт по совету из отчёта
$off = @(($off | ConvertFrom-Json).Findings); $back = @(("$(& powershell $run -Json)" | ConvertFrom-Json).Findings); "        WMI отключена: $($off[0].Seen)"
Want 'WMI отключена: названа, и совет помогает' ($code -eq 2 -and $off.Count -eq 1 -and $off[0].Title -eq 'Служба WMI не работает' -and $off[0].Seen -and $back.Count -gt 3 -and $back.Title -notcontains $off[0].Title) "код $code, $($off.Title -join '; '), потом находок $($back.Count)"

"`nСбоев: $failed"; exit [int]($failed -gt 0)
