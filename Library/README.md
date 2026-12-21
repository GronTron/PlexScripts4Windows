# Library scripts

> [!WARNING]
> **Use at your own risk.** These scripts were written with the help of AI (Anthropic's Claude) and may contain
> mistakes. Read a script before you run it, and keep backups of anything you can't afford to lose.
>
> The scripts are provided "as is", without warranty of any kind, express or implied, including fitness for a
> particular purpose. The author accepts no responsibility or liability for data loss, damage or any other
> problem that results from using them.

**Tested on:**

- `Get-LibraryStats.ps1` was run against a real Plex Media Server on Windows 10 22H2, with four libraries
  (Movies, TV Shows, 4K Movies, 4K TV Shows), 32,740 files and 39.7 TB. The first run found three bugs: files
  holding two episodes were counted twice, long-path drive names showed as extra drives, and widescreen films
  were put a resolution tier too low. All three were fixed, and a second run confirmed the fixes. The copy used
  for testing differed from this one only in its settings.
- `Find-UnmatchedItems.ps1` was run against the same server (6,799 movies, 448 shows, with Radarr and Sonarr).
  It worked, but most "title differs" rows were false alarms from accents, II/2/Two-style numbering and
  shortened subtitles, and festival-vs-release years were flagged even when Radarr confirmed the match. The
  title comparison was rewritten, year and title checks now trust Radarr/Sonarr, and two checks were added
  (merged titles and folders that were never renamed). Replaying that test's rows through the new comparison
  cut the title rows from 53 to 18, most of which are now reported by the new checks instead. A second run
  found two more bugs: Radarr/Sonarr lists were read as a single item on Windows PowerShell 5.1, so their
  confirmation never worked, and joined-up spellings ("Puppetmaster", "1114" for "11:14") were flagged again.
  Both are fixed. A third run confirmed the fixes: Radarr and Sonarr now confirm most matches, and the 85
  disagreements it found were spot-checked and are real (wrong Plex matches, remakes vs originals, a
  documentary vs a drama of the same name). After that run, a "LikelyWrong" column was added; it uses the
  same folder-year logic used to review that run's results. A fourth run with that column gave the same
  counts and split the 85 disagreements into Plex 17, Sonarr 8, Radarr 2 and 58 unclear.

| File | What it does |
|---|---|
| `Get-LibraryStats.ps1` | Builds an HTML stats page: where the space goes by library, resolution, codec, audio, container, decade and drive, plus the largest files and shows. |
| `Find-UnmatchedItems.ps1` | Finds movies and shows Plex hasn't matched, or has probably matched to the wrong title. |

Both only read from Plex (and Radarr/Sonarr). **Neither changes anything.**

![Example: library stats](../docs/examples/library-stats.png)

![Example: unmatched items](../docs/examples/unmatched-items.png)

*Example report with made-up data.*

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

How it counts:

- **Files**, not episodes: a file holding two episodes (`Show - S01E01-E02`) is counted once, so sizes are right.
  The episode count still includes both.
- **Resolution** uses Plex's own label (4K, 1080p, 720p, SD), which goes by width as well as height, so a
  widescreen 1920×800 film counts as 1080p. Files Plex hasn't analyzed show as Unknown.
- **Drives** are grouped by drive letter (or network share). Free space is shown for local drives only.
- **Sizes and formats** are what Plex recorded when it last scanned each file; no files are opened.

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
| High | Plex and Radarr/Sonarr disagree | The same folder is a different title in Radarr or Sonarr (different TMDb/IMDb/TVDb ID). The **LikelyWrong** column guesses which side is wrong: a Plex match with no year, or a folder year that matches only one side, points to the other; "Check" means both sides have the same title and year |
| High | Folder ID tag differs | The folder name's `{tmdb-…}`, `{imdb-…}` or `{tvdb-…}` tag isn't the ID Plex matched |
| High | Different titles merged into one item | One Plex item is made of folders with different titles or years, e.g. "Scrubs (2001)" + "Scrubs (2026)" |
| Medium | Year differs from folder | e.g. folder "Dune (2021)" but Plex says 1984 |
| Medium | Title differs from folder | Folder name and Plex title don't resemble each other. Accents, numbering (II / 2 / Two) and small words like "the" or "part" are ignored |
| Low | Legacy Plex agent | Matched with an old agent; the current Plex agents are more reliable |
| Low | No IMDb/TMDb/TVDb IDs | Matched, but without IDs other apps can use |
| Low | Folder not renamed | Still named like a download (`Movie.2002.2160p.BluRay…`), or a `Season 1` folder with no show folder above it |

Year and title differences are only reported when Radarr/Sonarr can't confirm the match: if they agree with
Plex on the ID, a different folder name is just naming.

Title checks still flag correct matches with alternate or translated titles (e.g. "D-Tox" / "Eye See You").
Those rows say to ignore them if Plex is right.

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
