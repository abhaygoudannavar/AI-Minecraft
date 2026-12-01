@echo off
REM Windows client launcher. Lives in ~/AIMinecraft/windows-client/minetest-5.6.1-win64 (next to bin\). Change "Ubuntu" if your WSL distro differs.
title AI Village launcher
echo Starting the AI Village server in WSL (keep its window open while playing)...
start "AI Village server - keep open" /min wsl.exe -d Ubuntu -e bash -lc "cd ~/AIMinecraft/ai_village && ./start_ai_server.sh; sleep 5"
for /f "tokens=1" %%i in ('wsl.exe -d Ubuntu -e hostname -I') do set WSLIP=%%i
echo Waiting for the server at %WSLIP%:30000 ...
timeout /t 8 /nobreak >nul
start "" "%~dp0bin\minetest.exe" --address %WSLIP% --port 30000 --name Abhay --go
