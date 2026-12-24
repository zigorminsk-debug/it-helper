# Проверяет it-csl-helper.exe так, как им пользуются: открывает окно, нажимает кнопки, заполняет поля и читает страницу.
# Меняет настройки, службы и учётные записи Windows, поэтому работает только на тестовой машине с CI=true.
param([string]$Exe = "$PSScriptRoot\..\dist\it-csl-helper.exe", [string]$Shots = "$env:TEMP\shots")
if (-not $env:CI) { throw 'Тест меняет настройки Windows. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'; $failed = 0; $Exe = (Resolve-Path $Exe).ProviderPath
trap { "::error::Тест прервался на строке $($_.InvocationInfo.ScriptLineNumber): $_" -replace '\r?\n', ' '; break }
Add-Type -AssemblyName System.Windows.Forms
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System; using System.Drawing; using System.Reflection; using System.Runtime.InteropServices; using System.Text;
public static class Page {   // страница встроенного браузера в окне другой программы
    delegate bool Each(IntPtr h, IntPtr p); struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h, Each f, IntPtr p);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint RegisterWindowMessage(string s);
    [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, IntPtr l, uint flags, uint ms, out IntPtr result);
    [DllImport("oleacc.dll")] static extern int ObjectFromLresult(IntPtr r, ref Guid id, IntPtr w, [MarshalAs(UnmanagedType.IDispatch)] out object o);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out Rect r);
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool EnumWindows(Each f, IntPtr p);
    [DllImport("user32.dll")] static extern int GetWindowThreadProcessId(IntPtr h, out int process);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
    [DllImport("ntdll.dll")] public static extern int NtSuspendProcess(IntPtr process);
    [DllImport("ntdll.dll")] public static extern int NtResumeProcess(IntPtr process);
    public static object Document(IntPtr window) {
        IntPtr ie = IntPtr.Zero, r; object doc; var name = new StringBuilder(99); var id = new Guid("332c4425-26cb-11d0-b483-00c04fd90119");   // IHTMLDocument2
        EnumChildWindows(window, delegate(IntPtr h, IntPtr p) { GetClassName(h, name, 99); if (name.ToString() == "Internet Explorer_Server") ie = h; return ie == IntPtr.Zero; }, IntPtr.Zero);
        SendMessageTimeout(ie, RegisterWindowMessage("WM_HTML_GETOBJECT"), IntPtr.Zero, IntPtr.Zero, 2, 3000, out r);
        return r != IntPtr.Zero && ObjectFromLresult(r, ref id, IntPtr.Zero, out doc) == 0 ? doc : null;
    }
    public static object Call(object o, string name, params object[] args) { return o.GetType().InvokeMember(name, BindingFlags.InvokeMethod | BindingFlags.GetProperty, null, o, args); }
    public static bool Accept(int process) {   // нажать «Сохранить» в окне Windows «Сохранить как»
        IntPtr dialog = IntPtr.Zero; var name = new StringBuilder(99);
        EnumWindows(delegate(IntPtr h, IntPtr p) { int id; GetWindowThreadProcessId(h, out id); GetClassName(h, name, 99); if (id == process && name.ToString() == "#32770") dialog = h; return true; }, IntPtr.Zero);
        return dialog != IntPtr.Zero && PostMessage(dialog, 0x0111, (IntPtr)1, IntPtr.Zero);   // WM_COMMAND, IDOK
    }
    public static void Shot(IntPtr window, string file) {
        Rect r; GetWindowRect(window, out r);
        using (var b = new Bitmap(r.Right - r.Left, r.Bottom - r.Top)) { using (var g = Graphics.FromImage(b)) { var dc = g.GetHdc(); PrintWindow(window, dc, 2); g.ReleaseHdc(dc); } b.Save(file); }
    }
}
'@
$null = [Page]::SetProcessDPIAware(); $null = New-Item $Shots -ItemType Directory -Force

