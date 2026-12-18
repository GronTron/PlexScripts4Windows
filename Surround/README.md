# Surround sound scripts

Find media whose audio won't play as surround on your sound system, then replace or remove it.
They were written for a Klipsch Flexus Core 300 soundbar, but the list of formats is a setting,
so they work for any receiver or soundbar.

| File | What it does |
|---|---|
| `Plex-FindNoSurround.ps1` | Lists every movie and episode in Plex whose audio is not surround (fewer than 6 channels), or is surround in a format your system can't decode (AAC, Opus, FLAC and so on). Writes `Plex_NoSurround.csv`. |
| `Radarr-SearchNoSurround.ps1` | Reads that CSV, finds the movies in Radarr and, with `-Search`, asks Radarr to search for a better copy of each. |
| `Plex-DeleteIncompatible.ps1` | Finds files with no audio track at all, and movies with only stereo AAC/MP3 audio. With `-Delete`, sends them to the Recycle Bin. |

## Requirements

- Built-in Windows PowerShell, nothing to install
- Run on the Plex server, as the Windows user that runs Plex. The scripts then read your Plex token from
  the registry. Otherwise pass `-Token` (and `-Server http://...` from another PC).
- For `Radarr-SearchNoSurround.ps1`: Radarr. The API key is read from `C:\ProgramData\Radarr\config.xml`
  or `%LOCALAPPDATA%\Radarr\config.xml`; otherwise pass `-ApiKey`.

## Setting it up for your sound system

The formats your system decodes are in `$GoodCodecs`, using Plex's codec names. The default is
Dolby Digital, DD+, TrueHD/Atmos, DTS/DTS-HD/DTS:X and multichannel PCM:

```powershell
@("ac3", "eac3", "truehd", "dca", "dts", "dca-ma", "pcm")
```

- `Plex-FindNoSurround.ps1`: pass `-GoodCodecs` or change its default in the `param()` block. Use
  `-MinChannels 8` to treat anything below 7.1 as not surround.
- `Plex-DeleteIncompatible.ps1`: change `$GoodCodecs` near the top of the script (and `$BadStereo`,
  default `aac`, `mp3`).

## Usage

```powershell
# 1. Find what isn't surround (all libraries, or one with -Library)
.\Plex-FindNoSurround.ps1
.\Plex-FindNoSurround.ps1 -Library "Movies"

# 2. Ask Radarr for better copies: preview, then search
.\Radarr-SearchNoSurround.ps1
.\Radarr-SearchNoSurround.ps1 -Search

# 3. Optionally remove files with no audio or stereo-only movies: preview, then delete
.\Plex-DeleteIncompatible.ps1
.\Plex-DeleteIncompatible.ps1 -Delete
```

If PowerShell blocks the scripts, run them as `powershell -ExecutionPolicy Bypass -File .\<script>.ps1`.

The CSVs (`Plex_NoSurround.csv`, `Plex_ToDelete.csv`, `Plex_Deleted_Log.csv`) are written to your Desktop.
`Plex-FindNoSurround.ps1` takes `-Out` and `Radarr-SearchNoSurround.ps1` takes `-Csv` to use another location.

Radarr only grabs a new copy if your quality profile rates it higher than the file you have, so add
Custom Formats that score surround audio (DD, DD+, TrueHD, DTS) higher.

`Plex-DeleteIncompatible.ps1` only uses the Recycle Bin. Files on a network drive or NAS can't go there,
so they're skipped. `-IncludeMono` also removes mono AAC/MP3 movies.
