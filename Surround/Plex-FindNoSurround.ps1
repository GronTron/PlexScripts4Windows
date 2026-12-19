<#
  Plex-FindNoSurround.ps1
  Lists every movie / TV episode in Plex whose audio won't play as surround on a
  Klipsch Flexus Core 300: either not surround (fewer than 6 channels), or surround in a
  format the soundbar can't decode (AAC, Opus, FLAC, etc.), so you know what to re-download. Built-in Windows PowerShell only - nothing to install.

  Run it ON THE PLEX SERVER, as the same Windows user that runs Plex:
      powershell -ExecutionPolicy Bypass -File .\Plex-FindNoSurround.ps1

  Settings (CONFIGURATION block below; each can also be passed on the command line):
      $PlexUrl / $PlexToken  Plex address; the token is found automatically on the Plex server
      $GoodCodecs            the audio formats your soundbar/receiver decodes
      $MinChannels           8 = treat anything under 7.1 as "not surround"
      $Library               only scan one library
      $OutputDir             where the report goes (default: Reports next to this script)

  Result: Plex_NoSurround.csv in the Reports folder (opens automatically unless $OpenReport = $false).
#>
param(
    # ================= CONFIGURATION: change these for your server =================

    # Plex address and token. Leave the token empty to read it from the registry
    # (works when this runs on the Plex server as the Windows user that runs Plex).
    [Alias('Server')][string]$PlexUrl   = 'http://localhost:32400',
    [Alias('Token')][string]$PlexToken  = '',

    # Audio formats your soundbar/receiver decodes itself (Plex codec names). The default suits a
    # Klipsch Flexus Core 300: Dolby Digital, DD+, TrueHD/Atmos, DTS / DTS-HD / DTS:X, multichannel PCM.
    [string[]]$GoodCodecs = @("ac3", "eac3", "truehd", "dca", "dts", "dca-ma", "pcm"),

    # Audio with fewer channels than this counts as "not surround" (6 = 5.1, 8 = 7.1).
    [int]$MinChannels     = 6,

    # Only scan this Plex library (name as shown in Plex). Empty = all movie and TV libraries.
    [string]$Library      = '',

    # Where the report (Plex_NoSurround.csv) is written. Radarr-SearchNoSurround.ps1 reads it from here.
    [string]$OutputDir    = (Join-Path $PSScriptRoot 'Reports'),

    # Open the report when done. $false = don't open anything (e.g. for scheduled runs).
    [bool]$OpenReport     = $true,

    # ===============================================================================

    # Full path of the report file, if you want it somewhere else. Empty = Plex_NoSurround.csv in $OutputDir.
    [string]$Out = ''
)

$ErrorActionPreference = "Stop"
$Server = $PlexUrl.TrimEnd('/')
$Token  = $PlexToken
if (-not $Out) {
    [void][IO.Directory]::CreateDirectory($OutputDir)
    $Out = Join-Path $OutputDir "Plex_NoSurround.csv"
}

# Plex on Windows stores the server's token in the registry - grab it automatically
if (-not $Token) {
    $reg = Get-ItemProperty "HKCU:\Software\Plex, Inc.\Plex Media Server" -ErrorAction SilentlyContinue
    if ($reg) { $Token = $reg.PlexOnlineToken }
}
if (-not $Token) {
    Write-Host "Couldn't find your Plex token automatically. Set `$PlexToken at the top of $PSCommandPath" -ForegroundColor Red
    Write-Host "(Plex Web > any item > ... > Get Info > View XML - the token is at the end of that URL)"
    exit 1
}

function Get-Plex([string]$Path, [hashtable]$Query = @{}) {
    $q = $Query.Clone()
    $q["X-Plex-Token"] = $Token
    $qs = ($q.GetEnumerator() | ForEach-Object { "$($_.Key)=$([uri]::EscapeDataString([string]$_.Value))" }) -join "&"
    $r = Invoke-RestMethod -UseBasicParsing -Uri "$Server$Path`?$qs" -Headers @{ Accept = "application/xml" }
    if ($r -is [string]) { $r = [xml]$r }
    return $r.MediaContainer
}

function Get-Kids($node) { if ($node) { return @($node) } else { return @() } }

function Get-ChannelLabel([int]$c) {
    switch ($c) { 0 { "unknown" } 1 { "mono" } 2 { "stereo" } 6 { "5.1" } 8 { "7.1" } default { "$c ch" } }
}

