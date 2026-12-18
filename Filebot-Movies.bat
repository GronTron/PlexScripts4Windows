@echo off
rem Moves finished movie downloads into their Radarr folders (renamed by FileBot).
rem Optional: pass one download path to process just that item.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Filebot-Arr.ps1" -Mode Movies %*
