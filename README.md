# PlexScripts4Windows

PowerShell and batch scripts for managing a Plex library on Windows alongside Radarr, Sonarr and FileBot.

## Scripts

| File | What it does |
|---|---|
| `Filebot-Arr.ps1` | Moves finished downloads into the folder Radarr/Sonarr already has for that movie or series, renaming with FileBot, then asks Radarr/Sonarr to rescan. Supports `-Test` for a dry run. |
| `Filebot-Movies.bat` | Runs `Filebot-Arr.ps1 -Mode Movies`. Pass a path to process a single download. |
| `Filebot-TV.bat` | Runs `Filebot-Arr.ps1 -Mode TV`. Pass a path to process a single download. |
| `Filebot-CleanDownloads.bat` | Runs FileBot's `cleaner` script over the TV and Movies download folders. |
| `Remove-EmptyFolders.ps1` | Removes folders under a library root that contain no video files. Set `$whatIf = $true` to preview. |
| `legacy/` | Older one-liners kept for reference. |

## Setup

`Filebot-Arr.ps1` needs the Radarr and Sonarr API keys. Leave `ApiKey` empty and it reads them from
`C:\ProgramData\Radarr\config.xml` and `C:\ProgramData\Sonarr\config.xml`, or paste a key in locally
(Settings > General in each app). **Don't commit real keys.**

Paths (`E:\Downloads\...`, `G:\TV`, `H:\Movies`) and the FileBot install path are set at the top of each script; adjust for your machine.

## Usage

```powershell
.\Filebot-Arr.ps1 -Mode Movies -Test
.\Filebot-Arr.ps1 -Mode TV -Path "E:\Downloads\TV\Some.Show.S01"
```

```powershell
.\Sync-ArrPathsWithPlex.ps1 -PlexUrl http://127.0.0.1:32400 -PlexToken <PLEX_TOKEN> `
  -RadarrUrl http://127.0.0.1:7878 -RadarrApiKey <RADARR_API_KEY> `
  -SonarrUrl http://127.0.0.1:8989 -SonarrApiKey <SONARR_API_KEY> `
  -PlexLibrary 'Movies','TV Shows' -RescanFirst -Fix -WhatIf
```
