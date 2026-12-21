# Transcoding scripts

> [!WARNING]
> **Use at your own risk.** These scripts were written with the help of AI (Anthropic's Claude) and may contain
> mistakes. Read a script before you run it, and keep backups of anything you can't afford to lose.
>
> The scripts are provided "as is", without warranty of any kind, express or implied, including fitness for a
> particular purpose. The author accepts no responsibility or liability for data loss, damage or any other
> problem that results from using them.

**Tested on:** `Get-TranscodeRisk.ps1` was run against a real Plex Media Server on Windows 10 22H2 (4 libraries,
about 32,700 files) with `-CheckStreams $false`, set up for a 4K HDR TV with a Chromecast with Google TV (4K). It
flagged 3,501 High, 33 Medium and 722 Low, matching the codec counts from `Get-LibraryStats.ps1`. After that run, files
holding two episodes are counted once (15 were listed twice) and codecs are shown by their common names
(DTS instead of DCA). A full run with the HDR and subtitle checks then took about six minutes, checked 32,735
files once each, and flagged 3,544 High, 299 Medium and 673 Low, including 59 files with image subtitles that are
forced or on by default and 269 that would be burned in if turned on. It detected Dolby Vision and HDR10
files, but with an HDR-capable player HDR is never flagged, so how complete HDR detection is hasn't been
checked yet.

| File | What it does |
|---|---|
| `Get-TranscodeRisk.ps1` | Lists the movies and episodes likely to make Plex transcode on your players, and why. **Changes nothing**; writes a report. |

When a player can't handle something in a file, Plex converts it on the fly. That costs CPU, can stutter,
and lowers quality. This report shows which files will cause it, so you can replace them or adjust your players.

![Example: transcode risk](../docs/examples/transcode-risk.png)

*Example report with made-up data.*

## Risk levels

| Risk | Reasons |
|---|---|
| **High** | Resolution above your players' limit, a video codec they can't decode, HDR on players without HDR (tone mapping), bitrate above your limit, or image-based subtitles (PGS/VobSub) that are forced or on by default and must be burned into the picture |
| **Medium** | Image-based subtitles that will be burned in if someone turns them on, or a container Plex has to repackage |
| **Low** | Only the audio has to be converted (cheap) |

## Setup

The script runs with no input. Describe your weakest player in the `CONFIGURATION` block at the top:

| Setting | Default | What it is |
|---|---|---|
| `$MaxResolution` | `1080` | Highest video height played directly: 720, 1080 or 2160 |
| `$VideoCodecs` | `h264, hevc` | Video codecs they decode (Plex names) |
| `$SupportsHdr` | `$false` | `$true` if they show HDR / Dolby Vision |
| `$MaxBitrateMbps` | `40` | Highest bitrate they or your network handle. 0 = no limit |
| `$AudioCodecs` | `aac, ac3, eac3, mp3, flac, opus` | Audio codecs they play |
| `$Containers` | `mkv, mp4, mov` | Containers they play without repackaging |
| `$CheckStreams` | `$true` | Check HDR and subtitles (one extra Plex request per item; slower) |
| `$IncludeOk` | `$false` | Also list files with no problems |
| `$Library` | empty | Only check these libraries. Empty = all |
| `$PlexUrl` / `$PlexToken` | `http://localhost:32400` / empty | Empty token = read from the registry on the Plex server |
| `$OutputDir` | `Reports` next to the script | Where the report goes |

## Usage

```powershell
.\Get-TranscodeRisk.ps1
.\Get-TranscodeRisk.ps1 -MaxResolution 2160 -SupportsHdr $true    # a 4K HDR TV
.\Get-TranscodeRisk.ps1 -CheckStreams $false                       # faster, skips HDR and subtitles
```

Resolution uses Plex's own label, which goes by width as well as height, so a widescreen 3840×1600 film counts
as 4K.

The report, `TranscodeRisk_<time>.csv`, is sorted by risk and lists every reason for each file. The console
shows the most common reasons, which usually point to one or two fixes: for example, replacing a few 4K
files, or turning off forced PGS subtitles.
