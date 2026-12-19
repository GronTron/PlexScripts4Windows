<#
  Plex-DeleteIncompatible.ps1
  Finds and (only with -Delete) removes:
    1. Files with NO audio track (movies and TV) - Plex has read the file and found video but no audio
    2. MOVIES whose audio is stereo AAC or MP3, with no Klipsch-compatible surround track anywhere in the file

  Files go to the Windows Recycle Bin - nothing is permanently deleted.
  Files on a network drive / NAS can't go to the Recycle Bin, so they are SKIPPED.

  Step 1 - preview (changes nothing, writes Plex_ToDelete.csv to the Reports folder next to this script):
      powershell -ExecutionPolicy Bypass -File .\Plex-DeleteIncompatible.ps1
  Step 2 - check the CSV, then delete (or set $Delete = $true below):
      powershell -ExecutionPolicy Bypass -File .\Plex-DeleteIncompatible.ps1 -Delete

  Settings are in the CONFIGURATION block below (each can also be passed on the command line):
      $GoodCodecs / $BadStereo   which audio formats count as good / incompatible
      $IncludeMono               also delete mono AAC/MP3 movies (off by default)
      $Library                   only check these Plex libraries (empty = all); leave out a 4K library Radarr doesn't manage
      $PlexUrl / $PlexToken      same as Plex-FindNoSurround.ps1
      $AskToConfirm              $true = ask you to type DELETE before deleting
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

    # Stereo codecs that count as incompatible when a movie has no good surround track.
    [string[]]$BadStereo  = @("aac", "mp3"),

    # $true = also count mono AAC/MP3 movies.
    [switch]$IncludeMono  = $false,

    # Only check these Plex libraries (names as shown in Plex), e.g. @('Movies', 'TV Shows'). Empty = all.
    # Leave out a separate library that Radarr doesn't manage (e.g. a 4K library): nothing would download
    # a replacement for a file deleted there.
    [string[]]$Library    = @(),

    # Where the list (Plex_ToDelete.csv) and the log (Plex_Deleted_Log.csv) are written.
    [string]$OutputDir    = (Join-Path $PSScriptRoot 'Reports'),

    # $true = move the files to the Recycle Bin. $false = preview only (writes the list, deletes nothing).
    [switch]$Delete       = $false,

    # Only delete the first N items, e.g. 20, to try it out on a few first. 0 = no limit.
    # Also works as -First 20 on the command line.
    [Alias('First')][int]$Limit = 0,

    # Ask you to type YES before changing anything. $false = run without stopping.
    [bool]$AskToConfirm    = $false

    # ===============================================================================
)
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName Microsoft.VisualBasic

$Server     = $PlexUrl.TrimEnd('/')
$Token      = $PlexToken
[void][IO.Directory]::CreateDirectory($OutputDir)
$ListFile   = Join-Path $OutputDir "Plex_ToDelete.csv"
$LogFile    = Join-Path $OutputDir "Plex_Deleted_Log.csv"
$MaxCh      = if ($IncludeMono) { @(1, 2) } else { @(2) }

if (-not $Token) {
    $reg = Get-ItemProperty "HKCU:\Software\Plex, Inc.\Plex Media Server" -ErrorAction SilentlyContinue
    if ($reg) { $Token = $reg.PlexOnlineToken }
}
if (-not $Token) { Write-Host "Couldn't find your Plex token. Set `$PlexToken at the top of $PSCommandPath" -ForegroundColor Red; exit 1 }

function Get-Plex([string]$Path, [hashtable]$Query = @{}) {
    $q = $Query.Clone(); $q["X-Plex-Token"] = $Token
    $qs = ($q.GetEnumerator() | ForEach-Object { "$($_.Key)=$([uri]::EscapeDataString([string]$_.Value))" }) -join "&"
    $r = Invoke-RestMethod -UseBasicParsing -Uri "$Server$Path`?$qs" -Headers @{ Accept = "application/xml" }
    if ($r -is [string]) { $r = [xml]$r }
    return $r.MediaContainer
}
function Get-Kids($node) { if ($node) { return @($node) } else { return @() } }
function To-Int($x) { $n = 0; [void][int]::TryParse([string]$x, [ref]$n); return $n }
function To-Int64($x) { $n = [long]0; [void][long]::TryParse([string]$x, [ref]$n); return $n }

function Get-Title($v) {
    if ($v.type -eq "episode") { return "{0} S{1:D2}E{2:D2} - {3}" -f $v.grandparentTitle, (To-Int $v.parentIndex), (To-Int $v.index), $v.title }
    if ($v.year) { return "$($v.title) ($($v.year))" } else { return $v.title }
}

$typeIds = @{ movie = 1; show = 4 }
$targets = New-Object System.Collections.Generic.List[object]

