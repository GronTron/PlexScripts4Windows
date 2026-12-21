# Sync scripts

> [!WARNING]
> **Use at your own risk.** These scripts were written with the help of AI (Anthropic's Claude) and may contain
> mistakes. With `-Fix`, this script changes movie and series paths in Radarr and Sonarr. Read it before you run
> it, preview with `-Fix -WhatIf` first, and back up Radarr and Sonarr (System > Backup) beforehand.
>
> The scripts are provided "as is", without warranty of any kind, express or implied, including fitness for a
> particular purpose. The author accepts no responsibility or liability for data loss, damage or any other
> problem that results from using them.

**Tested on:** the original, private version was tested against a real Plex Media Server on Windows 10 22H2. The
public version was then run there in report mode: it read Plex, Radarr (6,475 movies) and Sonarr (450 shows), and
wrote a report in exactly the original's format, with counts in line with the original's report three weeks
earlier (6,343 Radarr and 377 Sonarr folders matching, 22 fixable). A `-Fix -WhatIf` preview then listed 26 path
changes. Six of them would have pointed Radarr at movies in separate 4K library folders that Radarr doesn't manage.
Those are now marked `Mismatch-Review` and only changed with `-AddRootFolders`. The preview also showed the report
wasn't written under `-WhatIf`; it is now. A second preview listed exactly the 20 expected changes, but one would
have pointed "The Runner (2026)" at a folder that already belongs to a different movie in Radarr ("Runner (2026)"),
because Plex matched that folder to the wrong film. A change to a folder another item already uses is now marked
`Mismatch-Review`. That caught 6 more real conflicts, such as Fantasia (1940) in Radarr pointing at the
Fantasia 2000 folder, and two different films both called Escape Room (2017). The real `-Fix` then updated exactly
the 13 paths in the preview (9 Radarr, 4 Sonarr) with no errors. It wrote a change log with the old paths, so the
changes can be undone, and asked Radarr/Sonarr to rescan those items.

| File | What it does |
|---|---|
| `Sync-ArrPathsWithPlex.ps1` | Checks that every movie and show folder in Plex matches the path Radarr/Sonarr have for it, and with `-Fix` updates Radarr/Sonarr to the folder Plex uses. |

Files are never moved. Only the path Radarr/Sonarr look in changes.

![Example: path check](../docs/examples/path-check.png)

*Example report with made-up data.*

## Setup

The script runs with no input. Settings are in the `CONFIGURATION` block at the top, and anything left
empty is found automatically:

| Setting | Default | What it is |
|---|---|---|
| `$PlexUrl` / `$PlexToken` | `http://localhost:32400` / empty | Empty token = read from the registry (run on the Plex server as the user that runs Plex) |
| `$RadarrUrl` / `$SonarrUrl` | `localhost:7878` / `localhost:8989` | Radarr and Sonarr addresses |
| `$RadarrApiKey` / `$SonarrApiKey` | empty | Empty = read from `config.xml` in `$RadarrDataDir` / `$SonarrDataDir`. An app whose key isn't found is skipped. |
| `$OutputDir` | `Reports` next to the script | Where the report goes |
| `$PlexLibrary` | empty | Only check these Plex libraries. Empty = all movie and TV libraries |
| `$PlexPathMap` / `$ArrPathMap` | empty | Only when the apps see the same disks under different paths (Docker, NAS), e.g. `@{ '/movies' = 'E:\Movies' }` |
| `$RescanFirst` | `$true` | Have Radarr/Sonarr rescan their disks before comparing |
| `$Fix` / `$AddRootFolders` | off | Apply the fixes; add new parent folders to Radarr/Sonarr's root folders |
| `$AskToConfirm` | `$false` | `$true` = ask you to type YES before changing anything |
| `$Limit` | `0` | `-First 20` works too. Only fix the first N items, to try a real run on a few first. `0` = no limit |

If the token can't be found automatically: open any item in Plex Web > ⋯ > Get Info > View XML, and copy the
`X-Plex-Token` value from the address bar. **Don't commit your token or API keys to this repo.**

## Usage

```powershell
.\Sync-ArrPathsWithPlex.ps1                 # report only
.\Sync-ArrPathsWithPlex.ps1 -Fix -WhatIf    # preview the fixes
.\Sync-ArrPathsWithPlex.ps1 -Fix            # apply them
```

Each item in the report gets a status:

| Status | Meaning |
|---|---|
| `OK` | Plex and Radarr/Sonarr agree |
| `Mismatch` | Different folder and Radarr/Sonarr have no files at theirs. Fixed by `-Fix`. |
| `Mismatch-Review` | Different folder, but Radarr/Sonarr also have files at theirs (two copies?), the years differ, or Plex's folder is outside Radarr/Sonarr's root folders (e.g. a separate 4K library), or that folder already belongs to another item. Not changed (the last case is changed with `-AddRootFolders`). |
| `MultipleFolders` | Plex has the movie in more than one folder |
| `NoOwnFolder` | The file sits directly in the library root. Not changed. |
| `NotInArr` / `NotInPlex` | Only one side has it |
