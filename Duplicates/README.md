# Duplicate scripts

Find duplicate movies and TV episodes in your library, keep the best copy, and remove the rest safely.
It's a two-step process: **find** writes a report you can review and edit, then **remove** acts only on that report.

| File | What it does |
|---|---|
| `Find-MediaDuplicates.ps1` | Scans your library folders, groups copies of the same movie or episode, and marks each one Keep, Delete or Review. **Deletes nothing.** |
| `Remove-MediaDuplicates.ps1` | Takes the report and removes only the rows marked Delete: to a quarantine folder, the Recycle Bin, or permanently. |

## Requirements

- Windows PowerShell 5.1 or PowerShell 7
- Optional: [FFmpeg](https://ffmpeg.org/) (`ffprobe`) for real resolution, codec, HDR and runtime checks
- Optional: Radarr/Sonarr API access, so the report knows which file each app tracks

## Step 1: find duplicates

```powershell
.\Find-MediaDuplicates.ps1 -Path 'D:\Media\Movies','D:\Media\TV'
```

The best copy is chosen by resolution, then source (Remux > BluRay > WEB-DL > WEBRip > HDTV > DVD),
then HDR, then PROPER/REPACK, then which file Radarr/Sonarr track, then `-TieBreaker` (Larger, Smaller or Newer).
If two copies' runtimes differ a lot, the row is marked **Review** instead of Delete.

Reports go to `.\MediaDuplicateReports` (change with `-OutputDir`):

- `MediaDuplicates_<time>.csv`: every duplicate group with its Action
- `MediaDuplicates_<time>.html`: the same, colour-coded
- `Unparsed_<time>.csv`: files whose names couldn't be understood

Open the CSV and change any Action you disagree with before step 2.

Useful options: `-MinSizeMB` (skip small files, default 50), `-ExactMatch` (also find byte-identical copies
with different names), `-IgnoreEditions` (treat Extended/Director's Cut as the same movie), `-NoProbe`,
`-FFprobePath`, and `-RadarrUrl`/`-RadarrApiKey`/`-SonarrUrl`/`-SonarrApiKey`. If Radarr/Sonarr run in
Docker, use `-PathMap @{ '/movies' = 'D:\Media\Movies' }` so their paths match yours.

## Step 2: remove the duplicates

Always do a dry run first with `-WhatIf`:

```powershell
.\Remove-MediaDuplicates.ps1 .\MediaDuplicateReports\MediaDuplicates_<time>.csv -QuarantinePath 'D:\DupQuarantine' -WhatIf
.\Remove-MediaDuplicates.ps1 .\MediaDuplicateReports\MediaDuplicates_<time>.csv -QuarantinePath 'D:\DupQuarantine' -IncludeSidecars -RemoveEmptyFolders
```

Pick one removal method:

- `-QuarantinePath <folder>` (recommended): moves files there, keeping the folder structure. Easy to undo.
- `-RecycleBin`: local drives only. Files on network shares are skipped.
- `-PermanentDelete`: no undo.

Safety checks: a group is skipped unless one of its Keep files still exists, a Keep file is never removed,
a file whose size changed since the report is skipped, and you must type `YES` unless you pass `-Force`.

Add `-RadarrUrl`/`-SonarrUrl`/`-PlexUrl` (with keys/token) to trigger rescans when done. Every action is
logged to a CSV, which can be used to undo a quarantine (see the examples in the script's help:
`Get-Help .\Remove-MediaDuplicates.ps1 -Examples`).
