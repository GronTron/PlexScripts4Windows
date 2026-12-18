#Requires -Version 5.1
<#
.SYNOPSIS
    Builds an HTML page of statistics about your Plex libraries: where the space goes, by
    library, resolution, codec, audio, container, decade and drive. NOTHING IS CHANGED.

.DESCRIPTION
    Reads every movie and episode from Plex (no files are opened, so it's quick) and writes:

        LibraryStats_<time>.html   the stats page (opens when done)
        LibraryStats_<time>.csv    one row per file, for your own sorting and filtering

    The page has headline numbers, a table per library, bar charts (hover a bar for its
    count, size and share; each chart has a table view underneath), free space on each drive,
    and the largest files and shows. It follows your Windows light/dark setting.

    All settings are in the CONFIGURATION block below. Anything left empty is found
    automatically, so the script runs with no input.

.EXAMPLE
    .\Get-LibraryStats.ps1
#>
[CmdletBinding()]
param(
    # ================= CONFIGURATION: change these for your server =================

    # Plex address and token. Leave the token empty to read it from the registry
    # (works when this runs on the Plex server as the Windows user that runs Plex).
    [string]$PlexUrl       = 'http://localhost:32400',
    [string]$PlexToken     = '',

    # Only include these Plex libraries (names as shown in Plex). Empty = all movie and TV libraries.
    [string[]]$Library     = @(),

    # How many rows the "largest files" and "largest shows" tables show.
    [int]$TopCount         = 25,

    # Drives with less free space than this percentage get a "Low space" warning.
    [int]$LowSpacePercent  = 10,

    # Where the page and CSV are written.
    [string]$OutputDir     = (Join-Path $PSScriptRoot 'Reports'),

    # Open the page when done. $false = don't open anything (e.g. for scheduled runs).
    [bool]$OpenReport      = $true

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
function Get-ResolutionLabel($m) {
    # Plex's own label first: it goes by width too, so a 1920x800 widescreen film is still 1080p.
    switch ([string]$m.videoResolution) { '4k' { return '4K' } '2160' { return '4K' } '1080' { return '1080p' } '720' { return '720p' } '576' { return 'SD' } '480' { return 'SD' } 'sd' { return 'SD' } }
    $h = 0; [void][int]::TryParse([string]$m.height, [ref]$h)
    $w = 0; [void][int]::TryParse([string]$m.width, [ref]$w)
    $h = [Math]::Max($h, [int]($w * 9 / 16))
    if ($h -ge 1600) { return '4K' }
    if ($h -ge 900)  { return '1080p' }
    if ($h -ge 650)  { return '720p' }
    if ($h -gt 0)    { return 'SD' }
    return 'Unknown'
}
function Get-ChannelLabel([string]$c) {
    switch ($c) { '' { 'Unknown' } '1' { 'Mono' } '2' { 'Stereo' } '6' { '5.1' } '7' { '6.1' } '8' { '7.1' } default { "$c channels" } }
}
function Get-CodecLabel([string]$c) {
    $map = @{ h264 = 'H.264'; hevc = 'HEVC (H.265)'; av1 = 'AV1'; vp9 = 'VP9'; mpeg2video = 'MPEG-2'; mpeg4 = 'MPEG-4 / XviD'; vc1 = 'VC-1'
              aac = 'AAC'; ac3 = 'Dolby Digital'; eac3 = 'Dolby Digital+'; truehd = 'TrueHD'; dca = 'DTS'; 'dca-ma' = 'DTS-HD MA'
              dts = 'DTS'; mp3 = 'MP3'; flac = 'FLAC'; opus = 'Opus'; pcm = 'PCM'; vorbis = 'Vorbis' }
    if (-not $c) { return 'Unknown' }
    if ($map.ContainsKey($c.ToLowerInvariant())) { return $map[$c.ToLowerInvariant()] }
    return $c.ToUpperInvariant()
}

# ---------------- Read Plex ----------------
$started   = Get-Date
$stamp     = $started.ToString('yyyyMMdd_HHmmss')
$epoch     = [DateTime]'1970-01-01'
$recentCut = (Get-Date).ToUniversalTime().AddDays(-30)
$files     = New-Object System.Collections.Generic.List[object]
$libs      = New-Object System.Collections.Generic.List[object]
$seenFiles = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
$movieKeys = New-Object 'System.Collections.Generic.HashSet[string]'
$epKeys    = New-Object 'System.Collections.Generic.HashSet[string]'
$showEps   = @{}   # show title -> number of episodes

foreach ($sec in @(Get-PlexSections)) {
    Write-Host "Reading $($sec.title)..." -ForegroundColor Cyan
    $items = @(Get-PlexItems $sec)
    $shows = @{}
    foreach ($v in $items) {
        if ($v.type -eq 'episode') {
            $shows[[string]$v.grandparentTitle] = $true
            if ($epKeys.Add("$($sec.key)/$($v.ratingKey)")) { $showEps[[string]$v.grandparentTitle] = 1 + [int]$showEps[[string]$v.grandparentTitle] }
        }
        else { [void]$movieKeys.Add("$($sec.key)/$($v.ratingKey)") }
        $added = $null
        $sec_ = 0
        if ([long]::TryParse([string]$v.addedAt, [ref]$sec_)) { $added = $epoch.AddSeconds($sec_) }
        foreach ($m in (Get-Kids $v.Media)) {
            foreach ($p in (Get-Kids $m.Part)) {
                $size = [long]0; [void][long]::TryParse([string]$p.size, [ref]$size)
                $dur  = [long]0; [void][long]::TryParse([string]$p.duration, [ref]$dur)
                if ($dur -le 0) { [void][long]::TryParse([string]$m.duration, [ref]$dur) }
                $file = [string]$p.file
                # A file holding two episodes (S01E01-E02) is listed under both: count it once.
                if ($file -and -not $seenFiles.Add($file)) { continue }
                $root = ''
                # Strip Windows' long-path prefix (\\?\E:\... or \\?\UNC\server\share) so the drive is E:\
                $plain = $file -replace '^\\\\\?\\UNC\\', '\\' -replace '^\\\\\?\\', ''
                try { $root = [IO.Path]::GetPathRoot($plain) } catch { }
                $title = if ($v.type -eq 'episode') { '{0} S{1:D2}E{2:D2}' -f $v.grandparentTitle, [int]$v.parentIndex, [int]$v.index }
                         elseif ($v.year) { "$($v.title) ($($v.year))" } else { [string]$v.title }
                $decade = ''
                $yr = 0
                if ($v.type -eq 'movie' -and [int]::TryParse([string]$v.year, [ref]$yr) -and $yr -gt 1800) { $decade = '{0}s' -f ([Math]::Floor($yr / 10) * 10) }
                $files.Add([pscustomobject]@{
                    Library     = [string]$sec.title
                    Kind        = [string]$v.type
                    Title       = $title
                    Show        = [string]$v.grandparentTitle
                    RatingKey   = [string]$v.ratingKey
                    Decade      = $decade
                    Resolution  = Get-ResolutionLabel $m
                    VideoCodec  = Get-CodecLabel ([string]$m.videoCodec)
                    AudioCodec  = Get-CodecLabel ([string]$m.audioCodec)
                    Audio       = Get-ChannelLabel ([string]$m.audioChannels)
                    Container   = $(if ($m.container) { ([string]$m.container).ToUpperInvariant() } else { 'Unknown' })
                    SizeBytes   = $size
                    DurationMin = [Math]::Round($dur / 60000, 1)
                    BitrateMbps = $(if ($dur -gt 0) { [Math]::Round(($size * 8 / 1e6) / ($dur / 1000), 1) } else { 0 })
                    Drive       = $root
                    AddedUtc    = $added
                    File        = $file
                })
            }
        }
    }
    $libs.Add([pscustomobject]@{ Title = [string]$sec.title; Type = [string]$sec.type; Items = $items.Count; Shows = $shows.Count })
}
if ($files.Count -eq 0) { throw 'Plex returned no movies or episodes. Check $Library at the top of the script.' }

# ---------------- Numbers ----------------
function Format-Size([double]$b) {
    if ($b -ge 1TB) { return '{0:N1} TB' -f ($b / 1TB) }
    if ($b -ge 1GB) { return '{0:N1} GB' -f ($b / 1GB) }
    if ($b -ge 1MB) { return '{0:N0} MB' -f ($b / 1MB) }
    return '{0:N0} KB' -f ($b / 1KB)
}
function Format-Hours([double]$minutes) {
    if ($minutes -ge 2880) { return '{0:N0} days' -f ($minutes / 1440) }
    return '{0:N0} hours' -f ($minutes / 60)
}
function E([string]$s) { return [Net.WebUtility]::HtmlEncode($s) }

$totalBytes = [double](($files | Measure-Object SizeBytes -Sum).Sum)
$totalMin   = [double](($files | Measure-Object DurationMin -Sum).Sum)
$movieCount = $movieKeys.Count
$epCount    = $epKeys.Count
$showCount  = [int](($libs | Measure-Object Shows -Sum).Sum)
$recent     = @($files | Where-Object { $_.AddedUtc -and $_.AddedUtc -ge $recentCut })
$recentBytes = [double](($recent | Measure-Object SizeBytes -Sum).Sum)

function Get-Breakdown($rows, [string]$Field, [string]$Order = 'Bytes', [string[]]$FixedOrder = @(), [int]$MaxRows = 10) {
    $g = @($rows | Where-Object { $_.$Field } | Group-Object $Field | ForEach-Object {
            [pscustomobject]@{ Label = $_.Name; Count = $_.Count; Bytes = [double](($_.Group | Measure-Object SizeBytes -Sum).Sum) } })
    if ($FixedOrder.Count -gt 0) { $g = @($g | Sort-Object { $i = [array]::IndexOf($FixedOrder, $_.Label); if ($i -lt 0) { 999 } else { $i } }) }
    elseif ($Order -eq 'Label')   { $g = @($g | Sort-Object Label) }
    else                          { $g = @($g | Sort-Object $Order -Descending) }
    if ($g.Count -gt $MaxRows -and $FixedOrder.Count -eq 0 -and $Order -ne 'Label') {
        $rest = $g[($MaxRows - 1)..($g.Count - 1)]
        $g = @($g[0..($MaxRows - 2)]) + [pscustomobject]@{ Label = "Other ($($rest.Count))"; Count = [int](($rest | Measure-Object Count -Sum).Sum); Bytes = [double](($rest | Measure-Object Bytes -Sum).Sum) }
    }
    return $g
}

# ---------------- HTML pieces ----------------
function New-BarChart([string]$Title, [string]$Note, $Data, [string]$Value = 'Bytes', [string]$CountWord = 'files') {
    $sumVal = [double](($Data | Measure-Object $Value -Sum).Sum)
    $maxVal = [double](($Data | Measure-Object $Value -Maximum).Maximum)
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append("<section class=`"card`"><h2>$(E $Title)</h2>")
    if ($Note) { [void]$sb.Append("<p class=`"sub`">$(E $Note)</p>") }
    [void]$sb.Append('<div class="bars" role="list">')
    foreach ($d in $Data) {
        $v = [double]$d.$Value
        $pct = if ($maxVal -gt 0) { [Math]::Max(0.5, 100 * $v / $maxVal) } else { 0 }
        $share = if ($sumVal -gt 0) { 100 * $v / $sumVal } else { 0 }
        $shown = if ($Value -eq 'Bytes') { Format-Size $v } else { '{0:N0}' -f $v }
        $tip = '{0}: {1:N0} {2}, {3}, {4:N0}% of {5}' -f $d.Label, $d.Count, $CountWord, (Format-Size $d.Bytes), $share, $(if ($Value -eq 'Bytes') { 'storage' } else { 'the total' })
        [void]$sb.Append(('<div class="row" role="listitem" tabindex="0" data-tip="{0}" aria-label="{0}"><span class="lbl">{1}</span><span class="track"><span class="bar" style="width:{2}%"></span></span><span class="val">{3}</span></div>' -f
            (E $tip), (E $d.Label), $pct.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture), (E $shown)))
    }
    [void]$sb.Append('</div><details><summary>Table</summary><table><thead><tr><th>Name</th><th class="num">' + (E (Get-Culture).TextInfo.ToTitleCase($CountWord)) + '</th><th class="num">Size</th><th class="num">Share</th></tr></thead><tbody>')
    foreach ($d in $Data) {
        $share = if ($sumVal -gt 0) { 100 * [double]$d.$Value / $sumVal } else { 0 }
        [void]$sb.Append(('<tr><td>{0}</td><td class="num">{1:N0}</td><td class="num">{2}</td><td class="num">{3:N1}%</td></tr>' -f (E $d.Label), $d.Count, (Format-Size $d.Bytes), $share))
    }
    [void]$sb.Append('</tbody></table></details></section>')
    return $sb.ToString()
}

function New-Tile([string]$Label, [string]$Value, [string]$Sub) {
    return "<div class=`"tile`"><div class=`"tl`">$(E $Label)</div><div class=`"tv`">$(E $Value)</div><div class=`"ts`">$(E $Sub)</div></div>"
}

# Library table
$libRows = foreach ($l in $libs) {
    $lf = @($files | Where-Object Library -eq $l.Title)
    $lb = [double](($lf | Measure-Object SizeBytes -Sum).Sum)
    $lm = [double](($lf | Measure-Object DurationMin -Sum).Sum)
    $itemsText = if ($l.Type -eq 'show') { '{0:N0} shows, {1:N0} episodes' -f $l.Shows, $l.Items } else { '{0:N0} movies' -f $l.Items }
    $avg = if ($l.Items -gt 0) { Format-Size ($lb / $l.Items) } else { '' }
    '<tr><td>{0}</td><td>{1}</td><td class="num">{2:N0}</td><td class="num">{3}</td><td class="num">{4}</td><td class="num">{5}</td></tr>' -f (E $l.Title), (E $itemsText), $lf.Count, (Format-Size $lb), (E (Format-Hours $lm)), (E $avg)
}

# Drives
$driveHtml = New-Object Text.StringBuilder
foreach ($dg in ($files | Group-Object Drive | Sort-Object Name)) {
    $mediaBytes = [double](($dg.Group | Measure-Object SizeBytes -Sum).Sum)
    $name = if ($dg.Name) { $dg.Name } else { '(unknown)' }
    $info = $null
    if ($dg.Name -and $dg.Name -match '^[A-Za-z]:\\$') { try { $info = New-Object IO.DriveInfo $dg.Name; if (-not $info.IsReady) { $info = $null } } catch { $info = $null } }
    if ($info) {
        $total = [double]$info.TotalSize; $free = [double]$info.AvailableFreeSpace; $used = $total - $free
        $usedPct = if ($total -gt 0) { 100 * $used / $total } else { 0 }
        $freePct = 100 - $usedPct
        $warn = if ($freePct -lt $LowSpacePercent) { '<span class="badge warn" role="img" aria-label="Warning">&#9888; Low space</span>' } else { '' }
        $tip = '{0}: {1} used of {2} ({3:N0}%), {4} free. Plex media here: {5}' -f $name, (Format-Size $used), (Format-Size $total), $usedPct, (Format-Size $free), (Format-Size $mediaBytes)
        [void]$driveHtml.Append(('<div class="drive"><div class="dh"><span class="dn">{0}</span> {1}<span class="ds">{2} free of {3}</span></div><div class="row solo" tabindex="0" data-tip="{4}" aria-label="{4}"><span class="track"><span class="bar" style="width:{5}%"></span></span><span class="val">{6:N0}% used</span></div><div class="ts">Plex media on this drive: {7} ({8:N0} files)</div></div>' -f
            (E $name), $warn, (Format-Size $free), (Format-Size $total), (E $tip), $usedPct.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture), $usedPct, (Format-Size $mediaBytes), $dg.Count))
    }
    else {
        [void]$driveHtml.Append(('<div class="drive"><div class="dh"><span class="dn">{0}</span><span class="ds">free space not available (network or offline drive)</span></div><div class="ts">Plex media on this drive: {1} ({2:N0} files)</div></div>' -f (E $name), (Format-Size $mediaBytes), $dg.Count))
    }
}

# Top tables
$topFiles = $files | Sort-Object SizeBytes -Descending | Select-Object -First $TopCount | ForEach-Object {
    '<tr><td>{0}</td><td>{1}</td><td>{2}</td><td>{3}</td><td class="num">{4:N1}</td><td class="num">{5}</td></tr>' -f (E $_.Title), (E $_.Library), (E $_.Resolution), (E $_.VideoCodec), $_.BitrateMbps, (Format-Size $_.SizeBytes)
}
$topShows = $files | Where-Object Kind -eq 'episode' | Group-Object Show | ForEach-Object {
    [pscustomobject]@{ Show = $_.Name; Episodes = [int]$showEps[$_.Name]; Bytes = [double](($_.Group | Measure-Object SizeBytes -Sum).Sum) }
} | Sort-Object Bytes -Descending | Select-Object -First $TopCount | ForEach-Object {
    '<tr><td>{0}</td><td class="num">{1:N0}</td><td class="num">{2}</td><td class="num">{3}</td></tr>' -f (E $_.Show), $_.Episodes, (Format-Size ($_.Bytes / [Math]::Max(1, $_.Episodes))), (Format-Size $_.Bytes)
}

$charts = @(
    (New-BarChart 'Storage by library' '' (Get-Breakdown $files 'Library') 'Bytes')
    (New-BarChart 'Storage by resolution' '' (Get-Breakdown $files 'Resolution' -FixedOrder @('4K', '1080p', '720p', 'SD', 'Unknown')) 'Bytes')
    (New-BarChart 'Storage by video codec' 'HEVC and AV1 take roughly half the space of H.264 at the same quality.' (Get-Breakdown $files 'VideoCodec') 'Bytes')
    (New-BarChart 'Files by audio format' 'Main audio track of each file.' (Get-Breakdown $files 'AudioCodec' -Order 'Count') 'Count')
    (New-BarChart 'Files by audio channels' '' (Get-Breakdown $files 'Audio' -FixedOrder @('7.1', '6.1', '5.1', 'Stereo', 'Mono', 'Unknown')) 'Count')
    (New-BarChart 'Files by container' '' (Get-Breakdown $files 'Container' -Order 'Count') 'Count')
    (New-BarChart 'Movies by decade' 'Release year of each movie file.' (Get-Breakdown @($files | Where-Object Kind -eq 'movie') 'Decade' -Order 'Label' -MaxRows 30) 'Count' 'movies')
)

$css = @'
:root { --surface-1:#ffffff; --surface-2:#f5f5f5; --track:#ececec; --border:#e2e2e2; --text-primary:#191919; --text-secondary:#666666; --series-1:#257de0; --warn:#fbb315; --warn-ink:#191919; }
@media (prefers-color-scheme: dark) {
  :root { --surface-1:#191919; --surface-2:#222222; --track:#2e2e2e; --border:#333333; --text-primary:#efefef; --text-secondary:#9c9c9c; --series-1:#338ced; --warn:#fbb315; --warn-ink:#191919; }
}
* { box-sizing:border-box; }
body { margin:0; background:var(--surface-2); color:var(--text-primary); font:14px/1.45 "Segoe UI", system-ui, -apple-system, sans-serif; }
main { max-width:1180px; margin:0 auto; padding:28px 20px 48px; }
h1 { font-size:24px; margin:0 0 4px; }
h2 { font-size:15px; margin:0 0 4px; }
.meta { color:var(--text-secondary); margin:0 0 20px; }
.tiles { display:grid; grid-template-columns:repeat(auto-fit, minmax(170px, 1fr)); gap:12px; margin-bottom:16px; }
.tile, .card { background:var(--surface-1); border:1px solid var(--border); border-radius:10px; padding:14px 16px; }
.tl { color:var(--text-secondary); font-size:12px; }
.tv { font-size:24px; font-weight:600; margin:2px 0; font-variant-numeric:tabular-nums; }
.ts, .sub { color:var(--text-secondary); font-size:12px; }
.sub { margin:0 0 10px; }
.grid { display:grid; grid-template-columns:repeat(auto-fit, minmax(340px, 1fr)); gap:12px; margin-bottom:12px; align-items:start; }
.wide { margin-bottom:12px; }
.bars { display:flex; flex-direction:column; gap:2px; }
.row { position:relative; display:grid; grid-template-columns:minmax(90px, 34%) 1fr auto; align-items:center; gap:10px; padding:5px 4px; border-radius:6px; outline:none; cursor:default; }
.row.solo { grid-template-columns:1fr auto; padding:4px 0; }
.row:hover, .row:focus-visible { background:var(--surface-2); }
.row:focus-visible { box-shadow:0 0 0 2px var(--series-1); }
.lbl { overflow:hidden; text-overflow:ellipsis; white-space:nowrap; }
.track { display:block; height:14px; }
.solo .track { background:var(--track); border-radius:4px; }
.bar { display:block; height:14px; background:var(--series-1); border-radius:0 4px 4px 0; }
.solo .bar { border-radius:4px; }
.val { font-variant-numeric:tabular-nums; min-width:64px; text-align:right; }
.row:hover::after, .row:focus-visible::after { content:attr(data-tip); position:absolute; left:50%; bottom:calc(100% + 6px); transform:translateX(-50%); z-index:5; width:max-content; max-width:min(420px, 90vw); white-space:normal;
  background:var(--text-primary); color:var(--surface-1); padding:6px 9px; border-radius:6px; font-size:12px; box-shadow:0 4px 14px rgba(0,0,0,.25); pointer-events:none; }
details { margin-top:10px; }
summary { color:var(--text-secondary); cursor:pointer; font-size:12px; }
table { width:100%; border-collapse:collapse; margin-top:8px; font-size:13px; }
th, td { text-align:left; padding:6px 8px; border-bottom:1px solid var(--border); vertical-align:top; }
th { color:var(--text-secondary); font-weight:600; font-size:12px; }
td.num, th.num { text-align:right; font-variant-numeric:tabular-nums; white-space:nowrap; }
.drives { display:grid; grid-template-columns:repeat(auto-fit, minmax(300px, 1fr)); gap:14px 24px; }
.dh { display:flex; align-items:baseline; gap:8px; flex-wrap:wrap; }
.dn { font-weight:600; }
.ds { color:var(--text-secondary); font-size:12px; margin-left:auto; }
.badge { font-size:11px; font-weight:600; padding:1px 7px; border-radius:999px; }
.badge.warn { background:var(--warn); color:var(--warn-ink); }
footer { color:var(--text-secondary); font-size:12px; margin-top:20px; }
@media (forced-colors: active) { .bar { background:CanvasText; } .solo .track { border:1px solid CanvasText; } }
'@

$title = 'Plex library stats'
$html = New-Object Text.StringBuilder
[void]$html.Append("<!DOCTYPE html><html lang=`"en`"><head><meta charset=`"utf-8`"><meta name=`"viewport`" content=`"width=device-width, initial-scale=1`"><title>$title</title><style>$css</style></head><body><main>")
[void]$html.Append("<h1>$title</h1><p class=`"meta`">$(E ("{0} - {1}" -f $PlexUrl, $started.ToString('dddd d MMMM yyyy, HH:mm')))</p>")
[void]$html.Append('<div class="tiles">')
[void]$html.Append((New-Tile 'Total size' (Format-Size $totalBytes) ('{0:N0} files' -f $files.Count)))
[void]$html.Append((New-Tile 'Movies' ('{0:N0}' -f $movieCount) ''))
[void]$html.Append((New-Tile 'TV' ('{0:N0} shows' -f $showCount) ('{0:N0} episodes' -f $epCount)))
[void]$html.Append((New-Tile 'Total runtime' (Format-Hours $totalMin) 'to watch everything once'))
[void]$html.Append((New-Tile 'Added in the last 30 days' ('{0:N0} files' -f $recent.Count) (Format-Size $recentBytes)))
[void]$html.Append('</div>')
[void]$html.Append('<section class="card wide"><h2>Libraries</h2><table><thead><tr><th>Library</th><th>Items</th><th class="num">Files</th><th class="num">Size</th><th class="num">Runtime</th><th class="num">Average per item</th></tr></thead><tbody>')
[void]$html.Append(($libRows -join ''))
[void]$html.Append('</tbody></table></section>')
[void]$html.Append("<section class=`"card wide`"><h2>Drives</h2><p class=`"sub`">Space used on each drive that holds Plex media. Drives under $LowSpacePercent% free are marked.</p><div class=`"drives`">$($driveHtml.ToString())</div></section>")
[void]$html.Append('<div class="grid">' + ($charts -join '') + '</div>')
[void]$html.Append('<div class="grid">')
[void]$html.Append("<section class=`"card`"><h2>Largest files</h2><table><thead><tr><th>Title</th><th>Library</th><th>Res.</th><th>Codec</th><th class=`"num`">Mbps</th><th class=`"num`">Size</th></tr></thead><tbody>$($topFiles -join '')</tbody></table></section>")
if ($topShows) {
    [void]$html.Append("<section class=`"card`"><h2>Largest shows</h2><table><thead><tr><th>Show</th><th class=`"num`">Episodes</th><th class=`"num`">Per episode</th><th class=`"num`">Size</th></tr></thead><tbody>$($topShows -join '')</tbody></table></section>")
}
[void]$html.Append('</div>')
[void]$html.Append('<footer>Made by Get-LibraryStats.ps1 from PlexScripts4Windows. Sizes and formats are as Plex last read them.</footer>')
[void]$html.Append('</main></body></html>')

# ---------------- Write ----------------
[void][IO.Directory]::CreateDirectory($OutputDir)
$htmlPath = Join-Path $OutputDir "LibraryStats_$stamp.html"
$csvPath  = Join-Path $OutputDir "LibraryStats_$stamp.csv"
[IO.File]::WriteAllText($htmlPath, $html.ToString(), (New-Object Text.UTF8Encoding $false))
$files | Select-Object Library, Kind, Title, Resolution, VideoCodec, AudioCodec, Audio, Container,
    @{ n = 'SizeGB'; e = { [Math]::Round($_.SizeBytes / 1GB, 2) } }, DurationMin, BitrateMbps, Drive, File |
    Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8

Write-Host ''
Write-Host '================ Library stats ================' -ForegroundColor Cyan
Write-Host ("Files      : {0:N0} ({1})" -f $files.Count, (Format-Size $totalBytes))
Write-Host ("Movies     : {0:N0}   Shows: {1:N0}   Episodes: {2:N0}" -f $movieCount, $showCount, $epCount)
Write-Host ("Page       : {0}" -f $htmlPath)
Write-Host ("CSV        : {0}" -f $csvPath)
if ($OpenReport) { Invoke-Item $htmlPath }
