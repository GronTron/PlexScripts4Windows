# Subtitle scripts

> [!WARNING]
> **Use at your own risk.** These scripts were written with the help of AI (Anthropic's Claude) and may contain
> mistakes. They can delete subtitle files. Read a script before you run it, run its report or preview first
> (`-WhatIf`), and keep backups of anything you can't afford to lose.
>
> The scripts are provided "as is", without warranty of any kind, express or implied, including fitness for a
> particular purpose. The author accepts no responsibility or liability for data loss, damage or any other
> problem that results from using them.

**Tested on:** the original, private version was tested against a real Plex Media Server on Windows 10 22H2. The
first run of the public version found a bug: its per-file Keep/Delete variable had the same name, ignoring case, as
the new `$Action` setting, so every file showed "Report" and nothing was marked for deletion. Its language
detection matched the original exactly on the 235 subtitle files both runs saw. The fixed version was then run:
of 11,795 subtitle files it marked 88 for deletion (Spanish, Romanian, Portuguese, French and others) and kept
every file tagged with English plus another language. Removal was then run for real with
`-Action RecycleBin -First 20`: it sent exactly the first 20 of the 88 to the Recycle Bin, logged each one, and
started a Plex scan. All 20 were marked Delete in the report: French, Spanish, Romanian, the Swedish/Danish/
Finnish/Norwegian `.idx` with its `.sub` image file, and the non-English files in one movie's `Subs` folder.
A full run then removed the other 68, so all 88 are gone and no other file was touched. None of the removed
files was English.

| File | What it does |
|---|---|
| `Remove-NonEnglishSubtitles.ps1` | Finds external subtitle files that aren't in a language you keep (English by default) and reports, quarantines or deletes them. |

Only separate subtitle files (`.srt`, `.ass`, `.idx/.sub` and so on) are handled. Subtitle tracks embedded
inside MKV/MP4 files are not touched.

![Example: subtitles](../docs/examples/subtitles.png)

*Example report with made-up data.*

## Setup

The script runs with no input. Settings are in the `CONFIGURATION` block at the top:

| Setting | Default | What it is |
|---|---|---|
| `$Path` | empty | Library folders to scan. Empty = the folders of your Plex movie and TV libraries. |
| `$KeepLanguages` | `English` | Languages to keep, as names or codes, e.g. `@('English', 'es')` |
| `$DetectUntagged` | `$false` | `$true` = read untagged subtitles (`Movie.srt`) to guess their language |
| `$Action` | `Report` | `Report` (change nothing), `RecycleBin`, `Quarantine` or `Permanent` |
| `$QuarantinePath` | empty | Folder for `$Action = 'Quarantine'` |
| `$OutputDir` | `Reports` next to the script | Where the report CSVs go |
| `$PlexUrl` / `$PlexToken` | `http://localhost:32400` / empty | Used to find your libraries and rescan afterwards. Empty token = read from the registry on the Plex server. |
| `$AskToConfirm` | `$false` | `$true` = ask you to type YES before removing anything |
| `$Limit` | `0` | `-First 20` works too. Only remove the first N items, to try a real run on a few first. `0` = no limit |

Every setting can also be passed on the command line, e.g. `-Action Quarantine -QuarantinePath 'D:\SubQuarantine'`.

## How the language is worked out

1. The language tag after the video name, as Plex, Bazarr and Radarr name them (`Movie (2010).fr.forced.srt`).
2. Language names or 3-letter codes at the end of the file name, for `Subs\` folders (`Subs\5_French.srt`).
3. The `id:` lines inside VobSub `.idx` files.
4. With `$DetectUntagged` only: the text of untagged subtitles is read to guess the language.

Files whose language can't be determined are always **kept**, and so are files tagged with English plus another language.

## Usage

```powershell
.\Remove-NonEnglishSubtitles.ps1                                   # report only (default)
.\Remove-NonEnglishSubtitles.ps1 -Action RecycleBin -WhatIf        # preview a removal
.\Remove-NonEnglishSubtitles.ps1 -Action RecycleBin                # remove them
```

Check the report in the `Reports` folder before switching `$Action` away from `Report`. Files on network
shares can't go to the Recycle Bin, so they're skipped: use `Quarantine` for those.
