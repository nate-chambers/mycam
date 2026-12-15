@echo off
title MyCam - Sign in to xtool
echo Sign in with the Apple Account you use for iPhone development.
echo xtool uses private Apple APIs and a third-party device identification service. A secondary Apple account is an option.
echo.
echo After signing in, choose your Personal Team if asked.
wsl.exe -d Ubuntu -- bash -lc "xtool auth login --mode password"
if errorlevel 1 pause
