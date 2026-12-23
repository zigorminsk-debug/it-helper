// Окно программы: показывает app.html во встроенном браузере Windows и запускает diag.ps1 и tools.ps1. Разбирает ответы и рисует всё страница.
// Собирает build.ps1 компилятором, который есть в каждой Windows. Он знает только C# 5: без $"", ?. и nameof.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Windows.Forms;

static class Program
{
    [STAThread]
    static void Main()
    {
        Application.EnableVisualStyles();
        Application.Run(new MainWindow());
    }
    public static Stream Resource(string name) { return Assembly.GetExecutingAssembly().GetManifestResourceStream(name); }
}

class MainWindow : Form
{
    readonly Browser browser = new Browser { Dock = DockStyle.Fill, AllowWebBrowserDrop = false, ScriptErrorsSuppressed = true };
    readonly Bridge bridge;

    public MainWindow()
    {
        Text = "IT CSL Helper";
        using (var s = Program.Resource("app.ico")) Icon = new Icon(s);
        float scale;
        using (var g = Graphics.FromHwnd(IntPtr.Zero)) scale = g.DpiX / 96;
        var screen = Screen.PrimaryScreen.WorkingArea;
        MinimumSize = new Size(Math.Min(screen.Width, (int)(960 * scale)), Math.Min(screen.Height, (int)(560 * scale)));
        Size = new Size(Math.Min(screen.Width, (int)(1040 * scale)), Math.Min(screen.Height, (int)(820 * scale)));
        StartPosition = FormStartPosition.CenterScreen;

        bridge = new Bridge(this);
        browser.ObjectForScripting = bridge;
        browser.Navigating += delegate(object sender, WebBrowserNavigatingEventArgs e) { e.Cancel = e.Url.Scheme != "about"; };   // кроме своей страницы, здесь ничего не открывать
        browser.DocumentCompleted += delegate
        {
            // Масштаб экрана (125%, 150%) браузер сам не учитывает: 63 — OLECMDID_OPTICAL_ZOOM, 2 — без вопросов.
            if (scale != 1) browser.ActiveXInstance.GetType().InvokeMember("ExecWB", BindingFlags.InvokeMethod, null, browser.ActiveXInstance, new object[] { 63, 2, (int)(scale * 100), null });
            if (!true.Equals(browser.Document.InvokeScript("ready"))) MessageBox.Show(this, "Встроенный браузер Windows не показал страницу программы. Проверьте компьютер без неё: diag.cmd.", Text);
            browser.Select();
        };
        browser.DocumentStream = Program.Resource("app.html");
        Controls.Add(browser);
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {   // проверку можно оборвать всегда, а работу, которая меняет Windows, — только с согласия
        if (bridge.Changing && e.CloseReason == CloseReason.UserClosing) e.Cancel = MessageBox.Show(this, "Работа ещё не закончена. Всё равно закрыть программу?", Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes;
        base.OnFormClosing(e);
    }
    protected override void OnFormClosed(FormClosedEventArgs e) { bridge.Stop(); bridge.Wait(); base.OnFormClosed(e); }

    // Вызвать функцию страницы из любого потока.
    public void Call(string function, string text)
    {
        try { BeginInvoke((Action)delegate { browser.Document.InvokeScript(function, new object[] { text }); }); }
        catch (InvalidOperationException) { }   // окно уже закрыли
    }
}

// Всё, о чём страница может попросить программу: в app.html это api.
[ComVisible(true)]
public class Bridge
{
    const int Remember = 300;   // столько проверок хранится
    // Политика «только подписанные скрипты» сильнее, чем -ExecutionPolicy Bypass. Но запрещает она файлы, а не код самой программы: тогда тот же текст идёт командой.
    // AppLocker и App Control так не обойти, о них скажет diag.ps1. Всё, что пришло со страницы, передаётся переменными: в тексте команды оно могло бы выполниться.
    const string Command = "$a = @{ ARGS }; try { & $env:DIAG_FILE @a } catch [Management.Automation.PSSecurityException] { & ([scriptblock]::Create([IO.File]::ReadAllText($env:DIAG_FILE))) @a }";
    readonly MainWindow window;
    readonly string history = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "it-helper");   // имя прежнее: программу переименовали, а проверки остались
    readonly IntPtr job = CreateJobObject(IntPtr.Zero, null);   // в нём скрипт и всё, что он запустил: ssh, утилиты RAID, DISM
    Thread reader;
    string unsaved;   // почему последняя проверка не записалась: например, диск полон

    internal Bridge(MainWindow window)
    {
        this.window = window;
        Try(() =>
        {
            Directory.CreateDirectory(history);
            // Лишнее в истории: старые проверки и то, что осталось от прерванных.
            var keep = Directory.GetFiles(history, "*.json").Select(Path.GetFileNameWithoutExtension).OrderByDescending(f => f).Take(Remember).ToArray();
            foreach (var f in Directory.GetFiles(history).Where(f => !keep.Contains(Path.GetFileNameWithoutExtension(f)))) Try(() => File.Delete(f));
        });
    }

    public string Host { get { return Environment.MachineName; } }
    public int Build { get { return Assembly.GetExecutingAssembly().GetName().Version.Major; } }
    public bool Elevated { get { return new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator); } }

