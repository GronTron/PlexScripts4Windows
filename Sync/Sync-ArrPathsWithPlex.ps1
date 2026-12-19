#Requires -Version 5.1
<#
.SYNOPSIS
    Checks that every movie/show folder in Plex matches the path Radarr/Sonarr have for it,
    and (with -Fix) updates Radarr/Sonarr to the folder Plex is using.

.DESCRIPTION
    1. Reads your Plex movie and TV libraries: each movie's folder and each show's folder,
       plus the IMDb/TMDb/TVDb IDs Plex matched.
    2. Reads every movie from Radarr and every series from Sonarr.
    3. Pairs them up by ID (falling back to title + year) and compares the folders.

    Each item gets a Status in the report:
        OK               Plex and Radarr/Sonarr agree.
        Mismatch         Different folder, and Radarr/Sonarr find no files at their path.
                         -> fixed by -Fix: path updated (files are NOT moved), then rescanned.
        Mismatch-Review  Different folder, but Radarr/Sonarr ALSO have files at their own path
                         (two copies?). Not changed automatically.
        MultipleFolders  Plex has this movie in more than one folder (duplicate copies).
        NoOwnFolder      Plex's file sits directly in the library root. Radarr needs a
                         folder per movie, so this is not changed.
        NotInArr         In Plex but Radarr/Sonarr don't have it.
        NotInPlex        Radarr/Sonarr have files for it but Plex doesn't show it.

    All settings (addresses, keys, report folder) are in the CONFIGURATION block at the top;
    empty keys are found automatically, so the script runs with no input.

    Without -Fix nothing is changed. -WhatIf shows what -Fix would change, and
    $AskToConfirm = $true makes it ask you to type YES first. Radarr/Sonarr are always told "don't move files" - only the path
    they look in changes.

.PARAMETER PlexUrl / PlexToken
    e.g. http://127.0.0.1:32400. Token: open any item in Plex Web > ... > Get Info >
    View XML and copy the X-Plex-Token value from the address bar.

.PARAMETER RadarrUrl / RadarrApiKey / SonarrUrl / SonarrApiKey
    e.g. http://127.0.0.1:7878 / :8989. API key: Settings > General > Security.
    Give Radarr, Sonarr or both.

.PARAMETER PlexLibrary
    Only check these Plex libraries (names as shown in Plex), e.g. -PlexLibrary 'Movies','TV Shows'.
    Use this if 4K libraries are handled by a separate Radarr/Sonarr instance.

.PARAMETER PlexPathMap / ArrPathMap
    Only needed when the apps see the same disks under different paths (Docker, NAS,
    another PC). Each maps that app's path prefix to ONE common form, e.g. if Plex runs on
    this PC and Radarr in Docker:
        -ArrPathMap @{ '/movies' = 'E:\Movies'; '/movies2' = 'H:\movies'; '/tv' = 'E:\TV' }
    If everything runs on the same Windows PC, leave both out.

.PARAMETER RescanFirst
    Ask Radarr/Sonarr to rescan their disks first and wait for it, so their "has files"
    information is current. Recommended.

.PARAMETER Fix
    Update the Mismatch items in Radarr/Sonarr.

.PARAMETER AddRootFolders
    With -Fix, add any new parent folder (e.g. H:\movies) to Radarr/Sonarr's Root Folders.

.EXAMPLE
    # Report only
    .\Sync-ArrPathsWithPlex.ps1 -PlexUrl http://127.0.0.1:32400 -PlexToken abc `
        -RadarrUrl http://127.0.0.1:7878 -RadarrApiKey xxx -SonarrUrl http://127.0.0.1:8989 -SonarrApiKey yyy -RescanFirst

