<#
  Moves finished downloads into the folder Radarr / Sonarr already has for that
  movie or series, renaming them with FileBot on the way.

  For each item in the download folder it asks Radarr/Sonarr "what is this?"
  (their /parse endpoint), takes that movie's or series' library path as the
  FileBot output folder, pins FileBot to the same TMDB id so both agree on the
  match, then tells Radarr/Sonarr to rescan so the new file shows up.

  Items Radarr/Sonarr don't recognise are left where they are.

  Usage:
    Filebot-Arr.ps1                         # Movies, then TV (no input needed)
    Filebot-Arr.ps1 -Mode Movies            # every item in the Movies download folder
    Filebot-Arr.ps1 -Mode TV                # every item in the TV download folder
    Filebot-Arr.ps1 -Mode TV -Path "D:\Downloads\TV\Some.Show.S01"   # one item
    add -Test to see what would happen without moving anything

  Setup:
    Change the values in the CONFIGURATION section of the param() block below
    to match your server, or pass any of them on the command line, e.g.
      Filebot-Arr.ps1 -Mode Movies -MoviesDownloads "D:\Torrents\Movies"
#>
param(
    # Which downloads to process: Movies, TV, or Both (the default when nothing is given).
    [ValidateSet('Both', 'Movies', 'TV')][string]$Mode = 'Both',
    [string]$Path,
    [switch]$Test,

    # ================= CONFIGURATION: change these for your server =================

    # Folders your download client puts finished movies and TV episodes in.
    [string]$MoviesDownloads = 'E:\Downloads\Movies',
    [string]$TVDownloads     = 'E:\Downloads\TV',

    # Where FileBot is installed.
    [string]$FileBotPath     = 'C:\Program Files\FileBot\filebot.exe',

    # Radarr and Sonarr addresses.
    [string]$RadarrUrl       = 'http://localhost:7878',
    [string]$SonarrUrl       = 'http://localhost:8989',

    # API keys. Leave empty to read them from each app's config.xml (below).
    # Don't commit real keys to a public repo.
    [string]$RadarrApiKey    = '',
    [string]$SonarrApiKey    = '',

    # Radarr's and Sonarr's data folders, used to find config.xml when the key above is empty.
    [string]$RadarrDataDir   = (Join-Path $env:ProgramData 'Radarr'),
    [string]$SonarrDataDir   = (Join-Path $env:ProgramData 'Sonarr'),

    # Files changed within this many minutes are reported as possibly unfinished. They are still
    # moved: this only reports, so it works with any download client and setup.
    [int]$RecentMinutes      = 10,

    # Full path to ffprobe.exe (from FFmpeg), used only to compare a file's real resolution with its
    # release name. Empty = look for it on PATH; the check is skipped if it isn't found.
    [string]$FFprobePath     = '',

    # Each run writes everything shown on screen to a dated log here (Filebot-Arr_<date>_<time>.log).
    # Empty = no log.
    [string]$LogFolder       = (Join-Path $PSScriptRoot 'Logs'),

    # Logs older than this many days are deleted from $LogFolder. 0 = keep them all.
    [int]$KeepLogDays        = 30,

    # ===============================================================================

    # Used internally when one run starts the Movies and TV passes, so they share one log.
    [switch]$NoLog
)
$ErrorActionPreference = 'Stop'

# ---------------- Log ----------------
$logPath = $null
if ($LogFolder -and -not $NoLog) {
    try {
        [void][IO.Directory]::CreateDirectory($LogFolder)
        if ($KeepLogDays -gt 0) {
            Get-ChildItem -LiteralPath $LogFolder -Filter 'Filebot-Arr_*.log' -File -ErrorAction SilentlyContinue |
                Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-$KeepLogDays) } | Remove-Item -Force -ErrorAction SilentlyContinue
        }
        $logPath = Join-Path $LogFolder ('Filebot-Arr_{0:yyyyMMdd_HHmmss}.log' -f (Get-Date))
        Start-Transcript -LiteralPath $logPath | Out-Null
    }
    catch { Write-Warning "Couldn't start the log in '$LogFolder': $($_.Exception.Message)"; $logPath = $null }
}
function Stop-Log {
    if ($script:logPath) {
        Write-Host "Log: $script:logPath"
        try { Stop-Transcript | Out-Null } catch { }
        $script:logPath = $null
    }
}
function Exit-Script([int]$Code) { Stop-Log; exit $Code }
# If the script stops on an error, still close the log.
trap { Stop-Log; break }

