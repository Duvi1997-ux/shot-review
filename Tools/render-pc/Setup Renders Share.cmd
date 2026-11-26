@echo off
rem Double-click this. It asks for administrator rights, then runs setup-renders-share.ps1 next to it.
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','\"%~dp0setup-renders-share.ps1\"'"