function Want([string]$Name, $Ok, [string]$Detail) { if ($Ok) { "  ок    $Name" } else { $script:failed++; "СБОЙ    $Name$(if ($Detail) { ": $Detail" })"; if ($env:GITHUB_ACTIONS) { "::error::${Name}: $($Detail -replace '\s+', ' ')" } } }
function Wait-For([string]$What, [scriptblock]$Do, [int]$Seconds = 20) {
    $until = (Get-Date).AddSeconds($Seconds)
    do { $x = try { & $Do } catch { $null }; if ($x) { return $x }; Start-Sleep -Milliseconds 250 } while ((Get-Date) -lt $until)
    try { Shot 'error' } catch { }
    $page = try { Read-Page } catch { "ничего, $_" }; throw "не дождались: $What. На экране: $($page -replace '\s+', ' ')"
}
function Stop-App { if ($app -and -not $app.HasExited) { $null = taskkill.exe /T /F /PID $app.Id; $null = $app.WaitForExit(10000) } }
function Start-App([switch]$Weak) {   # Weak — без прав администратора
    if ($Weak) { $null = runas.exe /trustlevel:0x20000 "`"$Exe`""; $script:app = Wait-For 'программа без прав' { Get-Process it-csl-helper -ErrorAction SilentlyContinue | Select-Object -First 1 } }
    else { $script:app = Start-Process $Exe -PassThru }
    $null = Wait-For 'первая страница' { $app.Refresh(); $script:main = $app.MainWindowHandle; Test-Part 'local' } 60
}
function Part([string]$Name, [scriptblock]$Do, [switch]$Weak) {   # у каждой части своё окно: сбой в одной не мешает остальным
    "── $Name"
    try { Start-App -Weak:$Weak; & $Do } catch { Want $Name $false "$_"; $_.ScriptStackTrace } finally { Stop-App }
}
function Shot([string]$Name) { [Page]::Shot($main, "$Shots\$Name.png") }
function Get-Part([string]$Id) { [Page]::Call([Page]::Document($main), 'getElementById', $Id) }
function Test-Part([string]$Id) { $e = Get-Part $Id; $e -and $e -isnot [DBNull] }
function Read-Page { 'actions', 'build', 'main' | ForEach-Object { [Page]::Call((Get-Part $_), 'innerText') } | Out-String }
function Invoke-Page([string]$Script) { $null = [Page]::Call([Page]::Call([Page]::Document($main), 'parentWindow'), 'setTimeout', $Script, 0) }   # не ждём: сценарий может открыть диалог
function Click([string]$Id) { $null = Wait-For "кнопка $Id" { Test-Part $Id }; Invoke-Page "document.getElementById('$Id').click()" }
function Click-Text([string]$Text) { Invoke-Page "[].filter.call(document.getElementsByTagName('button'), function (b) { return b.textContent === '$Text'; })[0].click()" }
function Type-In([string]$Id, [string]$Text) { Invoke-Page "document.getElementById('$Id').value = '$Text'"; Start-Sleep -Milliseconds 300 }
function Wait-Result { $null = Wait-For 'итог проверки' { Test-Part 'again' } 300; Read-Page }
function Get-Child([string]$Pattern) { @(Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match $Pattern }) }
$garbage = "$env:TEMP\it-csl-helper-*"
function Wait-Message { $null = Wait-For 'сообщение на первой странице' { Test-Part 'message' } 60; Read-Page }
function New-Drive([string]$Letter, [string]$Format) {   # виртуальный диск на 100 МБ
    Set-Content "$temp\dp.txt" "create vdisk file=`"$temp\$Letter.vhd`" maximum=100", "select vdisk file=`"$temp\$Letter.vhd`"", 'attach vdisk', 'create partition primary', "format fs=$Format quick", "assign letter=$Letter" -Encoding ASCII
    $null = diskpart.exe /s "$temp\dp.txt"
}
function Fill-Drive([string]$Letter, [long]$Leave) {   # каждый раз половина остатка
    foreach ($i in 1..60) { $rest = (New-Object IO.DriveInfo $Letter).AvailableFreeSpace; if ($rest -lt $Leave) { return }; $null = fsutil.exe file createnew "${Letter}:\fill$i.bin" ([math]::Floor($rest / 8192) * 4096) }
}

'── Подготовка'
# Как на серверах: усиленная безопасность Internet Explorer запрещает страницам сценарии. Программе это мешать не должно.
$esc = 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{A509B1A7-37EF-4b3f-8CFC-4F3A74704073}'; $zones = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings\Zones'
if (Test-Path $esc) { Set-ItemProperty $esc IsInstalled 1; Start-Process rundll32.exe 'iesetup.dll,IEHardenAdmin' -Wait }
else { foreach ($z in 0, 3) { $null = New-Item "$zones\$z" -Force; Set-ItemProperty "$zones\$z" 1400 3 -Type DWord } }
$null = sc.exe create diagtest binPath= C:\none.exe start= auto DisplayName= 'Проверочная служба'
$defender = "$env:ProgramFiles\Windows Defender\MpCmdRun.exe"
if (Test-Path $defender) {
    for ($i = 0; $i -lt 18; $i++) { $said = "$(& $defender -Scan -ScanType 3 -File $Exe -DisableRemediation)"; $code = $LASTEXITCODE; if ($said -notmatch 'Failed with hr') { break }; Start-Sleep 10 }   # после загрузки Windows он запускается не сразу
    if ($said -match 'Failed with hr') { "::warning::Microsoft Defender на этой машине не работает и программу не проверил: $said" } else { Want 'Microsoft Defender не возражает' ($code -eq 0) $said }
}
$rest = 200 - ((Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime).TotalSeconds; if ($rest -gt 0) { Start-Sleep $rest }   # в первые 3 минуты после загрузки проверка служб молчит

Part 'Окно' {
    Shot '1-start'; $text = Read-Page
    Want 'первая страница' ($text -match 'Машины в сети' -and $text -notmatch 'без прав') $text
    Want 'номер сборки' ($text -match "$(if ($n = (Get-Item $Exe).VersionInfo.FileMajorPart) { "Сборка $n\b" } else { 'Без номера' })") $text
    Click 'build'; Want 'ссылка открывается в браузере' (Wait-For 'браузер' { Get-Child 'zigorminsk-debug/it-helper/releases' } 40)
}
Part 'Остановка' {
    Click 'local'; $null = Wait-For 'проверка запустилась' { Get-Child 'Live = ' }; Start-Sleep 3; Shot '2-progress'
    Click 'stop'; $null = Wait-For 'возврат на первую страницу' { Test-Part 'local' }
    Want 'кнопка «Остановить»' ((Read-Page) -match 'Проверка остановлена' -and -not (Get-Child 'Live = ') -and -not (Test-Path $garbage)) (Read-Page)
}
Part 'Этот компьютер' {
    Click 'local'; $text = Wait-Result; Shot '3-result'
    Want 'настоящие поломки на экране' ($text -match 'Проверочная служба' -and $text -match 'Проверено сегодня') $text
    Click 'ticket'; Start-Sleep 1; $clip = [Windows.Forms.Clipboard]::GetText()
    Want 'текст для заявки' ($clip -match 'Проверочная служба' -and $clip -match 'Что делать:') $clip
    $file = Join-Path ([Environment]::GetFolderPath('MyDocuments')) "diag-$env:COMPUTERNAME-$(Get-Date -Format yyyy-MM-dd).html"; Remove-Item $file -ErrorAction SilentlyContinue
    Click 'save'; $null = Wait-For 'сохранённый отчёт' { $null = [Page]::Accept($app.Id); Start-Sleep 1; Test-Path $file } 40
    Want 'сохранённый отчёт' ((Get-Content $file -Raw -Encoding UTF8) -match 'Проверочная служба')
    Click 'console'; $shell = Wait-For 'окно PowerShell' { Get-Child '-NoExit' }; Want 'кнопка «Открыть PowerShell»' $shell; $shell | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
}
Part 'После ремонта' {
    $null = sc.exe delete diagtest; Invoke-Page "document.querySelectorAll('.history button')[0].click()"; $null = Wait-Result
    Click 'again'; Start-Sleep 1; $text = Wait-Result; Shot '4-after'
    Want 'исправленное названо' ($text -match '✓[^\n]*Проверочная служба' -and $text -match 'В журналах только новое') $text
}
Part 'Прошлые проверки' {
    Shot '5-history'; Invoke-Page "document.querySelectorAll('.history button')[1].click()"; $text = Wait-Result
    Want 'прошлая проверка открывается' ($text -match 'Проверочная служба' -and $text -notmatch 'В журналах только новое') $text
}
Part 'Машины в сети' {
    Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
    $password = "Пароль-$([guid]::NewGuid())"; $null = New-LocalUser diagadmin -Password (ConvertTo-SecureString $password -AsPlainText -Force); Add-LocalGroupMember -SID S-1-5-32-544 -Member diagadmin
    $fill = { Type-In 'names' 'localhost\nnohost.invalid\nroot@nohost.invalid'; Type-In 'user' "$env:COMPUTERNAME\\diagadmin"; Type-In 'password' $password; Type-In 'days' '1' }
    $uac = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'; Set-ItemProperty $uac LocalAccountTokenFilterPolicy 0 -Type DWord   # так в обычной Windows: своему администратору по сети отказано
    & $fill; Click 'fleet'; $null = Wait-Result; Click-Text 'localhost'; $null = Wait-For 'страница машины' { Test-Part 'back' }; $text = Read-Page; Want 'почему отказано в доступе' ($text -match 'LocalAccountTokenFilterPolicy') $text
    Set-ItemProperty $uac LocalAccountTokenFilterPolicy 1 -Type DWord; Click 'tab-home'; $null = Wait-For 'первая страница' { Test-Part 'fleet' }
    & $fill; Click 'fleet'; Start-Sleep 2; Shot '6-fleet-progress'; $text = Wait-Result; Shot '7-fleet'
    Want 'сводка по трём машинам' ($text -match 'Проверено: 3 машины' -and $text -match '(?m)^nohost\.invalid.*Не удалось подключиться' -and $text -match '(?m)^root@nohost\.invalid.*Не удалось подключиться' -and $text -match 'localhost[^\n]*(Срочно|Важно|К сведению|Сбоев не найдено)') $text
    Click-Text 'localhost'; $null = Wait-For 'страница машины' { Test-Part 'back' }; $text = Read-Page
    Want 'подробности машины из сводки' ($text -match 'Windows' -and $text -notmatch 'Не удалось подключиться') $text
    Click 'back'; $null = Wait-For 'сводка' { (Read-Page) -match 'Проверено: 3 машины' }; Click-Text 'root@nohost.invalid'; $null = Wait-For 'страница машины' { Test-Part 'back' }
    Click 'console'; $shell = Wait-For 'окно SSH' { Get-Child '/k ssh root@nohost\.invalid' }; Want 'кнопка «Открыть SSH»' $shell; $shell | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Click 'brand'; $null = Wait-For 'первая страница' { Test-Part 'names' }; Type-In 'names' 'localhost'; Type-In 'password' 'неверный'
    Click 'fleet'; $text = Wait-Result; Shot '8-denied'
    Want 'неверный пароль назван, а проблемы не названы исправленными' ($text -match 'проверку не запустила' -and $text -notmatch '✓') $text
}
Part 'Печать' {
    Add-PrinterPort -Name testport -PrinterHostAddress 192.0.2.50; Add-PrinterPort -Name 'nul:'; Add-Printer -Name 'Склад' -DriverName 'Microsoft Print To PDF' -PortName 'nul:'; Add-Printer -Name 'Архив' -DriverName 'Microsoft Print To PDF' -PortName testport
    Click 'tab-print'; $null = Wait-For 'страница печати' { Test-Part 'printers-drop' } 90; $text = Read-Page; Shot '13-print'
    Want 'служба, принтеры и связь с ними' ($text -notmatch 'object' -and $text -match 'Работает' -and $text -match '(?s)Архив.*не отвечает' -and $text -match 'Склад' -and $text -match 'Лишние драйверы: \d+') $text
    Click 'rights-all'; $null = Wait-For 'вопрос' { Test-Part 'ask' }; Shot '14-ask'; Click 'no'; Start-Sleep 1; Want 'отказ ничего не меняет' (-not (Test-Part 'ask') -and (Read-Page) -match 'права обычные')
    Click 'rights-all'; Click 'yes'; $null = Wait-For 'права для всех' { Test-Part 'rights-back' } 60; Want 'полные права для всех' ((Read-Page) -match 'полные права есть у всех' -and "$((Get-Acl "$env:windir\System32\spool\PRINTERS").Sddl)" -match 'FA;;;WD') (Read-Page)
    Click 'rights-back'; Click 'yes'; $null = Wait-For 'обычные права' { Test-Part 'rights-all' } 60; Want 'обычные права вернулись' ("$((Get-Acl "$env:windir\System32\spool\PRINTERS").Sddl)" -notmatch ';;;WD')
    Click 'printers-drop'; Start-Sleep 1; Want 'без галочек ничего не удаляется' (-not (Test-Part 'ask'))
    Invoke-Page "[].forEach.call(document.querySelectorAll('.pick input'), function (b) { b.checked = b.title === 'Склад' || b.title === 'Архив'; })"; Click 'printers-drop'; $null = Wait-For 'вопрос' { Test-Part 'ask' }; Click 'yes'
    $null = Wait-For 'итог удаления' { (Test-Part 'said') -and (Read-Page) -match 'далён принтер' } 60; $text = Read-Page; Shot '15-removed'
    Want 'отмеченные принтеры удалены' ($text -match 'Удалён принтер «Склад»' -and $text -match 'Удалён принтер «Архив»' -and -not (Get-Printer | Where-Object Name -in 'Склад', 'Архив')) $text
}
Part 'Обновления' {
    Click 'tab-updates'; $null = Wait-For 'сверка с уязвимостями' { (Read-Page) -match 'Чем закрыть' } 90; $text = Read-Page; Shot '19-updates'
    Want 'сверка с уязвимостями' ($text -match 'Таблица уязвимостей от \d\d\.\d\d\.20\d\d' -and $text -match '(?m)^Windows' -and $text -match 'Закрытые: \d+|открыто уязвимостей: \d+' -and $text -notmatch 'Свежая таблица не скачалась|object|undefined|null') $text
    Click 'find-default'; $null = Wait-For 'список обновлений' { (Read-Page) -match 'Включить и найти|Найти снова' } 600; if (Test-Part 'enable') { Click 'enable'; Click 'yes'; $null = Wait-For 'список обновлений' { (Read-Page) -match 'Найти снова' } 600 }
    $text = Read-Page; Shot '20-offer'; Want 'что предлагает Windows' ($text -match 'Найти снова' -and $text -notmatch 'object|undefined') $text
}
Part 'Госпорталы' {
    Click 'tab-portals'; $null = Wait-For 'список порталов' { (Read-Page) -match 'Что проверено' } 120; $text = Read-Page; Shot '21-portals'
    Want 'порталы и настройки' ($text -match 'ЭСЧФ' -and $text -match 'Не хватает всем: Криптопровайдер Avest CSP' -and $text -match 'Режим Internet Explorer в Edge' -and $text -notmatch 'object|undefined') $text
    Click 'portal-zone'; Click 'yes'; $null = Wait-For 'настройка узлов' { Test-Part 'said' } 120; $text = Read-Page; Want 'надёжные узлы настроены' ($text -match 'В надёжных узлах: vat\.gov\.by' -and $text -match '(?s)Надёжные узлы и ActiveX.{0,200}настроены') $text
}
Part 'Инструменты' {
    Click 'tab-tools'; $null = Wait-For 'список инструментов' { Test-Part 'tool-net-host' }; Shot '16-tools'; $text = Read-Page
    Want 'инструменты и окна Windows' ($text -match 'Восстановить файлы Windows' -and $text -match 'Службы' -and $text -notmatch 'DHCP') $text
    Click-Text 'Службы'; $mmc = Wait-For 'окно служб' { Get-Child 'services\.msc' }; Want 'окно Windows открывается' $mmc; $mmc | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Click 'tool-net-host'; $null = Wait-For 'поле адреса' { Test-Part 'field' }; Type-In 'field' 'nohost.invalid'; Click 'go'; $null = Wait-For 'ответ' { Test-Part 'copy' } 60; $text = Read-Page; Shot '17-address'
    Want 'ответ инструмента' ($text -match 'Проверить адрес: nohost\.invalid' -and $text -match 'DNS: имени nohost\.invalid нет') $text
    Click 'copy'; Start-Sleep 1; Want 'ответ копируется' ([Windows.Forms.Clipboard]::GetText() -match 'имени nohost\.invalid нет')
    Click 'back'; Click 'tool-win-repair'; $null = Wait-For 'вопрос' { Test-Part 'ask' }; Click 'yes'; $null = Wait-For 'DISM' { Get-Child 'cleanup-image /restorehealth' } 60; Start-Sleep 2
    Want 'пока инструмент работает, других страниц нет' ([Page]::Call((Get-Part 'tab-print'), 'disabled'))
    Click 'stop'; $null = Wait-For 'остановка' { Test-Part 'said' } 30; Want 'инструмент останавливается' ((Read-Page) -match 'Остановлено на полпути' -and -not (Get-Child 'cleanup-image /restorehealth') -and -not (Test-Path $garbage)) "процессов: $(@(Get-Child 'cleanup-image /restorehealth').Count), папок: $(@(Get-Item $garbage).Count), держит: $((Get-Process | Where-Object Path -like '*\it-csl-helper-*').Name), внутри: $((Get-ChildItem $garbage -Recurse -Force | Select-Object -First 6 | ForEach-Object { "$($_.FullName) $($_.Attributes) $((Get-Acl -LiteralPath $_.FullName).Sddl)" }) -join '; '). $(Read-Page)"
}
Part 'О программе' {
    Click 'tab-about'; $null = Wait-For 'страница' { (Read-Page) -match 'Разработчик' }; $text = Read-Page; Shot '18-about'; $about = (Get-Item $Exe).VersionInfo
    Want 'разработчик на странице и в свойствах файла' ($text -match 'Группа компаний «Компьютерная безопасность»' -and $text -match 'csl\.by' -and $about.CompanyName -match 'Компьютерная безопасность' -and $about.ProductName -match '^IT CSL Helper' -and $app.MainWindowTitle -eq 'IT CSL Helper') "$text $($about.CompanyName) $($about.ProductName) $($app.MainWindowTitle)"
}
Part 'Закрытие во время проверки' {
    Click 'local'; $null = Wait-For 'проверка запустилась' { Get-Child 'Live = ' }; Start-Sleep 2
    $null = $app.CloseMainWindow(); $gone = $app.WaitForExit(20000)
    Want 'за собой ничего не оставляет' ($gone -and -not (Get-Child 'Live = ') -and -not (Test-Path $garbage)) "закрылась: $gone, проверок: $(@(Get-Child 'Live = ').Count), папок: $(@(Get-Item $garbage).Count)"
}
Part 'Без прав администратора' -Weak {
    $text = Read-Page; Click 'local'; $result = Wait-Result; Shot '9-weak'
    Want 'проверка без прав администратора' ($text -match 'без прав администратора' -and $result -match 'Проверено сегодня' -and $result -match 'Не проверено') "$text $result"
    Click 'tab-print'; $null = Wait-For 'печать' { Test-Part 'spool-restart' } 60; $text = Read-Page; Want 'печать без прав администратора' ($text -match 'не даст ей ничего изменить' -and $text -match 'Принтеры: \d' -and $text -match 'нужны права администратора') $text
    Click 'brand'; $null = Wait-For 'первая страница' { Test-Part 'local' }; Click-Text 'Перезапустить с правами'
    $new = Wait-For 'новое окно' { Get-Process it-csl-helper -ErrorAction SilentlyContinue | Where-Object Id -ne $app.Id | Select-Object -First 1 } 40   # прав на машинах GitHub оно не получит: запрос прав там выключен
    Want 'кнопка «Перезапустить с правами»' $app.WaitForExit(20000) 'старое окно не закрылось'; $script:app = $new
}

# ── Дальше сломано или запрещено то, на чём держится сама программа ──

$signed = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\PowerShell'; $null = New-Item $signed -Force; Set-ItemProperty $signed EnableScripts 1 -Type DWord; Set-ItemProperty $signed ExecutionPolicy AllSigned
Part 'Политика: только подписанные скрипты' {
    $policy = & powershell -NoProfile -ExecutionPolicy Bypass -Command Get-ExecutionPolicy
    Type-In 'names' 'localhost'; Click 'fleet'; $text = Wait-Result; Shot '10-signed'   # заодно скрипт отправляет себя на другую машину
    Want 'политика «только подписанные скрипты» не мешает' ($policy -eq 'AllSigned' -and $text -match 'Подробности' -and $text -notmatch 'digitally signed|cannot be loaded') "$policy. $text"
}
Remove-Item $signed -Recurse
Part 'PowerShell в ограниченном режиме' {
    $lock = '__PSLockdownPolicy'; [Environment]::SetEnvironmentVariable($lock, '4', 'Machine')   # без настоящей политики
    try { Click 'local'; $text = Wait-Message; Click 'tab-print'; $null = Wait-For 'ответ печати' { Test-Part 'said' } 60; $print = Read-Page } finally { [Environment]::SetEnvironmentVariable($lock, $null, 'Machine') }
    Want 'ограниченный режим PowerShell назван' ($text -match 'ограничен политикой \(AppLocker' -and $print -match 'ограничен политикой \(AppLocker') "$text $print"
}
Part 'Настоящий AppLocker' {   # скрипты разрешены только из папки Windows, программы — любые
    $rule = '<FilePathRule Id="fd686d83-a829-4351-8ff4-27c7de5755d2" Name="Windows" Description="" UserOrGroupSid="S-1-1-0" Action="Allow"><Conditions><FilePathCondition Path="%WINDIR%\System32\*" /></Conditions></FilePathRule>'
    $policy = { param($Mode, $Rules) Set-Content "$env:TEMP\applocker.xml" "<AppLockerPolicy Version=`"1`"><RuleCollection Type=`"Script`" EnforcementMode=`"$Mode`">$Rules</RuleCollection></AppLockerPolicy>" -Encoding UTF8; Set-AppLockerPolicy -XmlPolicy "$env:TEMP\applocker.xml" }
    $mode = { "$(& powershell.exe -NoProfile -Command '$ExecutionContext.SessionState.LanguageMode')" }
    sc.exe config AppIDSvc start= auto; $null = sc.exe start AppIDSvc
    $null = Wait-For 'AppIDSvc работает' { (Get-CimInstance Win32_Service -Filter "Name='AppIDSvc'").State -eq 'Running' } 60
    & $policy Enabled $rule
    try {
        try { $null = Wait-For 'политика действует' { (& $mode) -eq 'ConstrainedLanguage' } 180 }
        catch {
            $svc = Get-CimInstance Win32_Service -Filter "Name='AppIDSvc'" | Select-Object State, StartMode
            $eff = Get-AppLockerPolicy -Effective
            $probe = "$env:TEMP\al-check.ps1"; Set-Content $probe '1' -ErrorAction SilentlyContinue
            $dec = Test-AppLockerPolicy -Path $probe -ErrorAction SilentlyContinue
            $ev = @(try { Get-WinEvent -LogName 'Microsoft-Windows-AppLocker/MSI and Script' -MaxEvents 8 -ErrorAction Stop | ForEach-Object { $_.Id } } catch { 'нет журнала' })
            throw "$_ AppIDSvc: $($svc.State)/$($svc.StartMode) Режим: $(& $mode) Политика: $($eff.RuleCollections | Out-String) Решение: $($dec | Out-String) События: $($ev -join ',')"
        }
        Click 'local'; $text = Wait-Message; Want 'настоящий AppLocker назван' ($text -match 'ограничен политикой \(AppLocker') $text
    } finally { & $policy NotConfigured ''; $null = Wait-For 'политика снята' { (& $mode) -eq 'FullLanguage' } 90 }
}
Part 'Служба WMI зависла' {
    $own = { (Get-CimInstance Win32_Service -Filter "Name='Winmgmt'").ProcessId }
    if (@(Get-CimInstance Win32_Service -Filter "ProcessId=$(& $own)").Count -gt 1) { $null = sc.exe config Winmgmt type= own; Restart-Service Winmgmt -Force; Start-Sleep 5 }   # на Server 2016 в одном процессе с ней ещё десяток служб, без них не запустится и PowerShell
    [Diagnostics.Process]::EnterDebugMode(); $wmi = Get-Process -Id (& $own)
    $null = [Page]::NtSuspendProcess($wmi.Handle)   # как зависшая: жива, но не отвечает
    try {
        Click 'local'; $null = Wait-For 'проверка запустилась' { Test-Part 'stop' }; Start-Sleep 5; $clock = [Diagnostics.Stopwatch]::StartNew()
        Click 'stop'; $null = Wait-For 'возврат на первую страницу' { Test-Part 'local' }; Want 'при зависшей WMI проверка останавливается сразу' ($clock.Elapsed.TotalSeconds -lt 5) "$($clock.Elapsed.TotalSeconds) с"
        Click 'local'; $text = Wait-Result; Shot '11-wmi'
    } finally { $null = [Page]::NtResumeProcess($wmi.Handle) }
    Want 'зависшая WMI названа' ($text -match 'Служба WMI не работает' -and $text -match 'не ответила за минуту') $text
    Click 'again'; Start-Sleep 1; $text = Wait-Result
    Want 'когда WMI ожила, проверка проходит' ($text -match 'Подробности' -and $text -notmatch 'Служба WMI') $text
}

# История и временная папка лежат на диске, где нет места. Системный диск тоже полон, но туда пишет и сама Windows, поэтому на нём оставлено немного.
$temp = $env:TEMP; $history = "$env:LOCALAPPDATA\it-helper"; $was = $Exe
New-Drive V ntfs; New-Drive W fat32; Copy-Item $Exe V:\; Copy-Item $Exe W:\; $null = New-Item V:\history -ItemType Directory
Move-Item $history "$history.old"; $null = New-Item $history -ItemType Junction -Value V:\history; Fill-Drive V 24KB; $env:TEMP = $env:TMP = 'V:\'
$Exe = 'V:\it-csl-helper.exe'
Part 'Диск полон' { Click 'local'; $text = Wait-Message; Want 'на полном диске сказано, что делать' ($text -match 'Проверка не запустилась: .*с флешки') $text }
$Exe = 'W:\it-csl-helper.exe'
$null = Start-Process cmd.exe '/c ping -n 240 127.0.0.1 >nul & del C:\fill*.bin' -WindowStyle Hidden   # зависнет тест — место всё равно вернётся
Fill-Drive C 256KB
Part 'Диск полон, программа на флешке' {
    try { Click 'local'; $text = Wait-Result } finally { Remove-Item C:\fill*.bin }; Shot '12-full'
    Want 'с флешки проверка проходит и на полном диске' ($text -match 'Подробности' -and $text -match 'Заканчивается место на диске C:' -and $text -match 'Проверка не записана в историю' -and -not (Test-Part 'save')) $text
    $left = @(Get-ChildItem W:\it-csl-helper-*, V:\it-csl-helper-*, V:\history -ErrorAction SilentlyContinue); Want 'на полном диске и флешке ничего не остаётся' (-not $left) "$($left.FullName)"
}
Remove-Item C:\fill*.bin -ErrorAction SilentlyContinue; $Exe = $was; $env:TEMP = $env:TMP = $temp; cmd.exe /c rmdir $history; Move-Item "$history.old" $history

"`nСбоев: $failed"; exit [int]($failed -gt 0)
