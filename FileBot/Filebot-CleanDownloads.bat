@echo off
rem Runs FileBot's built-in cleaner script over the download folders to remove
rem leftover junk (samples, .nfo, .txt and so on) and empty folders.
rem Dry run (lists what would be deleted, deletes nothing):
rem     Filebot-CleanDownloads.bat --action test
rem Anything after the file name is passed on to FileBot.

rem ================= CONFIGURATION: change these for your server =================
set "FILEBOT=C:\Program Files\FileBot\filebot.exe"
set "TV_DOWNLOADS=E:\Downloads\TV"
set "MOVIES_DOWNLOADS=E:\Downloads\Movies"
rem Each run writes FileBot's output to a dated log here. Leave empty for no log.
set "LOGFOLDER=%~dp0Logs"
rem ===============================================================================

if "%LOGFOLDER%"=="" (
    "%FILEBOT%" -script fn:cleaner "%TV_DOWNLOADS%" %*
    "%FILEBOT%" -script fn:cleaner "%MOVIES_DOWNLOADS%" %*
    goto :eof
)

if not exist "%LOGFOLDER%" mkdir "%LOGFOLDER%"
for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd_HHmmss"') do set "STAMP=%%i"
set "LOG=%LOGFOLDER%\Filebot-CleanDownloads_%STAMP%.log"

echo Cleaning "%TV_DOWNLOADS%" and "%MOVIES_DOWNLOADS%"...
(
    echo === %DATE% %TIME% - cleaning "%TV_DOWNLOADS%" %*
    "%FILEBOT%" -script fn:cleaner "%TV_DOWNLOADS%" %*
    echo.
    echo === %DATE% %TIME% - cleaning "%MOVIES_DOWNLOADS%" %*
    "%FILEBOT%" -script fn:cleaner "%MOVIES_DOWNLOADS%" %*
) > "%LOG%" 2>&1

type "%LOG%"
echo.
echo Log: %LOG%
