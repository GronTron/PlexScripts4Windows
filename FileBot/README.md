# FileBot scripts

Scripts that take finished downloads, rename them with [FileBot](https://www.filebot.net/), and move them
into the folders Radarr and Sonarr already use for each movie and series, so Plex picks them up with clean names.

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

Open `Filebot-Arr.ps1` and check the `$Settings` block at the top:

- **`ApiKey`**: leave it empty and the script reads the key from `C:\ProgramData\Radarr\config.xml` /
  `C:\ProgramData\Sonarr\config.xml`. If yours live elsewhere, paste the key in locally
  (Radarr/Sonarr > Settings > General). **Don't commit real keys to this repo.**
- **`Downloads`**: the folder your download client drops finished movies or TV into.
- **`Url`**: change if Radarr/Sonarr aren't on the default ports.
- **`Format`**: the FileBot naming format, relative to the movie or series folder.

## Usage

Always try a dry run first. `-Test` shows what FileBot would do without moving anything.

```powershell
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

### Naming examples

- Movies: `Movie Name (2023) - [1080p WEB-DL AAC].mkv`
- TV: `Season 1\Show Name - S01E02 - Episode Title [1080p-WEB-x264].mkv`
