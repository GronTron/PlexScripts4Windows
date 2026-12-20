# FileBot scripts

> [!WARNING]
> **Use at your own risk.** These scripts were written with the help of AI (Anthropic's Claude) and may contain
> mistakes. They move and rename media files. Read a script before you run it, run its preview first, and keep
> backups of anything you can't afford to lose.
>
> The scripts are provided "as is", without warranty of any kind, express or implied, including fitness for a
> particular purpose. The author accepts no responsibility or liability for data loss, damage or any other
> problem that results from using them.

Scripts that take finished downloads, rename them with [FileBot](https://www.filebot.net/), and move them
into the folders Radarr and Sonarr already use for each movie and series, so Plex picks them up with clean names.

**Tested on:** a real Plex Media Server on Windows 10 22H2.

- `Filebot-Arr.ps1`: the original, private version was used on that server. The public version (settings block,
  both passes when no `-Mode` is given, unfinished-download report) was run there with `-Test` on 31 queued
  downloads: both passes completed without errors, and no unfinished-download warnings appeared because the
  downloads still in progress had no finished video and were skipped as before. That run also showed four TV
  downloads containing only `readme\readme.mkv`, with a resolution that didn't match the release name. The
  suspicious-file warnings were added after it and have since been tested on the same server.
- `Filebot-Movies.bat` and `Filebot-TV.bat` are unchanged from the versions used on that server.
- `Filebot-CleanDownloads.bat`: the original was used on that server. The public version was run there as a dry run
  (`--action test`) with downloads still in progress: it would have deleted nothing, kept every in-progress download,
  and wrote its log to `Logs`. A second dry run listed leftover foreign subtitles, a `.txt` and empty folders.
  A real (deleting) run then removed only that kind of thing: leftover subtitle files and the folders left empty
  (old season folders whose video had already been moved). Every video file, and every half-synced `~syncthing~`
  file, was kept, and the run wrote its log to `Logs`.
- Logging: a real (not `-Test`) Movies run started from `Filebot-Movies.bat` wrote a complete log to `Logs`,
  including FileBot's own output and both end-of-run lists. In that run the warnings fired as intended: a 0-byte
  `.mkv` was reported as possibly unfinished, and a 1.4 MB, 640x360 promo clip picked as the "movie" because the real
  file hadn't started downloading was reported as suspicious (too small; named 1080p). Both were still moved, as
  designed.

## Files

| File | What it does |
|---|---|
| `Filebot-Arr.ps1` | The main script. Matches each download to a Radarr movie or Sonarr series, renames and moves it with FileBot, then triggers a rescan. |
| `Filebot-Movies.bat` | Double-click launcher for `Filebot-Arr.ps1 -Mode Movies`. |
| `Filebot-TV.bat` | Double-click launcher for `Filebot-Arr.ps1 -Mode TV`. |
| `Filebot-CleanDownloads.bat` | Runs FileBot's built-in `cleaner` script over the download folders to remove leftover junk (samples, `.nfo`, `.txt` and so on). |
| `legacy/` | The original FileBot one-liners that moved straight into `H:\Movies` and `G:\TV` without Radarr/Sonarr. Kept for reference. |

## How `Filebot-Arr.ps1` works

1. Reads each item in the download folder (`E:\Downloads\Movies` or `E:\Downloads\TV`), or a single item passed with `-Path`.
2. Picks out the video files, skipping samples, trailers, extras and other bonus material. For movies, only the largest video is kept.
3. Asks Radarr/Sonarr's `/api/v3/parse` endpoint what the release is. If the folder name doesn't match, each video is tried on its own.
4. Runs FileBot once per movie or series, pinned to the same ID Radarr/Sonarr uses (TMDB for movies, TVDB for TV) so both agree on the match, with that movie's or series' library folder as the output.
5. Sends `RefreshMovie` / `RefreshSeries` so the new file shows up in Radarr/Sonarr (and from there, Plex).

Anything Radarr/Sonarr doesn't recognise is left in the download folder with a warning. Subtitle files
(`.srt`, `.ass`, `.sub` and so on) travel with their video.

TV uses **TheTVDB** rather than TheMovieDB because Sonarr numbers seasons and episodes the TVDB way; with
TheMovieDB some shows (anime especially) get different numbering and FileBot can overwrite the wrong episodes.

## Requirements

- FileBot installed at `C:\Program Files\FileBot\filebot.exe`, with a license
- Radarr on `http://localhost:7878` and Sonarr on `http://localhost:8989`
- Windows PowerShell 5.1 or PowerShell 7

## Setup

All server-specific paths and addresses are settings at the top of each script, in a block marked
`CONFIGURATION`. Change them once to match your server and leave the rest of the script alone.

### `Filebot-Arr.ps1`

| Setting | Default | What it is |
|---|---|---|
| `$Mode` | `Both` | `Movies`, `TV`, or `Both` (Movies then TV). Runs with no input. |
| `$MoviesDownloads` | `E:\Downloads\Movies` | Folder your download client puts finished movies in |
| `$TVDownloads` | `E:\Downloads\TV` | Folder your download client puts finished TV in |
| `$FileBotPath` | `C:\Program Files\FileBot\filebot.exe` | FileBot executable |
| `$RadarrUrl` | `http://localhost:7878` | Radarr address |
| `$SonarrUrl` | `http://localhost:8989` | Sonarr address |
| `$RadarrApiKey` / `$SonarrApiKey` | empty | API keys. Leave empty to read them from `config.xml` |
| `$RadarrDataDir` / `$SonarrDataDir` | `C:\ProgramData\Radarr` / `C:\ProgramData\Sonarr` | Where Radarr/Sonarr keep `config.xml` |
| `$RecentMinutes` | `10` | Files changed this recently are reported as possibly unfinished (see below). 0 = don't check the age |
| `$FFprobePath` | empty | Path to `ffprobe.exe`, used only to compare a file's resolution with its release name. Empty = look on PATH; skipped if not found |
| `$LogFolder` | `Logs` next to the script | Each run writes everything shown on screen to `Filebot-Arr_<date>_<time>.log` here. Empty = no log |
| `$KeepLogDays` | `30` | Older `Filebot-Arr_*.log` files in `$LogFolder` are deleted. 0 = keep all |

Where the movies and TV end up is not set here: the script uses each movie's or series' folder from
Radarr/Sonarr, so your library locations only need to be right in those apps.

Every setting can also be passed on the command line for a one-off run, without editing the file:

```powershell
.\Filebot-Arr.ps1 -Mode Movies -MoviesDownloads "D:\Torrents\Movies" -RadarrUrl "http://192.168.1.20:7878"
```

If FileBot, the download folder or an API key can't be found, the script stops and names the setting to fix.
**Don't commit real API keys to this repo.** The naming format (`Format`) is in the `$Settings` block if you
want different file names.

### `Filebot-CleanDownloads.bat`

Set `FILEBOT`, `TV_DOWNLOADS` and `MOVIES_DOWNLOADS` at the top of the file. `LOGFOLDER` (default: `Logs` next to
the file) is where each run's output is saved as `Filebot-CleanDownloads_<date>_<time>.log`; it's also shown on screen
when the run finishes. Leave it empty for no log.

The cleaner deletes clutter (`.nfo`, `.txt`, samples, artwork and so on) in folders that have no video left, and
empty folders. A download that's still in progress has no finished video yet, so its folder can look like
leftovers. Do a dry run first, which lists what would be deleted and deletes nothing:

```bat
Filebot-CleanDownloads.bat --action test
```

Anything after the file name is passed on to FileBot. Run it for real only when nothing is still downloading into
those folders, or when your download client keeps unfinished downloads in a separate folder.

### Folders ending in a backslash

Radarr and Sonarr sometimes store a movie or show folder with a trailing `\` (for example after a path was changed
by hand or by `Sync-ArrPathsWithPlex.ps1`). Windows reads `\"` at the end of an argument as an escaped quote, so
FileBot used to get a broken command ("`-` is not a valid option"). `Filebot-Arr.ps1` now trims the trailing `\`
before calling FileBot. This was found in a real run on the author's server: one movie in a batch failed this way.

## Logs

Both scripts save each run to the `Logs` folder, so you can check what happened after the window is closed:
what was moved where, FileBot's own output, and the unfinished-download and suspicious-file lists. The log's path is
shown at the end of each run. The `.bat` launchers run `Filebot-Arr.ps1`, so they're logged too.

## Usage

Always try a dry run first. `-Test` shows what FileBot would do without moving anything.

```powershell
.\Filebot-Arr.ps1 -Test
.\Filebot-Arr.ps1
.\Filebot-Arr.ps1 -Mode Movies -Test
.\Filebot-Arr.ps1 -Mode Movies
.\Filebot-Arr.ps1 -Mode TV
.\Filebot-Arr.ps1 -Mode TV -Path "E:\Downloads\TV\Some.Show.S01"
```

Or double-click `Filebot-Movies.bat` / `Filebot-TV.bat`. Both pass any extra arguments through, so they
work as a download client's "run on completion" command:

```bat
Filebot-TV.bat "E:\Downloads\TV\Some.Show.S01E02"
```

The `.bat` files find `Filebot-Arr.ps1` in their own folder, so keep them together.

The script's exit code is the number of FileBot runs that failed (0 means everything worked).

### Possibly unfinished downloads

If FileBot moves a download before it has finished, the library ends up with empty, all-zero or cut-off files
(often with an empty quality tag in the name, like `Movie (2024) - [ BluRay ].mp4`). To help spot this, every video
about to be moved is checked for signs that it may not be finished:

- it's 0 bytes
- it changed in the last `$RecentMinutes` minutes
- another program still has it open for writing
- its download folder still holds partial-download files (`.!ut`, `.!qB`, `.part`, `.crdownload` and similar)

Each one gets a warning, and a count and list are shown at the end. **These files are still moved as usual**:
setups differ (some clients write straight to the final name, some keep files open while seeding), so the script
only reports. If you see these warnings often, have your download client keep unfinished downloads in a separate
folder and move them into the download folder only when complete, and check moved files with
[`Find-CorruptMedia.ps1`](../Health/).

**If downloads reach this PC through a sync tool** (Syncthing, Resilio, a shared folder from a seedbox): the sync
copies files while the torrent client is still filling them in, so a half-downloaded file arrives full-size but
partly or wholly zeros. Have the torrent client on the downloading machine keep unfinished downloads in a folder
that isn't synced, and move only completed downloads into the synced folder. Syncthing's own temporary files
(`~syncthing~*.tmp`) are counted as partial files by the check above.

### Suspicious files (possibly fake releases)

Fake releases often contain a single video called `readme.mkv`, a bundled program, or a file that isn't what its
name says. Every video about to be moved is also checked for:

- a name like `readme`, `password`, `codec`, `setup` or `install`, or a `readme` folder
- a program or shortcut in the download (`.exe`, `.scr`, `.lnk`, `.bat`, `.msi` and similar)
- a size under 25 MB, too small for a movie or episode
- a resolution that doesn't match the release name (e.g. named 720p but the video is 1920x1080), if ffprobe is installed

These are reported the same way (a warning for each, then a count and list) and **still moved as usual**. Check them
before playing, and never run a program that came with a video download.

### Naming examples

- Movies: `Movie Name (2023) - [1080p WEB-DL AAC].mkv`
- TV: `Season 1\Show Name - S01E02 - Episode Title [1080p-WEB-x264].mkv`