# No -Mode: run the Movies pass, then the TV pass, with the same settings.
if ($Mode -eq 'Both') {
    if ($Path) { throw '-Path needs -Mode Movies or -Mode TV.' }
    $failed = 0
    foreach ($m in 'Movies', 'TV') {
        Write-Host "########## $m ##########" -ForegroundColor Cyan
        $passArgs = @{}
        foreach ($k in $PSBoundParameters.Keys) { $passArgs[$k] = $PSBoundParameters[$k] }
        $passArgs['Mode'] = $m
        $passArgs['NoLog'] = $true
        try {
            & $PSCommandPath @passArgs
            $failed += [int]$LASTEXITCODE
        }
        catch { Write-Warning "$m pass stopped: $($_.Exception.Message)"; $failed++ }
    }
    Exit-Script $failed
}

$FileBot  = $FileBotPath
$VideoExt = '.mkv', '.mp4', '.avi', '.m4v', '.mov', '.wmv', '.ts', '.m2ts'

$Settings = @{
    Movies = @{
        App       = 'Radarr'
        Url       = $RadarrUrl.TrimEnd('/')
        ApiKey    = $RadarrApiKey
        DataDir   = $RadarrDataDir
        Downloads = $MoviesDownloads
        Db        = 'TheMovieDB'
        IdField   = 'tmdbId'
        # relative to the movie's folder in Radarr
        Format    = '{n} ({y}) - [{vf} {vs} {acf}]'
    }
    TV = @{
        App       = 'Sonarr'
        Url       = $SonarrUrl.TrimEnd('/')
        ApiKey    = $SonarrApiKey
        DataDir   = $SonarrDataDir
        Downloads = $TVDownloads
        # TheTVDB, because Sonarr numbers seasons/episodes the TVDB way. With
        # TheMovieDB::TV, shows like Bleach, One Piece and The Kitchen get
        # different numbers and FileBot overwrites the wrong episodes.
        Db        = 'TheTVDB'
        IdField   = 'tvdbId'
        # relative to the series' folder in Sonarr
        # Tag is e.g. [1080p-WEB-x264]; any part FileBot can't read is left out.
        Format    = '{''Season ''+s}\{n} - {s00e00} - {t} {def x = allOf{vf}{vs}{vc}; x ? ''['' + x.join(''-'') + '']'' : ''''}'
    }
}
$cfg = $Settings[$Mode]

if (-not $cfg.ApiKey) {
    try { $cfg.ApiKey = ([xml](Get-Content (Join-Path $cfg.DataDir 'config.xml') -Raw)).Config.ApiKey } catch { }
}
if (-not $cfg.ApiKey) {
    throw "No $($cfg.App) API key. Set -$($cfg.App)ApiKey at the top of $PSCommandPath ($($cfg.App) > Settings > General), or point -$($cfg.App)DataDir at the folder holding its config.xml."
}
if (-not (Test-Path -LiteralPath $FileBot -PathType Leaf)) {
    throw "FileBot not found at '$FileBot'. Set -FileBotPath at the top of $PSCommandPath."
}
if (-not $Path -and -not (Test-Path -LiteralPath $cfg.Downloads -PathType Container)) {
    throw "Download folder '$($cfg.Downloads)' not found. Set -$($Mode)Downloads at the top of $PSCommandPath."
}

function Invoke-Arr([string]$Method, [string]$Endpoint, $Body) {
    $p = @{
        Method      = $Method
        Uri         = "$($cfg.Url)/api/v3/$Endpoint"
        Headers     = @{ 'X-Api-Key' = $cfg.ApiKey }
        ContentType = 'application/json'
    }
    if ($Body) { $p.Body = $Body | ConvertTo-Json -Compress }
    Invoke-RestMethod @p
}

# Returns the Radarr movie / Sonarr series a release name belongs to, or $null.
function Find-LibraryItem([string]$Title) {
    $r = Invoke-Arr GET ('parse?title=' + [uri]::EscapeDataString($Title))
    if ($Mode -eq 'Movies') { $r.movie } else { $r.series }
}

# One FileBot run per movie/series, with every input that belongs to it.
$jobs = [ordered]@{}
function Add-Job($Target, [string]$InputPath) {
    $key = "id$($Target.id)"   # string key: an int would index the ordered dict by position
    if (-not $jobs.Contains($key)) { $jobs[$key] = @{ Target = $Target; Inputs = @() } }
    $jobs[$key].Inputs += $InputPath
}

$SubExt   = '.srt', '.ass', '.ssa', '.sub', '.idx', '.sup'
# Bonus material would otherwise be renamed onto the main file's name.
$JunkPath = '(?i)\b(sample|extras?|featurettes?|behind.the.scenes|deleted.scenes?|trailers?|bonus)\b'

# The video files in a download that should go to the library.
function Get-Videos($item) {
    if (-not $item.PSIsContainer) {
        if ($VideoExt -contains $item.Extension.ToLower()) { return , $item } else { return @() }
    }
    $v = @(Get-ChildItem -LiteralPath $item.FullName -Recurse -File | Where-Object {
            $VideoExt -contains $_.Extension.ToLower() -and
            $_.FullName.Substring($item.FullName.Length) -notmatch $JunkPath })
    # A movie download is one film: keep only the biggest video.
    if ($Mode -eq 'Movies' -and $v.Count -gt 1) { $v = @($v | Sort-Object Length -Descending | Select-Object -First 1) }
    $v
}

function Get-Subs($item) {
    if (-not $item.PSIsContainer) { return @() }
    @(Get-ChildItem -LiteralPath $item.FullName -Recurse -File |
        Where-Object { $SubExt -contains $_.Extension.ToLower() })
}

# Signs that a download may not be finished. Reported only - nothing is skipped because of them.
$PartialExt = '.!ut', '.!qb', '.part', '.partial', '.crdownload', '.bc!', '.tmp'
$unfinished = New-Object System.Collections.Generic.List[object]
function Test-Unfinished($item, $file) {
    $why = @()
    $file.Refresh()
    if ($file.Length -eq 0) { $why += '0 bytes' }
    $age = ((Get-Date) - $file.LastWriteTime).TotalMinutes
    if ($RecentMinutes -gt 0 -and $age -ge 0 -and $age -lt $RecentMinutes) { $why += ('changed {0:N0} min ago' -f $age) }
    # Opening for reading while refusing other writers fails only if a program is still writing to it.
    try { $s = [IO.File]::Open($file.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read); $s.Close() }
    catch { $why += 'still open for writing in another program' }
    if ($item.PSIsContainer) {
        $parts = @(Get-ChildItem -LiteralPath $item.FullName -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $PartialExt -contains $_.Extension.ToLower() })
        if ($parts.Count -gt 0) { $why += "download folder still has $($parts.Count) partial file(s) ($($parts[0].Name))" }
    }
    if ($why.Count -gt 0) {
        $verb = if ($Test) { 'would be moved' } else { 'moved anyway' }
        Write-Warning "Possibly unfinished ($verb): $($file.Name) - $($why -join '; ')"
        $unfinished.Add([pscustomobject]@{ File = $file.FullName; Reasons = ($why -join '; ') })
    }
}
# Signs of a fake release (a "readme" video, a bundled program, a video that isn't what its name says).
# Also reported only - nothing is skipped because of them.
$ProgramExt = '.exe', '.scr', '.lnk', '.bat', '.cmd', '.com', '.msi', '.vbs', '.js', '.ps1', '.pif'
$suspicious = New-Object System.Collections.Generic.List[object]
$ffprobe = $null
if ($FFprobePath) { if (Test-Path -LiteralPath $FFprobePath -PathType Leaf) { $ffprobe = $FFprobePath } }
else {
    $cmd = Get-Command ffprobe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { $ffprobe = $cmd.Source }
    elseif ($env:LOCALAPPDATA -and (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffprobe.exe'))) {
        $ffprobe = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffprobe.exe'
    }
}
function Get-ResolutionTier([int]$Height) {
    if ($Height -ge 1600) { return 2160 }; if ($Height -ge 900) { return 1080 }; if ($Height -ge 650) { return 720 }; return 480
}
function Test-Suspicious($item, $file) {
    $why = @()
    $base = [IO.Path]::GetFileNameWithoutExtension($file.Name)
    $rel  = if ($item.PSIsContainer) { $file.FullName.Substring($item.FullName.Length) } else { $file.Name }
    if ($base -match '(?i)^(read[ ._-]?me|password|codec|setup|install)$' -or $rel -match '(?i)[\\/]read[ ._-]?me[\\/]') {
        $why += "video is named '$($file.Name)', typical of fake releases"
    }
    if ($item.PSIsContainer) {
        $progs = @(Get-ChildItem -LiteralPath $item.FullName -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object { $ProgramExt -contains $_.Extension.ToLower() })
        if ($progs.Count -gt 0) { $why += "download includes a program or shortcut ($($progs[0].Name)) - don't run it" }
    }
    if ($file.Length -gt 0 -and $file.Length -lt 25MB) { $why += ('only {0:N1} MB, too small for a movie or episode' -f ($file.Length / 1MB)) }
    # Release name says 720p/1080p/2160p, but the file is something else.
    $named = [regex]::Match("$($item.Name) $($file.Name)", '(?i)\b(2160|1080|720|576|480)p\b')
    if ($ffprobe -and $named.Success -and $file.Length -gt 0) {
        try {
            $wh = (& $ffprobe -v error -select_streams v:0 -show_entries stream=width,height -of csv=p=0 $file.FullName 2>$null | Select-Object -First 1)
            if ($wh -match '^(\d+),(\d+)') {
                $h = [Math]::Max([int]$Matches[2], [int]([int]$Matches[1] * 9 / 16))
                $namedTier = Get-ResolutionTier ([int]$named.Groups[1].Value)
                $realTier  = Get-ResolutionTier $h
                if ($namedTier -ne $realTier) { $why += "name says $($named.Groups[1].Value)p but the video is $($Matches[1])x$($Matches[2])" }
            }
        } catch { }
    }
    if ($why.Count -gt 0) {
        $verb = if ($Test) { 'would be moved' } else { 'moved anyway' }
        Write-Warning "Suspicious ($verb): $($file.Name) - $($why -join '; ')"
        $suspicious.Add([pscustomobject]@{ File = $file.FullName; Reasons = ($why -join '; ') })
    }
}

function Write-UnfinishedSummary {
    $verb = if ($Test) { 'would be moved' } else { 'were moved' }
    if ($unfinished.Count -gt 0) {
        Write-Host ''
        Write-Host ("Possibly unfinished files: {0} ({1} as usual; check them, e.g. with Find-CorruptMedia.ps1)" -f $unfinished.Count, $verb) -ForegroundColor Yellow
        foreach ($u in $unfinished) { Write-Host ("  {0}`n      {1}" -f $u.File, $u.Reasons) -ForegroundColor Yellow }
    }
    if ($suspicious.Count -gt 0) {
        Write-Host ''
        Write-Host ("Suspicious files, possibly fake releases: {0} ({1} as usual; check them before playing, and don't run any program in the download)" -f $suspicious.Count, $verb) -ForegroundColor Yellow
        foreach ($u in $suspicious) { Write-Host ("  {0}`n      {1}" -f $u.File, $u.Reasons) -ForegroundColor Yellow }
    }
}

$items = if ($Path) { Get-Item -LiteralPath $Path } else { Get-ChildItem -LiteralPath $cfg.Downloads }

foreach ($item in $items) {
    $videos = @(Get-Videos $item)
    if ($videos.Count -eq 0) {
        if ($item.PSIsContainer) { Write-Warning "No video yet, skipped: $($item.Name)" }
        continue   # stray .meta/.txt files etc.
    }
    $match = Find-LibraryItem $item.Name
    if ($match) {
        Write-Host "[$($cfg.App)] $($item.Name) -> $($match.title)"
        foreach ($v in $videos) { Test-Unfinished $item $v; Test-Suspicious $item $v }
        foreach ($f in @($videos) + @(Get-Subs $item)) { Add-Job $match $f.FullName }
        continue
    }
    # Release name didn't match: try each video on its own.
    $found = $false
    foreach ($v in $videos) {
        $m = Find-LibraryItem $v.Name
        if ($m) { Test-Unfinished $item $v; Test-Suspicious $item $v; Add-Job $m $v.FullName; $found = $true; Write-Host "[$($cfg.App)] $($v.Name) -> $($m.title)" }
    }
    if (-not $found) { Write-Warning "Not in $($cfg.App), skipped: $($item.Name)" }
}

if ($jobs.Count -eq 0) { Write-Host 'Nothing to move.'; Write-UnfinishedSummary; Exit-Script 0 }

$failed = 0
foreach ($job in $jobs.Values) {
    $t = $job.Target
    $id    = $t.($cfg.IdField)
    $query = if ($id) { "$id" } else { $t.title }
    Write-Host ''
    # Radarr/Sonarr sometimes store a folder with a trailing \. Passed to FileBot, "...\" reads as an escaped
    # quote and merges --output with the next argument, so trim it (but keep a bare drive root like D:\).
    $outDir = ([string]$t.path).TrimEnd('\', '/')
    if ($outDir -match '^[A-Za-z]:$') { $outDir += '\.' }
    Write-Host "=== $($t.title) -> $outDir"

    $fbArgs = @('-rename', '-r') + $job.Inputs + @(
        '--db', $cfg.Db, '--q', $query, '-non-strict',
        '--action', $(if ($Test) { 'test' } else { 'move' }),
        '--conflict', 'auto',
        '--output', $outDir,
        '--format', $cfg.Format)
    # Through PowerShell, so FileBot's output also goes into the log. Its error output shouldn't stop the script.
    $ErrorActionPreference = 'Continue'
    & $FileBot @fbArgs 2>&1 | ForEach-Object { if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" } } | Out-Host
    $fbExit = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($Test) { continue }   # FileBot exits 1 for --action test even when fine
    if ($fbExit -ne 0) { $failed++; continue }

    if ($Mode -eq 'Movies') { $cmd = @{ name = 'RefreshMovie'; movieIds = @($t.id) } }
    else                    { $cmd = @{ name = 'RefreshSeries'; seriesId = $t.id } }
    try { Invoke-Arr POST command $cmd | Out-Null }
    catch { Write-Warning "Moved, but couldn't ask $($cfg.App) to rescan: $_" }
}
Write-UnfinishedSummary
Exit-Script $failed