.EXAMPLE
    # Fix
    .\Sync-ArrPathsWithPlex.ps1 -PlexUrl http://127.0.0.1:32400 -PlexToken abc `
        -RadarrUrl http://127.0.0.1:7878 -RadarrApiKey xxx -SonarrUrl http://127.0.0.1:8989 -SonarrApiKey yyy `
        -RescanFirst -Fix -AddRootFolders
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    # ================= CONFIGURATION: change these for your server =================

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

    # Where the report CSVs are written.
    [string]$OutputDir     = (Join-Path $PSScriptRoot 'Reports'),

    # Only check these Plex libraries (names as shown in Plex). Empty = all movie and TV libraries.
    [string[]]$PlexLibrary = @(),

    # Only needed when the apps see the same disks under different paths (Docker, NAS, another PC).
    [hashtable]$PlexPathMap = @{},
    [hashtable]$ArrPathMap  = @{},

    # Have Radarr/Sonarr rescan their disks before comparing (recommended).
    [switch]$RescanFirst   = $true,

    # Update mismatched paths in Radarr/Sonarr. Off = report only.
    [switch]$Fix,

    # With -Fix, add any new parent folder to Radarr/Sonarr's root folders.
    [switch]$AddRootFolders,

    # Only fix the first N items, e.g. 20, to try it out on a few first. 0 = no limit.
    # Also works as -First 20 on the command line.
    [Alias('First')][int]$Limit = 0,

    # Ask you to type YES before changing anything. $false = run without stopping.
    [bool]$AskToConfirm    = $false,

    # ===============================================================================

    # Same as setting $AskToConfirm = $false (kept for older command lines).
    [switch]$Force
)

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
if (-not (($RadarrUrl -and $RadarrApiKey) -or ($SonarrUrl -and $SonarrApiKey))) {
    throw "No Radarr or Sonarr API key found. Set `$RadarrApiKey and/or `$SonarrApiKey at the top of $PSCommandPath."
}
# Windows PowerShell 5.1 serialises arrays oddly in ConvertTo-Json without this.
if ($PSVersionTable.PSVersion.Major -lt 6) { Remove-TypeData System.Array -ErrorAction SilentlyContinue -WhatIf:$false -Confirm:$false }
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

$cmdlet = $PSCmdlet
Write-Host 'Sync-ArrPathsWithPlex v1.4' -ForegroundColor DarkGray
$stamp  = Get-Date -Format 'yyyyMMdd_HHmmss'

# ============================================================================================
#  Helpers
# ============================================================================================

function Test-WindowsPath([string]$p) { return ($p -match '^[A-Za-z]:' -or $p -match '^\\\\') }

