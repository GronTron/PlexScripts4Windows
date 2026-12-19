#Requires -Version 5.1
<#
.SYNOPSIS
    Finds duplicate movies and TV episodes and marks the lower-quality copies for deletion.
    NOTHING IS DELETED by this script - it only writes a report.

.DESCRIPTION
    Scans one or more media folders and works out which movie (title + year + edition) or
    episode (series + SxxEyy, 1x02 or air date) each video file is, from its file and folder
    names. Copies of the same item are grouped, and the best copy is chosen by:

        1. Resolution         2160p > 1080p > 720p > SD
        2. Source             Remux > BluRay > WEB-DL/WEB > WEBRip > HDTV > DVD > CAM/TS
        3. HDR                HDR/Dolby Vision beats SDR
        4. PROPER/REPACK
        5. Radarr/Sonarr      the file they track wins a tie (optional, see -RadarrUrl)
        6. -TieBreaker        Larger (default), Smaller or Newer file

    If ffprobe (part of FFmpeg) is installed, every duplicate is probed for its real
    resolution, codec, HDR and runtime. The runtime is used to make sure two files really are
    the same movie/episode: if they differ a lot the row is marked Review instead of Delete.

    Output (in -OutputDir):
        MediaDuplicates_<time>.csv    every duplicate group; Action = Keep / Delete / Review
        MediaDuplicates_<time>.html   the same, colour-coded, easier to read
        Unparsed_<time>.csv           video files whose name could not be understood

    Review the report, change any Action you disagree with (Delete -> Keep, Review -> Delete),
    then run Remove-MediaDuplicates.ps1 on the CSV.

.PARAMETER Path
    One or more library folders, e.g. 'D:\Media\Movies','D:\Media\TV' or '\\NAS\media\Movies'.
    Empty (the default) = the folders of your Plex movie and TV libraries.

    All settings are in the CONFIGURATION block at the top of the script. Anything left empty
    (library folders, Plex token, Radarr/Sonarr keys) is found automatically, so the script
    runs with no input.

.PARAMETER OutputDir
    Where the reports are written. Default: a Reports folder next to this script.

.PARAMETER MinSizeMB
    Ignore video files smaller than this (samples, trailers). Default 50.

.PARAMETER TieBreaker
    Which copy to keep when quality is equal: Larger (default, usually higher bitrate),
    Smaller (saves the most space) or Newer.

.PARAMETER NoProbe
    Do not use ffprobe even if it is installed (faster, less accurate).

.PARAMETER FFprobePath
    Full path to ffprobe.exe if it is not on PATH.

.PARAMETER ExactMatch
    Also find byte-identical copies anywhere in the scanned folders, whatever their names
    (same size + sampled SHA-256 of the start, middle and end of the file).

.PARAMETER IgnoreEditions
    Treat Extended / Director's Cut / Unrated / 3D etc. as the same movie as the normal cut.
    By default different editions are never treated as duplicates.

.PARAMETER RadarrUrl / RadarrApiKey / SonarrUrl / SonarrApiKey
    Optional. Reads which file Radarr/Sonarr track for each movie/episode, so the report can
    warn when deleting a file would make them think the item is missing.
    API key: Radarr/Sonarr > Settings > General > Security.

.PARAMETER PathMap
    Translates Radarr/Sonarr paths to the paths this script sees, e.g. when they run in Docker:
    -PathMap @{ '/movies' = 'D:\Media\Movies'; '/tv' = 'D:\Media\TV' }

.EXAMPLE
    .\Find-MediaDuplicates.ps1 -Path 'D:\Media\Movies','D:\Media\TV'

.EXAMPLE
    .\Find-MediaDuplicates.ps1 -Path '\\NAS\media\Movies' -ExactMatch -TieBreaker Smaller `
        -RadarrUrl 'http://192.168.1.10:7878' -RadarrApiKey 'abc123' `
        -PathMap @{ '/data/media/movies' = '\\NAS\media\Movies' }
#>
[CmdletBinding()]
param(
    # ================= CONFIGURATION: change these for your server =================

    # Library folders to scan, e.g. @('D:\Media\Movies', 'D:\Media\TV').
    # Leave empty to scan the folders of your Plex movie and TV libraries.
    [Parameter(Position = 0)]
    [string[]]$Path        = @(),

    # Where the reports are written. Remove-MediaDuplicates.ps1 looks here for the newest one.
    [string]$OutputDir     = (Join-Path $PSScriptRoot 'Reports'),

    # Plex address and token. Leave the token empty to read it from the registry
    # (works when this runs on the Plex server as the Windows user that runs Plex).
    [string]$PlexUrl       = 'http://localhost:32400',
    [string]$PlexToken     = '',

    # Radarr and Sonarr addresses and API keys. Leave a key empty to read it from that
    # app's config.xml in its data folder. An app whose key can't be found is skipped.
    [string]$RadarrUrl     = 'http://localhost:7878',
    [string]$RadarrApiKey  = '',
    [string]$RadarrDataDir = (Join-Path $env:ProgramData 'Radarr'),
    [string]$SonarrUrl     = 'http://localhost:8989',
    [string]$SonarrApiKey  = '',
    [string]$SonarrDataDir = (Join-Path $env:ProgramData 'Sonarr'),

    # Translates Radarr/Sonarr paths to the paths this script sees (Docker, NAS), e.g.
    # @{ '/movies' = 'D:\Media\Movies'; '/tv' = 'D:\Media\TV' }
    [hashtable]$PathMap    = @{},

    # Full path to ffprobe.exe if it isn't on PATH. Empty = find it on PATH.
    [string]$FFprobePath   = '',

    # Folders kept apart: a file under one of these is only compared with files under the same folder,
    # e.g. a separate 4K library, so its copies aren't matched against your regular library.
    # Example: @('D:\4K Movies', 'G:\4K'). Empty = compare everything.
    [string[]]$SeparateFolders = @(),

    # Ignore video files smaller than this many MB (samples, trailers).
    [ValidateRange(0, 100000)]
    [int]$MinSizeMB        = 50,

    # Which copy to keep when quality is equal: Larger, Smaller or Newer.
    [ValidateSet('Larger', 'Smaller', 'Newer')]
    [string]$TieBreaker    = 'Larger',

    # How much the audio counts when picking the copy to keep (needs ffprobe):
    #   AfterSource  = compare audio when resolution, source (BluRay, WEB-DL...) and HDR are equal
    #   BeforeSource = also check the big audio differences (surround vs stereo, a format in $AvoidAudioCodecs)
    #                  right after resolution, before the source; finer ones (DD vs DD+) still come after HDR
    #   Off          = ignore audio
    # Better audio = more channels (5.1/7.1 beats stereo), then the format: lossless (TrueHD, DTS-HD MA,
    # FLAC, PCM) beats DTS and Dolby Digital Plus, which beat Dolby Digital, which beats AAC, Opus, MP3.
    [ValidateSet('AfterSource', 'BeforeSource', 'Off')]
    [string]$CompareAudio  = 'AfterSource',

    # Audio formats your sound system can't play, as ffprobe names them, e.g. @('aac', 'opus', 'vorbis')
    # for a soundbar that only takes Dolby/DTS. A copy whose audio is only in these formats loses to one
    # that isn't. Empty = none.
    [string[]]$AvoidAudioCodecs = @(),

    # ===============================================================================

    [switch]$NoProbe,
    [switch]$ExactMatch,
    [switch]$IgnoreEditions
)

