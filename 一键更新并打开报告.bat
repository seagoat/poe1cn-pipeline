@echo off
chcp 65001 >nul
title PoE1 CN - update data and open report
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0PoE1CN.ps1" update
set RC=%errorlevel%
echo.
if not "%RC%"=="0" (
    echo [FAILED] exit code %RC%
    echo Check that session.txt contains a valid POESESSID. See README.md.
)
echo Press any key to close...
pause >nul
exit /b %RC%
