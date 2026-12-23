<#
.SYNOPSIS
  Собирает it-helper.exe из app, diag.ps1 и diag.sh. Нужна только Windows: компилятор C# в ней уже есть.
.PARAMETER Number
  Номер сборки. Его выдаёт GitHub Actions, без номера получится пробная сборка.
.PARAMETER Out
  Папка для готовых файлов: it-helper.exe, diag.ps1 и diag.sh с тем же номером, они же вместе с diag.cmd в it-helper-scripts.zip.
.EXAMPLE
  .\build.ps1; .\dist\it-helper.exe
#>
param([int]$Number = 0, [string]$Out = "$PSScriptRoot\dist")
$ErrorActionPreference = 'Stop'
$app = "$PSScriptRoot\app"
$Out = (New-Item -ItemType Directory $Out -Force).FullName

foreach ($f in 'diag.ps1', 'diag.sh') {   # номер попадает и в отчёты
    $text = [IO.File]::ReadAllText("$PSScriptRoot\$f"); $line = [regex]'(?m)^(\$Build = |BUILD=)0(?=\s)'
    if ($line.Matches($text).Count -ne 1) { throw "В $f должна быть одна строка с номером сборки 0" }
    [IO.File]::WriteAllText("$Out\$f", $line.Replace($text, "`${1}$Number"), (New-Object Text.UTF8Encoding ($f -like '*.ps1')))   # PowerShell 5.1 без метки BOM не поймёт русский текст, а bash не поймёт её
}

$info = "$env:TEMP\it-helper-info.cs"
Set-Content -LiteralPath $info -Encoding UTF8 "using System.Reflection;
[assembly: AssemblyTitle(`"IT Helper: диагностика Windows и Linux`")]
[assembly: AssemblyProduct(`"IT Helper, сборка $Number`")]
[assembly: AssemblyVersion(`"$Number.0.0.0`")]"
& "$env:windir\Microsoft.NET\Framework\v4.0.30319\csc.exe" /nologo /target:winexe /optimize /warnaserror /codepage:65001 "/out:$Out\it-helper.exe" `
    /r:System.dll,System.Core.dll,System.Drawing.dll,System.Security.dll,System.Windows.Forms.dll "/win32manifest:$app\app.manifest" "/win32icon:$app\app.ico" `
    "/resource:$app\app.html,app.html" "/resource:$app\app.ico,app.ico" "/resource:$Out\diag.ps1,diag.ps1" "/resource:$Out\diag.sh,diag.sh" "$app\app.cs" $info
if ($LASTEXITCODE) { throw 'Компилятор нашёл ошибки' }
Remove-Item -LiteralPath $info
Compress-Archive "$Out\diag.ps1", "$Out\diag.sh", "$PSScriptRoot\diag.cmd" "$Out\it-helper-scripts.zip" -Force
"Готово: $Out\it-helper.exe, сборка $Number"