function Convert-Prefix([string]$p, [hashtable]$map, [bool]$reverse) {
    # Forward: replaces a key prefix with its value. Reverse: value prefix with its key.
    if (-not $p) { return $p }
    $pairs = foreach ($k in $map.Keys) {
        if ($reverse) { [pscustomobject]@{ From = [string]$map[$k]; To = [string]$k } }
        else          { [pscustomobject]@{ From = [string]$k; To = [string]$map[$k] } }
    }
    foreach ($pr in ($pairs | Sort-Object { $_.From.Length } -Descending)) {
        $from = $pr.From.TrimEnd('/', '\')
        $norm = $p -replace '/', '\'
        $nfrom = $from -replace '/', '\'
        if ($norm.StartsWith($nfrom, [StringComparison]::OrdinalIgnoreCase) -and
            ($norm.Length -eq $nfrom.Length -or $norm[$nfrom.Length] -eq '\')) {
            $rest = $p.Substring($from.Length)
            $to = $pr.To.TrimEnd('/', '\')
            if (Test-WindowsPath $to) { $rest = $rest -replace '/', '\' } else { $rest = $rest -replace '\\', '/' }
            return $to + $rest
        }
    }
    return $p
}

function Get-PathKey([string]$p) {
    if (-not $p) { return '' }
    return ($p -replace '/', '\').TrimEnd('\').ToLowerInvariant()
}
function Get-PlexCanonical([string]$p) { return (Convert-Prefix $p $script:PlexPathMap $false) }
function Get-ArrCanonical([string]$p)  { return (Convert-Prefix $p $script:ArrPathMap $false) }
function Get-ArrNative([string]$p)     { return (Convert-Prefix $p $script:ArrPathMap $true) }

function Get-Parent([string]$p) {
    $t = $p.TrimEnd('/', '\')
    $i = [Math]::Max($t.LastIndexOf('\'), $t.LastIndexOf('/'))
    if ($i -le 0) { return $t }
    if ($i -eq 2 -and $t[1] -eq ':') { return $t.Substring(0, 3) }   # E:\
    return $t.Substring(0, $i)
}

function Get-TitleKey([string]$title, $year) {
    $t = ([string]$title).ToLowerInvariant() -replace '&', 'and'
    $t = $t -replace '[^\p{L}\p{N}]', ''
    return "$t|$year"
}

function Invoke-Plex([string]$rel) {
    $sep = '?'
    if ($rel.Contains('?')) { $sep = '&' }
    $uri = $PlexUrl.TrimEnd('/') + $rel + $sep + 'X-Plex-Token=' + [uri]::EscapeDataString($PlexToken)
    # XML on purpose: Plex JSON has both "guid" and "Guid" keys, which PowerShell's JSON parser rejects.
    $r = Invoke-RestMethod -Uri $uri -Method Get -TimeoutSec 600
    if ($r -is [string]) { $r = [xml]$r }
    return $r
}

function Invoke-Arr([string]$base, [string]$key, [string]$endpoint, [string]$method = 'Get', $body = $null) {
    $p = @{
        Uri        = $base.TrimEnd('/') + '/api/v3/' + $endpoint
        Method     = $method
        Headers    = @{ 'X-Api-Key' = $key }
        TimeoutSec = 600
    }
    if ($null -ne $body) {
        $json = ConvertTo-Json -InputObject $body -Depth 30 -Compress
        $p.Body = [Text.Encoding]::UTF8.GetBytes($json)
        $p.ContentType = 'application/json; charset=utf-8'
    }
    # Windows PowerShell 5.1 returns a JSON array as ONE object; assigning and writing the
    # variable unrolls it into separate items.
    $r = Invoke-RestMethod @p
    foreach ($x in @($r)) { $x }
}

function Wait-ArrRescan([string]$name, [string]$base, [string]$key, [string]$command) {
    Write-Host "$name`: rescanning library (this can take a while)..."
    $cmd = Invoke-Arr $base $key 'command' 'Post' @{ name = $command }
    $deadline = (Get-Date).AddMinutes(90)
    do {
        Start-Sleep -Seconds 10
        $c = Invoke-Arr $base $key "command/$($cmd.id)"
        Write-Progress -Activity "$name rescan" -Status $c.status
    } while (@('queued', 'started') -contains [string]$c.status -and (Get-Date) -lt $deadline)
    Write-Progress -Activity "$name rescan" -Completed
    Write-Host "$name`: rescan $($c.status)."
}

function Get-IdsFromGuids([string[]]$guids) {
    $r = @{ imdb = $null; tmdb = $null; tvdb = $null }
    foreach ($g in $guids) {
        if (-not $g) { continue }
        if     ($g -match '(?:^imdb|agents\.imdb)://(tt\d+)')            { $r.imdb = $Matches[1] }
        elseif ($g -match '(?:^tmdb|agents\.themoviedb)://(\d+)')        { $r.tmdb = $Matches[1] }
        elseif ($g -match '(?:^tvdb|agents\.thetvdb)://(\d+)')           { $r.tvdb = $Matches[1] }
    }
    return $r
}

function Get-NodeGuids($node) {
    $list = @($node.GetAttribute('guid'))
    foreach ($g in $node.SelectNodes('Guid')) { $list += $g.GetAttribute('id') }
    return $list
}

# ============================================================================================
#  Read Plex
# ============================================================================================
Write-Host 'Reading Plex libraries...'
$sections = (Invoke-Plex '/library/sections').SelectNodes('/MediaContainer/Directory')
$plexMovies = New-Object System.Collections.Generic.List[object]
$plexShows  = New-Object System.Collections.Generic.List[object]

foreach ($sec in $sections) {
    $type = $sec.GetAttribute('type')
    if ($type -ne 'movie' -and $type -ne 'show') { continue }
    $secKey   = $sec.GetAttribute('key')
    $secTitle = $sec.GetAttribute('title')
    if ($PlexLibrary -and -not ($PlexLibrary -contains $secTitle)) { Write-Host "  $secTitle (skipped)"; continue }
    $secRoots = @($sec.SelectNodes('Location') | ForEach-Object { Get-PathKey (Get-PlexCanonical $_.GetAttribute('path')) })
    Write-Host "  $secTitle ($type)"
    $doc = Invoke-Plex "/library/sections/$secKey/all?includeGuids=1"

    if ($type -eq 'movie') {
        foreach ($v in $doc.SelectNodes('/MediaContainer/Video')) {
            $dirs = @($v.SelectNodes('Media/Part') | ForEach-Object { Get-Parent (Get-PlexCanonical $_.GetAttribute('file')) } |
                      Sort-Object -Unique)
            $plexMovies.Add([pscustomobject]@{
                Library = $secTitle; Title = $v.GetAttribute('title'); Year = $v.GetAttribute('year')
                Ids = (Get-IdsFromGuids (Get-NodeGuids $v)); Folders = $dirs; Roots = $secRoots
            })
        }
    }
    else {
        $dirsNodes = @($doc.SelectNodes('/MediaContainer/Directory'))
        $n = 0
        foreach ($d in $dirsNodes) {
            $n++
            Write-Progress -Activity "Reading $secTitle" -Status $d.GetAttribute('title') -PercentComplete (100 * $n / [Math]::Max(1, $dirsNodes.Count))
            $locs = @($d.SelectNodes('Location') | ForEach-Object { $_.GetAttribute('path') })
            if ($locs.Count -eq 0) {
                $meta = Invoke-Plex "/library/metadata/$($d.GetAttribute('ratingKey'))"
                $locs = @($meta.SelectNodes('/MediaContainer/Directory/Location') | ForEach-Object { $_.GetAttribute('path') })
            }
            $plexShows.Add([pscustomobject]@{
                Library = $secTitle; Title = $d.GetAttribute('title'); Year = $d.GetAttribute('year')
                Ids = (Get-IdsFromGuids (Get-NodeGuids $d))
                Folders = @($locs | ForEach-Object { Get-PlexCanonical $_ } | Sort-Object -Unique); Roots = $secRoots
            })
        }
        Write-Progress -Activity "Reading $secTitle" -Completed
    }
}
Write-Host ("Plex: {0} movies, {1} shows." -f $plexMovies.Count, $plexShows.Count)

# ============================================================================================
#  Compare
# ============================================================================================
$rows = New-Object System.Collections.Generic.List[object]

function Compare-Library {
    param([string]$AppName, [string]$BaseUrl, [string]$ApiKey, [object[]]$PlexItems,
          [string]$ListEndpoint, [string]$IdField, [string]$RescanCommand)

    if ($RescanFirst) { Wait-ArrRescan $AppName $BaseUrl $ApiKey $RescanCommand }
    Write-Host "Reading $AppName..."
    $arrItems  = @(Invoke-Arr $BaseUrl $ApiKey $ListEndpoint)
    if ($arrItems.Count -eq 1 -and $arrItems[0] -is [array]) { $arrItems = @($arrItems[0]) }   # PS 5.1 safety net
    # Which item each path belongs to, so a fix never points two items at the same folder
    $pathOwner = @{}
    foreach ($o in $arrItems) { if ($o.path) { $pathOwner[(Get-PathKey (Get-ArrCanonical $o.path))] = $o } }
    Write-Host ("{0}: {1} items." -f $AppName, $arrItems.Count)
    $rootKeys  = @(Invoke-Arr $BaseUrl $ApiKey 'rootfolder' | ForEach-Object { Get-PathKey (Get-ArrCanonical $_.path) })

    $byPrimary = @{}; $byImdb = @{}; $byTitle = @{}
    foreach ($a in $arrItems) {
        $primaryId = [string]$a.$IdField
        if ($primaryId -and $primaryId -ne '0') { $byPrimary[$primaryId] = $a }
        if ($a.imdbId) { $byImdb[[string]$a.imdbId] = $a }
        $byTitle[(Get-TitleKey $a.title $a.year)] = $a
    }
    $matched = @{}

    # Pass 1: match each Plex item to a Radarr/Sonarr item. The same movie can be in several
    # Plex libraries (e.g. "Movies" and "4K Movies"), so collect everything per Radarr/Sonarr id.
    $byArr = [ordered]@{}
    foreach ($p in $PlexItems) {
        $primary = $null
        if ($IdField -eq 'tmdbId') { $primary = $p.Ids.tmdb } else { $primary = $p.Ids.tvdb }
        $a = $null
        if ($primary -and $byPrimary.ContainsKey($primary)) { $a = $byPrimary[$primary] }
        elseif ($p.Ids.imdb -and $byImdb.ContainsKey($p.Ids.imdb)) { $a = $byImdb[$p.Ids.imdb] }
        elseif ($byTitle.ContainsKey((Get-TitleKey $p.Title $p.Year))) { $a = $byTitle[(Get-TitleKey $p.Title $p.Year)] }

        if (-not $a) {
            $script:rows.Add([pscustomobject]@{ App = $AppName; Status = 'NotInArr'; Title = "$($p.Title) ($($p.Year))"
                PlexFolder = ($p.Folders -join ' | '); ArrPath = ''; NewArrPath = ''; Note = "Plex library: $($p.Library)"; ArrId = '' })
            continue
        }
        $id = [string]$a.id
        $matched[$id] = $true
        if (-not $byArr.Contains($id)) {
            $byArr[$id] = [pscustomobject]@{ A = $a; Folders = @(); Roots = @(); Libraries = @(); PlexTitles = @() }
        }
        $g = $byArr[$id]
        $g.Folders    += @($p.Folders)
        $g.Roots      += @($p.Roots)
        $g.Libraries  += $p.Library
        $g.PlexTitles += "$($p.Title) ($($p.Year))"
        if (-not $g.PSObject.Properties['PlexYear']) { $g | Add-Member -NotePropertyName PlexYear -NotePropertyValue $p.Year }
    }

    # Pass 2: one decision per Radarr/Sonarr item.
    foreach ($g in $byArr.Values) {
        $a = $g.A
        $folders = @($g.Folders | Sort-Object -Unique)
        $plexFolders = ($folders -join ' | ')
        $libs = (@($g.Libraries | Sort-Object -Unique) -join ', ')
        $arrKey     = Get-PathKey (Get-ArrCanonical $a.path)
        $folderKeys = @($folders | ForEach-Object { Get-PathKey $_ } | Sort-Object -Unique)
        if ($AppName -eq 'Radarr') { $arrHasFiles = [bool]$a.hasFile }
        else { $arrHasFiles = ($a.statistics -and [int]$a.statistics.episodeFileCount -gt 0) }

        $yearGap = 0
        $py = 0; $ay = 0
        if ([int]::TryParse([string]$g.PlexYear, [ref]$py) -and [int]::TryParse([string]$a.year, [ref]$ay) -and $py -gt 0 -and $ay -gt 0) {
            $yearGap = [Math]::Abs($py - $ay)
        }

        $status = 'OK'; $newPath = ''; $note = ''
        if ($folderKeys -contains $arrKey) {
            if ($folderKeys.Count -gt 1) { $note = "Plex also has it in another folder ($libs)" }
        }
        elseif ($folderKeys.Count -eq 0) {
            $status = 'NotInPlex'; $note = 'Plex item has no file/folder'
        }
        elseif ($folderKeys.Count -gt 1) {
            $status = 'MultipleFolders'
            $note = "Plex has it in several folders ($libs). If 4K is a separate Radarr/Sonarr, run with -PlexLibrary for each; otherwise clean up duplicates first"
        }
        elseif ($g.Roots -contains $folderKeys[0]) {
            $status = 'NoOwnFolder'; $note = 'File is directly in the library root - give it its own folder first'
        }
        elseif ($arrHasFiles) {
            $status = 'Mismatch-Review'
            $note = "$AppName still finds files at its own path - two copies? Not changed automatically"
        }
        elseif ($pathOwner.ContainsKey($folderKeys[0]) -and $pathOwner[$folderKeys[0]].id -ne $a.id) {
            $o = $pathOwner[$folderKeys[0]]
            $status = 'Mismatch-Review'
            $note = "That folder is already the path of '$($o.title) ($($o.year))' in $AppName - Plex may have matched it to the wrong item. Not changed automatically"
        }
        elseif ($yearGap -gt 1) {
            $status = 'Mismatch-Review'
            $note = "Plex says '$($g.PlexTitles[0])' but $AppName says $($a.year) - possibly a wrong match in Plex. Not changed automatically"
        }
        else {
            $status = 'Mismatch'
            $newPath = Get-ArrNative $folders[0]
            $parentKey = Get-PathKey (Get-Parent $folders[0])
            if ($rootKeys -notcontains $parentKey) {
                # A folder outside the app's root folders is often a separate library (e.g. 4K) it doesn't manage,
                # so it's only changed when you ask for that root folder to be added too.
                $note = "Root folder '$(Get-Parent $newPath)' is not in $AppName"
                if (-not $AddRootFolders) {
                    $status = 'Mismatch-Review'
                    $note += ". Not changed: run with -AddRootFolders to change it and add that root folder, or if it's a separate library (e.g. 4K) that $AppName doesn't manage, leave it"
                }
            }
        }
        $script:rows.Add([pscustomobject]@{ App = $AppName; Status = $status; Title = "$($a.title) ($($a.year))"
            PlexFolder = $plexFolders; ArrPath = $a.path; NewArrPath = $newPath; Note = $note; ArrId = $a.id })
    }

    foreach ($a in $arrItems) {
        if ($matched.ContainsKey([string]$a.id)) { continue }
        if ($AppName -eq 'Radarr') { $has = [bool]$a.hasFile } else { $has = ($a.statistics -and [int]$a.statistics.episodeFileCount -gt 0) }
        if (-not $has) { continue }
        $script:rows.Add([pscustomobject]@{ App = $AppName; Status = 'NotInPlex'; Title = "$($a.title) ($($a.year))"
            PlexFolder = ''; ArrPath = $a.path; NewArrPath = ''; Note = 'Has files in Radarr/Sonarr but not found in Plex (folder not in a Plex library, or not matched)'; ArrId = $a.id })
    }
}

if ($RadarrUrl -and $RadarrApiKey) {
    Compare-Library -AppName 'Radarr' -BaseUrl $RadarrUrl -ApiKey $RadarrApiKey -PlexItems $plexMovies.ToArray() `
        -ListEndpoint 'movie' -IdField 'tmdbId' -RescanCommand 'RescanMovie'
}
if ($SonarrUrl -and $SonarrApiKey) {
    Compare-Library -AppName 'Sonarr' -BaseUrl $SonarrUrl -ApiKey $SonarrApiKey -PlexItems $plexShows.ToArray() `
        -ListEndpoint 'series' -IdField 'tvdbId' -RescanCommand 'RescanSeries'
}

# ============================================================================================
#  Report
# ============================================================================================
[void][IO.Directory]::CreateDirectory($OutputDir)
$reportPath = Join-Path $OutputDir "PathCheck_$stamp.csv"
$rows | Sort-Object App, Status, Title | Export-Csv -LiteralPath $reportPath -NoTypeInformation -Encoding UTF8 -WhatIf:$false -Confirm:$false   # the report is written with -WhatIf too

Write-Host ''
Write-Host '================ Path check ================' -ForegroundColor Cyan
$rows | Group-Object App, Status | Sort-Object Name | ForEach-Object { Write-Host ("  {0,-30} {1,6}" -f $_.Name, $_.Count) }
Write-Host "Report: $reportPath"

$fixes = @($rows | Where-Object { $_.Status -eq 'Mismatch' })
if (-not $Fix) {
    if ($fixes.Count -gt 0) { Write-Host "`n$($fixes.Count) item(s) can be fixed. Run again with -Fix (try -WhatIf first)." }
    return
}
if ($fixes.Count -eq 0) { Write-Host 'Nothing to fix.'; return }
if ($Limit -gt 0 -and $fixes.Count -gt $Limit) {
    Write-Host "`$Limit is $Limit, so only the first $Limit of $($fixes.Count) fixes will be made." -ForegroundColor Yellow
    $fixes = @($fixes | Select-Object -First $Limit)
}

if ($AskToConfirm -and -not $WhatIfPreference -and -not $Force) {
    $fixes | Select-Object -First 10 | ForEach-Object { Write-Host "  $($_.App): $($_.Title)`n      $($_.ArrPath)  ->  $($_.NewArrPath)" }
    if ($fixes.Count -gt 10) { Write-Host "  ... and $($fixes.Count - 10) more (see the report)" }
    $answer = Read-Host "Update $($fixes.Count) path(s) in Radarr/Sonarr (files are not moved)? Type YES to continue"
    if (([string]$answer).Trim() -ne 'YES') { Write-Host 'Cancelled. Nothing was changed.'; return }
}

# ============================================================================================
#  Fix
# ============================================================================================
$apps = @{
    Radarr = @{ Url = $RadarrUrl; Key = $RadarrApiKey; Item = 'movie';  Rescan = 'RescanMovie';  IdName = 'movieId' }
    Sonarr = @{ Url = $SonarrUrl; Key = $SonarrApiKey; Item = 'series'; Rescan = 'RescanSeries'; IdName = 'seriesId' }
}
$log = New-Object System.Collections.Generic.List[object]
$addedRoots = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$ok = 0

foreach ($f in $fixes) {
    $app = $apps[$f.App]
    if ($AddRootFolders -and $f.Note -like 'Root folder*') {
        $root = Get-Parent $f.NewArrPath
        if (-not $addedRoots.Contains("$($f.App)|$root") -and $cmdlet.ShouldProcess("$($f.App) root folders", "Add $root")) {
            try {
                Invoke-Arr $app.Url $app.Key 'rootfolder' 'Post' @{ path = $root } | Out-Null
                Write-Host "$($f.App): added root folder $root"
            }
            catch { Write-Warning "$($f.App): could not add root folder $root - $($_.Exception.Message)" }
            [void]$addedRoots.Add("$($f.App)|$root")
        }
    }
    if (-not $cmdlet.ShouldProcess("$($f.App): $($f.Title)", "Change path to $($f.NewArrPath)")) { continue }
    try {
        $item = Invoke-Arr $app.Url $app.Key "$($app.Item)/$($f.ArrId)"
        $old = $item.path
        $item.path = $f.NewArrPath
        Invoke-Arr $app.Url $app.Key "$($app.Item)/$($f.ArrId)?moveFiles=false" 'Put' $item | Out-Null
        $rescanBody = @{ name = $app.Rescan }
        $rescanBody[$app.IdName] = [int]$f.ArrId
        Invoke-Arr $app.Url $app.Key 'command' 'Post' $rescanBody | Out-Null
        $ok++
        $log.Add([pscustomobject]@{ App = $f.App; Result = 'Updated'; Title = $f.Title; OldPath = $old; NewPath = $f.NewArrPath; Error = '' })
    }
    catch {
        # Radarr/Sonarr put the real reason in the response body (e.g. "Path is already configured for an existing movie").
        $why = $_.Exception.Message
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
            $why = $_.ErrorDetails.Message
            try { $why = ((ConvertFrom-Json $_.ErrorDetails.Message) | ForEach-Object { $_.errorMessage }) -join '; ' } catch { }
        }
        Write-Warning "$($f.App): $($f.Title) - $why"
        $log.Add([pscustomobject]@{ App = $f.App; Result = 'Failed'; Title = $f.Title; OldPath = $f.ArrPath; NewPath = $f.NewArrPath; Error = $why })
    }
}

if ($log.Count -gt 0) {
    $logPath = Join-Path $OutputDir "PathCheck_${stamp}_changes.csv"
    $log | Export-Csv -LiteralPath $logPath -NoTypeInformation -Encoding UTF8
    Write-Host "Change log (has the old paths, to undo): $logPath"
}
if ($WhatIfPreference) { Write-Host "WhatIf: $($fixes.Count) path(s) would be updated. Nothing was changed." -ForegroundColor Yellow }
else { Write-Host "Updated $ok path(s). Radarr/Sonarr are rescanning those items now." -ForegroundColor Green }
