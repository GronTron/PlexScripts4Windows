@echo off
rem Moves finished TV downloads into their Sonarr series folders (renamed by FileBot).
rem Optional: pass one download path to process just that item.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Filebot-Arr.ps1" -Mode TV %*
