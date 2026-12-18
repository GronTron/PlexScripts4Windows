#Requires -Version 5.1
<#
.SYNOPSIS
    Lists the movies and episodes in Plex that are likely to make Plex transcode on your
    players, and why. NOTHING IS CHANGED - it only writes a report.

.DESCRIPTION
    Plex plays a file directly when the player supports everything in it. When it doesn't,
    Plex converts it on the fly (transcodes), which costs CPU, can stutter, and lowers quality.
    Describe what your players can handle in the CONFIGURATION block, and every file is
    checked against it:

        High    video must be transcoded: resolution above $MaxResolution, a video codec not in
                $VideoCodecs, HDR on players without HDR, bitrate above $MaxBitrateMbps, or
                image-based subtitles (PGS/VobSub) that are forced or on by default (Plex has
                to burn them into the picture)
        Medium  image-based subtitles that will be burned in if someone turns them on, or a
                container not in $Containers (Plex has to repackage it)
        Low     only the audio has to be converted (cheap)

    HDR and subtitle checks need one extra Plex request per item, so they can be turned off
    with $CheckStreams = $false for a faster run.

    All settings are in the CONFIGURATION block below. Anything left empty is found
    automatically, so the script runs with no input.

.EXAMPLE
    .\Get-TranscodeRisk.ps1

.EXAMPLE
    # A 4K HDR TV that plays almost everything
    .\Get-TranscodeRisk.ps1 -MaxResolution 2160 -SupportsHdr $true -VideoCodecs h264,hevc,av1
#>
[CmdletBinding()]
param(
    # ================= CONFIGURATION: change these for your server =================

    # Plex address and token. Leave the token empty to read it from the registry
    # (works when this runs on the Plex server as the Windows user that runs Plex).
    [string]$PlexUrl          = 'http://localhost:32400',
    [string]$PlexToken        = '',

    # Only check these Plex libraries (names as shown in Plex). Empty = all movie and TV libraries.
    [string[]]$Library        = @(),

    # --- What your players can play directly (set these for the weakest player you care about) ---

    # Highest video height they play: 720, 1080 or 2160 (4K).
    [int]$MaxResolution       = 1080,

    # Video codecs they decode (Plex names): h264, hevc, av1, vp9, mpeg2video, vc1, mpeg4 ...
    [string[]]$VideoCodecs    = @('h264', 'hevc'),

    # $true if they show HDR / Dolby Vision. $false = HDR files need tone mapping (a heavy transcode).
    [bool]$SupportsHdr        = $false,

    # Highest bitrate they (or your network) handle, in megabits per second. 0 = no limit.
    [double]$MaxBitrateMbps   = 40,

    # Audio codecs they play (Plex names). Others are converted, which is cheap.
    [string[]]$AudioCodecs    = @('aac', 'ac3', 'eac3', 'mp3', 'flac', 'opus'),

    # Containers they play without Plex repackaging the file.
    [string[]]$Containers     = @('mkv', 'mp4', 'mov'),

    # Check HDR and image-based subtitles (one extra Plex request per item; slower).
    [bool]$CheckStreams       = $true,

    # Also list files with no problems.
    [bool]$IncludeOk          = $false,

    # Where the report is written.
    [string]$OutputDir        = (Join-Path $PSScriptRoot 'Reports')

    # ===============================================================================
)

$ErrorActionPreference = 'Stop'

# ---------------- Fill in settings left empty above ----------------
if (-not $PlexToken) {
    # Plex on Windows keeps the server's token in the registry of the user that runs it.
    $plexReg = Get-ItemProperty 'HKCU:\Software\Plex, Inc.\Plex Media Server' -ErrorAction SilentlyContinue
    if ($plexReg) { $PlexToken = [string]$plexReg.PlexOnlineToken }
}
if (-not $PlexToken) {
    throw "No Plex token found. Set `$PlexToken at the top of $PSCommandPath (Plex Web > any item > ... > Get Info > View XML: X-Plex-Token in the address bar)."
}

