@echo off
chcp 65001 >nul
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0PoE1CN.ps1" pob -Open
echo.
echo Press any key to close...
pause >nul
exit /b %errorlevel%
