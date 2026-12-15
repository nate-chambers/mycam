@echo off
cd /d "%~dp0"
call "%~dp0setup.cmd" || exit /b 1
"%LOCALAPPDATA%\MyCam\venv\Scripts\python.exe" mycam.py --pair
pause
