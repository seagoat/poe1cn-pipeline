@echo off
setlocal
cd /d "%~dp0"
where pwsh >nul 2>nul
if %errorlevel%==0 (
    pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0PoE1CN.ps1" %*
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0PoE1CN.ps1" %*
)
set RC=%errorlevel%
if "%1"=="watch" goto :end
if not "%RC%"=="0" (
    echo.
    echo Exit code: %RC%
    pause
)
:end
exit /b %RC%
