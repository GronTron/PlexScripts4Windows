# Sync scripts

| File | What it does |
|---|---|
| `Sync-ArrPathsWithPlex.ps1` | Checks that every movie and show folder in Plex matches the path Radarr/Sonarr have for it, and with `-Fix` updates Radarr/Sonarr to the folder Plex uses. |

Files are never moved. Only the path Radarr/Sonarr look in changes.

## What you need

- **Plex URL and token.** Token: open any item in Plex Web > ⋯ > Get Info > View XML, and copy the
  `X-Plex-Token` value from the address bar.
- **Radarr and/or Sonarr URL and API key.** API key: Settings > General > Security.

**Don't save your token or API keys in this repo.**

## Usage

```powershell
# Report only
.\Sync-ArrPathsWithPlex.ps1 -PlexUrl http://127.0.0.1:32400 -PlexToken <PLEX_TOKEN> `
  -RadarrUrl http://127.0.0.1:7878 -RadarrApiKey <RADARR_API_KEY> `
  -SonarrUrl http://127.0.0.1:8989 -SonarrApiKey <SONARR_API_KEY> -RescanFirst

# Preview the fixes, then apply them
.\Sync-ArrPathsWithPlex.ps1 ...same as above... -PlexLibrary 'Movies','TV Shows' -Fix -WhatIf
.\Sync-ArrPathsWithPlex.ps1 ...same as above... -PlexLibrary 'Movies','TV Shows' -Fix -AddRootFolders
```

The report is written to `.\MediaDuplicateReports` (change with `-OutputDir`). Each item gets a status:

| Status | Meaning |
|---|---|
| `OK` | Plex and Radarr/Sonarr agree |
| `Mismatch` | Different folder and Radarr/Sonarr have no files at theirs. Fixed by `-Fix`. |
| `Mismatch-Review` | Different folder, but Radarr/Sonarr also have files at theirs (two copies?). Not changed. |
| `MultipleFolders` | Plex has the movie in more than one folder |
| `NoOwnFolder` | The file sits directly in the library root. Not changed. |
| `NotInArr` / `NotInPlex` | Only one side has it |

Options:

- `-RescanFirst` (recommended): has Radarr/Sonarr rescan their disks before comparing.
- `-PlexLibrary`: only check certain libraries, for example when 4K libraries use a separate Radarr/Sonarr.
- `-AddRootFolders`: with `-Fix`, adds any new parent folder to Radarr/Sonarr's root folders.
- `-PlexPathMap` / `-ArrPathMap`: only when the apps see the same disks under different paths (Docker, NAS,
  another PC), e.g. `-ArrPathMap @{ '/movies' = 'E:\Movies'; '/tv' = 'E:\TV' }`.
- With `-Fix` you must type `YES` unless you pass `-Force`.