# ============================================================================================
#  Settings and patterns
# ============================================================================================

$VideoExtensions = '.mkv', '.mp4', '.m4v', '.avi', '.mov', '.wmv', '.ts', '.m2ts', '.mts',
                   '.mpg', '.mpeg', '.webm', '.flv', '.vob', '.divx', '.ogm'
$videoExt = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($e in $VideoExtensions) { [void]$videoExt.Add($e) }

# Folders never scanned (NAS recycle bins, Synology thumbnails, Plex optimized versions).
$skipDirRx    = '(?i)[\\/](?:@eaDir|#recycle|#snapshot|\$RECYCLE\.BIN|System Volume Information|Plex Versions|\.Trash[^\\/]*|\.grab)(?:[\\/]|$)'
# Plex "local extras" folders and file suffixes - these are not duplicates of the main video.
$extrasDirRx  = '(?i)[\\/](?:extras?|featurettes?|behind the scenes|deleted scenes|interviews|scenes|shorts|trailers?|other|samples?)(?:[\\/]|$)'
$extrasFileRx = '(?i)(?:-(?:trailer|featurette|behindthescenes|deleted|interview|scene|short|other)|[-._ ]sample)$'

$tvSxERx       = '(?i)(?<![a-z0-9])s(?<s>\d{1,3})[ ._-]*e(?<e>\d{1,4})(?:[ ._-]*e(?<e2>\d{1,4})|-(?<e2>\d{1,4})(?![0-9p]))?'
$tvNxNRx       = '(?i)(?<![a-z0-9])(?<s>\d{1,2})x(?<e>\d{2,3})(?![0-9])'
$tvDateRx      = '(?<![0-9])(?<y>(?:19|20)\d{2})[ ._-](?<m>0[1-9]|1[0-2])[ ._-](?<d>0[1-9]|[12]\d|3[01])(?![0-9])'
$seasonDirRx   = '(?i)^(?:(?:season|series|staffel|saison|temporada|stagione)[ ._-]*\d{1,4}|specials?|s\d{1,3})$'
$seasonTokenRx = '(?i)(?<![a-z0-9])s\d{1,3}(?:[ ._-]*e\d{1,4})?(?![0-9])'
# Greedy title so the LAST year-like number wins ("Blade Runner 2049 (2017)" -> 2017).
$yearRx        = '^(?<t>.+)[ ._\-\(\[]+(?<y>(?:19|20)\d{2})(?=[ ._\-\)\]]|$)'
$partRx        = '(?i)(?<![a-z0-9])(?:cd|dis[ck]|part|pt)[ ._-]*(?<n>\d{1,2})(?![0-9])'
$editionTagRx  = '(?i)\{edition-(?<ed>[^}]+)\}'
$editionWordRx = '(?i)(?<![a-z0-9])(?<ed>extended(?:[ ._-]?(?:cut|edition))?|director''?s[ ._-]?cut|dc|unrated|uncut|ultimate[ ._-]?(?:cut|edition)|final[ ._-]?cut|special[ ._-]?edition|theatrical(?:[ ._-]?cut)?|imax|3d|h-?sbs|half[ ._-]?sbs|h-?ou|half[ ._-]?ou|sbs)(?![a-z0-9])'
$idTagRx       = '(?i)[\[\{](?:tvdb|tmdb|imdb|tvdbid|tmdbid|imdbid|tvmaze)[-=][^\]\}]*[\]\}]'

$maxYear = (Get-Date).Year + 1

# ============================================================================================
#  Helpers
# ============================================================================================

function Remove-Tags([string]$s) {
    # Strip {imdb-tt123} / [tmdbid-456] / {edition-...} so they don't end up in titles.
    $s = $s -replace $idTagRx, ' '
    $s = $s -replace $editionTagRx, ' '
    return $s
}

function Format-Spaces([string]$s) {
    $s = $s -replace '[._]', ' '
    $s = $s -replace '\s+', ' '
    return $s.Trim().Trim('-', '(', '[').Trim()
}

function ConvertTo-Key([string]$s) {
    # Lower-case, accents removed, punctuation removed, leading article removed.
    if ([string]::IsNullOrWhiteSpace($s)) { return '' }
    $d  = $s.Normalize([Text.NormalizationForm]::FormD)
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $d.ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [Globalization.UnicodeCategory]::NonSpacingMark) {
            [void]$sb.Append($ch)
        }
    }
    $t = $sb.ToString().ToLowerInvariant()
    $t = $t -replace '&', ' and '
    $t = $t -replace '[''`\u2019]', ''
    $t = ($t -replace '[^\p{L}\p{N}]+', ' ').Trim()
    $t = $t -replace '^(?:the|a|an) ', ''
    return ($t -replace ' ', '')
}

function Get-EditionKey([string]$e) {
    $k = ConvertTo-Key $e
    if (-not $k)                               { return '' }
    if ($k -match '^theatrical')               { return '' }
    if ($k -match '3d|sbs|^h?ou$|halfou')      { return '3d' }
    if ($k -match '^dc$|directorscut')         { return 'directorscut' }
    if ($k -match '^extended')                 { return 'extended' }
    if ($k -match '^ultimate')                 { return 'ultimate' }
    return $k
}