    // ── Проверка ──

    // Возвращает имя проверки. На неё в истории три файла: .log — строки diag.ps1, .html — отчёт, .json — краткий итог, его пишет страница.
    public string Run(string windows, string linux, string user, string password, string days)
    {
        var id = DateTime.Now.ToString("yyyy-MM-dd_HHmmss", CultureInfo.InvariantCulture);
        var vars = new Dictionary<string, string> { { "DIAG_OUT", FileOf(id, ".html") }, { "DIAG_DAYS", days }, { "DIAG_WINDOWS", windows }, { "DIAG_LINUX", linux } };
        if (!string.IsNullOrEmpty(user))
        {   // В том же виде, что у ConvertFrom-SecureString: прочесть может только этот пользователь.
            vars["DIAG_USER"] = user;
            vars["DIAG_PASSWORD"] = BitConverter.ToString(ProtectedData.Protect(Encoding.Unicode.GetBytes(password ?? ""), null, DataProtectionScope.CurrentUser)).Replace("-", "");
        }
        unsaved = null;
        Start("diag.ps1", "Live = $true; Days = $env:DIAG_DAYS; Out = $env:DIAG_OUT; ComputerName = $env:DIAG_WINDOWS; Linux = $env:DIAG_LINUX", vars, "engine", log => Save(id, ".log", log));
        return id;
    }

    // Инструмент из tools.ps1, with — его параметры в JSON. Всё, что меняет Windows, страница запускает только после вопроса.
    public void Tool(string name, string with)
    {
        Changing = true;
        try { Start("tools.ps1", "Do = $env:DIAG_DO; With = $env:DIAG_WITH", new Dictionary<string, string> { { "DIAG_DO", name }, { "DIAG_WITH", with } }, "tool", log => Changing = false); }
        catch { Changing = false; throw; }
    }
    internal bool Changing { get; private set; }

    // Запускает скрипт и передаёт странице его строки: engineLine или toolLine — каждую, engineEnd или toolEnd — в конце.
    void Start(string script, string arguments, Dictionary<string, string> vars, string listener, Action<string> done)
    {
        var folder = Unpack();
        var start = new ProcessStartInfo(PowerShell, "-NoProfile -NonInteractive -ExecutionPolicy Bypass -Command \"" + Command.Replace("ARGS", arguments) + "\"")
        {
            UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Environment.SystemDirectory,
            RedirectStandardOutput = true, StandardOutputEncoding = Encoding.UTF8,
            RedirectStandardError = true, StandardErrorEncoding = Encoding.GetEncoding(GetOEMCP())
        };
        foreach (var v in vars) start.EnvironmentVariables[v.Key] = v.Value ?? "";   // пустые строки приходят со страницы как null
        start.EnvironmentVariables["DIAG_FILE"] = Path.Combine(folder, script);
        start.EnvironmentVariables["TEMP"] = start.EnvironmentVariables["TMP"] = folder;   // если писать во временную папку нельзя, PowerShell запрещает скриптам почти всё, а сюда точно можно
        var p = Process.Start(start);
        AssignProcessToJobObject(job, p.Handle);
        var errors = new StringBuilder();
        p.ErrorDataReceived += delegate(object sender, DataReceivedEventArgs e) { errors.AppendLine(e.Data); };
        p.BeginErrorReadLine();
        reader = new Thread(delegate()
        {
            var log = new StringBuilder();
            for (string line; (line = p.StandardOutput.ReadLine()) != null; )
                if (line.StartsWith("{")) { log.AppendLine(line); window.Call(listener + "Line", line); }
            p.WaitForExit();
            foreach (var helper in Process.GetProcessesByName("DismHost"))   // помощник DISM живёт вне задания и держит временную папку
                try { if (helper.MainModule.FileName.IndexOf(Path.GetFileName(folder), StringComparison.OrdinalIgnoreCase) >= 0) helper.Kill(); } catch (Win32Exception) { } catch (InvalidOperationException) { }
            for (var i = 0; i < 40 && Directory.Exists(folder); i++) { if (i > 0) Thread.Sleep(250); Try(() => Drop(folder)); }   // остановленные процессы отпускают файлы не сразу
            done(log.ToString());
            window.Call(listener + "End", errors.ToString().Trim());
        });
        reader.Start();
    }

