$t = Get-Content "$PSScriptRoot\..\tests\app.ps1" -Raw -Encoding UTF8
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition ([regex]::Match($t, "(?s)@'\r?\n(.*?)\r?\n'@").Groups[1].Value)
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices; using System.Text; using System.Collections.Generic;
public static class Tree {
    delegate bool Each(IntPtr h, IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumWindows(Each f, IntPtr p);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h, Each f, IntPtr p);
    [DllImport("user32.dll")] static extern int GetWindowThreadProcessId(IntPtr h, out int process);
    [DllImport("user32.dll")] static extern int GetDlgCtrlID(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr h, uint m, IntPtr w, StringBuilder l, uint flags, uint ms, out IntPtr result);
    static string Name(IntPtr h) { var c = new StringBuilder(99); GetClassName(h, c, 99); var s = new StringBuilder(300); IntPtr r; SendMessageTimeout(h, 0x000D, (IntPtr)299, s, 2, 500, out r); return h + " " + c + " id=" + GetDlgCtrlID(h) + (IsWindowVisible(h) ? "" : " скрыто") + " «" + s + "»"; }
    public static string[] Of(int process) { var all = new List<string>();
        EnumWindows(delegate(IntPtr h, IntPtr p) { int id; GetWindowThreadProcessId(h, out id); if (id == process) { all.Add(Name(h)); var c = new StringBuilder(99); GetClassName(h, c, 99); if (c.ToString() == "#32770") EnumChildWindows(h, delegate(IntPtr k, IntPtr q) { all.Add("    " + Name(k)); return true; }, IntPtr.Zero); } return true; }, IntPtr.Zero);
        return all.ToArray(); }
}
'@
function Screen([string]$Name) { $b = New-Object Drawing.Bitmap 1024, 768; $g = [Drawing.Graphics]::FromImage($b); $g.CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save("$env:RUNNER_TEMP\shots\$Name.png"); $g.Dispose(); $b.Dispose() }
$null = New-Item "$env:RUNNER_TEMP\shots", "$env:LOCALAPPDATA\it-helper" -ItemType Directory -Force
$h = "$env:LOCALAPPDATA\it-helper\2026-12-01_101010"
[IO.File]::WriteAllText("$h.json", '{"id":"2026-12-01_101010","title":"PC-1","n":{"crit":0,"warn":1,"info":0},"hosts":{"pc-1":[["k|t","t"]]},"names":[]}')
[IO.File]::WriteAllText("$h.log", '{"Result":{"Host":"PC-1","OS":"Windows","When":"x","Took":5,"Facts":[],"Findings":[{"N":0,"Key":"k","Level":"warn","Title":"t","Seen":["s"],"Why":"w","Fix":["f"],"Url":"","After":""}],"Load":null,"Other":[],"Ok":[],"Skipped":[]},"Ticket":"x"}' + "`n")
[IO.File]::WriteAllText("$h.html", '<h1>x</h1>')
$app = Start-Process dist\it-helper.exe -PassThru; Start-Sleep 8; $app.Refresh(); $main = $app.MainWindowHandle
function Run($s) { $null = [Page]::Call([Page]::Call([Page]::Document($main), 'parentWindow'), 'setTimeout', $s, 0) }
Run "document.querySelectorAll('.history button')[0].click()"; Start-Sleep 2
Run "document.getElementById('save').click()"; Start-Sleep 5
'--- после щелчка'; [Tree]::Of($app.Id); Screen 'a'
$file = "$env:TEMP\saved.html"; "Save: $([Page]::Save($app.Id, $file))"; Start-Sleep 3
'--- после Save'; [Tree]::Of($app.Id); Screen 'b'; "файл: $(Test-Path $file)"; Get-ChildItem ([Environment]::GetFolderPath('MyDocuments')), ([Environment]::GetFolderPath('Desktop')) -Filter *.html | ForEach-Object FullName
[Page]::Call([Page]::Call([Page]::Document($main), 'body'), 'innerText').Substring(0, 200)
$app.Kill()
