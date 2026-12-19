#Requires -Version 5.1
<#
.SYNOPSIS
    Finds video files that are empty, truncated or can't be read, before someone presses play.
    NOTHING IS CHANGED - it only writes a report.

.DESCRIPTION
    Every video file in your library folders is checked:

        Empty file           0 bytes, and no other copy of that episode/movie (it's missing)
        Empty leftover       0 bytes, next to a real copy (warning; safe to delete)
        Unreadable           ffprobe can't open it or read its container
        No video stream      the file has no video track
        No duration          ffprobe can't work out how long it is
        Too small            far fewer bytes than its length needs (often a cut-off download)
        No audio stream      the file has no audio track (warning)
        Damaged partway      zeros or a broken header partway through - usually a download that
                             was moved before it finished
        Container errors     ffprobe opened it but reported other errors (warning)
        Decode errors        (CheckLevel = 'Decode' only) errors decoding the first and last
                             seconds of video, which catches most truncated files

    Files that pass are remembered in a cache (size + date), so later runs only check new or
    changed files. Problem files are checked again every run.

    Needs FFmpeg (ffprobe.exe, plus ffmpeg.exe for 'Decode'): winget install Gyan.FFmpeg
    Without it, only the "Empty file" check runs.

    All settings are in the CONFIGURATION block below. Anything left empty is found
    automatically, so the script runs with no input.

.EXAMPLE
    .\Find-CorruptMedia.ps1

.EXAMPLE
    .\Find-CorruptMedia.ps1 -CheckLevel Decode -Path 'D:\Media\Movies'
#>
[CmdletBinding()]
param(
    # ================= CONFIGURATION: change these for your server =================

    # Library folders to check, e.g. @('D:\Media\Movies', 'D:\Media\TV').
    # Leave empty to check the folders of your Plex movie and TV libraries.
    [Parameter(Position = 0)]
    [string[]]$Path          = @(),

    # Plex address and token. Leave the token empty to read it from the registry
    # (works when this runs on the Plex server as the Windows user that runs Plex).
    # Only used to find your library folders when $Path is empty.
    [string]$PlexUrl         = 'http://localhost:32400',
    [string]$PlexToken       = '',

    # How thorough to be:
    #   Quick   read each file's header with ffprobe (fast, catches most broken files)
    #   Decode  also decode the first and last $DecodeSeconds of video (slower, catches truncation)
    [ValidateSet('Quick', 'Decode')]
    [string]$CheckLevel      = 'Quick',

    # Seconds of video decoded at the start and the end of each file with CheckLevel = 'Decode'.
    [ValidateRange(1, 600)]
    [int]$DecodeSeconds      = 10,

    # Full path to ffprobe.exe if it isn't on PATH. Empty = find it (ffmpeg.exe is looked for next to it).
    [string]$FFprobePath     = '',

    # Only check files added or changed in the last this many days. 0 = check everything.
    [int]$ChangedInLastDays  = 0,

    # Remember files that passed, and skip them next time unless they change.
    [bool]$UseCache          = $true,

    # Give up on one file after this many seconds.
    [int]$TimeoutSeconds     = 120,

    # Where the report and the cache are written.
    [string]$OutputDir       = (Join-Path $PSScriptRoot 'Reports')

    # ===============================================================================
)

$ErrorActionPreference = 'Stop'
# Same spelling whatever was typed (-CheckLevel decode), so cache entries always match.
$CheckLevel = if ($CheckLevel -eq 'Decode') { 'Decode' } else { 'Quick' }

# ---------------- Fill in settings left empty above ----------------
if (-not $PlexToken) {
    # Plex on Windows keeps the server's token in the registry of the user that runs it.
    $plexReg = Get-ItemProperty 'HKCU:\Software\Plex, Inc.\Plex Media Server' -ErrorAction SilentlyContinue
    if ($plexReg) { $PlexToken = [string]$plexReg.PlexOnlineToken }
}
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

$ffprobe = $null
if ($FFprobePath) {
    if (Test-Path -LiteralPath $FFprobePath -PathType Leaf) { $ffprobe = $FFprobePath }
    else { Write-Warning "ffprobe not found at '$FFprobePath'." }
}
else {
    $cmd = Get-Command ffprobe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { $ffprobe = $cmd.Source }
    elseif ($env:LOCALAPPDATA -and (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffprobe.exe'))) {
        $ffprobe = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffprobe.exe'
    }
}
$ffmpeg = $null
if ($ffprobe) {
    $candidate = Join-Path (Split-Path -Parent $ffprobe) 'ffmpeg.exe'
    if (Test-Path -LiteralPath $candidate) { $ffmpeg = $candidate }
    else {
        $cmd = Get-Command ffmpeg -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($cmd) { $ffmpeg = $cmd.Source }
    }
}
if (-not $ffprobe) {
    Write-Warning 'ffprobe not found - only empty files can be detected. Install FFmpeg (winget install Gyan.FFmpeg) or set $FFprobePath.'
}
if ($CheckLevel -eq 'Decode' -and -not $ffmpeg) {
    Write-Warning 'ffmpeg.exe not found - decode checks are skipped. Install FFmpeg (winget install Gyan.FFmpeg).'
}

# ---------------- Helpers ----------------
$VideoExtensions = '.mkv', '.mp4', '.m4v', '.avi', '.mov', '.wmv', '.ts', '.m2ts', '.mts',
                   '.mpg', '.mpeg', '.webm', '.flv', '.vob', '.divx', '.ogm'
# Folders never checked (NAS recycle bins, Synology thumbnails, Plex optimized versions).
$skipDirRx = '(?i)[\\/](?:@eaDir|#recycle|#snapshot|\$RECYCLE\.BIN|System Volume Information|Plex Versions|\.Trash[^\\/]*|\.grab)(?:[\\/]|$)'

# ffprobe messages that don't affect playback (e.g. an MP4 chapter list pointing at a missing track).
# MP3 "Header missing" is common in old AVI rips and only means a tiny blip at most.
$harmlessRx = '(?i)Referenced QT chapter track not found|\[mp[23](float)? @ [0-9a-fx]+\] Header missing'
# ffmpeg messages from its output stage during decode checks, not from the file.
$harmlessDecodeRx = '(?i)^\s*\[null @|non monotonically increasing dts|low_delay flag set incorrectly|Cannot determine format of input .* after EOF|first frame is no keyframe|Last message repeated'
# Decoding the end starts a few seconds before the end, usually mid-scene, so the first frames there can lack
# the frames they refer to. These messages are expected at the end and only count at the start.
$seekArtifactRx = '(?i)mmco: unref short failure|Could not find ref with POC|co located POCs unavailable|missing picture in access unit|number of reference frames .* exceeds max|Error constructing the frame RPS|no frame!'

function Invoke-Tool([string]$Exe, [string]$Arguments) {
    # Runs ffprobe/ffmpeg, returns exit code + output, and stops it after $TimeoutSeconds.
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName               = $Exe
    $psi.Arguments              = $Arguments
    $psi.UseShellExecute        = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.CreateNoWindow         = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding  = [Text.Encoding]::UTF8
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
        try { $p.Kill() } catch { }
        return [pscustomobject]@{ TimedOut = $true; ExitCode = -1; Out = ''; Err = '' }
    }
    $p.WaitForExit()
    return [pscustomobject]@{ TimedOut = $false; ExitCode = $p.ExitCode; Out = $out.Result; Err = $err.Result }
}

function Get-FirstLine([string]$text) {
    $line = @(($text -split "`r?`n") | Where-Object { $_.Trim() }) | Select-Object -First 1
    if ($line -and $line.Length -gt 200) { $line = $line.Substring(0, 200) + '...' }
    return [string]$line
}

function Test-MediaFile([IO.FileInfo]$f) {
    # Returns a list of problems: @{ Severity; Problem; Details; Duration }
    $problems = New-Object System.Collections.Generic.List[object]
    if ($f.Length -eq 0) {
        # A 0-byte file next to a real copy of the same episode/movie is a leftover: safe to delete.
        $code = [regex]::Match($f.Name, '(?i)S\d+E\d+').Value
        $siblings = @(Get-ChildItem -LiteralPath $f.DirectoryName -File -ErrorAction SilentlyContinue | Where-Object {
            $_.FullName -ne $f.FullName -and $_.Length -gt 0 -and $VideoExtensions -contains $_.Extension.ToLowerInvariant() -and
            (-not $code -or $_.Name -match ('(?i)' + [regex]::Escape($code) + '(?!\d)')) })
        if ($siblings.Count -gt 0) {
            $problems.Add(@{ Severity = 'Warning'; Problem = 'Empty leftover'; Details = "0 bytes; a real copy is next to it: $($siblings[0].Name)" })
        }
        else { $problems.Add(@{ Severity = 'Error'; Problem = 'Empty file'; Details = '0 bytes and no other copy - this title is missing' }) }
        return $problems
    }
    if (-not $ffprobe) { return $problems }

    $q = '"' + $f.FullName + '"'
    $r = Invoke-Tool $ffprobe "-v error -print_format json -show_format -show_streams $q"
    if ($r.TimedOut) {
        $problems.Add(@{ Severity = 'Error'; Problem = 'Unreadable'; Details = "ffprobe gave up after $TimeoutSeconds s" }); return $problems
    }
    $info = $null
    if ($r.Out) { try { $info = $r.Out | ConvertFrom-Json } catch { } }
    if ($r.ExitCode -ne 0 -or -not $info -or -not $info.format) {
        $problems.Add(@{ Severity = 'Error'; Problem = 'Unreadable'; Details = (Get-FirstLine $r.Err) }); return $problems
    }

    $streams  = @($info.streams)
    $video    = @($streams | Where-Object { $_.codec_type -eq 'video' -and -not ($_.disposition -and $_.disposition.attached_pic -eq 1) })
    $audio    = @($streams | Where-Object { $_.codec_type -eq 'audio' })
    $duration = 0.0
    [void][double]::TryParse([string]$info.format.duration, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$duration)

    if ($video.Count -eq 0) { $problems.Add(@{ Severity = 'Error'; Problem = 'No video stream'; Details = '' }) }
    if ($duration -le 0)    { $problems.Add(@{ Severity = 'Error'; Problem = 'No duration'; Details = 'ffprobe could not work out the length' }) }
    elseif ($video.Count -gt 0) {
        # Bits per pixel per frame, so a 240p cartoon at 120 kbps is fine but a 1080p film at 300 kbps isn't.
        $kbps = ($f.Length * 8 / 1000) / $duration
        $v0 = $video[0]
        $w = 0; $h = 0; [void][int]::TryParse([string]$v0.width, [ref]$w); [void][int]::TryParse([string]$v0.height, [ref]$h)
        $fps = 0.0
        $rate = [string]$v0.avg_frame_rate; if (-not $rate -or $rate -eq '0/0') { $rate = [string]$v0.r_frame_rate }
        if ($rate -match '^(\d+)/(\d+)$' -and [double]$Matches[2] -gt 0) { $fps = [double]$Matches[1] / [double]$Matches[2] }
        if ($fps -le 0 -or $fps -gt 120) { $fps = 24 }
        $tooSmall = $false
        # HEVC, AV1 and VP9 need about half the data of H.264 for the same picture.
        $minBpp = if (@('hevc', 'av1', 'vp9') -contains ([string]$v0.codec_name).ToLowerInvariant()) { 0.004 } else { 0.01 }
        if ($w -gt 0 -and $h -gt 0) { $tooSmall = ($kbps * 1000 / ($w * $h * $fps)) -lt $minBpp }
        else { $tooSmall = $kbps -lt 150 }
        if ($tooSmall) {
            $problems.Add(@{ Severity = 'Error'; Problem = 'Too small'; Details = ("{0:N0} kbps for {1}x{2} over {3:N0} min - probably cut off" -f $kbps, $w, $h, ($duration / 60)) })
        }
    }
    if ($audio.Count -eq 0) { $problems.Add(@{ Severity = 'Warning'; Problem = 'No audio stream'; Details = '' }) }
    # Messages that don't affect playback are ignored.
    $errLines = @(($r.Err -split "`r?`n") | Where-Object { $_.Trim() -and $_ -notmatch $harmlessRx })
    if ($errLines.Count -gt 0) {
        $errText = $errLines -join "`n"
        # A run of zeros partway through (an unfinished download that was moved anyway) or a broken header is damage, not a quirk.
        if ($errText -match '0x00 at pos [1-9]|missing mandatory atoms|broken header') {
            $problems.Add(@{ Severity = 'Error'; Problem = 'Damaged partway'; Details = (Get-FirstLine $errText) })
        }
        else { $problems.Add(@{ Severity = 'Warning'; Problem = 'Container errors'; Details = (Get-FirstLine $errText) }) }
    }

    if ($CheckLevel -eq 'Decode' -and $ffmpeg -and $video.Count -gt 0 -and $duration -gt 0) {
        $start = Invoke-Tool $ffmpeg "-hide_banner -nostdin -v error -t $DecodeSeconds -i $q -map 0:v:0 -f null -"
        $endR  = Invoke-Tool $ffmpeg "-hide_banner -nostdin -v error -sseof -$DecodeSeconds -i $q -map 0:v:0 -f null -"
        foreach ($pair in @(@('start', $start), @('end', $endR))) {
            $res = $pair[1]
            if ($res.TimedOut) { $problems.Add(@{ Severity = 'Error'; Problem = 'Decode errors'; Details = "decoding the $($pair[0]) took over $TimeoutSeconds s" }) }
            else {
                # Only problems reading the file count: messages from ffmpeg's throwaway output ("[null @ ...]",
                # e.g. timestamp warnings when decoding just a few seconds) say nothing about the file.
                $atEnd  = $pair[0] -eq 'end'
                $decErr = @(($res.Err -split "`r?`n") | Where-Object {
                    $_.Trim() -and $_ -notmatch $harmlessDecodeRx -and $_ -notmatch $harmlessRx -and -not ($atEnd -and $_ -match $seekArtifactRx) })
                if ($res.ExitCode -ne 0 -or $decErr.Count -gt 0) {
                    $msg = if ($decErr.Count -gt 0) { $decErr -join "`n" } else { $res.Err }
                    $problems.Add(@{ Severity = 'Error'; Problem = 'Decode errors'; Details = "at the $($pair[0]): " + (Get-FirstLine $msg) })
                }
            }
        }
    }
    foreach ($pr in $problems) { $pr.Duration = $duration }
    return $problems
}

# ---------------- Find files ----------------
$started = Get-Date
$stamp   = $started.ToString('yyyyMMdd_HHmmss')
[void][IO.Directory]::CreateDirectory($OutputDir)
$cachePath = Join-Path $OutputDir 'CorruptMedia_cache.csv'

$files = New-Object System.Collections.Generic.List[IO.FileInfo]
foreach ($root in $Path) {
    if (-not (Test-Path -LiteralPath $root -PathType Container)) { Write-Warning "Folder not found, skipped: '$root'"; continue }
    Write-Host "Listing $root ..."
    Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
        if ($VideoExtensions -contains $_.Extension.ToLowerInvariant() -and $_.FullName -notmatch $skipDirRx) { $files.Add($_) }
    }
}
if ($ChangedInLastDays -gt 0) {
    $since = (Get-Date).AddDays(-$ChangedInLastDays)
    # The newer of Modified and Created: a file moved to another drive (e.g. by FileBot or Radarr) keeps its
    # old Modified date but gets a new Created date.
    $files = @($files | Where-Object { $_.LastWriteTime -ge $since -or $_.CreationTime -ge $since })
}