$typeIds  = @{ movie = 1; show = 4 }   # movies, TV episodes
$results  = New-Object System.Collections.Generic.List[object]
$scanned  = 0
$altFound = 0
# A file holding two episodes (S01E01-E02) is listed under both: check it once.
$seenFiles = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

foreach ($sec in (Get-Kids (Get-Plex "/library/sections").Directory)) {
    if (-not $typeIds.ContainsKey($sec.type)) { continue }
    if ($Library -and $sec.title -ne $Library) { continue }
    Write-Host "Scanning $($sec.title)..." -ForegroundColor Cyan
    $libFound = 0

    $start = 0
    do {
        $mc = Get-Plex "/library/sections/$($sec.key)/all" @{
            type = $typeIds[$sec.type]; "X-Plex-Container-Start" = $start; "X-Plex-Container-Size" = 500 }
        $items = Get-Kids $mc.Video

        $total = [int]$mc.totalSize
        $done = $start
        foreach ($v in $items) {
            $scanned++
            $done++
            if ($total -gt 0 -and ($done % 25 -eq 1 -or $done -eq $total)) {
                Write-Progress -Activity "Scanning $($sec.title)" -Status "$done of $total in this library - $libFound to replace here, $($results.Count) in all" `
                    -PercentComplete ([Math]::Min(100, [int](100 * $done / $total)))
            }
            foreach ($m in (Get-Kids $v.Media)) {
                $firstFile = [string](Get-Kids $m.Part | Select-Object -First 1).file
                if ($firstFile -and -not $seenFiles.Add($firstFile)) { continue }
                $ch = 0; [void][int]::TryParse([string]$m.audioChannels, [ref]$ch)
                $codec = ([string]$m.audioCodec).ToLower()
                if ($ch -ge $MinChannels -and $GoodCodecs -contains $codec) { continue }   # main track is fine

                # Main track is a problem - check whether ANY audio track in the file is surround + compatible
                $ok = $false; $tracks = @()
                $meta = Get-Plex "/library/metadata/$($v.ratingKey)"
                foreach ($mm in (Get-Kids $meta.Video.Media)) {
                    if ($mm.id -ne $m.id) { continue }
                    foreach ($p in (Get-Kids $mm.Part)) {
                        foreach ($s in (Get-Kids $p.Stream)) {
                            if ($s.streamType -ne "2") { continue }
                            $c = 0; [void][int]::TryParse([string]$s.channels, [ref]$c)
                            if ($c -ge $MinChannels -and $GoodCodecs -contains ([string]$s.codec).ToLower()) { $ok = $true }
                            $tracks += $s.displayTitle
                        }
                    }
                }
                if ($ok) { $altFound++; continue }   # a good track exists, it's just not the default one

                if ($ch -lt $MinChannels) { $reason = "Not surround" }
                else { $reason = "Surround, but $($codec.ToUpper()) isn't supported by the soundbar" }

                if ($v.type -eq "episode") {
                    $title = "{0} S{1:D2}E{2:D2} - {3}" -f $v.grandparentTitle, [int]$v.parentIndex, [int]$v.index, $v.title
                } else {
                    $title = if ($v.year) { "$($v.title) ($($v.year))" } else { $v.title }
                }

                $results.Add([pscustomobject]@{
                    Library     = $sec.title
                    Title       = $title
                    Problem     = $reason
                    Audio       = Get-ChannelLabel $ch
                    AudioCodec  = $m.audioCodec
                    AudioTracks = ($tracks -join " | ")
                    Resolution  = $m.videoResolution
                    File        = @($m.Part)[0].file
                })
                $libFound++
            }
        }
        $start += $items.Count
    } while ($items.Count -gt 0 -and $start -lt [int]$mc.totalSize)
}

Write-Progress -Activity "Scanning" -Completed
$results | Sort-Object Library, Title | Export-Csv -Path $Out -NoTypeInformation -Encoding UTF8

Write-Host ""
Write-Host "Scanned $scanned items. $($results.Count) need replacing." -ForegroundColor Green
$results | Group-Object Library | ForEach-Object { Write-Host ("  {0,-6} in {1}" -f $_.Count, $_.Name) }
if ($altFound) { Write-Host "($altFound more have a good surround track that just isn't the default - left off the list.)" }
$results | Group-Object Problem | Sort-Object Count -Descending | ForEach-Object { Write-Host ("  {0,-5} {1}" -f $_.Count, $_.Name) }
Write-Host "Saved to $Out"
if ($OpenReport -and $results.Count) { Invoke-Item $Out }