# ---------------- Plex helpers ----------------
function Get-Plex([string]$RelPath, [hashtable]$Query = @{}) {
    # XML, not JSON: Plex JSON can hold both "guid" and "Guid", which Windows PowerShell can't parse.
    $q = $Query.Clone(); $q['X-Plex-Token'] = $PlexToken
    $qs = ($q.GetEnumerator() | ForEach-Object { "$($_.Key)=$([uri]::EscapeDataString([string]$_.Value))" }) -join '&'
    $r = Invoke-RestMethod -UseBasicParsing -Uri ($PlexUrl.TrimEnd('/') + $RelPath + '?' + $qs) -Headers @{ Accept = 'application/xml' }
    if ($r -is [string]) { $r = [xml]$r }
    return $r.MediaContainer
}
function Get-Kids($node) { if ($node) { return @($node) } else { return @() } }
function Get-PlexSections {
    Get-Kids (Get-Plex '/library/sections').Directory |
        Where-Object { ($_.type -eq 'movie' -or $_.type -eq 'show') -and (-not $Library -or $Library.Count -eq 0 -or $Library -contains $_.title) }
}
function Get-PlexItems($Section) {
    # Every movie (type 1) or episode (type 4) in a library, 500 at a time.
    $type = 4; if ($Section.type -eq 'movie') { $type = 1 }
    $start = 0
    do {
        $mc = Get-Plex "/library/sections/$($Section.key)/all" @{ type = $type; 'X-Plex-Container-Start' = $start; 'X-Plex-Container-Size' = 500 }
        $items = Get-Kids $mc.Video
        foreach ($i in $items) { $i }
        $start += $items.Count
    } while ($items.Count -gt 0 -and $start -lt [int]$mc.totalSize)
}
function Get-ItemTitle($v) {
    if ($v.type -eq 'episode') { return ('{0} S{1:D2}E{2:D2} - {3}' -f $v.grandparentTitle, [int]$v.parentIndex, [int]$v.index, $v.title) }
    if ($v.year) { return "$($v.title) ($($v.year))" }
    return [string]$v.title
}
function Get-Height($m) {
    # Plex's own label first: it goes by width too, so a 3840x1600 widescreen film counts as 2160p.
    switch ([string]$m.videoResolution) { '4k' { return 2160 } '2160' { return 2160 } '1080' { return 1080 } '720' { return 720 } '576' { return 576 } '480' { return 480 } 'sd' { return 480 } }
    $h = 0; [void][int]::TryParse([string]$m.height, [ref]$h)
    $w = 0; [void][int]::TryParse([string]$m.width, [ref]$w)
    return [Math]::Max($h, [int]($w * 9 / 16))
}

function Get-CodecName([string]$c) {
    # Plex's codec names, as people know them.
    $names = @{ h264 = 'H.264'; hevc = 'HEVC'; av1 = 'AV1'; vp9 = 'VP9'; vp8 = 'VP8'; mpeg4 = 'MPEG-4 (XviD/DivX)'; mpeg2video = 'MPEG-2'
                mpeg1video = 'MPEG-1'; vc1 = 'VC-1'; wmv1 = 'WMV 7'; wmv2 = 'WMV 8'; wmv3 = 'WMV 9'; msmpeg4v2 = 'MS MPEG-4 v2'; msmpeg4v3 = 'MS MPEG-4 v3'
                rv40 = 'RealVideo 4'; vp6f = 'Flash VP6'; aac = 'AAC'; ac3 = 'Dolby Digital'; eac3 = 'Dolby Digital+'; truehd = 'TrueHD'; dca = 'DTS'
                'dca-ma' = 'DTS-HD MA'; dts = 'DTS'; mp3 = 'MP3'; mp2 = 'MP2'; flac = 'FLAC'; opus = 'Opus'; vorbis = 'Vorbis'; pcm = 'PCM'
                wmav2 = 'WMA'; wmapro = 'WMA Pro'; cook = 'RealAudio'; avi = 'AVI'; asf = 'ASF (WMV)'; mpegts = 'MPEG-TS'; flv = 'FLV'; rm = 'RealMedia'; mpeg = 'MPEG' }
    if ($names.ContainsKey($c)) { return $names[$c] }
    return $c.ToUpperInvariant()
}
$imageSubCodecs = @('pgs', 'hdmv_pgs_subtitle', 'vobsub', 'dvd_subtitle', 'dvdsub', 'dvb_subtitle', 'xsub')
$videoCodecsL   = @($VideoCodecs | ForEach-Object { $_.ToLowerInvariant() })
$audioCodecsL   = @($AudioCodecs | ForEach-Object { $_.ToLowerInvariant() })
$containersL    = @($Containers  | ForEach-Object { $_.ToLowerInvariant() })
$rank           = @{ High = 3; Medium = 2; Low = 1; OK = 0 }

