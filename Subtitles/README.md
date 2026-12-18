# Subtitle scripts

| File | What it does |
|---|---|
| `Remove-NonEnglishSubtitles.ps1` | Finds external subtitle files that aren't in a language you keep (English by default) and reports, quarantines or deletes them. |

Only separate subtitle files (`.srt`, `.ass`, `.idx/.sub` and so on) are handled. Subtitle tracks embedded
inside MKV/MP4 files are not touched.

## How the language is worked out

1. The language tag after the video name, as Plex, Bazarr and Radarr name them (`Movie (2010).fr.forced.srt`).
2. Language names or 3-letter codes at the end of the file name, for `Subs\` folders (`Subs\5_French.srt`).
3. The `id:` lines inside VobSub `.idx` files.
4. With `-DetectUntagged` only: the text of untagged subtitles is read to guess the language.

Files whose language can't be determined are always **kept**, and so are files tagged with English plus another language.

## Usage

With no removal switch it only writes a CSV report to `.\MediaDuplicateReports` (change with `-OutputDir`).

```powershell
# Report only
.\Remove-NonEnglishSubtitles.ps1 -Path 'D:\Media\Movies','D:\Media\TV'

# Dry run, then move them to a quarantine folder
.\Remove-NonEnglishSubtitles.ps1 -Path 'D:\Media' -DetectUntagged -QuarantinePath 'D:\SubQuarantine' -WhatIf
.\Remove-NonEnglishSubtitles.ps1 -Path 'D:\Media' -DetectUntagged -QuarantinePath 'D:\SubQuarantine'

# Keep English and Spanish
.\Remove-NonEnglishSubtitles.ps1 -Path '\\NAS\media' -KeepLanguages en,es -RecycleBin
```

Removal methods: `-QuarantinePath <folder>` (recommended, easy to undo), `-RecycleBin` (local drives only)
or `-PermanentDelete` (no undo). You're asked to type `YES` unless you pass `-Force`.
Add `-PlexUrl` and `-PlexToken` to have Plex rescan afterwards.
