# Library scripts

> [!WARNING]
> **Use at your own risk.** These scripts were written with the help of AI (Anthropic's Claude) and may contain
> mistakes. Read a script before you run it, and keep backups of anything you can't afford to lose.
>
> The scripts are provided "as is", without warranty of any kind, express or implied, including fitness for a
> particular purpose. The author accepts no responsibility or liability for data loss, damage or any other
> problem that results from using them.

**Tested on:** not yet. These scripts are new and haven't been run against a real Plex server.

| File | What it does |
|---|---|
| `Get-LibraryStats.ps1` | Builds an HTML stats page: where the space goes by library, resolution, codec, audio, container, decade and drive, plus the largest files and shows. |
| `Find-UnmatchedItems.ps1` | Finds movies and shows Plex hasn't matched, or has probably matched to the wrong title. |

Both only read from Plex (and Radarr/Sonarr). **Neither changes anything.**

## Get-LibraryStats.ps1

```powershell
.\Get-LibraryStats.ps1
```

Writes `LibraryStats_<time>.html` and opens it, plus `LibraryStats_<time>.csv` with one row per file.
It reads what Plex already knows, without opening any files, so it's quick. The page has:

- Headline numbers: total size, movies, shows and episodes, total runtime, files added in the last 30 days
- A table per library with items, files, size, runtime and average size
- Each drive's used and free space, with a low-space warning
- Bar charts of storage by library, resolution and video codec, and file counts by audio format,
  audio channels, container and decade. Hover a bar (or tab to it) for its count, size and share;
  every chart has a table view underneath.
- The largest files and shows

It follows your Windows light/dark setting.

| Setting | Default | What it is |
|---|---|---|
| `$PlexUrl` / `$PlexToken` | `http://localhost:32400` / empty | Empty token = read from the registry on the Plex server |
| `$Library` | empty | Only include these libraries. Empty = all |
| `$TopCount` | `25` | Rows in the largest files and shows tables |
| `$LowSpacePercent` | `10` | Drives with less free space than this are marked |
| `$OutputDir` | `Reports` next to the script | Where the page and CSV go |
| `$OpenReport` | `$true` | Open the page when done |

## Find-UnmatchedItems.ps1

```powershell
.\Find-UnmatchedItems.ps1
```

Writes `UnmatchedItems_<time>.csv`. Each row says what's wrong and how to fix it in Plex.

| Severity | Problem | Meaning |
|---|---|---|
| High | Unmatched in Plex | Plex has no online match |
| High | Plex and Radarr/Sonarr disagree | The same folder is a different title in Radarr or Sonarr (different TMDb/IMDb/TVDb ID) |
| High | Folder ID tag differs | The folder name's `{tmdb-…}`, `{imdb-…}` or `{tvdb-…}` tag isn't the ID Plex matched |
| Medium | Year differs from folder | e.g. folder "Dune (2021)" but Plex says 1984 |
| Medium | Title differs from folder | Folder name and Plex title don't resemble each other (only checked when Radarr/Sonarr can't confirm the match) |
| Low | Legacy Plex agent | Matched with an old agent; the current Plex agents are more reliable |
| Low | No IMDb/TMDb/TVDb IDs | Matched, but without IDs other apps can use |

Title checks can flag correct matches with translated or very different titles. Those rows say to ignore
them if Plex is right.

| Setting | Default | What it is |
|---|---|---|
| `$PlexUrl` / `$PlexToken` | `http://localhost:32400` / empty | Empty token = read from the registry on the Plex server |
| `$RadarrUrl` / `$SonarrUrl` | `localhost:7878` / `localhost:8989` | Optional. Used to compare IDs |
| `$RadarrApiKey` / `$SonarrApiKey` | empty | Empty = read from `config.xml` in `$RadarrDataDir` / `$SonarrDataDir`. Skipped if not found |
| `$ArrPathMap` | empty | Only if Radarr/Sonarr see your media under different paths (Docker, NAS), e.g. `@{ '/movies' = 'E:\Movies' }` |
| `$Library` | empty | Only check these libraries. Empty = all |
| `$YearTolerance` | `1` | Years this far apart still count as the same |
| `$CheckFolderNames` | `$true` | Compare Plex titles and years with folder names |
| `$FlagLegacyAgents` | `$true` | Report items matched with old agents |
| `$OutputDir` | `Reports` next to the script | Where the report goes |