# ---------------- Check ----------------
$started = Get-Date
$stamp   = $started.ToString('yyyyMMdd_HHmmss')
$rows    = New-Object System.Collections.Generic.List[object]
$checked = 0
$seenFiles = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

foreach ($sec in @(Get-PlexSections)) {
    Write-Host "Checking $($sec.title)..." -ForegroundColor Cyan
    $items = @(Get-PlexItems $sec)
    $n = 0
    foreach ($v in $items) {
        $n++
        if ($n % 10 -eq 1 -or $n -eq $items.Count) {
            Write-Progress -Activity "Checking $($sec.title)" -Status "$n of $($items.Count)" -PercentComplete ([int](100 * $n / [Math]::Max(1, $items.Count)))
        }
        $medias = Get-Kids $v.Media
        $streamsByMedia = @{}
        if ($CheckStreams -and $medias.Count -gt 0) {
            try {
                $meta = Get-Plex "/library/metadata/$($v.ratingKey)"
                foreach ($mm in (Get-Kids $meta.Video.Media)) {
                    $streamsByMedia[[string]$mm.id] = @(Get-Kids $mm.Part | ForEach-Object { Get-Kids $_.Stream })
                }
            }
            catch { Write-Warning "Couldn't read details of '$(Get-ItemTitle $v)': $($_.Exception.Message)" }
        }

        foreach ($m in $medias) {
            # A file holding two episodes (S01E01-E02) is listed under both: check it once.
            $firstFile = [string](Get-Kids $m.Part | Select-Object -First 1).file
            if ($firstFile -and -not $seenFiles.Add($firstFile)) { continue }
            $checked++
            $reasons = New-Object System.Collections.Generic.List[object]
            $height  = Get-Height $m
            $vcodec  = ([string]$m.videoCodec).ToLowerInvariant()
            $acodec  = ([string]$m.audioCodec).ToLowerInvariant()
            $cont    = ([string]$m.container).ToLowerInvariant()
            $kbps    = 0; [void][int]::TryParse([string]$m.bitrate, [ref]$kbps)
            $mbps    = [Math]::Round($kbps / 1000, 1)

            if ($height -gt $MaxResolution)                          { $reasons.Add(@('High', "Resolution ${height}p is above ${MaxResolution}p", "Resolution above ${MaxResolution}p")) }
            if ($vcodec -and $videoCodecsL -notcontains $vcodec)     { $reasons.Add(@('High', "Video codec $(Get-CodecName $vcodec) isn't supported", "Video codec $(Get-CodecName $vcodec)")) }
            if ($MaxBitrateMbps -gt 0 -and $mbps -gt $MaxBitrateMbps) { $reasons.Add(@('High', "Bitrate $mbps Mbps is above $MaxBitrateMbps Mbps", "Bitrate above $MaxBitrateMbps Mbps")) }

            $hdr = ''; $imageSubs = @()
            $streams = $streamsByMedia[[string]$m.id]
            if ($streams) {
                $vs = @($streams | Where-Object { $_.streamType -eq '1' }) | Select-Object -First 1
                if ($vs) {
                    if ($vs.DOVIPresent -eq '1' -or ([string]$vs.displayTitle) -match 'Dolby Vision|DoVi') { $hdr = 'Dolby Vision' }
                    elseif ($vs.colorTrc -eq 'smpte2084' -or ([string]$vs.displayTitle) -match 'HDR10') { $hdr = 'HDR10' }
                    elseif ($vs.colorTrc -eq 'arib-std-b67' -or ([string]$vs.displayTitle) -match 'HLG') { $hdr = 'HLG' }
                    elseif (([string]$vs.displayTitle) -match '\bHDR\b') { $hdr = 'HDR' }
                }
                $imageSubs = @($streams | Where-Object { $_.streamType -eq '3' -and $imageSubCodecs -contains ([string]$_.codec).ToLowerInvariant() })
            }
            if ($hdr -and -not $SupportsHdr) { $reasons.Add(@('High', "$hdr needs tone mapping on players without HDR", "$hdr (tone mapping)")) }
            if ($imageSubs.Count -gt 0) {
                $onByDefault = @($imageSubs | Where-Object { $_.forced -eq '1' -or $_.default -eq '1' })
                $names = ($imageSubs | ForEach-Object { if ($_.language) { "$($_.language) $($_.codec)" } else { [string]$_.codec } } | Select-Object -Unique) -join ', '
                if ($onByDefault.Count -gt 0) { $reasons.Add(@('High', "Image subtitles forced/on by default will be burned in ($names)", 'Image subtitles forced/on by default')) }
                else { $reasons.Add(@('Medium', "Image subtitles will be burned in if turned on ($names)", 'Image subtitles (if turned on)')) }
            }
            if ($cont -and $containersL -notcontains $cont)          { $reasons.Add(@('Medium', "Container $(Get-CodecName $cont) has to be repackaged", "Container $(Get-CodecName $cont)")) }
            if ($acodec -and $audioCodecsL -notcontains $acodec)     { $reasons.Add(@('Low', "Audio $(Get-CodecName $acodec) will be converted", "Audio $(Get-CodecName $acodec)")) }

            $risk = 'OK'
            foreach ($r in $reasons) { if ($rank[$r[0]] -gt $rank[$risk]) { $risk = $r[0] } }
            if ($risk -eq 'OK' -and -not $IncludeOk) { continue }

            $file = (Get-Kids $m.Part | Select-Object -First 1).file
            $rows.Add([pscustomobject]@{
                Risk        = $risk
                Library     = $sec.title
                Title       = Get-ItemTitle $v
                Reasons     = (($reasons | Sort-Object { -$rank[$_[0]] } | ForEach-Object { $_[1] }) -join '; ')
                Kinds       = @($reasons | ForEach-Object { $_[2] })
                Resolution  = $(if ($height) { "${height}p" } else { '' })
                VideoCodec  = $(if ($vcodec) { Get-CodecName $vcodec } else { '' })
                HDR         = $hdr
                BitrateMbps = $mbps
                AudioCodec  = $(if ($acodec) { Get-CodecName $acodec } else { '' })
                Container   = $(if ($cont) { Get-CodecName $cont } else { '' })
                File        = $file
            })
        }
    }
    Write-Progress -Activity "Checking $($sec.title)" -Completed
}

