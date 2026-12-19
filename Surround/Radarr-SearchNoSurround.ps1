<#
  Radarr-SearchNoSurround.ps1
  Takes the Plex_NoSurround.csv made by Plex-FindNoSurround.ps1, finds those movies in Radarr,
  and (only when you add -Search) tells Radarr to search for a better copy of each one.

  Step 1 - preview only (changes nothing):
      powershell -ExecutionPolicy Bypass -File .\Radarr-SearchNoSurround.ps1
  Step 2 - actually start the searches (or set $Search = $true below):
      powershell -ExecutionPolicy Bypass -File .\Radarr-SearchNoSurround.ps1 -Search

  Settings (CONFIGURATION block below; each can also be passed on the command line):
      $RadarrUrl       your Radarr address
      $RadarrApiKey    found automatically from Radarr's config.xml; set it only if that fails
      $Csv             the report (default: Reports\Plex_NoSurround.csv next to this script)

  NOTE: Radarr only grabs a new copy if your quality profile rates it higher than the file you have.
  Add Custom Formats in Radarr that score surround audio (DD, DD+, TrueHD, DTS) higher, or it won't upgrade.
#>
param(
    # ================= CONFIGURATION: change these for your server =================

    # Radarr address and API key. Leave the key empty to read it from config.xml in Radarr's data folder.
    [Alias('Radarr')][string]$RadarrUrl    = 'http://localhost:7878',
    [Alias('ApiKey')][string]$RadarrApiKey = '',
    [string]$RadarrDataDir                 = (Join-Path $env:ProgramData 'Radarr'),

    # The report made by Plex-FindNoSurround.ps1.
    [string]$Csv     = (Join-Path (Join-Path $PSScriptRoot 'Reports') 'Plex_NoSurround.csv'),

    # Only search for the first N movies, e.g. 20, to try it out on a few first. 0 = no limit.
    # Also works as -First 20 on the command line.
    [Alias('First')][int]$Limit = 0,

    # $true = tell Radarr to search for better copies. $false = preview only, change nothing.
    [switch]$Search  = $false

    # ===============================================================================
)
$ErrorActionPreference = "Stop"
$Radarr = $RadarrUrl.TrimEnd('/')
$ApiKey = $RadarrApiKey

if (-not (Test-Path $Csv)) { Write-Host "Can't find $Csv - run Plex-FindNoSurround.ps1 first." -ForegroundColor Red; exit 1 }

# Radarr on Windows keeps its API key here - read it automatically
if (-not $ApiKey) {
    foreach ($cfg in @((Join-Path $RadarrDataDir "config.xml"), "$env:LOCALAPPDATA\Radarr\config.xml")) {
        if (Test-Path -LiteralPath $cfg) { $ApiKey = ([xml](Get-Content $cfg -Raw)).Config.ApiKey; break }
    }
}
if (-not $ApiKey) { Write-Host "Couldn't find your Radarr API key. Set `$RadarrApiKey at the top of $PSCommandPath (Radarr > Settings > General)." -ForegroundColor Red; exit 1 }
$headers = @{ "X-Api-Key" = $ApiKey }

function Norm([string]$s) { return (($s.ToLower()) -replace "[^a-z0-9]", "") }

Write-Host "Loading movies from Radarr..." -ForegroundColor Cyan
# Windows PowerShell 5.1 returns a JSON array as ONE object; assigning it first and then @() unrolls it.
$response = Invoke-RestMethod -UseBasicParsing -Uri "$Radarr/api/v3/movie" -Headers $headers
$movies = @($response)