function Normalize-PathKey([string]$p) {
    if (-not $p) { return '' }
    return ($p -replace '/', '\').TrimEnd('\').ToLowerInvariant()
}

function Test-UnderRoot([string]$dir, [string]$root) {
    $d = $dir.TrimEnd('\', '/')
    return ($d.Length -gt $root.Length -and $d.StartsWith($root, [StringComparison]::OrdinalIgnoreCase))
}

function ConvertTo-Number($v) {
    $r = 0.0
    if ($null -ne $v -and [double]::TryParse([string]$v, [Globalization.NumberStyles]::Float,
            [Globalization.CultureInfo]::InvariantCulture, [ref]$r)) {
        return $r
    }
    return 0.0
}

function Get-ResolutionTier([int]$w, [int]$h) {
    # Width matters too: a 1920x800 scope movie is still "1080p".
    if ($w -ge 3200 -or $h -ge 1600) { return 2160 }
    if ($w -ge 1800 -or $h -ge 900)  { return 1080 }
    if ($w -ge 1200 -or $h -ge 650)  { return 720 }
    if ($w -gt 0 -or $h -gt 0)       { return 480 }
    return 0
}

function Get-NameQuality([string]$text) {
    # Uses the LAST matching token of each kind, because quality tags come after the title
    # ("S01E03 - The Web HDTV-720p" is HDTV, not WEB).
    $t = ' ' + ([string]$text).ToLowerInvariant() + ' '
    $b = '(?<![a-z0-9])'
    $a = '(?![a-z0-9])'
    $q = [pscustomobject]@{ Resolution = 0; Source = ''; SourceRank = 0; Codec = ''; HDR = $false; Proper = $false }

    $resolutions = @(
        @{ Rx = "${b}(?:2160p|4k|uhd)${a}";             Value = 2160 }
        @{ Rx = "${b}1080[pi]${a}";                      Value = 1080 }
        @{ Rx = "${b}720p${a}";                          Value = 720 }
        @{ Rx = "${b}(?:576[pi]|480[pi]|sdtv|sd)${a}";   Value = 480 }
    )
    $sources = @(
        @{ Rx = "${b}(?:cam|camrip|hdcam|ts|hdts|telesync|tc|hdtc|telecine|dvdscr|scr|screener|r5)${a}"; Name = 'CAM/TS'; Rank = -5 }
        @{ Rx = "${b}(?:remux|bdremux)${a}";                         Name = 'Remux';  Rank = 7 }
        @{ Rx = "${b}(?:blu-?ray|bdrip|brrip|bd25|bd50|bd)${a}";     Name = 'BluRay'; Rank = 6 }
        @{ Rx = "${b}(?:web-?dl|web)${a}";                           Name = 'WEB-DL'; Rank = 5 }
        @{ Rx = "${b}web-?rip${a}";                                  Name = 'WEBRip'; Rank = 4.5 }
        @{ Rx = "${b}(?:hdtv|ahdtv|pdtv|dsr|dsrip|tvrip)${a}";       Name = 'HDTV';   Rank = 3 }
        @{ Rx = "${b}(?:dvd|dvdrip|dvd-?r|dvd5|dvd9)${a}";           Name = 'DVD';    Rank = 2 }
        @{ Rx = "${b}vhs(?:rip)?${a}";                               Name = 'VHS';    Rank = 1 }
    )
    $codecs = @(
        @{ Rx = "${b}(?:x265|h\.?265|hevc)${a}"; Name = 'HEVC' }
        @{ Rx = "${b}av1${a}";                   Name = 'AV1' }
        @{ Rx = "${b}(?:x264|h\.?264|avc)${a}";  Name = 'AVC' }
        @{ Rx = "${b}(?:xvid|divx)${a}";         Name = 'XviD' }
        @{ Rx = "${b}mpeg-?2${a}";               Name = 'MPEG2' }
        @{ Rx = "${b}vc-?1${a}";                 Name = 'VC-1' }
    )

    $last = -1
    foreach ($r in $resolutions) {
        $ms = [regex]::Matches($t, $r.Rx)
        if ($ms.Count -gt 0 -and $ms[$ms.Count - 1].Index -gt $last) { $last = $ms[$ms.Count - 1].Index; $q.Resolution = $r.Value }
    }
    $last = -1
    foreach ($r in $sources) {
        $ms = [regex]::Matches($t, $r.Rx)
        if ($ms.Count -gt 0 -and $ms[$ms.Count - 1].Index -gt $last) { $last = $ms[$ms.Count - 1].Index; $q.Source = $r.Name; $q.SourceRank = $r.Rank }
    }
    $last = -1
    foreach ($r in $codecs) {
        $ms = [regex]::Matches($t, $r.Rx)
        if ($ms.Count -gt 0 -and $ms[$ms.Count - 1].Index -gt $last) { $last = $ms[$ms.Count - 1].Index; $q.Codec = $r.Name }
    }

    if ($t -match "${b}(?:hdr|hdr10|hdr10\+|hdr10plus|dv|dovi|dolby[ ._-]?vision|hlg)(?![a-z0-9])") { $q.HDR = $true }
    if ($t -match "${b}(?:proper|repack|rerip)${a}") { $q.Proper = $true }
    return $q
}

function Get-MediaIdentity([System.IO.FileInfo]$File, [string]$Root) {
    $rawBase   = [IO.Path]::GetFileNameWithoutExtension($File.Name)
    $rawDir    = $File.Directory.Name
    $base      = Remove-Tags $rawBase
    $dirName   = Remove-Tags $rawDir
    $dirIsRoot = -not (Test-UnderRoot $File.DirectoryName $Root)

    # ---------------- TV episode ----------------
    $m = [regex]::Match($base, $tvSxERx)
    if (-not $m.Success) { $m = [regex]::Match($base, $tvNxNRx) }
    $epKey = $null
    if ($m.Success) {
        $s = [int]$m.Groups['s'].Value
        $e = [int]$m.Groups['e'].Value
        $epKey = 'S{0:D2}E{1:D2}' -f $s, $e
        if ($m.Groups['e2'].Success) {
            $e2 = [int]$m.Groups['e2'].Value
            if ($e2 -gt $e) { $epKey += ('-E{0:D2}' -f $e2) }
        }
    }
    else {
        $m = [regex]::Match($base, $tvDateRx)
        if ($m.Success) { $epKey = '{0}-{1}-{2}' -f $m.Groups['y'].Value, $m.Groups['m'].Value, $m.Groups['d'].Value }
    }

    if ($epKey) {
        # Series name: the series folder (skipping a "Season 01" folder), else the file name prefix.
        $series = ''
        $d = $File.Directory
        if ($d -and $d.Name -match $seasonDirRx -and (Test-UnderRoot $d.FullName $Root)) { $d = $d.Parent }
        if ($d -and (Test-UnderRoot $d.FullName $Root)) {
            $dn = Remove-Tags $d.Name
            $sm = [regex]::Match($dn, $seasonTokenRx)       # release folder like Show.S01.1080p
            if ($sm.Success) { $dn = $dn.Substring(0, $sm.Index) }
            $series = Format-Spaces $dn
        }
        if (-not $series) { $series = Format-Spaces $base.Substring(0, $m.Index) }
        if (-not $series) { return $null }

        $dirTail = ''
        $dm = [regex]::Match($dirName, $seasonTokenRx)
        if ($dm.Success) { $dirTail = $dirName.Substring($dm.Index + $dm.Length) }

        return [pscustomobject]@{
            MediaType    = 'Episode'
            Key          = 'tv|' + (ConvertTo-Key $series) + '|' + $epKey
            Title        = "$series $epKey"
            Confidence   = 'High'
            QualityText  = $base.Substring($m.Index + $m.Length)
            FallbackText = $dirTail
        }
    }

    # ---------------- Movie ----------------
    $title = $null; $year = $null; $tail = ''; $dirTail = ''; $confidence = 'High'
    $fm = [regex]::Match($base, $yearRx)
    if ($fm.Success -and [int]$fm.Groups['y'].Value -gt $maxYear) { $fm = [regex]::Match('', 'x') }
    $dm = [regex]::Match('', 'x')
    if (-not $dirIsRoot) {
        $dm = [regex]::Match($dirName, $yearRx)
        if ($dm.Success -and [int]$dm.Groups['y'].Value -gt $maxYear) { $dm = [regex]::Match('', 'x') }
    }

    if ($fm.Success) {
        $title = $fm.Groups['t'].Value
        $year  = $fm.Groups['y'].Value
        $tail  = $base.Substring($fm.Groups['y'].Index + 4)
    }
    elseif ($dm.Success) {
        # File has no year (e.g. "movie-720p.mkv"); trust the folder, but only with a runtime check.
        $title = $dm.Groups['t'].Value
        $year  = $dm.Groups['y'].Value
        $tail  = $base
        $confidence = 'Medium'
    }
    else {
        return $null
    }
    if ($dm.Success) { $dirTail = $dirName.Substring($dm.Groups['y'].Index + 4) }

    $title = Format-Spaces $title
    if (-not (ConvertTo-Key $title)) { return $null }

    $edition = ''
    if (-not $IgnoreEditions) {
        $em = [regex]::Match($rawBase + ' ' + $rawDir, $editionTagRx)
        if ($em.Success) { $edition = $em.Groups['ed'].Value }
        else {
            $em = [regex]::Match($tail + ' ' + $dirTail, $editionWordRx)
            if ($em.Success) { $edition = $em.Groups['ed'].Value }
        }
        $edition = Get-EditionKey $edition
    }

    $part = ''
    $pm = [regex]::Match($tail, $partRx)
    if ($pm.Success) { $part = 'part' + [int]$pm.Groups['n'].Value }

    $display = "$title ($year)"
    if ($edition) { $display += " [$edition]" }
    if ($part)    { $display += " [$part]" }

    return [pscustomobject]@{
        MediaType    = 'Movie'
        Key          = 'movie|' + (ConvertTo-Key $title) + '|' + $year + '|' + $edition + '|' + $part
        Title        = $display
        Confidence   = $confidence
        QualityText  = $tail
        FallbackText = $dirTail
    }
}

function Get-ProbeInfo([string]$file) {
    if (-not $script:ffprobe) { return $null }
    try {
        # V:0 = first real video stream (skips embedded cover art)
        $out = & $script:ffprobe -v error -select_streams V:0 `
                 -show_entries 'stream=codec_name,width,height,color_transfer:format=duration' `
                 -of json $file 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $out) { return $null }
        $o = ($out -join "`n") | ConvertFrom-Json
        $st = $null
        if ($o.streams) { $st = @($o.streams)[0] }
        if (-not $st) { return $null }
        $codec = switch ([string]$st.codec_name) {
            'hevc'       { 'HEVC' }
            'h264'       { 'AVC' }
            'av1'        { 'AV1' }
            'mpeg4'      { 'XviD' }
            'mpeg2video' { 'MPEG2' }
            'vc1'        { 'VC-1' }
            default      { [string]$st.codec_name }
        }
        $dur = 0.0
        if ($o.format) { $dur = ConvertTo-Number $o.format.duration }
        return [pscustomobject]@{
            Width       = [int](ConvertTo-Number $st.width)
            Height      = [int](ConvertTo-Number $st.height)
            Codec       = $codec
            HDR         = (@('smpte2084', 'arib-std-b67') -contains [string]$st.color_transfer)
            DurationSec = $dur
        }
    }
    catch { return $null }
}

function Get-AudioInfo([string]$file) {
    # Best audio track of a file as a score (higher = better) plus a short label such as "TrueHD 7.1".
    if (-not $script:ffprobe) { return $null }
    try {
        $out = & $script:ffprobe -v error -select_streams a -show_entries 'stream=codec_name,profile,channels' -of json $file 2>$null
        if ($LASTEXITCODE -ne 0 -or -not $out) { return $null }
        $o = ($out -join "`n") | ConvertFrom-Json
        $best = [pscustomobject]@{ Score = -1000; Label = 'no audio' }
        foreach ($st in @($o.streams)) {
            if (-not $st) { continue }
            $c = ([string]$st.codec_name).ToLower(); $prof = [string]$st.profile
            $ch = [int](ConvertTo-Number $st.channels)
            $rank = 1; $name = $c.ToUpper()
            switch -Regex ($c) {
                '^truehd$|^mlp$'     { $rank = 4; $name = 'TrueHD' }
                '^flac$'             { $rank = 4; $name = 'FLAC' }
                '^alac$'             { $rank = 4; $name = 'ALAC' }
                '^pcm'               { $rank = 4; $name = 'PCM' }
                '^dts$|^dca$'        { if ($prof -match 'MA|HD') { $rank = 4; $name = 'DTS-HD MA' } else { $rank = 3; $name = 'DTS' } }
                '^eac3$'             { $rank = 3; $name = 'DD+' }
                '^ac3$'              { $rank = 2; $name = 'DD' }
                '^aac$'              { $name = 'AAC' }
                '^opus$'             { $name = 'Opus' }
                '^vorbis$'           { $name = 'Vorbis' }
            }
            $bucket = 0; if ($ch -ge 6) { $bucket = 2 } elseif ($ch -ge 2) { $bucket = 1 }
            $score = $bucket * 10 + $rank
            if ($AvoidAudioCodecs -contains $c -or ($c -eq 'dca' -and $AvoidAudioCodecs -contains 'dts')) { $score -= 100 }
            $chLabel = switch ($ch) { 1 { '1.0' } 2 { '2.0' } 6 { '5.1' } 7 { '6.1' } 8 { '7.1' } default { "${ch}ch" } }
            if ($score -gt $best.Score) { $best = [pscustomobject]@{ Score = $score; Label = "$name $chLabel" } }
        }
        return $best
    }
    catch { return $null }
}

function Compare-Audio($a, $b, [switch]$Coarse) {
    # Only when both copies' audio is known. -Coarse compares only the big differences: a format your sound
    # system can't play ($AvoidAudioCodecs), and surround vs stereo vs mono - not DD vs DD+ or DTS vs TrueHD.
    if ($CompareAudio -eq 'Off' -or $null -eq $a.AudioScore -or $null -eq $b.AudioScore) { return 0 }
    if ($Coarse) { return [Math]::Sign([Math]::Floor($a.AudioScore / 10) - [Math]::Floor($b.AudioScore / 10)) }
    return [Math]::Sign($a.AudioScore - $b.AudioScore)
}

function Get-SampledHash([string]$file, [long]$length) {
    # SHA-256 of 3 x 1 MB (start, middle, end) + file size. Fast on huge files and network shares.
    $chunk = 1MB
    $fs = $null
    try {
        $fs  = [IO.File]::Open($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        $sha = [Security.Cryptography.SHA256]::Create()
        $buf = New-Object byte[] $chunk
        $offsets = @([long]0, [long][Math]::Max(0, [Math]::Floor($length / 2) - $chunk / 2), [long][Math]::Max(0, $length - $chunk))
        foreach ($off in $offsets) {
            $fs.Position = $off
            $read = $fs.Read($buf, 0, $chunk)
            [void]$sha.TransformBlock($buf, 0, $read, $null, 0)
        }
        $lenBytes = [BitConverter]::GetBytes($length)
        [void]$sha.TransformFinalBlock($lenBytes, 0, $lenBytes.Length)
        return ([BitConverter]::ToString($sha.Hash) -replace '-', '')
    }
    catch { return $null }
    finally { if ($fs) { $fs.Dispose() } }
}

function Compare-Quality($a, $b) {
    # > 0 : $a is better, < 0 : $b is better, 0 : equal
    if ($a.Resolution -ne $b.Resolution) { return [Math]::Sign($a.Resolution - $b.Resolution) }
    if ($CompareAudio -eq 'BeforeSource') { $au = Compare-Audio $a $b -Coarse; if ($au -ne 0) { return $au } }
    # Only compare source when both are known (a renamed remux may have no source in its name),
    # except that a CAM/TS copy always loses.
    $useSource = ($a.SourceRank -ne 0 -and $b.SourceRank -ne 0) -or $a.SourceRank -lt 0 -or $b.SourceRank -lt 0
    if ($useSource -and $a.SourceRank -ne $b.SourceRank) { return [Math]::Sign($a.SourceRank - $b.SourceRank) }
    if ($a.HDR -ne $b.HDR) { if ($a.HDR) { return 1 } else { return -1 } }
    if ($a.Proper -ne $b.Proper) { if ($a.Proper) { return 1 } else { return -1 } }
    if ($CompareAudio -ne 'Off') { return (Compare-Audio $a $b) }
    return 0
}

function Compare-Candidate($a, $b) {
    $q = Compare-Quality $a $b
    if ($q -ne 0) { return $q }
    # The copy Radarr/Sonarr tracks wins only when the copies are in different folders (deleting it would look
    # like a missing file). In the same folder, the rescan after removing picks up the kept copy, so the
    # tiebreaker (e.g. the larger file) decides.
    if ($a.ArrTracked -ne $b.ArrTracked -and $a.Directory -ne $b.Directory) { if ($a.ArrTracked) { return 1 } else { return -1 } }
    switch ($TieBreaker) {
        'Larger'  { if ($a.SizeBytes -ne $b.SizeBytes) { return [Math]::Sign($a.SizeBytes - $b.SizeBytes) } }
        'Smaller' { if ($a.SizeBytes -ne $b.SizeBytes) { return [Math]::Sign($b.SizeBytes - $a.SizeBytes) } }
        'Newer'   { if ($a.Modified -ne $b.Modified)   { return [Math]::Sign(($a.Modified - $b.Modified).Ticks) } }
    }
    return [Math]::Sign($b.Path.Length - $a.Path.Length)   # shorter (tidier) path wins
}

function Get-QualityLabel($i) {
    $parts = @()
    if ($i.Resolution -gt 0) { $parts += "$($i.Resolution)p" } else { $parts += '?p' }
    if ($i.Source) { $parts += $i.Source }
    if ($i.Codec)  { $parts += $i.Codec }
    if ($i.HDR)    { $parts += 'HDR' }
    if ($i.Proper) { $parts += 'PROPER' }
    if ($i.AudioLabel) { $parts += $i.AudioLabel }
    return ($parts -join ' ')
}

function New-ReportRow($Item, [int]$GroupId, [string]$GroupType, [string]$Action, [string]$Reason, [string]$Notes) {
    $dur = ''
    if ($Item.DurationSec -gt 0) { $dur = [Math]::Round($Item.DurationSec / 60, 1) }
    return [pscustomobject]@{
        GroupId     = $GroupId
        GroupType   = $GroupType
        Action      = $Action
        Reason      = $Reason
        Notes       = $Notes
        MediaType   = $Item.MediaType
        Title       = $Item.Title
        Quality     = (Get-QualityLabel $Item)
        SizeGB      = [Math]::Round($Item.SizeBytes / 1GB, 2)
        DurationMin = $dur
        ArrTracked  = $Item.ArrTracked
        Hardlinked  = $Item.Hardlinked
        Path        = $Item.Path
        SizeBytes   = $Item.SizeBytes
        Modified    = $Item.Modified.ToString('yyyy-MM-dd HH:mm')
        Key         = $Item.Key
    }
}

function Invoke-ArrApi([string]$baseUrl, [string]$apiKey, [string]$endpoint) {
    $uri = $baseUrl.TrimEnd('/') + '/api/v3/' + $endpoint
    # Windows PowerShell 5.1 returns a JSON array as ONE object; writing the items out one by one unrolls it.
    $r = Invoke-RestMethod -Uri $uri -Headers @{ 'X-Api-Key' = $apiKey } -Method Get -TimeoutSec 300
    foreach ($x in @($r)) { $x }
}

function Convert-ArrPath([string]$p) {
    foreach ($k in ($PathMap.Keys | Sort-Object { $_.Length } -Descending)) {
        $kk = ([string]$k).TrimEnd('/', '\')
        if ($p.StartsWith($kk, [StringComparison]::OrdinalIgnoreCase) -and
            ($p.Length -eq $kk.Length -or '/\'.Contains($p[$kk.Length]))) {
            $p = ([string]$PathMap[$k]).TrimEnd('/', '\') + $p.Substring($kk.Length)
            break
        }
    }
    return (Normalize-PathKey $p)
}

function ConvertTo-Html-Encoded([string]$s) { return [System.Net.WebUtility]::HtmlEncode($s) }

# ============================================================================================
#  Main
# ============================================================================================

# ---------------- Fill in settings left empty above ----------------
if (-not $PlexToken) {
    # Plex on Windows keeps the server's token in the registry of the user that runs it.
    $plexReg = Get-ItemProperty 'HKCU:\Software\Plex, Inc.\Plex Media Server' -ErrorAction SilentlyContinue
    if ($plexReg) { $PlexToken = [string]$plexReg.PlexOnlineToken }
}
function Get-ArrApiKey([string]$App, [string]$DataDir) {
    # Radarr/Sonarr keep their API key in config.xml in their data folder.
    $dirs = @($DataDir)
    if ($env:LOCALAPPDATA) { $dirs += (Join-Path $env:LOCALAPPDATA $App) }
    foreach ($dir in $dirs) {
        if (-not $dir) { continue }
        $file = Join-Path $dir 'config.xml'
        if (Test-Path -LiteralPath $file) {
            try { return [string]([xml](Get-Content -LiteralPath $file -Raw)).Config.ApiKey } catch { }
        }
    }
    return ''
}
if (-not $RadarrApiKey) { $RadarrApiKey = Get-ArrApiKey 'Radarr' $RadarrDataDir }
if (-not $SonarrApiKey) { $SonarrApiKey = Get-ArrApiKey 'Sonarr' $SonarrDataDir }
if ($RadarrUrl -and -not $RadarrApiKey) { Write-Warning "No Radarr API key found, so Radarr is skipped. Set `$RadarrApiKey at the top of $PSCommandPath if you use it." }
if ($SonarrUrl -and -not $SonarrApiKey) { Write-Warning "No Sonarr API key found, so Sonarr is skipped. Set `$SonarrApiKey at the top of $PSCommandPath if you use it." }
function Get-PlexLibraryFolders([string[]]$Types) {
    # The folders of your Plex libraries of the given types (movie, show).
    if (-not $PlexToken) {
        throw "No library folders set and no Plex token found. Set `$Path (or `$PlexToken) at the top of $PSCommandPath."
    }
    try {
        # XML, not JSON: Plex JSON can hold both "guid" and "Guid", which Windows PowerShell can't parse.
        $sections = Invoke-RestMethod -UseBasicParsing `
            -Uri ($PlexUrl.TrimEnd('/') + '/library/sections?X-Plex-Token=' + [uri]::EscapeDataString($PlexToken))
        if ($sections -is [string]) { $sections = [xml]$sections }
    }
    catch {
        throw "No library folders set, and Plex at $PlexUrl couldn't be reached to look them up ($($_.Exception.Message)). Set `$Path at the top of $PSCommandPath."
    }
    $folders = @($sections.SelectNodes('/MediaContainer/Directory') | Where-Object { $Types -contains $_.GetAttribute('type') } |
        ForEach-Object { $_.SelectNodes('Location') } | ForEach-Object { $_.GetAttribute('path') } | Where-Object { $_ } | Sort-Object -Unique)
    if ($folders.Count -eq 0) { throw "Plex has no libraries of type $($Types -join '/'). Set `$Path at the top of $PSCommandPath." }
    Write-Host ("Library folders from Plex: {0}" -f ($folders -join ', '))
    return $folders
}
if (-not $Path -or $Path.Count -eq 0) { $Path = Get-PlexLibraryFolders @('movie', 'show') }

$started = Get-Date
$stamp   = $started.ToString('yyyyMMdd_HHmmss')

# Resolve roots
$roots = @()
foreach ($p in $Path) {
    if (-not (Test-Path -LiteralPath $p -PathType Container)) { throw "Folder not found: $p" }
    $roots += (Resolve-Path -LiteralPath $p).ProviderPath.TrimEnd('\', '/')
}

# ffprobe
$script:ffprobe = $null
if (-not $NoProbe) {
    if ($FFprobePath) {
        if (Test-Path -LiteralPath $FFprobePath) { $script:ffprobe = $FFprobePath }
        else { Write-Warning "ffprobe not found at '$FFprobePath'." }
    }
    else {
        $cmd = Get-Command ffprobe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { $script:ffprobe = $cmd.Source }
    }
    if (-not $script:ffprobe) {
        Write-Warning 'ffprobe not found - quality comes from file names only and runtimes are not checked. Install FFmpeg (winget install Gyan.FFmpeg) for better results.'
    }
}

# Radarr / Sonarr tracked files
$tracked = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$arrUsed = $false
if ($RadarrUrl -or $SonarrUrl) {
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
}
if ($RadarrUrl -and $RadarrApiKey) {
    try {
        Write-Host 'Reading Radarr library...'
        foreach ($mv in @(Invoke-ArrApi $RadarrUrl $RadarrApiKey 'movie')) {
            if ($mv.hasFile -and $mv.movieFile -and $mv.movieFile.path) { [void]$tracked.Add((Convert-ArrPath $mv.movieFile.path)) }
        }
        $arrUsed = $true
    }
    catch { Write-Warning "Could not read Radarr: $($_.Exception.Message)" }
}
if ($SonarrUrl -and $SonarrApiKey) {
    try {
        Write-Host 'Reading Sonarr library...'
        $seriesList = @(Invoke-ArrApi $SonarrUrl $SonarrApiKey 'series')
        $n = 0
        foreach ($sr in $seriesList) {
            $n++
            Write-Progress -Activity 'Reading Sonarr' -Status $sr.title -PercentComplete (100 * $n / [Math]::Max(1, $seriesList.Count))
            foreach ($ef in @(Invoke-ArrApi $SonarrUrl $SonarrApiKey "episodefile?seriesId=$($sr.id)")) {
                if ($ef.path) { [void]$tracked.Add((Convert-ArrPath $ef.path)) }
            }
        }
        Write-Progress -Activity 'Reading Sonarr' -Completed
        $arrUsed = $true
    }
    catch { Write-Warning "Could not read Sonarr: $($_.Exception.Message)" }
}

# ---------------- Scan ----------------
$items    = New-Object System.Collections.Generic.List[object]
$unparsed = New-Object System.Collections.Generic.List[object]
$seen     = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$minBytes = [long]$MinSizeMB * 1MB
$scanErrors = @()

foreach ($root in $roots) {
    Write-Host "Scanning $root ..."
    $count = 0
    $errs = $null
    Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue -ErrorVariable errs | ForEach-Object {
        $f = $_
        $count++
        if ($count % 500 -eq 0) { Write-Progress -Activity "Scanning $root" -Status "$count files" }

        if (-not $videoExt.Contains($f.Extension)) { return }
        if ($f.Length -lt $minBytes) { return }
        if (-not $seen.Add($f.FullName)) { return }

        $relDir = ''
        if ($f.DirectoryName.Length -gt $root.Length) { $relDir = $f.DirectoryName.Substring($root.Length) }
        if ($relDir -match $skipDirRx -or $relDir -match $extrasDirRx) { return }
        if ([IO.Path]::GetFileNameWithoutExtension($f.Name) -match $extrasFileRx) { return }
        $linkType = [string]$f.LinkType
        if ($linkType -eq 'SymbolicLink') { return }

        $id = Get-MediaIdentity -File $f -Root $root
        $item = [pscustomobject]@{
            Path        = $f.FullName
            Directory   = $f.DirectoryName
            SizeBytes   = $f.Length
            Modified    = $f.LastWriteTime
            Hardlinked  = ($linkType -eq 'HardLink')
            ArrTracked  = $tracked.Contains((Normalize-PathKey $f.FullName))
            MediaType   = 'Unknown'
            Key         = $null
            Title       = $f.Name
            Confidence  = ''
            Resolution  = 0
            Source      = ''
            SourceRank  = 0
            Codec       = ''
            HDR         = $false
            Proper      = $false
            DurationSec = 0.0
            AudioScore  = $null
            AudioLabel  = ''
            ProbeOk     = $false
            Hash        = $null
            InIdenticalGroupAsCopy = $false
        }
        if ($id) {
            $item.MediaType  = $id.MediaType
            $item.Key        = $id.Key
            # Files under one of $SeparateFolders only match files under that same folder.
            foreach ($sep in $SeparateFolders) {
                $sepRoot = $sep.TrimEnd('\', '/') + '\'
                if ($item.Key -and $item.Path.StartsWith($sepRoot, [StringComparison]::OrdinalIgnoreCase)) { $item.Key = "$($item.Key)|$sepRoot"; break }
            }
            $item.Title      = $id.Title
            $item.Confidence = $id.Confidence
            $q  = Get-NameQuality $id.QualityText
            $fq = Get-NameQuality $id.FallbackText
            foreach ($prop in 'Resolution', 'SourceRank', 'Codec') {
                if (-not $q.$prop) { $q.$prop = $fq.$prop }
            }
            if (-not $q.Source) { $q.Source = $fq.Source }
            $item.Resolution = $q.Resolution
            $item.Source     = $q.Source
            $item.SourceRank = $q.SourceRank
            $item.Codec      = $q.Codec
            $item.HDR        = ($q.HDR -or $fq.HDR)
            $item.Proper     = ($q.Proper -or $fq.Proper)
        }
        else {
            $unparsed.Add([pscustomobject]@{ Path = $f.FullName; SizeGB = [Math]::Round($f.Length / 1GB, 2) })
        }
        $items.Add($item)
    }
    Write-Progress -Activity "Scanning $root" -Completed
    if ($errs) { $scanErrors += $errs }
}

if ($scanErrors.Count -gt 0) {
    Write-Warning "$($scanErrors.Count) folder(s)/file(s) could not be read (access denied or path too long). First: $($scanErrors[0].TargetObject)"
}
if ($arrUsed) {
    $matched = @($items | Where-Object { $_.ArrTracked }).Count
    if ($matched -eq 0) { Write-Warning 'None of the Radarr/Sonarr file paths matched the scanned files. If they run in Docker, add -PathMap @{ ''/movies'' = ''D:\Media\Movies'' }.' }
    else { Write-Host "$matched scanned file(s) are tracked by Radarr/Sonarr." }
}
Write-Host ("Found {0} video files ({1} could not be identified by name)." -f $items.Count, $unparsed.Count)

$rows    = New-Object System.Collections.Generic.List[object]
$groupId = 0

# ---------------- Byte-identical copies ----------------
if ($ExactMatch) {
    $sizeGroups = @($items | Group-Object SizeBytes | Where-Object { $_.Count -gt 1 })
    $n = 0
    foreach ($sg in $sizeGroups) {
        $n++
        Write-Progress -Activity 'Checking for identical files' -Status "$n of $($sizeGroups.Count)" -PercentComplete (100 * $n / $sizeGroups.Count)
        foreach ($it in $sg.Group) { $it.Hash = Get-SampledHash $it.Path $it.SizeBytes }
        foreach ($hg in @($sg.Group | Where-Object { $_.Hash } | Group-Object Hash | Where-Object { $_.Count -gt 1 })) {
            $sorted = @($hg.Group | Sort-Object @{ Expression = { $_.ArrTracked }; Descending = $true },
                                               @{ Expression = { [bool]$_.Key }; Descending = $true },
                                               @{ Expression = { $_.Modified }; Descending = $false })
            $keep = $sorted[0]
            $groupId++
            $rows.Add((New-ReportRow $keep $groupId 'Identical' 'Keep' 'Kept copy of identical files' ''))
            foreach ($c in ($sorted | Select-Object -Skip 1)) {
                $c.InIdenticalGroupAsCopy = $true
                $action = 'Delete'
                $reason = 'Byte-identical copy of the kept file'
                $notes  = ''
                if ($c.Hardlinked -and $keep.Hardlinked) {
                    $action = 'Review'
                    $reason = 'Both are hardlinks - probably the same file on disk, deleting one frees no space'
                }
                elseif ($c.ArrTracked) {
                    $notes = 'Radarr/Sonarr tracks this path: rescan after deleting'
                }
                $rows.Add((New-ReportRow $c $groupId 'Identical' $action $reason $notes))
            }
        }
    }
    Write-Progress -Activity 'Checking for identical files' -Completed
}

# ---------------- Same title, different quality ----------------
$qualityGroups = @($items | Where-Object { $_.Key -and -not $_.InIdenticalGroupAsCopy } |
                   Group-Object Key | Where-Object { $_.Count -gt 1 })

if ($script:ffprobe -and $qualityGroups.Count -gt 0) {
    $toProbe = @($qualityGroups | ForEach-Object { $_.Group })
    $n = 0
    foreach ($it in $toProbe) {
        $n++
        Write-Progress -Activity 'Reading video details with ffprobe' -Status "$n of $($toProbe.Count): $($it.Title)" -PercentComplete (100 * $n / $toProbe.Count)
        $pi = Get-ProbeInfo $it.Path
        if ($pi) {
            $it.ProbeOk = $true
            $tier = Get-ResolutionTier $pi.Width $pi.Height
            if ($tier -gt 0) { $it.Resolution = $tier }
            if ($pi.Codec)   { $it.Codec = $pi.Codec }
            if ($pi.HDR)     { $it.HDR = $true }
            $it.DurationSec = $pi.DurationSec
        }
        if ($CompareAudio -ne 'Off') {
            $ai = Get-AudioInfo $it.Path
            if ($ai) { $it.AudioScore = $ai.Score; $it.AudioLabel = $ai.Label }
        }
    }
    Write-Progress -Activity 'Reading video details with ffprobe' -Completed
}

foreach ($g in $qualityGroups) {
    $members = @($g.Group)
    $best = $members[0]
    for ($i = 1; $i -lt $members.Count; $i++) {
        if ((Compare-Candidate $members[$i] $best) -gt 0) { $best = $members[$i] }
    }

    $groupId++
    $keepNotes = ''
    if ($script:ffprobe -and -not $best.ProbeOk) { $keepNotes = 'ffprobe could not read this file' }
    $rows.Add((New-ReportRow $best $groupId 'Quality' 'Keep' 'Best copy in group' $keepNotes))

    foreach ($c in $members) {
        if ([object]::ReferenceEquals($c, $best)) { continue }
        $review = New-Object System.Collections.Generic.List[string]
        $notes  = New-Object System.Collections.Generic.List[string]

        if ((Compare-Quality $best $c) -gt 0) { $reason = "Lower quality than kept copy ($(Get-QualityLabel $best))" }
        elseif ($best.ArrTracked -and -not $c.ArrTracked -and $best.Directory -ne $c.Directory) { $reason = 'Same quality as kept copy - kept the copy Radarr/Sonarr tracks (checked before the tiebreaker)' }
        else { $reason = "Same quality as kept copy - kept by tiebreaker ($TieBreaker)" }

        if ($best.Resolution -eq 0 -or $c.Resolution -eq 0) {
            if ($script:ffprobe) { $review.Add('Resolution unknown for one copy: ffprobe could not read it, so it may be damaged (check it with Find-CorruptMedia.ps1)') }
            else { $review.Add('Resolution unknown for one copy (install ffprobe or check by hand)') }
        }
        if ($script:ffprobe -and -not $best.ProbeOk) {
            $review.Add('ffprobe could not read the kept copy - it may be damaged')
        }
        if ($best.DurationSec -gt 0 -and $c.DurationSec -gt 0) {
            $diff = [Math]::Abs($best.DurationSec - $c.DurationSec)
            if ($diff -gt 300 -and $diff -gt 0.10 * [Math]::Max($best.DurationSec, $c.DurationSec)) {
                $review.Add(("Runtimes differ by {0:N0} min - may be a different cut or a different title" -f ($diff / 60)))
            }
        }
        elseif ($best.Confidence -ne 'High' -or $c.Confidence -ne 'High') {
            $review.Add('Title taken from the folder name and runtime could not be checked')
        }
        if ($c.ArrTracked -and -not $best.ArrTracked) {
            if ($c.Directory -ne $best.Directory) {
                $review.Add('Radarr/Sonarr tracks this file and the kept copy is in another folder - it would show as missing and may re-download')
            }
            else {
                $notes.Add('Radarr/Sonarr tracks this file: rescan after deleting so it picks up the kept copy')
            }
        }
        if ($c.Hardlinked) { $notes.Add('Hardlinked - space is only freed once every link (e.g. in the torrent folder) is gone') }

        if ($review.Count -gt 0) { $rows.Add((New-ReportRow $c $groupId 'Quality' 'Review' ($review -join '; ') ((@($notes) + $reason) -join '; '))) }
        else                     { $rows.Add((New-ReportRow $c $groupId 'Quality' 'Delete' $reason ($notes -join '; '))) }
    }
}

# ---------------- Write reports ----------------
[void][IO.Directory]::CreateDirectory($OutputDir)
$csvPath      = Join-Path $OutputDir "MediaDuplicates_$stamp.csv"
$htmlPath     = Join-Path $OutputDir "MediaDuplicates_$stamp.html"
$unparsedPath = Join-Path $OutputDir "Unparsed_$stamp.csv"

$rows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8
if ($unparsed.Count -gt 0) { $unparsed | Export-Csv -LiteralPath $unparsedPath -NoTypeInformation -Encoding UTF8 }

$deleteRows = @($rows | Where-Object { $_.Action -eq 'Delete' })
$reviewRows = @($rows | Where-Object { $_.Action -eq 'Review' })
$freeBytes  = [long](($deleteRows | Where-Object { -not $_.Hardlinked } | Measure-Object SizeBytes -Sum).Sum)
$reviewBytes = [long](($reviewRows | Measure-Object SizeBytes -Sum).Sum)
$freeGB     = [Math]::Round($freeBytes / 1GB, 1)
$reviewGB   = [Math]::Round($reviewBytes / 1GB, 1)

$sb = New-Object System.Text.StringBuilder
[void]$sb.Append(@"
<!DOCTYPE html><html><head><meta charset="utf-8"><title>Media duplicates $stamp</title>
<style>
body{font-family:Segoe UI,Arial,sans-serif;margin:24px;color:#222}
h1{font-size:22px;margin:0 0 4px} .sum{margin:8px 0 20px;color:#444}
table{border-collapse:collapse;width:100%;font-size:13px}
th,td{padding:5px 8px;border-bottom:1px solid #ddd;text-align:left;vertical-align:top}
th{background:#f3f3f3;position:sticky;top:0}
tr.Keep td{background:#eef8ee} tr.Delete td{background:#fdeeee} tr.Review td{background:#fff7e0}
tr.first td{border-top:2px solid #999}
td.path{font-family:Consolas,monospace;font-size:12px;word-break:break-all}
.pill{display:inline-block;padding:1px 8px;border-radius:9px;font-weight:600;font-size:12px}
.Keep .pill{background:#2e7d32;color:#fff} .Delete .pill{background:#c62828;color:#fff} .Review .pill{background:#ef9a00;color:#fff}
</style></head><body>
<h1>Media duplicate report</h1>
<div class="sum">$($started.ToString('yyyy-MM-dd HH:mm')) &middot; $($items.Count) files scanned &middot;
$groupId duplicate groups &middot; <b>$($deleteRows.Count) to delete, $freeGB GB freed</b> &middot;
$($reviewRows.Count) to review ($reviewGB GB) &middot; tiebreaker: $TieBreaker &middot; ffprobe: $(if ($script:ffprobe) { 'yes' } else { 'no' })</div>
<table><tr><th>#</th><th>Action</th><th>Title</th><th>Quality</th><th>Size GB</th><th>Min</th><th>Reason / notes</th><th>Path</th></tr>
"@)
$lastGroup = -1
foreach ($r in $rows) {
    $cls = $r.Action
    if ($r.GroupId -ne $lastGroup) { $cls += ' first'; $lastGroup = $r.GroupId }
    $why = $r.Reason
    if ($r.Notes) { $why += ' - ' + $r.Notes }
    [void]$sb.AppendFormat('<tr class="{0}"><td>{1}</td><td><span class="pill">{2}</span></td><td>{3}</td><td>{4}</td><td>{5}</td><td>{6}</td><td>{7}</td><td class="path">{8}</td></tr>',
        $cls, $r.GroupId, $r.Action, (ConvertTo-Html-Encoded $r.Title), (ConvertTo-Html-Encoded $r.Quality),
        $r.SizeGB, $r.DurationMin, (ConvertTo-Html-Encoded $why), (ConvertTo-Html-Encoded $r.Path))
    [void]$sb.AppendLine()
}
[void]$sb.Append('</table></body></html>')
[IO.File]::WriteAllText($htmlPath, $sb.ToString(), (New-Object System.Text.UTF8Encoding $false))

# ---------------- Summary ----------------
Write-Host ''
Write-Host '================ Duplicate summary ================' -ForegroundColor Cyan
Write-Host ("Duplicate groups : {0}" -f $groupId)
Write-Host ("Marked Delete    : {0} files, {1} GB would be freed" -f $deleteRows.Count, $freeGB) -ForegroundColor Green
Write-Host ("Marked Review    : {0} files, {1} GB (not deleted unless you change them to Delete)" -f $reviewRows.Count, $reviewGB) -ForegroundColor Yellow
Write-Host ("CSV report       : {0}" -f $csvPath)
Write-Host ("HTML report      : {0}" -f $htmlPath)
if ($unparsed.Count -gt 0) { Write-Host ("Unidentified     : {0}" -f $unparsedPath) }
Write-Host ''
Write-Host 'Next: review the report, edit Action in the CSV if needed, then for example:'
Write-Host '  .\Remove-MediaDuplicates.ps1 -WhatIf     (uses the newest report; then run it without -WhatIf)'
Write-Host ("Elapsed: {0:mm\:ss}" -f ((Get-Date) - $started))
