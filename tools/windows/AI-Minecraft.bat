@echo off
REM AI Minecraft - Windows client launcher (for WSL users; the game window inside WSL has a distorted mouse).
REM Put this file in the Windows Minetest 5.6.1 folder (next to bin\) and set PROJECT to where the
REM repository lives inside WSL. Change DISTRO if your WSL distribution is not "Ubuntu".
set DISTRO=Ubuntu
set PROJECT=~/AI-Minecraft
title AI Minecraft launcher
echo Starting the AI Minecraft server in WSL (keep its window open while playing)...
start "AI Minecraft server - keep open" /min wsl.exe -d %DISTRO% -e bash -lc "cd %PROJECT% && ./start_ai_server.sh; sleep 5"
for /f "tokens=1" %%i in ('wsl.exe -d %DISTRO% -e hostname -I') do set WSLIP=%%i
echo Waiting for the server at %WSLIP%:30000 ...
timeout /t 8 /nobreak >nul
start "" "%~dp0bin\minetest.exe" --address %WSLIP% --port 30000 --name Player --go
