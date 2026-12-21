# PlexScripts4Windows

PowerShell and batch scripts for managing a Plex library on Windows alongside Radarr, Sonarr and FileBot.

> [!WARNING]
> **Use at your own risk.** These scripts were written with the help of AI (Anthropic's Claude) and may contain
> mistakes. Several of them move, rename or delete media files, or change settings in Radarr and Sonarr. Read a
> script before you run it, run its preview first, and keep backups of anything you can't afford to lose.
>
> The scripts are provided "as is", without warranty of any kind, express or implied, including fitness for a
> particular purpose. The author accepts no responsibility or liability for data loss, damage or any other
> problem that results from using them.

![Example of the library stats page made by Get-LibraryStats.ps1](docs/examples/library-stats.png)

*The library stats page from `Library/Get-LibraryStats.ps1`. All screenshots here use made-up example data.*

**Tested on:** a real Plex Media Server on Windows 10 22H2 (four libraries, about 33,000 files, with Radarr and
Sonarr). Each folder's README has the details.

| Script | Tested |
|---|---|
| `FileBot/Filebot-Arr.ps1` | ✅ Public version, with `-Test` and in a real run, including the unfinished-download and suspicious-file warnings and the log file |
| `FileBot/Filebot-Movies.bat`, `Filebot-TV.bat` | ✅ Unchanged from the versions used on the server |
| `FileBot/Filebot-CleanDownloads.bat` | ✅ Fully tested: dry runs, then a real (deleting) run, with log files |
| `Library/Get-LibraryStats.ps1` | ✅ Public version, fixed after the first run and confirmed |
| `Library/Find-UnmatchedItems.ps1` | ✅ Public version, fixed over three runs and confirmed on a fourth |
| `Transcoding/Get-TranscodeRisk.ps1` | ✅ Public version, fast and full runs |
| `Health/Find-CorruptMedia.ps1` | ✅ Public version, full Quick and full Decode runs; every fix since confirmed by a re-run |
| `Sync/Sync-ArrPathsWithPlex.ps1` | ✅ Fully tested: report mode, `-Fix -WhatIf` (two safety fixes after previews), then a real `-Fix` (13 paths) |
| `Surround/Plex-FindNoSurround.ps1` | ✅ Public version; 99% same verdicts as the original |
| `Surround/Plex-DeleteIncompatible.ps1` | ✅ Fully tested: preview, then real `-Delete -First 20` runs, including `$Library` |
| `Surround/Radarr-SearchNoSurround.ps1` | ✅ Fully tested: preview, then a real `-Search -First 20` |
| `Duplicates/Find-MediaDuplicates.ps1` | ✅ Fully tested: public version, including `$SeparateFolders` and the audio comparison |
| `Subtitles/Remove-NonEnglishSubtitles.ps1` | ✅ Fully tested: report mode after a fix, then real Recycle Bin runs (`-First 20`, then the other 68) |
| `Remove-EmptyFolders.ps1` | ✅ Fully tested: `-WhatIf` listed 25 folders, all confirmed leftovers; the real run removed exactly those 25 with no errors |
| `Duplicates/Remove-MediaDuplicates.ps1` | ✅ Fully tested: `-WhatIf`, then real runs in batches with `-First` (410 files, about 488 GB, removed) |

## Quick start

Run these in PowerShell on the Plex server, signed in as the Windows user that runs Plex. The scripts then find
your Plex token, library folders and Radarr/Sonarr keys by themselves.

1. **Download the scripts.** On this page, click **Code > Download ZIP** and extract it, for example to
   `C:\PlexScripts`. Then unblock the files, so Windows doesn't treat them as unsafe downloads:
   ```powershell
   cd C:\PlexScripts
   Get-ChildItem -Recurse | Unblock-File
   ```
2. **Allow scripts to run** (once, for your Windows user):
   ```powershell
   Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
   ```
3. **Install FFmpeg (optional, recommended).** The corrupt-file finder needs it. The duplicate and transcode
   scripts use it to read resolution and audio:
   ```powershell
   winget install Gyan.FFmpeg
   ```
4. **Start with a report that changes nothing.** This opens the page shown above:
   ```powershell
   .\Library\Get-LibraryStats.ps1
   ```
5. **Try a cleanup safely.** Find duplicates, preview what would be removed, then remove only a few:
   ```powershell
   .\Duplicates\Find-MediaDuplicates.ps1               # report only: open the HTML report it makes
   .\Duplicates\Remove-MediaDuplicates.ps1 -WhatIf     # lists what would go to the Recycle Bin
   .\Duplicates\Remove-MediaDuplicates.ps1 -First 20   # removes the first 20, then check them in Plex
   ```

Every script that changes things works the same way: preview first (`-WhatIf`, `-Test`, or report mode), then a
small real run with `-First 20`, then the rest. Read the folder's README before running a script for the first
time, and back up Radarr and Sonarr (**System > Backup**) before running the scripts that change them.

## What the reports look like

All of these use made-up example data. The CSV reports open in Excel or any spreadsheet app; they're shown here
as a spreadsheet would show them, with long cells cut short.

**Duplicates** (`Duplicates/Find-MediaDuplicates.ps1`, HTML and CSV): each group of copies, which one is kept and why.

![Example duplicate report](docs/examples/duplicates.png)

**Corrupt files** (`Health/Find-CorruptMedia.ps1`):

![Example corrupt media report](docs/examples/corrupt-media.png)

**Unmatched and mismatched items** (`Library/Find-UnmatchedItems.ps1`), with how to fix each one:

![Example unmatched items report](docs/examples/unmatched-items.png)

**Transcode risk** (`Transcoding/Get-TranscodeRisk.ps1`): what your player can't play directly, and why.

![Example transcode risk report](docs/examples/transcode-risk.png)

**Radarr/Sonarr path check** (`Sync/Sync-ArrPathsWithPlex.ps1`):

![Example path check report](docs/examples/path-check.png)

**Movies without usable surround audio** (`Surround/Plex-FindNoSurround.ps1`):

![Example no-surround report](docs/examples/no-surround.png)

**Subtitles** (`Subtitles/Remove-NonEnglishSubtitles.ps1`):

![Example subtitle report](docs/examples/subtitles.png)

## Folders and scripts

| Path | What it does |
|---|---|
| [`FileBot/`](FileBot/) | Renames finished downloads with FileBot and moves them into the matching Radarr/Sonarr folders. |
| [`Duplicates/`](Duplicates/) | Finds duplicate movies and episodes, keeps the best copy, and safely removes the rest. |
| [`Subtitles/`](Subtitles/) | Removes external subtitle files that aren't in the languages you keep. |
| [`Surround/`](Surround/) | Finds media without surround audio your sound system can decode, asks Radarr for better copies, and removes files with no usable audio. |
| [`Sync/`](Sync/) | Checks that Radarr/Sonarr point at the same folders Plex uses, and fixes mismatches. |
| [`Health/`](Health/) | Finds video files that are empty, truncated or can't be read. |
| [`Transcoding/`](Transcoding/) | Lists files likely to make Plex transcode on your players, and why. |
| [`Library/`](Library/) | An HTML stats page of your libraries, and a report of unmatched or wrongly matched items. |
| `Remove-EmptyFolders.ps1` | Removes folders under your library roots that contain no video files. Set your library folders in `$Path` at the top (or pass `-Path`); it does nothing until you do. Run with `-WhatIf` to preview. `-First 20` removes only the first 20. To keep the preview, add `*>&1 \| Tee-Object preview.txt` (PowerShell 5.1 shows the "What if" lines on screen only; the folder list is saved). |
| `legacy/` | Older one-liners kept for reference. |

Each folder has its own README with setup and usage.

## Setting it up for your server

Every script has a `CONFIGURATION` block at the top with its paths, server addresses and options, and runs
with no input. Change the values there once to match your server; any of them can also be passed on the
command line for a one-off run, e.g. `-Path 'D:\Media\Movies'`.

Settings left empty are found automatically:

- **Library folders:** read from your Plex libraries.
- **Plex token:** read from the registry when the script runs on the Plex server, as the Windows user that runs Plex.
- **Radarr/Sonarr API keys:** read from each app's `config.xml` (by default in `C:\ProgramData\Radarr` and `C:\ProgramData\Sonarr`).

Reports are written to a `Reports` folder next to each script.

What a plain run does:

- **Reports only, until you turn the action on in its settings:** Find-MediaDuplicates,
  Remove-NonEnglishSubtitles, Plex-FindNoSurround, Radarr-SearchNoSurround, Plex-DeleteIncompatible and
  Sync-ArrPathsWithPlex.
- **Only ever report, never change anything:** Find-CorruptMedia, Get-TranscodeRisk, Get-LibraryStats and
  Find-UnmatchedItems.
- **Acts straight away:** Filebot-Arr moves downloads, Remove-MediaDuplicates sends the newest report's Delete
  rows to the Recycle Bin, and Remove-EmptyFolders **permanently** deletes folders with no video.
  Run these with `-WhatIf` (`-Test` for Filebot-Arr) first.
- `$AskToConfirm = $true` makes the scripts that delete or change things ask before acting.
- `$Limit` (or `-First 20` on the command line) makes those scripts change only the first N items, so you can try
  a real run on a few and check the result before doing the rest. `0` (the default) means no limit. It's in
  Remove-MediaDuplicates, Remove-EmptyFolders, Remove-NonEnglishSubtitles, Sync-ArrPathsWithPlex,
  Plex-DeleteIncompatible and Radarr-SearchNoSurround. The FileBot scripts don't have it: FileBot itself has no
  such option, so use `-Test` / `--action test` to preview instead.

The FileBot defaults (`E:\Downloads\...`) are the author's setup. `Remove-EmptyFolders.ps1` has no default folder: it stops until you set `$Path`.
Change them for yours.

## Keys and tokens

Never commit real Radarr/Sonarr API keys or your Plex token. Scripts read keys from the apps' own config
files where possible; otherwise paste them in locally or pass them as parameters.

## Safety

Every script that removes or changes anything has a preview mode (`-WhatIf`, `-Test`, or running without
`-Delete`/`-Search`/`-Fix`). Run the preview first.

## License

MIT - see [LICENSE](LICENSE). You can use, change and share these scripts freely; they come with no warranty.
