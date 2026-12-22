@echo off
setlocal
cd /d "%~dp0"
echo Starting Portable Media Downloader...
echo.
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0MediaDownloader.ps1"
if errorlevel 1 (
    echo.
    echo The downloader returned an error.
    pause
)
