@echo off
cd /d "%~dp0"
echo Starting BlindGuard Backend & Database Dashboard...
start "" http://localhost:5000
node server.js
pause
