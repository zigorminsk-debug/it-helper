<#
.SYNOPSIS
  Собирает it-csl-helper.exe из app, diag.ps1, diag.sh и tools.ps1. Нужна только Windows: компилятор C# в ней уже есть.
.PARAMETER Number
  Номер сборки. Его выдаёт GitHub Actions, без номера получится пробная сборка.
.PARAMETER Out
  Папка для готовых файлов: it-csl-helper.exe, diag.ps1 и diag.sh с тем же номером, они же вместе с diag.cmd и tools.ps1 в it-csl-helper-scripts.zip.
.EXAMPLE
  .\build.ps1; .\dist\it-csl-helper.exe
#>
param([int]$Number = 0, [string]$Out = "$PSScriptRoot\dist")
$ErrorActionPreference = 'Stop'
$app = "$PSScriptRoot\app"
$Out = (New-Item -ItemType Directory $Out -Force).FullName

# Таблица уязвимостей на день сборки: для машин без интернета. В своей области видимости, потому что diag.ps1 приносит и свои параметры.
$script = & {
    $env:DIAG_TEST = 1; . "$PSScriptRoot\diag.ps1"; Remove-Item Env:DIAG_TEST; $text = [IO.File]::ReadAllText("$PSScriptRoot\diag.ps1")
    foreach ($try in 1..5) { try { return Set-Table $text (Get-Threats) } catch { $why = $_; Start-Sleep (10 * $try) } }
    if ($Number) { throw "Таблица уязвимостей не скачалась: $why" }; Write-Warning "Сборка без таблицы уязвимостей: $why"; $text
}

foreach ($f in 'diag.ps1', 'diag.sh') {   # номер попадает и в отчёты
    $text = if ($f -eq 'diag.ps1') { $script } else { [IO.File]::ReadAllText("$PSScriptRoot\$f") }; $line = [regex]'(?m)^(\$Build = |BUILD=)0(?=\s)'
    if ($line.Matches($text).Count -ne 1) { throw "В $f должна быть одна строка с номером сборки 0" }
    [IO.File]::WriteAllText("$Out\$f", $line.Replace($text, "`${1}$Number"), (New-Object Text.UTF8Encoding ($f -like '*.ps1')))   # PowerShell 5.1 без метки BOM не поймёт русский текст, а bash не поймёт её
}

$info = "$env:TEMP\it-csl-helper-info.cs"
Set-Content -LiteralPath $info -Encoding UTF8 "using System.Reflection;
[assembly: AssemblyTitle(`"IT CSL Helper: диагностика и обслуживание компьютеров`")]
[assembly: AssemblyProduct(`"IT CSL Helper, сборка $Number`")]
[assembly: AssemblyCompany(`"Группа компаний «Компьютерная безопасность», csl.by`")]
[assembly: AssemblyCopyright(`"© $((Get-Date).Year) Группа компаний «Компьютерная безопасность»`")]
[assembly: AssemblyVersion(`"$Number.0.0.0`")]"
& "$env:windir\Microsoft.NET\Framework\v4.0.30319\csc.exe" /nologo /target:winexe /optimize /warnaserror /codepage:65001 "/out:$Out\it-csl-helper.exe" `
    /r:System.dll,System.Core.dll,System.Drawing.dll,System.Security.dll,System.Windows.Forms.dll "/win32manifest:$app\app.manifest" "/win32icon:$app\app.ico" `
    "/resource:$app\app.html,app.html" "/resource:$app\app.ico,app.ico" "/resource:$Out\diag.ps1,diag.ps1" "/resource:$Out\diag.sh,diag.sh" "/resource:$PSScriptRoot\tools.ps1,tools.ps1" "$app\app.cs" $info
if ($LASTEXITCODE) { throw 'Компилятор нашёл ошибки' }
Remove-Item -LiteralPath $info
Compress-Archive "$Out\diag.ps1", "$Out\diag.sh", "$PSScriptRoot\tools.ps1", "$PSScriptRoot\diag.cmd" "$Out\it-csl-helper-scripts.zip" -Force
"Готово: $Out\it-csl-helper.exe, сборка $Number"
