@echo off
setlocal
cd /d "%~dp0"
title MyCam USB - Prepare for Xcode
call "%~dp0setup.cmd" || exit /b 1
set "HOMEUSB=%LOCALAPPDATA%\MyCam"
"%HOMEUSB%\venv\Scripts\python.exe" mycam.py --usb-key || goto :fail
"%HOMEUSB%\venv\Scripts\python.exe" ios\stage.py "%HOMEUSB%" --xcode || goto :fail
echo.
echo Copy the entire Xcode folder to your Mac. It contains your private pairing key.
echo Keep it out of public folders and Git repositories.
echo "%HOMEUSB%\Xcode"
pause
exit /b 0
:fail
echo Could not prepare the Xcode project. Check the message above.
pause
exit /b 1