    static void Drop(string folder)
    {
        foreach (var f in new DirectoryInfo(folder).GetFiles("*", SearchOption.AllDirectories)) f.Attributes = FileAttributes.Normal;   // DISM оставляет файлы «только для чтения»
        Directory.Delete(folder, true);
    }
    public void Stop() { TerminateJobObject(job, 1); }
    internal void Wait() { if (reader != null) reader.Join(10000); }

    // Проверка идёт с правами администратора, поэтому подменить её файлы не должна даже программа того же пользователя без этих прав.
    // Системный диск бывает полон. Тогда файлы ложатся рядом с программой, например на флешку.
    string Unpack()
    {
        var why = "";
        foreach (var root in new[] { Path.GetTempPath(), AppDomain.CurrentDomain.BaseDirectory })
        {
            var folder = Path.Combine(root, "it-csl-helper-" + Guid.NewGuid().ToString("N"));
            try { Unpack(folder); return folder; }
            catch (Exception e) { why += root + ": " + e.Message.Trim() + " "; Try(() => Directory.Delete(folder, true)); }
        }
        throw new IOException(why + "Освободите на диске 1 МБ или запустите программу с флешки.");
    }
    void Unpack(string folder)
    {
        var who = Elevated ? new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null) : WindowsIdentity.GetCurrent().User;
        var rights = new DirectorySecurity();
        rights.SetOwner(who);
        rights.SetAccessRuleProtection(true, false);
        rights.AddAccessRule(new FileSystemAccessRule(who, FileSystemRights.FullControl, InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit, PropagationFlags.None, AccessControlType.Allow));
        Directory.CreateDirectory(folder, rights);
        foreach (var name in new[] { "diag.ps1", "diag.sh", "tools.ps1" })
            using (var from = Program.Resource(name))
            using (var to = File.Create(Path.Combine(folder, name))) from.CopyTo(to);
    }

    // ── История ──

    public string List() { return Directory.Exists(history) ? string.Join("\n", Directory.GetFiles(history, "*.json").Select(File.ReadAllText)) : ""; }
    public string Read(string id) { return File.ReadAllText(FileOf(id, ".log")); }
    public void Keep(string id, string summary)
    {
        if (unsaved == null && !File.Exists(FileOf(id, ".html"))) unsaved = "Отчёт не записался в папку " + history + ".";
        Save(id, ".json", summary);
        if (unsaved != null) throw new IOException(unsaved);
    }
    void Save(string id, string type, string text)
    {   // не поместилось — убираем и то, что успело лечь: чужой диск и так полон
        if (unsaved == null) try { File.WriteAllText(FileOf(id, type), text); } catch (Exception e) { unsaved = e.Message.Trim(); }
        if (unsaved != null) foreach (var t in new[] { ".log", ".html", ".json" }) Try(() => File.Delete(FileOf(id, t)));
    }
    public bool SaveReport(string id, string name)
    {
        using (var d = new SaveFileDialog { FileName = name, Filter = "Отчёт (*.html)|*.html" })
        {
            if (d.ShowDialog(window) != DialogResult.OK) return false;
            File.Copy(FileOf(id, ".html"), d.FileName, true);
            return true;
        }
    }
    string FileOf(string id, string type) { return Path.Combine(history, id + type); }

    // ── Прочее ──

    // Ссылку открывает Проводник: иначе браузер получил бы права администратора вместе с программой.
    public void OpenLink(string url)
    {
        Uri u;
        if (Uri.TryCreate(url, UriKind.Absolute, out u) && (u.Scheme == "https" || u.Scheme == "http" || u.Scheme == "ms-settings"))
            Process.Start(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"), "\"" + u.AbsoluteUri + "\"");
    }

    public void Copy(string text) { Clipboard.SetDataObject(text, true, 10, 100); }   // буфер бывает занят другой программой, поэтому до 10 попыток

    public void OpenConsole(string target, string user)
    {
        if (string.IsNullOrEmpty(target)) Process.Start(PowerShell, "-NoExit");
        else if (target.Contains("@")) Process.Start(Tool("cmd.exe"), "/k ssh " + target);
        else Process.Start(PowerShell, "-NoExit -Command \"Enter-PSSession -ComputerName '" + target + "'" + (string.IsNullOrEmpty(user) ? "" : " -Credential '" + user.Replace("'", "''").Replace("\"", "") + "'") + "\"");
    }

    // Оснастки и окна Windows: services.msc, ncpa.cpl, regedit.exe. Есть ли такое на этой Windows, знает Has.
    public bool Has(string name) { return File.Exists(Tool(name)) || File.Exists(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), name)); }
    public void OpenTool(string name)
    {
        var file = File.Exists(Tool(name)) ? Tool(name) : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), name);
        if (name.EndsWith(".msc")) Process.Start(Tool("mmc.exe"), "\"" + file + "\""); else if (name.EndsWith(".cpl")) Process.Start(Tool("control.exe"), "\"" + file + "\""); else Process.Start(file);
    }

    public void Elevate()
    {
        try { Process.Start(new ProcessStartInfo(Application.ExecutablePath) { Verb = "runas" }); window.BeginInvoke((Action)window.Close); }
        catch (Win32Exception) { }   // в запросе прав нажали «Нет»
    }

    // Полный путь: иначе Windows сначала ищет программу рядом с собой, а там может лежать чужая.
    static string Tool(string name) { return Path.Combine(Environment.SystemDirectory, name); }
    static string PowerShell { get { return Tool(@"WindowsPowerShell\v1.0\powershell.exe"); } }
    static void Try(Action action) { try { action(); } catch (IOException) { } catch (UnauthorizedAccessException) { } }
    [DllImport("kernel32.dll")] static extern int GetOEMCP();
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr security, string name);
    [DllImport("kernel32.dll")] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
    [DllImport("kernel32.dll")] static extern bool TerminateJobObject(IntPtr job, int exitCode);
}

