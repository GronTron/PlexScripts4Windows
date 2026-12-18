@echo off
rem Runs FileBot's built-in cleaner script over the download folders to remove
rem leftover junk (samples, .nfo, .txt and so on).

rem ================= CONFIGURATION: change these for your server =================
set "FILEBOT=C:\Program Files\FileBot\filebot.exe"
set "TV_DOWNLOADS=E:\Downloads\TV"
set "MOVIES_DOWNLOADS=E:\Downloads\Movies"
rem ===============================================================================

"%FILEBOT%" -script fn:cleaner "%TV_DOWNLOADS%"
"%FILEBOT%" -script fn:cleaner "%MOVIES_DOWNLOADS%"
