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
        High    Different titles merged    one Plex item is made of folders with different titles or
                into one item              years, e.g. "Scrubs (2001)" + "Scrubs (2026)"
        Medium  Year differs from folder   e.g. folder "Dune (2021)" but Plex says 1984
        Medium  Title differs from folder  the folder name and Plex title don't resemble each other
                                           (year and title are only checked when Radarr/Sonarr can't
                                           confirm the match; accents, II/2/Two and small words are
                                           ignored)
        Low     Folder not renamed         still named like a download, or a "Season 1" folder with no
                                           show folder above it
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
    # Windows PowerShell 5.1 returns a JSON array as ONE object; writing the items out one by one unrolls it.
    $r = Invoke-RestMethod -UseBasicParsing -TimeoutSec 600 -Uri ($base.TrimEnd('/') + '/api/v3/' + $endpoint) -Headers @{ 'X-Api-Key' = $key }
    foreach ($x in @($r)) { $x }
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
$numberWords = @{ one = '1'; two = '2'; three = '3'; four = '4'; five = '5'; six = '6'; seven = '7'; eight = '8'; nine = '9'; ten = '10'
    eleven = '11'; twelve = '12'; thirteen = '13'; twenty = '20'; first = '1'; second = '2'; third = '3'; fourth = '4'; fifth = '5'; thirteenth = '13'
    ii = '2'; iii = '3'; iv = '4'; vi = '6'; vii = '7'; viii = '8'; ix = '9' }
