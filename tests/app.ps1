# Проверяет it-helper.exe так, как им пользуется человек: открывает окно, нажимает кнопки и читает экран через средства специальных возможностей.
# Меняет настройки и учётные записи, поэтому работает только на тестовой машине с CI=true. Запускать после test.ps1: он оставляет настоящие поломки.
param([string]$Exe = "$PSScriptRoot\..\dist\it-helper.exe", [string]$Shots = "$env:TEMP\shots")
if (-not $env:CI) { throw 'Тест меняет настройки Windows. Запускайте его только на тестовой машине с CI=true.' }
$ErrorActionPreference = 'Stop'; $failed = 0
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
Add-Type -Namespace Native -Name Win -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int t, uint flags); [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();'
$null = [Native.Win]::SetProcessDPIAware(); $null = New-Item $Shots -ItemType Directory -Force
$A = [Windows.Automation.AutomationElement]; $All = [Windows.Automation.TreeScope]::Descendants

function Want([string]$Name, $Ok, [string]$Detail) { if ($Ok) { "  ок    $Name" } else { $script:failed++; "СБОЙ    $Name$(if ($Detail) { ": $Detail" })"; if ($env:GITHUB_ACTIONS) { "::error::${Name}: $Detail" } } }
function Get-Part([string]$Id) { $win.FindFirst($All, (New-Object Windows.Automation.PropertyCondition $A::AutomationIdProperty, $Id)) }   # Id — то же, что id на странице
function Read-Page { (@($win.FindAll($All, [Windows.Automation.Condition]::TrueCondition)) | ForEach-Object { $_.Current.Name } | Where-Object { $_ } | Select-Object -Unique) -join "`n" }
function Save-Shot([string]$Name) {
    $null = [Native.Win]::SetWindowPos($app.MainWindowHandle, [IntPtr]-1, 0, 0, 0, 0, 3); Start-Sleep -Milliseconds 500   # поверх остальных окон
    $r = $win.Current.BoundingRectangle; $b = New-Object Drawing.Bitmap ([int]$r.Width), ([int]$r.Height); $g = [Drawing.Graphics]::FromImage($b)
    $g.CopyFromScreen([int]$r.X, [int]$r.Y, 0, 0, $b.Size); $b.Save("$Shots\$Name.png"); $g.Dispose(); $b.Dispose()
}
function Wait-For([string]$What, [scriptblock]$Do, [int]$Seconds = 20) {
    $until = (Get-Date).AddSeconds($Seconds)
    do { $x = try { & $Do } catch { $null }; if ($x) { return $x }; Start-Sleep -Milliseconds 250 } while ((Get-Date) -lt $until)
    try { Save-Shot 'error' } catch { }
    throw "Не дождались: $What. На экране: $(try { (Read-Page) -replace '\s+', ' ' } catch { 'ничего' })"
}
function Click([string]$Id, [int]$Seconds = 20) { (Wait-For "кнопка $Id" { Get-Part $Id } $Seconds).GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke() }
function Click-Text([string]$Text) { (Wait-For "кнопка «$Text»" { $win.FindFirst($All, (New-Object Windows.Automation.PropertyCondition $A::NameProperty, $Text)) }).GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke() }
function Type-In([string]$Id, [string]$Text) { (Wait-For "поле $Id" { Get-Part $Id }).GetCurrentPattern([Windows.Automation.ValuePattern]::Pattern).SetValue($Text) }
function Get-Engine { @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match '-Live' }) }

try {
    '── Окно'
    $app = Start-Process $Exe -PassThru
    $win = Wait-For 'окно программы' { $app.Refresh(); if ($app.MainWindowHandle -ne 0) { $A::FromHandle($app.MainWindowHandle) } } 60
    $null = Wait-For 'первая страница' { Get-Part 'local' }
    Save-Shot '1-start'; Want 'первая страница' ((Read-Page) -match 'Машины в сети')

    '── Остановка'
    Click 'local'; $null = Wait-For 'проверка запустилась' { Get-Engine }; Save-Shot '2-progress'
    Click 'stop'; $null = Wait-For 'возврат на первую страницу' { Get-Part 'local' }
    Want 'кнопка «Остановить»' ((Read-Page) -match 'Проверка остановлена' -and -not (Get-Engine)) (Read-Page)

    '── Проверка этого компьютера'
    Click 'local'; $null = Wait-For 'итог' { Get-Part 'again' } 240
    Save-Shot '3-result'; $text = Read-Page
    Want 'настоящие поломки на экране' ($text -match 'Проверочная служба' -and $text -match 'Срочно: \d') $text
} catch { Want 'программа работает' $false "$_"; $_.ScriptStackTrace }
finally { if ($app -and -not $app.HasExited) { $app.Kill() } }

"`nСбоев: $failed"; exit [int]($failed -gt 0)
