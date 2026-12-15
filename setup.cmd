@echo off
setlocal
cd /d "%~dp0"
set "VENV=%LOCALAPPDATA%\MyCam\venv"
if not exist "%VENV%\Scripts\pythonw.exe" (
    py -3.12 -m venv "%VENV%" || goto :error
)
fc /b requirements.txt "%VENV%\mycam-requirements.txt" >nul 2>&1
if errorlevel 1 (
    "%VENV%\Scripts\python.exe" -m pip install --disable-pip-version-check --only-binary=:all: -r requirements.txt || goto :error
    copy /y requirements.txt "%VENV%\mycam-requirements.txt" >nul || goto :error
)
exit /b 0
:error
echo MyCam setup failed. Check that py -3.12 --version works and that you have internet access.
pause
exit /b 1
