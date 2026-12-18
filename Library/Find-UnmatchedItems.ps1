#Requires -Version 5.1
<#
.SYNOPSIS
    Finds movies and shows that Plex hasn't matched, or has probably matched to the wrong
    title. NOTHING IS CHANGED - it only writes a report.

.DESCRIPTION
    Each movie and show in Plex is checked for:

        High    Unmatched in Plex          Plex has no online match for it
        High    Plex and Radarr/Sonarr     the same folder is a different movie/show in Radarr or
                disagree                   Sonarr (different TMDb/IMDb/TVDb ID)
        High    Folder ID tag differs      the folder name has an ID tag ({tmdb-123}, {imdb-tt123},
                                           {tvdb-123}) that isn't the ID Plex matched
        Medium  Year differs from folder   e.g. folder "Dune (2021)" but Plex says 1984
        Medium  Title differs from folder  the folder name and Plex title don't resemble each other
                                           (only checked when Radarr/Sonarr can't confirm the match)
        Low     Legacy Plex agent          matched with an old agent; Plex's current agents are
                                           more reliable
        Low     No IMDb/TMDb/TVDb IDs      matched, but without IDs other apps can use

    Each row says how to fix it in Plex. Radarr and Sonarr are optional: an app whose API key
    can't be found is skipped.

    All settings are in the CONFIGURATION block below. Anything left empty is found
    automatically, so the script runs with no input.

.EXAMPLE
    .\Find-UnmatchedItems.ps1
#>
[CmdletBinding()]
param(
    # ================= CONFIGURATION: change these for your server =================

    # Plex address and token. Leave the token empty to read it from the registry
    # (works when this runs on the Plex server as the Windows user that runs Plex).
    [string]$PlexUrl        = 'http://localhost:32400',
    [string]$PlexToken      = '',

    # Radarr and Sonarr addresses and API keys. Leave a key empty to read it from that
    # app's config.xml in its data folder. An app whose key can't be found is skipped.
    [string]$RadarrUrl      = 'http://localhost:7878',
    [string]$RadarrApiKey   = '',
    [string]$RadarrDataDir  = (Join-Path $env:ProgramData 'Radarr'),
    [string]$SonarrUrl      = 'http://localhost:8989',
    [string]$SonarrApiKey   = '',
    [string]$SonarrDataDir  = (Join-Path $env:ProgramData 'Sonarr'),

    # Only needed when Radarr/Sonarr see your media under different paths than Plex (Docker, NAS).
    # Maps their path prefix to Plex's, e.g. @{ '/movies' = 'E:\Movies'; '/tv' = 'E:\TV' }
    [hashtable]$ArrPathMap  = @{},

    # Only check these Plex libraries (names as shown in Plex). Empty = all movie and TV libraries.
    [string[]]$Library      = @(),

    # Years this far apart still count as the same (release dates differ between countries).
    [int]$YearTolerance     = 1,

    # Compare Plex titles and years with folder names.
    [bool]$CheckFolderNames = $true,

    # Report items matched with Plex's old agents.
    [bool]$FlagLegacyAgents = $true,

    # Where the report is written.
    [string]$OutputDir      = (Join-Path $PSScriptRoot 'Reports')

    # ===============================================================================
)

$ErrorActionPreference = 'Stop'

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
if (-not $PlexToken) {
    throw "No Plex token found. Set `$PlexToken at the top of $PSCommandPath (Plex Web > any item > ... > Get Info > View XML: X-Plex-Token in the address bar)."
}

# ---------------- Helpers ----------------
function Invoke-Plex([string]$rel) {
    # XML, not JSON: Plex JSON can hold both "guid" and "Guid", which Windows PowerShell can't parse.
    $sep = '?'; if ($rel.Contains('?')) { $sep = '&' }
    $r = Invoke-RestMethod -UseBasicParsing -TimeoutSec 600 -Uri ($PlexUrl.TrimEnd('/') + $rel + $sep + 'X-Plex-Token=' + [uri]::EscapeDataString($PlexToken))
    if ($r -is [string]) { $r = [xml]$r }
    return $r
}
function Invoke-Arr([string]$base, [string]$key, [string]$endpoint) {
    return Invoke-RestMethod -UseBasicParsing -TimeoutSec 600 -Uri ($base.TrimEnd('/') + '/api/v3/' + $endpoint) -Headers @{ 'X-Api-Key' = $key }
}
function Get-PathKey([string]$p) {
    if (-not $p) { return '' }
    return ($p -replace '/', '\').TrimEnd('\').ToLowerInvariant()
}
function Convert-ArrPath([string]$p) {
    # Radarr/Sonarr path -> the path Plex sees, using $ArrPathMap (longest prefix first).
    if (-not $p) { return $p }
    foreach ($k in ($ArrPathMap.Keys | Sort-Object { ([string]$_).Length } -Descending)) {
        $from = ([string]$k).TrimEnd('/', '\')
        $norm = $p -replace '/', '\'; $nfrom = $from -replace '/', '\'
        if ($norm.StartsWith($nfrom, [StringComparison]::OrdinalIgnoreCase) -and ($norm.Length -eq $nfrom.Length -or $norm[$nfrom.Length] -eq '\')) {
            return ([string]$ArrPathMap[$k]).TrimEnd('/', '\') + ($norm.Substring($nfrom.Length))
        }
    }
    return $p
}
function Get-Parent([string]$p) {
    $t = $p.TrimEnd('/', '\')
    $i = [Math]::Max($t.LastIndexOf('\'), $t.LastIndexOf('/'))
    if ($i -le 0) { return $t }
    if ($i -eq 2 -and $t[1] -eq ':') { return $t.Substring(0, 3) }
    return $t.Substring(0, $i)
}
function Get-Leaf([string]$p) {
    $t = $p.TrimEnd('/', '\')
    $i = [Math]::Max($t.LastIndexOf('\'), $t.LastIndexOf('/'))
    return $t.Substring($i + 1)
}
function Get-IdsFromGuids([string[]]$guids) {
    $r = @{ imdb = ''; tmdb = ''; tvdb = '' }
    foreach ($g in $guids) {
        if (-not $g) { continue }
        if     ($g -match '(?:^imdb|agents\.imdb)://(tt\d+)')     { $r.imdb = $Matches[1] }
        elseif ($g -match '(?:^tmdb|agents\.themoviedb)://(\d+)') { $r.tmdb = $Matches[1] }
        elseif ($g -match '(?:^tvdb|agents\.thetvdb)://(\d+)')    { $r.tvdb = $Matches[1] }
    }
    return $r
}
function Format-Ids($ids) {
    return (@(foreach ($k in 'imdb', 'tmdb', 'tvdb') { if ($ids[$k]) { "${k}:$($ids[$k])" } }) -join ' ')
}
function Get-TitleKey([string]$t) {
    $t = ([string]$t).ToLowerInvariant() -replace '&', 'and'
    $t = $t -replace '^(the|a|an)\s+', ''
    return ($t -replace '[^\p{L}\p{N}]', '')
}
function Get-NameInfo([string]$name, [bool]$isFile) {
    # Title, year and ID tags from a folder or file name such as
    #   "Dune (2021) {tmdb-438631}"  or  "Dune.2021.1080p.WEB-DL.x264"
    $info = @{ Title = ''; Year = 0; Ids = @{ imdb = ''; tmdb = ''; tvdb = '' } }
    if ($name -match '(?i)[\[{(]\s*tmdb(?:id)?[-=\s]*(\d+)\s*[\]})]')   { $info.Ids.tmdb = $Matches[1] }
    if ($name -match '(?i)[\[{(]\s*imdb(?:id)?[-=\s]*(tt\d+)\s*[\]})]') { $info.Ids.imdb = $Matches[1] }
    if ($name -match '(?i)[\[{(]\s*tvdb(?:id)?[-=\s]*(\d+)\s*[\]})]')   { $info.Ids.tvdb = $Matches[1] }
    $n = $name -replace '[\[{][^\]}]*[\]}]', ' '
    if ($isFile) { $n = $n -replace '[._]', ' ' }
    # A year in brackets wins ("2001 A Space Odyssey (1968)", "1917 (2019)"); otherwise the first
    # year after some title text (release names such as "Dune.2021.1080p").
    if ($n -match '^(?<t>.+?)\s*\((?<y>(?:19|20)\d{2})\)' -or $n -match '^(?<t>.+?)[\s\[-]+(?<y>(?:19|20)\d{2})(?!\d)') {
        $info.Title = $Matches['t'].Trim(' ', '-', '(', '.')
        $info.Year  = [int]$Matches['y']
    }
    else { $info.Title = ($n -replace '\(.*?\)', '').Trim() }
    return $info
}

$rows = New-Object System.Collections.Generic.List[object]
function Add-Row([string]$Severity, [string]$Problem, $Item, [string]$Details, [string]$Fix, [string]$ArrInfo = '') {
    $rows.Add([pscustomobject]@{
        Severity  = $Severity
        Problem   = $Problem
        Library   = $Item.Library
        Kind      = $Item.Kind
        PlexTitle = $Item.Title
        PlexYear  = $Item.Year
        PlexIds   = (Format-Ids $Item.Ids)
        ArrMatch  = $ArrInfo
        Details   = $Details
        HowToFix  = $Fix
        Folder    = ($Item.Folders -join ' | ')
    })
}

# ---------------- Read Plex ----------------
Write-Host 'Reading Plex libraries...'
$items = New-Object System.Collections.Generic.List[object]
foreach ($sec in (Invoke-Plex '/library/sections').SelectNodes('/MediaContainer/Directory')) {
    $type  = $sec.GetAttribute('type')
    $title = $sec.GetAttribute('title')
    if ($type -ne 'movie' -and $type -ne 'show') { continue }
    if ($Library -and $Library.Count -gt 0 -and -not ($Library -contains $title)) { continue }
    $roots = @($sec.SelectNodes('Location') | ForEach-Object { Get-PathKey $_.GetAttribute('path') })
    Write-Host "  $title ($type)"
    $start = 0
    do {
        $doc = Invoke-Plex ("/library/sections/{0}/all?includeGuids=1&X-Plex-Container-Start={1}&X-Plex-Container-Size=500" -f $sec.GetAttribute('key'), $start)
        $total = 0; [void][int]::TryParse($doc.DocumentElement.GetAttribute('totalSize'), [ref]$total)
        $nodes = @()
        if ($type -eq 'movie') { $nodes = @($doc.SelectNodes('/MediaContainer/Video')) } else { $nodes = @($doc.SelectNodes('/MediaContainer/Directory')) }
        foreach ($n in $nodes) {
            $guids = @($n.GetAttribute('guid')) + @($n.SelectNodes('Guid') | ForEach-Object { $_.GetAttribute('id') })
            if ($type -eq 'movie') {
                $files   = @($n.SelectNodes('Media/Part') | ForEach-Object { $_.GetAttribute('file') })
                $folders = @($files | ForEach-Object { Get-Parent $_ } | Sort-Object -Unique)
            }
            else {
                $files   = @()
                $folders = @($n.SelectNodes('Location') | ForEach-Object { $_.GetAttribute('path') })
                if ($folders.Count -eq 0) {
                    $meta = Invoke-Plex "/library/metadata/$($n.GetAttribute('ratingKey'))"
                    $folders = @($meta.SelectNodes('/MediaContainer/Directory/Location') | ForEach-Object { $_.GetAttribute('path') })
                }
            }
            $yr = 0; [void][int]::TryParse($n.GetAttribute('year'), [ref]$yr)
            $items.Add([pscustomobject]@{
                Library = $title; Kind = $(if ($type -eq 'movie') { 'Movie' } else { 'Show' })
                Title = $n.GetAttribute('title'); OriginalTitle = $n.GetAttribute('originalTitle'); Year = $yr
                Guid = $n.GetAttribute('guid'); Ids = (Get-IdsFromGuids $guids)
                Folders = $folders; Files = $files; Roots = $roots
            })
        }
        $start += $nodes.Count
    } while ($nodes.Count -gt 0 -and ($start -lt $total -or ($total -eq 0 -and $nodes.Count -ge 500)))
}

# ---------------- Read Radarr / Sonarr ----------------
$arrByFolder = @{}   # path key -> @{ App; Title; Year; Ids }
if ($RadarrUrl -and $RadarrApiKey) {
    try {
        Write-Host 'Reading Radarr...'
        foreach ($m in @(Invoke-Arr $RadarrUrl $RadarrApiKey 'movie')) {
            if (-not $m.path) { continue }
            $arrByFolder[(Get-PathKey (Convert-ArrPath $m.path))] = @{ App = 'Radarr'; Title = $m.title; Year = $m.year
                Ids = @{ imdb = [string]$m.imdbId; tmdb = $(if ($m.tmdbId) { [string]$m.tmdbId } else { '' }); tvdb = '' } }
        }
    }
    catch { Write-Warning "Could not read Radarr: $($_.Exception.Message)" }
}
if ($SonarrUrl -and $SonarrApiKey) {
    try {
        Write-Host 'Reading Sonarr...'
        foreach ($s in @(Invoke-Arr $SonarrUrl $SonarrApiKey 'series')) {
            if (-not $s.path) { continue }
            $arrByFolder[(Get-PathKey (Convert-ArrPath $s.path))] = @{ App = 'Sonarr'; Title = $s.title; Year = $s.year
                Ids = @{ imdb = [string]$s.imdbId; tmdb = $(if ($s.tmdbId) { [string]$s.tmdbId } else { '' }); tvdb = $(if ($s.tvdbId) { [string]$s.tvdbId } else { '' }) } }
        }
    }
    catch { Write-Warning "Could not read Sonarr: $($_.Exception.Message)" }
}

# ---------------- Check ----------------
$fixMatch  = 'Plex: open the item > ... > Fix Match, and pick the right title (search by name and year, or paste the TMDb/TVDb/IMDb ID).'
$fixAgent  = 'Plex: Settings > Manage > Libraries > Edit library > Advanced: switch to the Plex Movie / Plex TV Series agent, then refresh metadata.'
$fixRefresh = 'Plex: open the item > ... > Refresh Metadata. If the IDs are still missing, use Fix Match.'

foreach ($it in $items) {
    $g = [string]$it.Guid
    if (-not $g -or $g -like 'local://*' -or $g -like 'com.plexapp.agents.none*') {
        Add-Row 'High' 'Unmatched in Plex' $it 'Plex has no online match for this item.' $fixMatch
        continue
    }
    if ($FlagLegacyAgents -and $g -like 'com.plexapp.agents.*') {
        Add-Row 'Low' 'Legacy Plex agent' $it "Matched with $(($g -split '://')[0])." $fixAgent
    }
    elseif (-not ($it.Ids.imdb -or $it.Ids.tmdb -or $it.Ids.tvdb)) {
        Add-Row 'Low' 'No IMDb/TMDb/TVDb IDs' $it 'Matched, but Plex has no external IDs for it.' $fixRefresh
    }

    # Radarr / Sonarr
    $arrConfirmed = $false
    foreach ($f in $it.Folders) {
        $a = $arrByFolder[(Get-PathKey $f)]
        if (-not $a) { continue }
        $arrInfo = "{0}: {1} ({2}) {3}" -f $a.App, $a.Title, $a.Year, (Format-Ids $a.Ids)
        $compared = $false; $same = $true
        foreach ($k in 'tmdb', 'tvdb', 'imdb') {
            if ($it.Ids[$k] -and $a.Ids[$k]) {
                $compared = $true
                if ($it.Ids[$k] -ne $a.Ids[$k]) { $same = $false }
                break   # the first ID both have decides (TMDb for movies, TVDb for shows)
            }
        }
        if ($compared -and -not $same) {
            Add-Row 'High' "Plex and $($a.App) disagree" $it ("Same folder, different title: Plex has '{0} ({1})', {2} has '{3} ({4})'." -f $it.Title, $it.Year, $a.App, $a.Title, $a.Year) `
                "Check which is right. If Plex is wrong: $fixMatch If $($a.App) is wrong, fix the movie/series in $($a.App) (edit, or remove and re-add without deleting files)." $arrInfo
        }
        elseif ($compared) { $arrConfirmed = $true }
    }

    # Folder names
    if (-not $CheckFolderNames) { continue }
    $names = @()
    foreach ($f in $it.Folders) {
        if ($it.Roots -contains (Get-PathKey $f)) {
            # No folder of its own: use the file names instead.
            foreach ($file in $it.Files) { if ((Get-PathKey (Get-Parent $file)) -eq (Get-PathKey $f)) { $names += , @([IO.Path]::GetFileNameWithoutExtension($file), $true) } }
        }
        else { $names += , @((Get-Leaf $f), $false) }
    }
    $flagged = @{}
    foreach ($nm in $names) {
        $ni = Get-NameInfo $nm[0] $nm[1]
        foreach ($k in 'tmdb', 'tvdb', 'imdb') {
            if ($ni.Ids[$k] -and $it.Ids[$k] -and $ni.Ids[$k] -ne $it.Ids[$k] -and -not $flagged['id']) {
                Add-Row 'High' 'Folder ID tag differs' $it ("'{0}' says {1}:{2}, Plex matched {1}:{3}." -f $nm[0], $k, $ni.Ids[$k], $it.Ids[$k]) $fixMatch
                $flagged['id'] = $true
            }
        }
        if ($ni.Year -gt 0 -and $it.Year -gt 0 -and [Math]::Abs($ni.Year - $it.Year) -gt $YearTolerance -and -not $flagged['year']) {
            Add-Row 'Medium' 'Year differs from folder' $it ("'{0}' says {1}, Plex says {2}." -f $nm[0], $ni.Year, $it.Year) "If Plex is wrong: $fixMatch If the folder is wrong, rename it."
            $flagged['year'] = $true
        }
        if (-not $arrConfirmed -and $ni.Title -and -not $flagged['title']) {
            $fk = Get-TitleKey $ni.Title
            $pk = Get-TitleKey $it.Title
            $ok = Get-TitleKey $it.OriginalTitle
            $alike = $false
            foreach ($cand in @($pk, $ok)) {
                if ($cand -and $fk -and ($fk.Contains($cand) -or $cand.Contains($fk))) { $alike = $true }
            }
            if ($fk.Length -ge 3 -and -not $alike) {
                Add-Row 'Medium' 'Title differs from folder' $it ("'{0}' doesn't look like '{1}'." -f $nm[0], $it.Title) "If Plex is wrong: $fixMatch If it's right (e.g. a translated title), ignore this row."
                $flagged['title'] = $true
            }
        }
    }
}

# ---------------- Report ----------------
[void][IO.Directory]::CreateDirectory($OutputDir)
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$reportPath = Join-Path $OutputDir "UnmatchedItems_$stamp.csv"
$order = @{ High = 0; Medium = 1; Low = 2 }
$rows | Sort-Object @{ e = { $order[$_.Severity] } }, Problem, Library, PlexTitle | Export-Csv -LiteralPath $reportPath -NoTypeInformation -Encoding UTF8

Write-Host ''
Write-Host '================ Unmatched and mismatched items ================' -ForegroundColor Cyan
Write-Host ("Checked : {0} movies, {1} shows" -f @($items | Where-Object Kind -eq 'Movie').Count, @($items | Where-Object Kind -eq 'Show').Count)
foreach ($lvl in 'High', 'Medium', 'Low') {
    $c = @($rows | Where-Object Severity -eq $lvl).Count
    Write-Host ("{0,-7} : {1}" -f $lvl, $c) -ForegroundColor (@{ High = 'Red'; Medium = 'Yellow'; Low = 'Gray' }[$lvl])
}
$rows | Group-Object Problem | Sort-Object Count -Descending | ForEach-Object { Write-Host ("  {0,6}  {1}" -f $_.Count, $_.Name) }
Write-Host ("Report  : {0}" -f $reportPath)
