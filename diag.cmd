@echo off
rem Двойной щелчок: проверить этот компьютер и открыть отчёт. Параметры передаются в diag.ps1.
setlocal
set "SELF=%~f0"
set ARGS=%*
rem Сетевой диск после повышения прав пропадает, поэтому букву меняем на адрес \\сервер\папка.
fltmc >nul 2>&1 || (powershell -NoProfile -Command "$p = $env:SELF; $r = (Get-PSDrive $p[0] -EA 0).DisplayRoot; if ($r) { $p = $r.Trim([char]0).TrimEnd('\') + $p.Substring(2) }; Start-Process cmd.exe -Verb RunAs -ArgumentList ('/c \"\"' + $p + '\" ' + $env:ARGS + '\"')" & exit /b)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0diag.ps1" %*
set CODE=%errorlevel%
if "%CI%"=="" pause
exit /b %CODE%
