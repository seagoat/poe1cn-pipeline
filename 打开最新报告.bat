@echo off
chcp 65001 >nul
cd /d "%~dp0"
if not exist "%~dp0reports\latest.html" (
    echo Report not found: reports\latest.html
    echo Run "一键更新并打开报告.bat" first.
    pause
    exit /b 1
)
start "" "%~dp0reports\latest.html"
exit /b 0
