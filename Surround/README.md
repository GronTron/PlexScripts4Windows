# Surround sound scripts

> [!WARNING]
> **Use at your own risk.** These scripts were written with the help of AI (Anthropic's Claude) and may contain
> mistakes. `Plex-DeleteIncompatible.ps1` deletes media files and `Radarr-SearchNoSurround.ps1` starts downloads.
> Read a script before you run it, run its preview first, and keep backups of anything you can't afford to lose.
>
> The scripts are provided "as is", without warranty of any kind, express or implied, including fitness for a
> particular purpose. The author accepts no responsibility or liability for data loss, damage or any other
> problem that results from using them.

**Tested on:** the original, private versions were tested against a real Plex Media Server on Windows 10 22H2.

- `Plex-FindNoSurround.ps1`: the public version was run there on four libraries (about 29,000 items). For the 5,323
  movies also in the original's report, 99.2% got the same verdict; the rest had been replaced since. That run led
  to a clearer progress line (this library vs. the total) and to counting two-episode files once (142 were listed
  twice).
- `Radarr-SearchNoSurround.ps1` and `Plex-DeleteIncompatible.ps1`: the first run of the public versions stopped on a
  syntax error (a stray comma in the settings block), which is fixed.
- `Plex-DeleteIncompatible.ps1`: the fixed version was then run in preview mode. 1,803 of its 1,816 movies were also
  on the original's list; the rest of the difference is the original run's `-IncludeMono` and movies replaced
  since. A real `-Delete -First 20` then moved exactly 20 files (86 GB) to the Recycle Bin and logged them. 3 of
  them were the only copies in a separate 4K library that Radarr doesn't manage, so nothing would replace them. The
  `$Library` setting was added so a library like that can be left out. A second `-Delete -First 20` with
  `$Library = @('Movies', 'TV Shows')` skipped both 4K libraries, as intended, and moved the next 20 movies (all
  stereo AAC, 34 GB) to the Recycle Bin.
- `Radarr-SearchNoSurround.ps1`: the fixed version was run in preview mode. It found 5,366 movies in Radarr. That run
  also showed movies as "not found" when only their 4K copy was in a folder Radarr doesn't manage, or when the folder
  name was spelled differently. Matching now also uses the folder name, and a movie is only "not found" when none of
  its copies match. Checked against the run's data, 8 of the 28 "not found" movies now match. The other 20 aren't in
  Radarr, or Radarr has a different year. A real `-Search -First 20` (with the improved matching) then found 5,370
  movies and asked Radarr to search for exactly the first 20.

Find media whose audio won't play as surround on your sound system, then replace or remove it.
The defaults suit a Klipsch Flexus Core 300 soundbar, but the list of formats is a setting, so they work
for any receiver or soundbar.

| File | What it does |
|---|---|
| `Plex-FindNoSurround.ps1` | Lists every movie and episode in Plex whose audio is not surround, or is surround in a format your system can't decode (AAC, Opus, FLAC and so on). Writes `Plex_NoSurround.csv`. |
| `Radarr-SearchNoSurround.ps1` | Reads that CSV, finds the movies in Radarr and, with `$Search` on, asks Radarr to search for a better copy of each. |
| `Plex-DeleteIncompatible.ps1` | Finds files with no audio track at all, and movies with only stereo AAC/MP3 audio. With `$Delete` on, sends them to the Recycle Bin. |

![Example: no surround](../docs/examples/no-surround.png)

*Example report with made-up data.*

## Setup

All three run with no input, using built-in Windows PowerShell only. Run them on the Plex server as the
Windows user that runs Plex, and the Plex token is found in the registry. Settings are in the
`CONFIGURATION` block at the top of each script:

| Setting | Default | Script | What it is |
|---|---|---|---|
| `$PlexUrl` / `$PlexToken` | `http://localhost:32400` / empty | Find, Delete | Empty token = read from the registry |
| `$GoodCodecs` | `ac3, eac3, truehd, dca, dts, dca-ma, pcm` | Find, Delete | Audio formats your system decodes (Plex codec names) |
| `$MinChannels` | `6` | Find | `8` = treat anything below 7.1 as not surround |
| `$Library` | empty | Find | Only scan one library. Empty = all |
| `$OutputDir` | `Reports` next to the scripts | Find, Delete | Where the CSVs go |
| `$OpenReport` | `$true` | Find | Open the CSV when done |
| `$RadarrUrl` / `$RadarrApiKey` | `http://localhost:7878` / empty | Search | Empty key = read from `config.xml` in `$RadarrDataDir` |
| `$Csv` | `Reports\Plex_NoSurround.csv` | Search | The report from Find |
| `$Search` | `$false` | Search | `$true` = start the Radarr searches |
| `$BadStereo` / `$IncludeMono` | `aac, mp3` / `$false` | Delete | Which stereo (and optionally mono) formats count as incompatible |
| `$Library` | empty (all) | Delete | Only check these Plex libraries. Leave out a 4K library Radarr doesn't manage, or nothing will replace what's deleted there |
| `$Delete` | `$false` | Delete | `$true` = move the files to the Recycle Bin |
| `$AskToConfirm` | `$false` | Delete | `$true` = ask you to type DELETE first |
| `$Limit` | `0` | Search, Delete | `-First 20` works too. Only search for / delete the first N movies, to try a real run on a few first. `0` = no limit |

Every setting can also be passed on the command line, e.g. `-Library "Movies"` or `-Search`.

## Usage

```powershell
.\Plex-FindNoSurround.ps1             # 1. find what isn't surround
.\Radarr-SearchNoSurround.ps1         # 2. preview which movies Radarr would search for
.\Radarr-SearchNoSurround.ps1 -Search #    ...then start the searches
.\Plex-DeleteIncompatible.ps1         # 3. preview files with no or stereo-only audio
.\Plex-DeleteIncompatible.ps1 -Delete #    ...then send them to the Recycle Bin
```

If PowerShell blocks the scripts, run them as `powershell -ExecutionPolicy Bypass -File .\<script>.ps1`.

While `Plex-FindNoSurround.ps1` runs, the progress line shows the library being scanned ("16812 of 22900 in this
library"), how many need replacing in that library, and the total so far across all libraries. The summary at the
end gives the count per library. Most TV is stereo, so expect a large share of TV episodes on the list.

Radarr only grabs a new copy if your quality profile rates it higher than the file you have, so add
Custom Formats that score surround audio (DD, DD+, TrueHD, DTS) higher.

`Plex-DeleteIncompatible.ps1` only uses the Recycle Bin. Files on a network drive or NAS can't go there,
so they're skipped. Every deletion is logged to `Plex_Deleted_Log.csv`.
