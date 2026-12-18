# PlexScripts4Windows

PowerShell and batch scripts for managing a Plex library on Windows alongside Radarr, Sonarr and FileBot.

## Folders and scripts

| Path | What it does |
|---|---|
| [`FileBot/`](FileBot/) | Renames finished downloads with FileBot and moves them into the matching Radarr/Sonarr folders. |
| [`Duplicates/`](Duplicates/) | Finds duplicate movies and episodes, keeps the best copy, and safely removes the rest. |
| [`Subtitles/`](Subtitles/) | Removes external subtitle files that aren't in the languages you keep. |
| [`Surround/`](Surround/) | Finds media without surround audio your sound system can decode, asks Radarr for better copies, and removes files with no usable audio. |
| [`Sync/`](Sync/) | Checks that Radarr/Sonarr point at the same folders Plex uses, and fixes mismatches. |
| `Remove-EmptyFolders.ps1` | Removes folders under your library roots that contain no video files. Set your library folders in `$Path` at the top (or pass `-Path`), and run with `-WhatIf` to preview. |
| `legacy/` | Older one-liners kept for reference. |

Each folder has its own README with setup and usage.

## Setting it up for your server

Nothing is tied to one server. Library folders, addresses and keys are parameters: the FileBot scripts
and `Remove-EmptyFolders.ps1` keep them in a `CONFIGURATION` block at the top (the defaults are just the
author's setup, like `E:\Downloads\...` and `G:\TV`), and the other scripts take them on the command line,
e.g. `-Path 'D:\Media\Movies'`.

## Keys and tokens

Never commit real Radarr/Sonarr API keys or your Plex token. Scripts read keys from the apps' own config
files where possible; otherwise paste them in locally or pass them as parameters.

## Safety

Every script that removes or changes anything has a preview mode (`-WhatIf`, `-Test`, or running without
`-Delete`/`-Search`/`-Fix`). Run the preview first.