# Cache of files that passed: Path -> "size|ticks|level"
$cache = @{}
if ($UseCache -and (Test-Path -LiteralPath $cachePath)) {
    foreach ($row in (Import-Csv -LiteralPath $cachePath)) { $cache[$row.Path] = $row.Key }
}
function Get-CacheKey([IO.FileInfo]$f) { return "{0}|{1}|{2}" -f $f.Length, $f.LastWriteTimeUtc.Ticks, $CheckLevel }
function Test-Cached([IO.FileInfo]$f) {
    if (-not $UseCache -or -not $cache.ContainsKey($f.FullName)) { return $false }
    $k = $cache[$f.FullName]
    if ($k -eq (Get-CacheKey $f)) { return $true }
    # A file that passed the Decode check also counts for a Quick run.
    return ($CheckLevel -eq 'Quick' -and $k -eq ("{0}|{1}|Decode" -f $f.Length, $f.LastWriteTimeUtc.Ticks))
}

$todo = @($files | Where-Object { -not (Test-Cached $_) })
Write-Host ("Video files: {0}. Already checked and unchanged: {1}. To check now: {2}." -f $files.Count, ($files.Count - $todo.Count), $todo.Count)

# ---------------- Check ----------------
$rows = New-Object System.Collections.Generic.List[object]
$n = 0
$finished   = $false
$reportPath = Join-Path $OutputDir "CorruptMedia_$stamp.csv"
$lastSave   = Get-Date
function Save-Cache {
    if (-not $UseCache) { return }
    $cache.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Path = $_.Key; Key = $_.Value } } |
        Export-Csv -LiteralPath $cachePath -NoTypeInformation -Encoding UTF8
}
function Save-Report {
    # Written as problems are found, so stopping the script (Ctrl+C) never loses them.
    $rows | Sort-Object @{ e = { if ($_.Severity -eq 'Error') { 0 } else { 1 } } }, Problem, Path |
        Export-Csv -LiteralPath $reportPath -NoTypeInformation -Encoding UTF8
}
try {
    foreach ($f in $todo) {
        $n++
        if ($n % 5 -eq 1 -or $n -eq $todo.Count) {
            Write-Progress -Activity 'Checking video files' -Status ("{0} of {1} - {2} problem(s) so far - {3}" -f $n, $todo.Count, $rows.Count, $f.Name) `
                -PercentComplete ([int](100 * $n / [Math]::Max(1, $todo.Count)))
        }
        try {
            $f.Refresh()
            if (-not $f.Exists) { continue }
            $problems = @(Test-MediaFile $f)
        }
        catch { $problems = @(@{ Severity = 'Error'; Problem = 'Unreadable'; Details = $_.Exception.Message; Duration = 0 }) }

        if ($problems.Count -eq 0) {
            $cache[$f.FullName] = Get-CacheKey $f
            if (((Get-Date) - $lastSave).TotalSeconds -ge 60) { Save-Cache; $lastSave = Get-Date }
            continue
        }
        if ($cache.ContainsKey($f.FullName)) { $cache.Remove($f.FullName) }
        foreach ($pr in $problems) {
            $rows.Add([pscustomobject]@{
                Severity    = $pr.Severity
                Problem     = $pr.Problem
                Details     = $pr.Details
                File        = $f.Name
                SizeMB      = [Math]::Round($f.Length / 1MB, 1)
                DurationMin = [Math]::Round(([double]$pr.Duration) / 60, 1)
                Modified    = $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm')
                Path        = $f.FullName
            })
        }
        Save-Report
    }
    $finished = $true
}
finally {
    # Runs when the check ends, and also when it's stopped with Ctrl+C.
    Write-Progress -Activity 'Checking video files' -Completed
    Save-Cache
    Save-Report
    if (-not $finished) {
        Write-Warning ("Stopped after {0} of {1} file(s). Problems found so far are in {2}; files that passed are remembered, so the next run carries on." -f $n, $todo.Count, $reportPath)
    }
}

# ---------------- Report ----------------

$errFiles  = @($rows | Where-Object Severity -eq 'Error' | Select-Object -ExpandProperty Path -Unique).Count
$warnFiles = @($rows | Where-Object Severity -eq 'Warning' | Select-Object -ExpandProperty Path -Unique).Count
Write-Host ''
Write-Host '================ Corrupt media check ================' -ForegroundColor Cyan
Write-Host ("Checked now      : {0} file(s) ({1} check)" -f $n, $CheckLevel)
Write-Host ("Errors           : {0} file(s)" -f $errFiles) -ForegroundColor $(if ($errFiles) { 'Red' } else { 'Green' })
Write-Host ("Warnings         : {0} file(s)" -f $warnFiles) -ForegroundColor $(if ($warnFiles) { 'Yellow' } else { 'Green' })
$rows | Group-Object Problem | Sort-Object Count -Descending | ForEach-Object { Write-Host ("  {0,-18} {1,6}" -f $_.Name, $_.Count) }
Write-Host ("Report           : {0}" -f $reportPath)
Write-Host ("Elapsed          : {0:hh\:mm\:ss}" -f ((Get-Date) - $started))
