# Проверяет it-helper.exe так, как им пользуются: открывает окно, нажимает кнопки, заполняет поля и читает страницу.
# Меняет настройки и учётные записи, поэтому работает только на тестовой машине с CI=true. Запускать после test.ps1: он оставляет настоящие поломки.
param([string]$Exe = "$PSScriptRoot\..\dist\it-helper.exe", [string]$Shots = "$env:TEMP\shots")
if (-not $env:CI) { throw 'Тест меняет настройки Windows. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'; $failed = 0; $Exe = (Resolve-Path $Exe).ProviderPath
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
    [DllImport("user32.dll")] static extern int GetDlgCtrlID(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, string text);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, int m, IntPtr w, IntPtr l);
    public static object Document(IntPtr window) {
        IntPtr ie = IntPtr.Zero, r; object doc; var name = new StringBuilder(99); var id = new Guid("332c4425-26cb-11d0-b483-00c04fd90119");   // IHTMLDocument2
        EnumChildWindows(window, delegate(IntPtr h, IntPtr p) { GetClassName(h, name, 99); if (name.ToString() == "Internet Explorer_Server") ie = h; return ie == IntPtr.Zero; }, IntPtr.Zero);
        SendMessageTimeout(ie, RegisterWindowMessage("WM_HTML_GETOBJECT"), IntPtr.Zero, IntPtr.Zero, 2, 3000, out r);
        return r != IntPtr.Zero && ObjectFromLresult(r, ref id, IntPtr.Zero, out doc) == 0 ? doc : null;
    }
    public static object Call(object o, string name, params object[] args) { return o.GetType().InvokeMember(name, BindingFlags.InvokeMethod | BindingFlags.GetProperty, null, o, args); }
    public static bool Save(int process, string file) {   // заполнить окно Windows «Сохранить как»: 1001 — имя файла, 1 — кнопка
        IntPtr dialog = IntPtr.Zero, edit = IntPtr.Zero, ok = IntPtr.Zero; var name = new StringBuilder(99);
        EnumWindows(delegate(IntPtr h, IntPtr p) { int id; GetWindowThreadProcessId(h, out id); GetClassName(h, name, 99); if (id == process && name.ToString() == "#32770") dialog = h; return true; }, IntPtr.Zero);
        if (dialog == IntPtr.Zero) return false;
        EnumChildWindows(dialog, delegate(IntPtr h, IntPtr p) { GetClassName(h, name, 99); if (name.ToString() == "Edit" && GetDlgCtrlID(h) == 1001) edit = h; if (name.ToString() == "Button" && GetDlgCtrlID(h) == 1) ok = h; return true; }, IntPtr.Zero);
        if (edit == IntPtr.Zero || ok == IntPtr.Zero) return false;
        SendMessage(edit, 0x000C, IntPtr.Zero, file); PostMessage(dialog, 0x0111, (IntPtr)1, ok); return true;   // WM_SETTEXT, WM_COMMAND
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
    throw "не дождались: $What. На экране: $(try { Read-Page } catch { "ничего, $_" })"
}
function Start-App([switch]$Weak) {   # Weak — без прав администратора
    if ($Weak) { $null = runas.exe /trustlevel:0x20000 "`"$Exe`""; $script:app = Wait-For 'программа без прав' { Get-Process it-helper -ErrorAction SilentlyContinue | Select-Object -First 1 } }
    else { $script:app = Start-Process $Exe -PassThru }
    $null = Wait-For 'первая страница' { $app.Refresh(); $script:main = $app.MainWindowHandle; Test-Part 'local' } 60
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
$garbage = "$env:TEMP\it-helper-*"

try {
    '── Окно'
    Start-App; Shot '1-start'; $text = Read-Page
    Want 'первая страница' ($text -match 'Машины в сети' -and $text -notmatch 'без прав') $text
    Want 'номер сборки' ($text -match "Сборка $((Get-Item $Exe).VersionInfo.FileMajorPart)\b") $text

    Click 'build'; Want 'ссылка открывается в браузере' (Wait-For 'браузер' { Get-Child 'zigorminsk-debug/it-helper/releases' } 40)

    '── Остановка'
    Click 'local'; $null = Wait-For 'проверка запустилась' { Get-Child '-Live' }; Start-Sleep 3; Shot '2-progress'
    Click 'stop'; $null = Wait-For 'возврат на первую страницу' { Test-Part 'local' }
    Want 'кнопка «Остановить»' ((Read-Page) -match 'Проверка остановлена' -and -not (Get-Child '-Live') -and -not (Test-Path $garbage)) (Read-Page)

    '── Этот компьютер'
    Click 'local'; $text = Wait-Result; Shot '3-result'
    Want 'настоящие поломки на экране' ($text -match 'Проверочная служба' -and $text -match 'Срочно' -and $text -match 'Проверено сегодня') $text
    Click 'ticket'; Start-Sleep 1; $clip = [Windows.Forms.Clipboard]::GetText()
    Want 'текст для заявки' ($clip -match 'Проверочная служба' -and $clip -match 'Что делать:') $clip
    $file = "$env:TEMP\saved.html"; Click 'save'
    $null = Wait-For 'сохранённый отчёт' { Start-Sleep 1; $null = [Page]::Save($app.Id, $file); Start-Sleep 1; Test-Path $file } 40
    Want 'сохранённый отчёт' ((Get-Content $file -Raw -Encoding UTF8) -match 'Проверочная служба')
    Click 'console'; $shell = Wait-For 'окно PowerShell' { Get-Child '-NoExit' }; Want 'кнопка «Открыть PowerShell»' $shell; $shell | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }

    '── После ремонта'
    $null = sc.exe delete diagtest
    Click 'again'; Start-Sleep 1; $text = Wait-Result; Shot '4-after'
    Want 'исправленное названо' ($text -match 'больше не видно \d' -and $text -match '✓[^\n]*Проверочная служба' -and $text -match 'В журналах только новое') $text

    '── История'
    Click 'brand'; $null = Wait-For 'первая страница' { Test-Part 'history' }; Shot '5-history'
    Invoke-Page "document.querySelectorAll('.history button')[1].click()"; $text = Wait-Result
    Want 'прошлая проверка открывается' ($text -match 'Проверочная служба' -and $text -notmatch 'больше не видно') $text

    '── Машины в сети'
    Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
    $password = "Пароль-$([guid]::NewGuid())"; $null = net.exe user diagadmin /delete 2>&1; $null = New-LocalUser diagadmin -Password (ConvertTo-SecureString $password -AsPlainText -Force); Add-LocalGroupMember -SID S-1-5-32-544 -Member diagadmin
    Click 'brand'; $null = Wait-For 'первая страница' { Test-Part 'names' }
    Type-In 'names' 'localhost\nnohost.invalid'; Type-In 'user' "$env:COMPUTERNAME\\diagadmin"; Type-In 'password' $password; Type-In 'days' '1'
    Click 'fleet'; Start-Sleep 2; Shot '6-fleet-progress'; $text = Wait-Result; Shot '7-fleet'
    Want 'сводка по двум машинам' ($text -match 'Проверено: 2 машины' -and $text -match 'nohost\.invalid[^\n]*Не удалось подключиться' -and $text -match 'localhost[^\n]*(Срочно|Важно|К сведению)') $text
    Click-Text 'localhost'; $null = Wait-For 'страница машины' { Test-Part 'back' }; $text = Read-Page
    Want 'подробности машины из сводки' ($text -match 'Windows' -and $text -notmatch 'Не удалось подключиться') $text
    Click 'brand'; $null = Wait-For 'первая страница' { Test-Part 'names' }; Type-In 'names' 'localhost'; Type-In 'password' 'неверный'
    Click 'fleet'; $text = Wait-Result
    Want 'неверный пароль назван' ($text -match 'проверку не запустила') $text

    '── Закрытие во время проверки'
    Click 'brand'; Click 'local'; $null = Wait-For 'проверка запустилась' { Get-Child '-Live' }; Start-Sleep 2
    $null = $app.CloseMainWindow(); $gone = $app.WaitForExit(20000)
    Want 'за собой ничего не оставляет' ($gone -and -not (Get-Child '-Live') -and -not (Test-Path $garbage)) "закрылась: $gone, проверок: $(@(Get-Child '-Live').Count), папок: $(@(Get-Item $garbage).Count)"

    '── Без прав администратора'
    Start-App -Weak; $text = Read-Page; Click 'local'; $result = Wait-Result; Shot '8-weak'
    Want 'проверка без прав администратора' ($text -match 'без прав администратора' -and $result -match 'Проверено сегодня' -and $result -match 'Не проверено') "$text $result"
} catch { Want 'программа' $false "$_"; $_.ScriptStackTrace }
finally { if ($app -and -not $app.HasExited) { $app.Kill() } }

"`nСбоев: $failed"; exit [int]($failed -gt 0)
