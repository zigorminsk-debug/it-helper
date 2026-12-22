@echo off
rem Двойной щелчок: проверить этот компьютер и открыть отчёт. Параметры передаются в diag.ps1.
setlocal
set "SELF=%~f0"
set ARGS=%*
fltmc >nul 2>&1 || (powershell -NoProfile -Command "Start-Process cmd.exe -Verb RunAs -ArgumentList ('/c \"\"' + $env:SELF + '\" ' + $env:ARGS + '\"')" & exit /b)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0diag.ps1" %*
set CODE=%errorlevel%
if "%CI%"=="" pause
exit /b %CODE%