foreach ($sec in (Get-Kids (Get-Plex "/library/sections").Directory)) {
    if (-not $typeIds.ContainsKey($sec.type)) { continue }
    if ($Library.Count -gt 0 -and -not ($Library -contains $sec.title)) { Write-Host "Skipping library: $($sec.title)"; continue }
    $isMovie = $sec.type -eq "movie"
    $start = 0
    do {
        $mc = Get-Plex "/library/sections/$($sec.key)/all" @{
            type = $typeIds[$sec.type]; "X-Plex-Container-Start" = $start; "X-Plex-Container-Size" = 500 }
        $items = Get-Kids $mc.Video
        $total = To-Int $mc.totalSize
        $i = 0
        foreach ($v in $items) {
            $i++
            if ($total) { Write-Progress -Activity "Checking $($sec.title)" -Status "$($start + $i) of $total - $($targets.Count) to delete so far" -PercentComplete ([Math]::Min(100, [int](100 * ($start + $i) / $total))) }

            foreach ($m in (Get-Kids $v.Media)) {
                $codec = ([string]$m.audioCodec).ToLower()
                $ch    = To-Int $m.audioChannels
                $maybeNoAudio = -not $codec
                $maybeStereo  = $isMovie -and ($BadStereo -contains $codec) -and ($MaxCh -contains $ch)
                if (-not ($maybeNoAudio -or $maybeStereo)) { continue }

                # Look at every stream in the file before deciding
                $meta = Get-Plex "/library/metadata/$($v.ratingKey)"
                $mm = Get-Kids $meta.Video.Media | Where-Object { $_.id -eq $m.id } | Select-Object -First 1
                if (-not $mm) { continue }
                $parts = Get-Kids $mm.Part
                $streams = @($parts | ForEach-Object { Get-Kids $_.Stream })
                $video = @($streams | Where-Object { $_.streamType -eq "1" })
                $audio = @($streams | Where-Object { $_.streamType -eq "2" })

                $reason = $null
                if ($maybeNoAudio) {
                    # Only if Plex actually analyzed the file (it found video) and there is no audio at all
                    if ($video.Count -gt 0 -and $audio.Count -eq 0) { $reason = "No audio track" }
                } else {
                    $goodSurround = @($audio | Where-Object { (To-Int $_.channels) -ge 6 -and ($GoodCodecs -contains ([string]$_.codec).ToLower()) })
                    $anySurround  = @($audio | Where-Object { (To-Int $_.channels) -ge 6 })
                    if ($goodSurround.Count -eq 0 -and $anySurround.Count -eq 0) {
                        $reason = "Movie, $(if ($ch -eq 1) {'mono'} else {'stereo'}) $($codec.ToUpper())"
                    }
                }
                if (-not $reason) { continue }

                foreach ($p in $parts) {
                    if (-not $p.file) { continue }
                    $targets.Add([pscustomobject]@{
                        Library = $sec.title
                        Title   = Get-Title $v
                        Reason  = $reason
                        SizeGB  = [Math]::Round((To-Int64 $p.size) / 1GB, 2)
                        File    = $p.file
                    })
                }
            }
        }
        $start += $items.Count
    } while ($items.Count -gt 0 -and $start -lt $total)
}
Write-Progress -Activity "Checking" -Completed

$targets | Sort-Object Library, Title | Export-Csv -Path $ListFile -NoTypeInformation -Encoding UTF8
$totalGB = [Math]::Round(($targets | Measure-Object SizeGB -Sum).Sum, 1)

Write-Host ""
Write-Host "$($targets.Count) files to delete ($totalGB GB):" -ForegroundColor Green
$targets | Group-Object Reason | Sort-Object Count -Descending | ForEach-Object { Write-Host ("  {0,-6} {1}" -f $_.Count, $_.Name) }
Write-Host "Full list: $ListFile"
if ($Limit -gt 0 -and $targets.Count -gt $Limit) {
    $targets = @($targets | Sort-Object Library, Title | Select-Object -First $Limit)
    $totalGB = [Math]::Round(($targets | Measure-Object SizeGB -Sum).Sum, 1)
    Write-Host "`$Limit is $Limit, so only the first $Limit files on the list ($totalGB GB) will be deleted." -ForegroundColor Yellow
}

if (-not $Delete) {
    Write-Host ""
    Write-Host "Preview only - nothing was deleted. Check the list, then set `$Delete = `$true at the top of the script (or run with -Delete)." -ForegroundColor Cyan
    exit 0
}
if (-not $targets.Count) { exit 0 }

Write-Host ""
Write-Host "This will move $($targets.Count) files ($totalGB GB) to the Recycle Bin." -ForegroundColor Yellow
if ($AskToConfirm -and (Read-Host "Type DELETE to continue") -cne "DELETE") { Write-Host "Cancelled - nothing was deleted."; exit 0 }

function Test-Network([string]$path) {
    if ($path.StartsWith("\\")) { return $true }
    try { return ([System.IO.DriveInfo]::new([System.IO.Path]::GetPathRoot($path))).DriveType -eq "Network" } catch { return $true }
}

$moved = 0; $skipped = 0; $failed = 0; $n = 0
foreach ($t in $targets) {
    $n++
    Write-Progress -Activity "Moving to Recycle Bin" -Status "$n of $($targets.Count)" -PercentComplete ([int](100 * $n / $targets.Count))
    $status = ""
    if (-not (Test-Path -LiteralPath $t.File)) { $status = "Skipped - file not found"; $skipped++ }
    elseif (Test-Network $t.File) { $status = "Skipped - network drive (no Recycle Bin)"; $skipped++ }
    else {
        try {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($t.File,
                [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
            $status = "Moved to Recycle Bin"; $moved++
        } catch { $status = "Failed - $($_.Exception.Message)"; $failed++ }
    }
    [pscustomobject]@{ Time = (Get-Date -Format s); Status = $status; Reason = $t.Reason; Title = $t.Title; File = $t.File } |
        Export-Csv -Path $LogFile -NoTypeInformation -Encoding UTF8 -Append
}
Write-Progress -Activity "Moving to Recycle Bin" -Completed
Write-Host ""
Write-Host "Moved $moved to the Recycle Bin. Skipped $skipped. Failed $failed." -ForegroundColor Green
Write-Host "Log: $LogFile"
