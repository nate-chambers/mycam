@echo off
setlocal
cd /d "%~dp0"
call "%~dp0setup.cmd" || exit /b 1
set "VENV=%LOCALAPPDATA%\MyCam\venv"
if /i "%~1"=="--usb" (
    start "" "%VENV%\Scripts\pythonw.exe" "%~dp0mycam.py" --usb
) else (
    start "" "%VENV%\Scripts\pythonw.exe" "%~dp0mycam.py"
)
