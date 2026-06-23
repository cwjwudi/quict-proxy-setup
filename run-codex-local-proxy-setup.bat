@echo off
setlocal
set "SCRIPT=%~dp0set-codex-proxy.ps1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" -Local
echo.
pause