$byTitle = @{}; $byFile = @{}; $byFolder = @{}; $byFolderName = @{}; $sharedFolderName = @{}
foreach ($m in $movies) {
    $byTitle["$(Norm $m.title)|$($m.year)"] = $m
    if ($m.originalTitle) { $byTitle["$(Norm $m.originalTitle)|$($m.year)"] = $m }
    if ($m.path) {
        $byFolder[$m.path.TrimEnd('\').ToLower()] = $m
        # Folder name alone, so a copy in another library (e.g. a 4K folder Radarr doesn't manage) still matches
        $fname = Norm (Split-Path $m.path.TrimEnd('\') -Leaf)
        if ($fname) {
            if ($byFolderName.ContainsKey($fname) -and $byFolderName[$fname].id -ne $m.id) { $sharedFolderName[$fname] = $true }
            else { $byFolderName[$fname] = $m }
        }
    }
    if ($m.hasFile -and $m.movieFile.path) { $byFile[$m.movieFile.path.ToLower()] = $m }
}

$matched = @{}; $matchedTitles = @{}; $notFound = @()
foreach ($row in (Import-Csv $Csv)) {
    if ($row.Title -match " S\d+E\d+ ") { continue }          # TV episode - that's Sonarr, not Radarr
    $m = $null
    $file = ([string]$row.File).ToLower()
    if ($file -and $byFile.ContainsKey($file)) { $m = $byFile[$file] }
    if (-not $m -and $file) {
        $folder = (Split-Path $file -Parent).TrimEnd('\')
        if ($byFolder.ContainsKey($folder)) { $m = $byFolder[$folder] }
    }
    if (-not $m -and $file) {
        $fname = Norm (Split-Path (Split-Path $file -Parent) -Leaf)
        if ($fname -and $byFolderName.ContainsKey($fname) -and -not $sharedFolderName.ContainsKey($fname)) { $m = $byFolderName[$fname] }
    }
    if (-not $m -and $row.Title -match '^(.*) \((\d{4})\)$') {
        $key = "$(Norm $Matches[1])|$($Matches[2])"
        if ($byTitle.ContainsKey($key)) { $m = $byTitle[$key] }
    }
    if ($m) {
        $matchedTitles[$row.Title] = $true
        if (-not $matched.ContainsKey($m.id)) {
            $matched[$m.id] = [pscustomobject]@{ Id = $m.id; Movie = "$($m.title) ($($m.year))"; Monitored = $m.monitored; Problem = $row.Problem }
        }
    } else { $notFound += $row.Title }
}
# A movie with one copy matched (e.g. the 1080p) isn't "not found" because another copy (e.g. the 4K) wasn't
$notFound = @($notFound | Where-Object { -not $matchedTitles.ContainsKey($_) } | Sort-Object -Unique)

$list = @($matched.Values | Sort-Object Movie)
Write-Host ""
Write-Host "Found $($list.Count) of the movies in Radarr:" -ForegroundColor Green
$list | Format-Table Movie, Problem, Monitored -AutoSize | Out-String -Width 200 | Write-Host

$unmon = @($list | Where-Object { -not $_.Monitored })
if ($unmon.Count) { Write-Host "$($unmon.Count) of these are UNMONITORED in Radarr - Radarr may skip them. Turn monitoring on for them first." -ForegroundColor Yellow }
if ($notFound.Count) {
    Write-Host "$($notFound.Count) movies weren't found in Radarr (not added there, or the name differs):" -ForegroundColor Yellow
    $notFound | ForEach-Object { Write-Host "  $_" }
}

$toSearch = $list
if ($Limit -gt 0 -and $list.Count -gt $Limit) {
    $toSearch = @($list | Select-Object -First $Limit)
    Write-Host "`$Limit is $Limit, so only the first $Limit movies above will be searched for." -ForegroundColor Yellow
}

if (-not $Search) {
    Write-Host ""
    Write-Host "Preview only - nothing was changed. Re-run with -Search to start the searches." -ForegroundColor Cyan
    exit 0
}

$ids = @($toSearch | ForEach-Object { $_.Id })
for ($i = 0; $i -lt $ids.Count; $i += 50) {
    $batch = $ids[$i..([Math]::Min($i + 49, $ids.Count - 1))]
    $body = @{ name = "MoviesSearch"; movieIds = @($batch) } | ConvertTo-Json -Compress
    Invoke-RestMethod -UseBasicParsing -Method Post -Uri "$Radarr/api/v3/command" -Headers $headers -ContentType "application/json" -Body $body | Out-Null
}
Write-Host ""
Write-Host "Asked Radarr to search for $($ids.Count) movies. Watch progress in Radarr > Activity / System > Tasks." -ForegroundColor Green
