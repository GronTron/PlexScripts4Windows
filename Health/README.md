# Health scripts

> [!WARNING]
> **Use at your own risk.** These scripts were written with the help of AI (Anthropic's Claude) and may contain
> mistakes. Read a script before you run it, and keep backups of anything you can't afford to lose.
>
> The scripts are provided "as is", without warranty of any kind, express or implied, including fitness for a
> particular purpose. The author accepts no responsibility or liability for data loss, damage or any other
> problem that results from using them.

**Tested on:** `Find-CorruptMedia.ps1` was run against a real Plex Media Server on Windows 10 22H2 with
`-ChangedInLastDays 30` (603 files, Quick check, 1 minute 12 seconds). It found 5 empty files, 2 unreadable
files and 2 files damaged partway through, all confirmed by their details. After that run, a harmless MP4 chapter
warning is ignored, and "changed in the last N days" also counts a file's Created date, because files moved
to another drive keep their old Modified date (that run missed most recent imports for that reason). A second
run checked 3,078 recent files in under 7 minutes, skipped the 589 cached from the first, and found 15 files that
are all zeros from the start and 9 damaged partway through. Zeros partway through are now reported as errors
("Damaged partway"), not warnings. A `Decode` run was started and stopped partway; it showed that stopping
lost that run's findings, so problems are now saved to the report as they're found. A second `Decode` run, stopped
after 183 files, confirmed that: it saved its partial report and cache and printed where they were. It flagged 39
files, but 38 were ffmpeg timestamp messages from its own output stage, not faults in the files (whole seasons that
play fine), so those are now ignored; the one real find was a movie with zeros 5.5 GB in, which the Quick check
can't see. A full Quick run then checked the remaining 29,421 files (33,012 in all) in 1 hour 17 minutes. Its
findings were checked against the Plex library: the 208 unreadable, 94 damaged and 30 no-audio/no-video files are all
in Plex, and of 286 empty files, 198 were leftovers next to a good copy and 88 were titles with no other copy. Two
kinds of false alarm were fixed after that run: "Too small" now allows for resolution (86 low-bitrate 240p cartoons
were flagged), and MP3 "Header missing" messages from old AVI rips are ignored (64 rows). Empty files next to a real
copy are now reported separately as "Empty leftover" warnings.

A complete `Decode` run of all 33,012 files took about 11 hours over two sittings: the server rebooted partway
through, and the restarted run skipped the 6,337 files already decoded and finished the rest in 7 hours 26 minutes.
It reported 2,594 decode-error rows in 1,098 files, but most were noise. The Quick check's harmless-message filter
wasn't applied to decode output (1,507 MP4 chapter and 148 MP3 header rows), a few decoder messages are harmless
(e.g. `low_delay flag set incorrectly`), and some are expected when decoding starts a few seconds before the end
(`Could not find ref with POC`, `mmco: unref short failure`). All three are now filtered. Replaying both reports
through the new filter leaves 557 rows in 311 files: zeroed data, broken H.264 and files that end early. Of those,
210 files weren't caught by the Quick check.

The filtered version was then re-run on the server: it rechecked only the 1,633 previously flagged files (41
minutes) and reported 592 decode-error rows in 395 files, most of them zeroed data. Two more end-only messages
from decoding near the end (`Error constructing the frame RPS`, `no frame!`) are now ignored there, and "Too small"
now allows HEVC, AV1 and VP9 about half the data of H.264. 34 efficient x265 encodes (e.g. 1080p South Park at
70 MB per episode) had been flagged. Replaying that run through these changes leaves 535 rows in 353 files, and
only 2 "Too small" files, both leftover `.sample.mkv` clips.

A final `Decode` run with those changes (1,003 files rechecked in 36 minutes) gave exactly the predicted 535 rows
in 353 files. "Too small" fell to 3: the two sample clips and one very small H.264 episode of normal length. It
also correctly reported a new empty file that had been moved in while still downloading.

**If you see many all-zero or damaged files:** that's the pattern of downloads moved before they finished
(torrent clients reserve the whole file first and fill it in). Have your download client keep unfinished
downloads in a separate folder from the one FileBot, Radarr or Sonarr import from.

| File | What it does |
|---|---|
| `Find-CorruptMedia.ps1` | Finds video files that are empty, truncated or can't be read. **Changes nothing**; writes a report. |

![Example: corrupt media](../docs/examples/corrupt-media.png)

*Example report with made-up data.*

## What it checks

| Problem | Severity | Meaning |
|---|---|---|
| Empty file | Error | 0 bytes, and no other copy of that episode or movie in the folder: the title is missing |
| Empty leftover | Warning | 0 bytes, next to a real copy of the same episode or movie: safe to delete |
| Unreadable | Error | ffprobe can't open the file or read its container |
| No video stream | Error | The file has no video track |
| No duration | Error | ffprobe can't work out how long it is |
| Too small | Error | Far fewer bytes than its length, resolution and codec need, usually a cut-off download (a 240p cartoon at 120 kbps is fine; a 1080p H.264 film at 300 kbps isn't). HEVC, AV1 and VP9 are allowed about half as much |
| Damaged partway | Error | A run of zeros or a broken header partway through the file, usually a download that was moved before it finished |
| Decode errors | Error | `Decode` level only: errors decoding the first or last seconds of video |
| No audio stream | Warning | The file has no audio track |
| Container errors | Warning | ffprobe opened it but reported other problems. Harmless messages (an MP4 chapter list pointing at a missing track, MP3 "Header missing" in old AVI rips) are ignored |

## Requirements

- [FFmpeg](https://ffmpeg.org/) for `ffprobe.exe` (and `ffmpeg.exe` for the `Decode` level): `winget install Gyan.FFmpeg`.
  Without it, only empty files are detected.

## Setup

The script runs with no input. Settings are in the `CONFIGURATION` block at the top:

| Setting | Default | What it is |
|---|---|---|
| `$Path` | empty | Folders to check. Empty = the folders of your Plex movie and TV libraries |
| `$PlexUrl` / `$PlexToken` | `http://localhost:32400` / empty | Used to find your library folders. Empty token = read from the registry on the Plex server |
| `$CheckLevel` | `Quick` | `Quick` reads each file's header; `Decode` also decodes the start and end (slower, catches truncation) |
| `$DecodeSeconds` | `10` | Seconds decoded at each end with `Decode` |
| `$FFprobePath` | empty | Path to `ffprobe.exe` if it isn't on PATH |
| `$ChangedInLastDays` | `0` | Only check files added or changed recently (newer of Created and Modified). 0 = all |
| `$UseCache` | `$true` | Skip files that passed before and haven't changed |
| `$TimeoutSeconds` | `120` | Give up on one file after this long |
| `$OutputDir` | `Reports` next to the script | Where the report and cache go |

## Usage

```powershell
.\Find-CorruptMedia.ps1                      # quick check of everything (cached after the first run)
.\Find-CorruptMedia.ps1 -CheckLevel Decode   # thorough check
```

The first run reads every file, so a large library can take a while. Files that pass are remembered in
`Reports\CorruptMedia_cache.csv`, so later runs only check new or changed files. Delete the cache to check
everything again.

You can stop a run at any time with Ctrl+C. Problems are written to the report as soon as they're found, and the
cache is saved at least once a minute and again when you stop, so the next run carries on where it left off.
Closing the window instead loses at most the last minute of progress.

The report, `CorruptMedia_<time>.csv`, lists errors first. Re-download or replace those files; warnings are
worth a look but often play fine.
