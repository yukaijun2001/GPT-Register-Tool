@echo off
setlocal EnableExtensions
chcp 65001 >nul

set "ROOT=%~dp0"
if "%ROOT:~-1%"=="\" set "ROOT=%ROOT:~0,-1%"

if not exist "%ROOT%\scripts\bootstrap_start.ps1" (
    echo [start.bat] scripts\bootstrap_start.ps1 is missing.
    exit /b 1
)

powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\scripts\bootstrap_start.ps1" %*
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" (
    echo [start.bat] bootstrap failed with exit code %RC%.
    exit /b %RC%
)
exit /b 0