$stopWords = @('the', 'a', 'an', 'of', 'and', 'part', 'vol', 'volume', 'episode', 'chapter')
function Get-TitleWords([string]$t) {
    # The words of a title, made comparable: no accents (Deja Vu = Déjà Vu), numbers as digits
    # (II = 2 = Two, 13th = Thirteenth), and small words like "the", "part", "volume" left out.
    $t = ([string]$t).ToLowerInvariant() -replace '\((19|20)\d{2}\)', ' '
    $t = $t.Replace([string][char]0xE6, 'ae').Replace([string][char]0x153, 'oe').Replace([string][char]0xDF, 'ss').Replace([string][char]0xB2, ' 2').Replace([string][char]0xB3, ' 3').Replace('&', ' and ')
    $t = $t -replace ('[' + [char]0x27 + [char]0x2019 + [char]0x60 + ']'), ''   # apostrophes: Philosopher's = Philosophers
    $sb = New-Object Text.StringBuilder
    foreach ($ch in $t.Normalize([Text.NormalizationForm]::FormD).ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne [Globalization.UnicodeCategory]::NonSpacingMark) { [void]$sb.Append($ch) }
    }
    $words = New-Object System.Collections.Generic.List[string]
    foreach ($w in ($sb.ToString() -split '[^\p{L}\p{N}]+')) {
        if (-not $w -or $stopWords -contains $w) { continue }
        if ($numberWords.ContainsKey($w)) { $w = $numberWords[$w] }
        elseif ($w -match '^(\d+)(st|nd|rd|th)$') { $w = $Matches[1] }
        if (-not $words.Contains($w)) { $words.Add($w) }
    }
    return $words.ToArray()
}
function Test-TitleAlike([string]$a, [string]$b) {
    # Alike when most words of the shorter title appear in the other one.
    $wa = @(Get-TitleWords $a); $wb = @(Get-TitleWords $b)
    if ($wa.Count -eq 0 -or $wb.Count -eq 0) { return $true }
    # Joined up, so "Puppetmaster" = "Puppet Master" and "1114" = "11:14" (Windows can't put ':' in folder names).
    $ga = -join $wa; $gb = -join $wb
    if ($ga -eq $gb -or ($ga.Length -ge 4 -and $gb.Contains($ga)) -or ($gb.Length -ge 4 -and $ga.Contains($gb))) { return $true }
    $common = @($wa | Where-Object { $wb -contains $_ }).Count
    return (($common / [Math]::Min($wa.Count, $wb.Count)) -ge 0.75)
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
function Add-Row([string]$Severity, [string]$Problem, $Item, [string]$Details, [string]$Fix, [string]$ArrInfo = '', [string]$LikelyWrong = '') {
    $rows.Add([pscustomobject]@{
        Severity    = $Severity
        Problem     = $Problem
        LikelyWrong = $LikelyWrong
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
            # Which side is probably wrong: a Plex match with no year is usually a stub; otherwise the folder's year decides.
            $folderYear = (Get-NameInfo (Get-Leaf $f) $false).Year
            $arrYear = 0; [void][int]::TryParse([string]$a.Year, [ref]$arrYear)
            $likely = 'Check'
            if ($it.Year -le 0 -and $arrYear -gt 0) { $likely = 'Plex' }
            elseif ($folderYear -gt 0 -and $folderYear -eq $arrYear -and $folderYear -ne $it.Year) { $likely = 'Plex' }
            elseif ($folderYear -gt 0 -and $folderYear -eq $it.Year -and $folderYear -ne $arrYear) { $likely = $a.App }
            Add-Row 'High' "Plex and $($a.App) disagree" $it ("Same folder, different title: Plex has '{0} ({1})', {2} has '{3} ({4})'." -f $it.Title, $it.Year, $a.App, $a.Title, $a.Year) `
                "Check which is right. If Plex is wrong: $fixMatch If $($a.App) is wrong, fix the movie/series in $($a.App) (edit, or remove and re-add without deleting files)." $arrInfo $likely
        }
        elseif ($compared) { $arrConfirmed = $true }
    }

    # One Plex item whose folders have different titles or years: Plex merged them.
    $own = @($it.Folders | Where-Object { $it.Roots -notcontains (Get-PathKey $_) })
    if ($own.Count -gt 1) {
        $infos = @($own | ForEach-Object { Get-NameInfo (Get-Leaf $_) $false })
        $merged = $false
        for ($i = 1; $i -lt $infos.Count; $i++) {
            if (-not (Test-TitleAlike $infos[0].Title $infos[$i].Title)) { $merged = $true }
            elseif ($infos[0].Year -gt 0 -and $infos[$i].Year -gt 0 -and [Math]::Abs($infos[0].Year - $infos[$i].Year) -gt $YearTolerance) { $merged = $true }
        }
        if ($merged) {
            $fixMerge = if ($it.Kind -eq 'Movie') { 'Plex: open the movie > ... > Split Apart, then use Fix Match on the part that is wrong.' }
                        else { "Plex can't split a show: give each show its own correctly named folder (e.g. 'Show (2026)'), then use Fix Match on the wrong one, or remove its folder from the library and scan again." }
            Add-Row 'High' 'Different titles merged into one item' $it ("Plex shows these folders as one {0}: {1}" -f $it.Kind.ToLowerInvariant(), (($own | ForEach-Object { Get-Leaf $_ }) -join ' + ')) $fixMerge
            continue
        }
    }

    # Folders still named like a download, or named "Season 1" with no show folder above them.
    $junkRx = '(?i)\b(2160p|1080p|720p|480p|x26[45]|h\.?26[45]|hevc|blu-?ray|web-?dl|webrip|remux|uhd|hdr10?|atmos)\b'
    $badNames = @($own | Where-Object { $leaf = Get-Leaf $_
        $leaf -match '(?i)^(season \d+|series \d+|specials|movie|sample|movie and sample|extras|featurettes)$' -or ($leaf -match $junkRx -and $leaf -notmatch '\((19|20)\d{2}\)') })
    if ($badNames.Count -gt 0) {
        Add-Row 'Low' 'Folder not renamed' $it ("Folder name doesn't look like 'Title (Year)': {0}" -f (($badNames | ForEach-Object { Get-Leaf $_ }) -join ', ')) `
            'Move or rename it to Title (Year) - e.g. with Rename/Organize in Radarr or Sonarr, or with FileBot - then scan the library.'
        continue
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
        # When Radarr/Sonarr confirm the match, a different year in the folder name is only naming (festival vs release year).
        if (-not $arrConfirmed -and $ni.Year -gt 0 -and $it.Year -gt 0 -and [Math]::Abs($ni.Year - $it.Year) -gt $YearTolerance -and -not $flagged['year']) {
            Add-Row 'Medium' 'Year differs from folder' $it ("'{0}' says {1}, Plex says {2}." -f $nm[0], $ni.Year, $it.Year) "If Plex is wrong: $fixMatch If the folder is wrong, rename it."
            $flagged['year'] = $true
        }
        if (-not $arrConfirmed -and $ni.Title -and -not $flagged['title']) {
            $alike = (Test-TitleAlike $ni.Title $it.Title) -or ($it.OriginalTitle -and (Test-TitleAlike $ni.Title $it.OriginalTitle))
            if (-not $alike) {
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
$rows | Sort-Object @{ e = { $order[$_.Severity] } }, Problem, @{ e = { if ($_.LikelyWrong -eq 'Check') { 1 } else { 0 } } }, Library, PlexTitle | Export-Csv -LiteralPath $reportPath -NoTypeInformation -Encoding UTF8

Write-Host ''
Write-Host '================ Unmatched and mismatched items ================' -ForegroundColor Cyan
Write-Host ("Checked : {0} movies, {1} shows" -f @($items | Where-Object Kind -eq 'Movie').Count, @($items | Where-Object Kind -eq 'Show').Count)
foreach ($lvl in 'High', 'Medium', 'Low') {
    $c = @($rows | Where-Object Severity -eq $lvl).Count
    Write-Host ("{0,-7} : {1}" -f $lvl, $c) -ForegroundColor (@{ High = 'Red'; Medium = 'Yellow'; Low = 'Gray' }[$lvl])
}
$rows | Group-Object Problem | Sort-Object Count -Descending | ForEach-Object { Write-Host ("  {0,6}  {1}" -f $_.Count, $_.Name) }
$dis = @($rows | Where-Object { $_.LikelyWrong })
if ($dis.Count -gt 0) {
    Write-Host 'Disagreements, probably wrong in:'
    $dis | Group-Object LikelyWrong | Sort-Object Count -Descending | ForEach-Object { Write-Host ("  {0,6}  {1}" -f $_.Count, $(if ($_.Name -eq 'Check') { 'unclear (same title and year on both sides)' } else { $_.Name })) }
}
Write-Host ("Report  : {0}" -f $reportPath)