// На серверах с усиленной безопасностью Internet Explorer встроенный браузер запрещает странице сценарии и даже about:blank.
// Страница здесь только своя, поэтому на вопрос браузера «что ей можно» отвечаем сами: всё.
class Browser : WebBrowser
{
    protected override WebBrowserSiteBase CreateWebBrowserSiteBase() { return new TrustedSite(this); }

    protected class TrustedSite : WebBrowserSite, IServiceProviderCom, IInternetSecurityManager
    {
        const int Ok = 0, NoInterface = unchecked((int)0x80004002), Default = unchecked((int)0x800C0011);   // Default — INET_E_DEFAULT_ACTION: решай сам

        public TrustedSite(WebBrowser host) : base(host) { }

        int IServiceProviderCom.QueryService(ref Guid service, ref Guid wanted, out IntPtr result)
        {
            result = IntPtr.Zero;
            if (service != typeof(IInternetSecurityManager).GUID || wanted != typeof(IInternetSecurityManager).GUID) return NoInterface;
            result = Marshal.GetComInterfaceForObject(this, typeof(IInternetSecurityManager));
            return Ok;
        }

        int IInternetSecurityManager.MapUrlToZone(string url, out int zone, int flags) { zone = 0; return Ok; }   // 0 — этот компьютер
        int IInternetSecurityManager.ProcessUrlAction(string url, int action, IntPtr policy, int size, IntPtr context, int contextSize, int flags, int reserved)
        {
            if (policy != IntPtr.Zero && size >= 4) Marshal.WriteInt32(policy, 0);   // 0 — URLPOLICY_ALLOW
            return Ok;
        }
        int IInternetSecurityManager.SetSecuritySite(IntPtr site) { return Default; }
        int IInternetSecurityManager.GetSecuritySite(out IntPtr site) { site = IntPtr.Zero; return Default; }
        int IInternetSecurityManager.GetSecurityId(string url, IntPtr id, IntPtr size, IntPtr reserved) { return Default; }
        int IInternetSecurityManager.QueryCustomPolicy(string url, ref Guid key, IntPtr policy, IntPtr size, IntPtr context, int contextSize, int reserved) { return Default; }
        int IInternetSecurityManager.SetZoneMapping(int zone, string pattern, int flags) { return Default; }
        int IInternetSecurityManager.GetZoneMappings(int zone, IntPtr list, int flags) { return Default; }
    }
}

[ComImport, Guid("6d5140c1-7436-11ce-8034-00aa006009fa"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IServiceProviderCom
{
    [PreserveSig] int QueryService(ref Guid service, ref Guid wanted, out IntPtr result);
}

[ComImport, Guid("79eac9ee-baf9-11ce-8c82-00aa004ba90b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IInternetSecurityManager
{
    [PreserveSig] int SetSecuritySite(IntPtr site);
    [PreserveSig] int GetSecuritySite(out IntPtr site);
    [PreserveSig] int MapUrlToZone([MarshalAs(UnmanagedType.LPWStr)] string url, out int zone, int flags);
    [PreserveSig] int GetSecurityId([MarshalAs(UnmanagedType.LPWStr)] string url, IntPtr id, IntPtr size, IntPtr reserved);
    [PreserveSig] int ProcessUrlAction([MarshalAs(UnmanagedType.LPWStr)] string url, int action, IntPtr policy, int size, IntPtr context, int contextSize, int flags, int reserved);
    [PreserveSig] int QueryCustomPolicy([MarshalAs(UnmanagedType.LPWStr)] string url, ref Guid key, IntPtr policy, IntPtr size, IntPtr context, int contextSize, int reserved);
    [PreserveSig] int SetZoneMapping(int zone, [MarshalAs(UnmanagedType.LPWStr)] string pattern, int flags);
    [PreserveSig] int GetZoneMappings(int zone, IntPtr list, int flags);
}