# ---------------- Report ----------------
[void][IO.Directory]::CreateDirectory($OutputDir)
$reportPath = Join-Path $OutputDir "TranscodeRisk_$stamp.csv"
$rows | Sort-Object @{ e = { -$rank[$_.Risk] } }, Library, Title | Select-Object * -ExcludeProperty Kinds | Export-Csv -LiteralPath $reportPath -NoTypeInformation -Encoding UTF8

Write-Host ''
Write-Host '================ Transcode risk ================' -ForegroundColor Cyan
Write-Host ("Players: up to {0}p, video {1}, HDR {2}, max {3} Mbps" -f $MaxResolution, ($VideoCodecs -join '/'), $(if ($SupportsHdr) { 'yes' } else { 'no' }), $(if ($MaxBitrateMbps -gt 0) { $MaxBitrateMbps } else { 'unlimited' }))
Write-Host ("Files checked : {0}" -f $checked)
foreach ($lvl in 'High', 'Medium', 'Low') {
    $c = @($rows | Where-Object Risk -eq $lvl).Count
    $color = @{ High = 'Red'; Medium = 'Yellow'; Low = 'Gray' }[$lvl]
    Write-Host ("{0,-13} : {1}" -f $lvl, $c) -ForegroundColor $color
}
Write-Host 'Most common reasons:'
$rows | ForEach-Object { $_.Kinds } | Where-Object { $_ } |
    Group-Object | Sort-Object Count -Descending | Select-Object -First 8 | ForEach-Object { Write-Host ("  {0,6}  {1}" -f $_.Count, $_.Name) }
Write-Host ("Report        : {0}" -f $reportPath)
