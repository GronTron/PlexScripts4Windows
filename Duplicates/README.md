# Duplicate scripts

> [!WARNING]
> **Use at your own risk.** These scripts were written with the help of AI (Anthropic's Claude) and may contain
> mistakes. They move and delete media files. Read a script before you run it, run its preview first (`-WhatIf`),
> and keep backups of anything you can't afford to lose.
>
> The scripts are provided "as is", without warranty of any kind, express or implied, including fitness for a
> particular purpose. The author accepts no responsibility or liability for data loss, damage or any other
> problem that results from using them.

**Tested on:** the original, private versions were tested against a real Plex Media Server on Windows 10 22H2.

- `Find-MediaDuplicates.ps1`: the public version was run there on eight library folders (about 33,000 files),
  including separate 4K libraries. It found 2,583 duplicate groups; 361 of them paired a 4K-library copy with its
  regular-library copy. The original's safeguard marked 357 of those regular copies Review, but 19 were marked
  Delete. The `$SeparateFolders` setting was added after that run so separate libraries are never compared. A
  second run with the 4K folders in `$SeparateFolders` had no groups mixing the two libraries (2,242 groups, as
  predicted). The other groups were genuine duplicates, mostly the same episode in two qualities side by side. In
  18 groups one copy couldn't be read; all 18 were also reported "Unreadable" by `Find-CorruptMedia.ps1`, and the
  Review reason now says the copy may be damaged rather than suggesting installing ffprobe.
- `Remove-MediaDuplicates.ps1`: **fully tested.** A `-WhatIf` run listed exactly the newest report's Delete rows.
  Then real runs in batches with `-First` (20, 10, 200 and 200 files) used the Recycle Bin as intended. The first
  20 were restored after the audio check below; the other runs removed 410 files, about 488 GB. Every file removed was a Delete row in that report, every group still had its kept copy, files already
  gone were skipped, and each run wrote a log and asked Radarr/Sonarr to rescan.
- Fixes to `Find-MediaDuplicates.ps1` that came out of those runs, each confirmed by a new report:
  - It now compares audio (`$CompareAudio`, `$AvoidAudioCodecs`). The first batch showed it had deleted Dolby/DTS
    copies and kept AAC ones the author's soundbar can't play. Those files were restored and are now kept.
  - `BeforeSource` puts only big audio differences (surround vs stereo, an avoided format) ahead of the source and
    HDR, so a BluRay or HDR copy isn't deleted for a slightly different Dolby track.
  - The copy Radarr/Sonarr tracks only beats a larger copy when they're in different folders. In the same folder
    the larger copy is kept and the rescan picks it up.
  - A wrong reason label ("kept by tiebreaker (Larger)" on rows decided by which copy Radarr/Sonarr tracks) was
    corrected.

Find duplicate movies and TV episodes in your library, keep the best copy, and remove the rest.
It's two steps: **find** writes a report you can review and edit, then **remove** acts only on that report.

| File | What it does |
|---|---|
| `Find-MediaDuplicates.ps1` | Scans your libraries, groups copies of the same movie or episode, and marks each one Keep, Delete or Review. **Deletes nothing.** |
| `Remove-MediaDuplicates.ps1` | Takes the newest report and removes only the rows marked Delete. |

![Example: duplicates](../docs/examples/duplicates.png)

*Example report with made-up data.*

## Setup

Both scripts run with no input. Their settings are in the `CONFIGURATION` block at the top of each file,
and anything left empty is found automatically:

| Setting | Default | What it is |
|---|---|---|
| `$Path` | empty | Library folders to scan. Empty = the folders of your Plex movie and TV libraries. |
| `$SeparateFolders` | empty | Folders kept apart, e.g. separate 4K libraries `@('D:\4K Movies', 'G:\4K')`: a file under one is only compared with files under the same folder, so a 4K copy and its 1080p copy in another library aren't treated as duplicates |
| `$OutputDir` / `$ReportDir` | `Reports` next to the scripts | Where reports are written and read |
| `$PlexUrl` / `$PlexToken` | `http://localhost:32400` / empty | Empty token = read from the registry on the Plex server |
| `$RadarrUrl` / `$SonarrUrl` | `localhost:7878` / `localhost:8989` | Used to see which file each app tracks, and to rescan afterwards |
| `$RadarrApiKey` / `$SonarrApiKey` | empty | Empty = read from each app's `config.xml` (`$RadarrDataDir` / `$SonarrDataDir`). Skipped if not found. |
| `$PathMap` | empty | Only if Radarr/Sonarr run in Docker, e.g. `@{ '/movies' = 'D:\Media\Movies' }` |
| `$FFprobePath` | empty | Path to `ffprobe.exe` if it isn't on PATH |
| `$MinSizeMB` / `$TieBreaker` | `50` / `Larger` | Skip small files; which copy wins a tie (Larger, Smaller, Newer) |
| `$CompareAudio` | `AfterSource` | When audio counts: `AfterSource`, `BeforeSource` or `Off`. Needs ffprobe |
| `$AvoidAudioCodecs` | empty | Audio formats your sound system can't play, e.g. `@('aac', 'opus')`. A copy with only these loses |
| `$Action` | `RecycleBin` | How Remove deletes: `RecycleBin`, `Quarantine` or `Permanent` |
| `$QuarantinePath` | empty | Folder for `$Action = 'Quarantine'` |
| `$IncludeSidecars` / `$RemoveEmptyFolders` | `$false` | Also remove matching subtitles/NFO/artwork; remove folders left without video |
| `$AskToConfirm` | `$false` | `$true` = ask you to type YES before removing anything |
| `$Limit` | `0` | `-First 20` works too. Only remove the first N items, to try a real run on a few first. `0` = no limit |

Every setting can also be passed on the command line, e.g. `-Path 'D:\Media\Movies'`.

Optional: install [FFmpeg](https://ffmpeg.org/) (`winget install Gyan.FFmpeg`) so files are probed for their
real resolution, codec, HDR and runtime.

## Step 1: find duplicates

```powershell
.\Find-MediaDuplicates.ps1
```

The best copy is chosen by resolution, then source (Remux > BluRay > WEB-DL > WEBRip > HDTV > DVD), then HDR,
then PROPER/REPACK, then audio (with ffprobe; see `$CompareAudio`), then which file Radarr/Sonarr track (only
when the copies are in different folders), then `$TieBreaker`. Better audio means more channels first (5.1/7.1 beats stereo), then the format: lossless (TrueHD,
DTS-HD MA, FLAC, PCM) beats DTS and Dolby Digital Plus, which beat Dolby Digital, which beats AAC, Opus and MP3.
`$CompareAudio = 'BeforeSource'` also checks the big audio differences right after resolution: surround vs stereo,
and a format in `$AvoidAudioCodecs` vs one that isn't. Smaller ones (DD vs DD+, DTS vs TrueHD) still come after HDR,
so a BluRay or HDR copy isn't lost for a slightly different Dolby track. If two copies' runtimes differ a
lot, the row is marked **Review** instead of Delete.

The `Reports` folder gets `MediaDuplicates_<time>.csv`, a colour-coded `.html` copy, and `Unparsed_<time>.csv`
for files whose names couldn't be understood. **Open the CSV and change any Action you disagree with.**

Extra switches: `-ExactMatch` (also find byte-identical copies with different names), `-IgnoreEditions`
(treat Extended/Director's Cut as the same movie), `-NoProbe` (skip ffprobe).

## Step 2: remove the duplicates

```powershell
.\Remove-MediaDuplicates.ps1 -WhatIf   # shows what would happen
.\Remove-MediaDuplicates.ps1           # removes the rows marked Delete in the newest report
```

By default files go to the Recycle Bin. Files on network shares have no Recycle Bin, so they're skipped:
use `$Action = 'Quarantine'` with a `$QuarantinePath` for those (easy to undo), or `'Permanent'` (no undo).

Safety checks: a group is skipped unless one of its Keep files still exists, a Keep file is never removed, and
a file whose size changed since the report is skipped. Every action is logged to a CSV next to the report,
and Radarr, Sonarr and Plex are asked to rescan when done. To undo a quarantine, see
`Get-Help .\Remove-MediaDuplicates.ps1 -Examples`.
