<#
  Moves finished downloads into the folder Radarr / Sonarr already has for that
  movie or series, renaming them with FileBot on the way.

  For each item in the download folder it asks Radarr/Sonarr "what is this?"
  (their /parse endpoint), takes that movie's or series' library path as the
  FileBot output folder, pins FileBot to the same TMDB id so both agree on the
  match, then tells Radarr/Sonarr to rescan so the new file shows up.

  Items Radarr/Sonarr don't recognise are left where they are.

  Usage:
    Filebot-Arr.ps1 -Mode Movies            # every item in the Movies download folder
    Filebot-Arr.ps1 -Mode TV                # every item in the TV download folder
    Filebot-Arr.ps1 -Mode TV -Path "E:\Downloads\TV\Some.Show.S01"   # one item
    add -Test to see what would happen without moving anything
#>
param(
    [Parameter(Mandatory)][ValidateSet('Movies', 'TV')][string]$Mode,
    [string]$Path,
    [switch]$Test
)
$ErrorActionPreference = 'Stop'

$FileBot  = 'C:\Program Files\FileBot\filebot.exe'
$VideoExt = '.mkv', '.mp4', '.avi', '.m4v', '.mov', '.wmv', '.ts', '.m2ts'

# ApiKey: leave empty to read it from C:\ProgramData\<App>\config.xml
$Settings = @{
    Movies = @{
        App       = 'Radarr'
        Url       = 'http://localhost:7878'
        ApiKey    = ''
        Downloads = 'E:\Downloads\Movies'
        Db        = 'TheMovieDB'
        IdField   = 'tmdbId'
        # relative to the movie's folder in Radarr
        Format    = '{n} ({y}) - [{vf} {vs} {acf}]'
    }
    TV = @{
        App       = 'Sonarr'
        Url       = 'http://localhost:8989'
        ApiKey    = ''
        Downloads = 'E:\Downloads\TV'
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
    try { $cfg.ApiKey = ([xml](Get-Content "C:\ProgramData\$($cfg.App)\config.xml" -Raw)).Config.ApiKey } catch { }
}
if (-not $cfg.ApiKey) {
    throw "No $($cfg.App) API key. Paste it into ApiKey at the top of $PSCommandPath ($($cfg.App) > Settings > General)."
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
        foreach ($f in @($videos) + @(Get-Subs $item)) { Add-Job $match $f.FullName }
        continue
    }
    # Release name didn't match: try each video on its own.
    $found = $false
    foreach ($v in $videos) {
        $m = Find-LibraryItem $v.Name
        if ($m) { Add-Job $m $v.FullName; $found = $true; Write-Host "[$($cfg.App)] $($v.Name) -> $($m.title)" }
    }
    if (-not $found) { Write-Warning "Not in $($cfg.App), skipped: $($item.Name)" }
}

if ($jobs.Count -eq 0) { Write-Host 'Nothing to move.'; exit 0 }

$failed = 0
foreach ($job in $jobs.Values) {
    $t = $job.Target
    $id    = $t.($cfg.IdField)
    $query = if ($id) { "$id" } else { $t.title }
    Write-Host ''
    Write-Host "=== $($t.title) -> $($t.path)"

    $fbArgs = @('-rename', '-r') + $job.Inputs + @(
        '--db', $cfg.Db, '--q', $query, '-non-strict',
        '--action', $(if ($Test) { 'test' } else { 'move' }),
        '--conflict', 'auto',
        '--output', $t.path,
        '--format', $cfg.Format)
    & $FileBot @fbArgs
    if ($Test) { continue }   # FileBot exits 1 for --action test even when fine
    if ($LASTEXITCODE -ne 0) { $failed++; continue }

    if ($Mode -eq 'Movies') { $cmd = @{ name = 'RefreshMovie'; movieIds = @($t.id) } }
    else                    { $cmd = @{ name = 'RefreshSeries'; seriesId = $t.id } }
    try { Invoke-Arr POST command $cmd | Out-Null }
    catch { Write-Warning "Moved, but couldn't ask $($cfg.App) to rescan: $_" }
}
exit $failed
