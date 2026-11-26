@echo off
rem Double-click this. It asks for administrator rights, then runs add-mac-ssh-key.ps1 next to it.
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','\"%~dp0add-mac-ssh-key.ps1\"'"
