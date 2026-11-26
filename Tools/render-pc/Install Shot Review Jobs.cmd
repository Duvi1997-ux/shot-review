@echo off
rem Double-click this. It asks for administrator rights, then runs install-shotreview-jobs.ps1 next to it.
rem Files sent again with Taildrop land beside the old ones as "name (1).ext": the newest installer is used.
setlocal
set "PS1="
for /f "delims=" %%F in ('dir /b /a-d /o-d "%~dp0install-shotreview-jobs*.ps1" 2^>nul') do if not defined PS1 set "PS1=%%F"
if not defined PS1 (
    echo Can't find install-shotreview-jobs.ps1 next to this file. Keep all the files together in one folder.
    pause
    exit /b 1
)
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','\"%~dp0%PS1%\"'"
