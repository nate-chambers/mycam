@echo off
setlocal
cd /d "%~dp0"
title MyCam USB - Build and renew
call "%~dp0setup.cmd" || exit /b 1
set "HOMEUSB=%LOCALAPPDATA%\MyCam"
"%HOMEUSB%\venv\Scripts\python.exe" mycam.py --usb-key || goto :fail
"%HOMEUSB%\venv\Scripts\python.exe" -c "from usb import start_apple_service; start_apple_service()" || goto :fail
set "LOCALDIR="
for /f "delims=" %%i in ('wsl.exe -d Ubuntu --exec wslpath -u "%HOMEUSB%"') do set "LOCALDIR=%%i"
if not defined LOCALDIR goto :fail
wsl.exe -d Ubuntu -- bash ios/renew.sh "%LOCALDIR%" || goto :fail
echo Installed. Open MyCam USB on your phone.
call "%~dp0Start MyCam USB.cmd"
exit /b
:fail
echo Could not finish the install. See the message above.
pause
exit /b 1
