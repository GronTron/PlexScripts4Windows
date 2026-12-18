# PlexScripts4Windows

PowerShell and batch scripts for managing a Plex library on Windows alongside Radarr, Sonarr and FileBot.

## Folders and scripts

| Path | What it does |
|---|---|
| [`FileBot/`](FileBot/) | Renames finished downloads with FileBot and moves them into the matching Radarr/Sonarr folders. See the [FileBot README](FileBot/README.md). |
| `Remove-EmptyFolders.ps1` | Removes folders under your library roots that contain no video files. Set your library folders in `$Path` at the top (or pass `-Path`), and run with `-WhatIf` to preview. |
| `legacy/` | Older one-liners kept for reference. |

## Setting it up for your server

Every script keeps its paths, addresses and keys in a `CONFIGURATION` block at the top. Edit those values to
match your server; you can also pass any of them as parameters for a one-off run. The defaults are just the
author's setup (`E:\Downloads\...`, `G:\TV` and so on).

## Keys and tokens

Never commit real Radarr/Sonarr API keys or your Plex token. Scripts read keys from the apps' own config
files where possible; otherwise paste them in locally or pass them as parameters.

## Sync-ArrPathsWithPlex.ps1

Not in the repo yet. Example usage:

```powershell
.\Sync-ArrPathsWithPlex.ps1 -PlexUrl http://127.0.0.1:32400 -PlexToken <PLEX_TOKEN> `
  -RadarrUrl http://127.0.0.1:7878 -RadarrApiKey <RADARR_API_KEY> `
  -SonarrUrl http://127.0.0.1:8989 -SonarrApiKey <SONARR_API_KEY> `
  -PlexLibrary 'Movies','TV Shows' -RescanFirst -Fix -WhatIf
```
