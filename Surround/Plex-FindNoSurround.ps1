<#
  Plex-FindNoSurround.ps1
  Lists every movie / TV episode in Plex whose audio won't play as surround on a
  Klipsch Flexus Core 300: either not surround (fewer than 6 channels), or surround in a
  format the soundbar can't decode (AAC, Opus, FLAC, etc.), so you know what to re-download. Built-in Windows PowerShell only - nothing to install.

  Run it ON THE PLEX SERVER, as the same Windows user that runs Plex:
      powershell -ExecutionPolicy Bypass -File .\Plex-FindNoSurround.ps1

  Options:
      -Library "Movies"     only scan one library
      -MinChannels 8        treat anything under 7.1 as "not surround"
      -Token XXXX           only needed if it can't find your token automatically
      -Server http://...    if running from another PC

  Result: Plex_NoSurround.csv on your Desktop (opens automatically).
#>
param(
    [string]$Server = "http://localhost:32400",
    [string]$Token,
    [string]$Library,
    [int]$MinChannels = 6,
    # Formats the Klipsch Flexus Core 300 decodes itself (Plex names): Dolby Digital, DD+, TrueHD/Atmos,
    # DTS / DTS-HD / DTS:X, and multichannel PCM
    [string[]]$GoodCodecs = @("ac3", "eac3", "truehd", "dca", "dts", "dca-ma", "pcm"),
    [string]$Out = (Join-Path ([Environment]::GetFolderPath("Desktop")) "Plex_NoSurround.csv")
)

$ErrorActionPreference = "Stop"

# Plex on Windows stores the server's token in the registry - grab it automatically
if (-not $Token) {
    $reg = Get-ItemProperty "HKCU:\Software\Plex, Inc.\Plex Media Server" -ErrorAction SilentlyContinue
    if ($reg) { $Token = $reg.PlexOnlineToken }
}
if (-not $Token) {
    Write-Host "Couldn't find your Plex token automatically. Re-run with -Token YOUR_TOKEN" -ForegroundColor Red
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

foreach ($sec in (Get-Kids (Get-Plex "/library/sections").Directory)) {
    if (-not $typeIds.ContainsKey($sec.type)) { continue }
    if ($Library -and $sec.title -ne $Library) { continue }
    Write-Host "Scanning $($sec.title)..." -ForegroundColor Cyan

    $start = 0
    do {
        $mc = Get-Plex "/library/sections/$($sec.key)/all" @{
            type = $typeIds[$sec.type]; "X-Plex-Container-Start" = $start; "X-Plex-Container-Size" = 500 }
        $items = Get-Kids $mc.Video

        $total = [int]$mc.totalSize
        foreach ($v in $items) {
            $scanned++
            $done = $start + [array]::IndexOf($items, $v) + 1
            if ($total -gt 0) {
                Write-Progress -Activity "Scanning $($sec.title)" -Status "$done of $total - found $($results.Count) to replace so far" `
                    -PercentComplete ([Math]::Min(100, [int](100 * $done / $total)))
            }
            foreach ($m in (Get-Kids $v.Media)) {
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
            }
        }
        $start += $items.Count
    } while ($items.Count -gt 0 -and $start -lt [int]$mc.totalSize)
}

Write-Progress -Activity "Scanning" -Completed
$results | Sort-Object Library, Title | Export-Csv -Path $Out -NoTypeInformation -Encoding UTF8

Write-Host ""
Write-Host "Scanned $scanned items. $($results.Count) need replacing." -ForegroundColor Green
if ($altFound) { Write-Host "($altFound more have a good surround track that just isn't the default - left off the list.)" }
$results | Group-Object Problem | Sort-Object Count -Descending | ForEach-Object { Write-Host ("  {0,-5} {1}" -f $_.Count, $_.Name) }
Write-Host "Saved to $Out"
if ($results.Count) { Invoke-Item $Out }
