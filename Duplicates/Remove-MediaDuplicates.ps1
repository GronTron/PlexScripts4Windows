#Requires -Version 5.1
<#
.SYNOPSIS
    Deletes (or quarantines) the files marked "Delete" in a report from Find-MediaDuplicates.ps1.

.DESCRIPTION
    Only rows whose Action is exactly "Delete" are touched. "Review" rows are left alone unless
    you change them to "Delete" in the CSV. Safety checks before each file:

      * a group is skipped entirely unless at least one of its "Keep" files still exists
      * a file marked "Keep" anywhere in the report is never removed
      * a file is skipped if its size changed since the report was made
      * -WhatIf shows the plan without touching anything, and $AskToConfirm = $true makes
        it ask you to type YES first

    All settings are in the CONFIGURATION block at the top, so the script runs with no input:
    it uses the newest report in the Reports folder and removes files with $Action:
      RecycleBin   send to the Windows Recycle Bin (default; local drives only - network
                   shares have no Recycle Bin, so those files are skipped)
      Quarantine   move them to $QuarantinePath, keeping the original folder structure
                   (easy to undo; delete the folder when happy)
      Permanent    delete immediately, no undo

    Every action is written to a log CSV, which can also be used to undo a quarantine.

.PARAMETER ReportPath
    The MediaDuplicates_*.csv written by Find-MediaDuplicates.ps1.

.PARAMETER IncludeSidecars
    Also remove subtitle/NFO/artwork files that belong to the deleted video
    (same base name, e.g. Movie.1080p.en.srt, Movie.1080p-thumb.jpg). Sidecars that also match
    a remaining video's name are kept.

.PARAMETER RemoveEmptyFolders
    After deleting, remove a deleted file's folder if no video files are left in it and what
    remains is under 100 MB (posters, NFOs, subs).

.PARAMETER RadarrUrl / RadarrApiKey / SonarrUrl / SonarrApiKey
    Ask Radarr/Sonarr to rescan their libraries when done, so they pick up the kept copies.

.PARAMETER PlexUrl / PlexToken
    Ask Plex to scan all libraries when done, e.g. -PlexUrl http://127.0.0.1:32400

.EXAMPLE
    # Dry run - shows what would happen
    .\Remove-MediaDuplicates.ps1 .\MediaDuplicateReports\MediaDuplicates_20261129_013000.csv -QuarantinePath E:\DupQuarantine -WhatIf

.EXAMPLE
    .\Remove-MediaDuplicates.ps1 .\MediaDuplicateReports\MediaDuplicates_20261129_013000.csv `
        -QuarantinePath E:\DupQuarantine -IncludeSidecars -RemoveEmptyFolders `
        -RadarrUrl http://localhost:7878 -RadarrApiKey xxx -SonarrUrl http://localhost:8989 -SonarrApiKey yyy `
        -PlexUrl http://localhost:32400 -PlexToken zzz

.EXAMPLE
    # Undo a quarantine using the log
    Import-Csv .\MediaDuplicateReports\MediaDuplicates_..._actions_....csv |
        Where-Object Result -eq 'Quarantined' | ForEach-Object {
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $_.Path))
            [IO.File]::Move($_.Destination, $_.Path)
        }
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    # ================= CONFIGURATION: change these for your server =================

    # The MediaDuplicates_*.csv report to act on. Empty = the newest report in $ReportDir.
    [Parameter(Position = 0)]
    [string]$ReportPath      = '',

    # Where Find-MediaDuplicates.ps1 writes its reports.
    [string]$ReportDir       = (Join-Path $PSScriptRoot 'Reports'),

    # How to remove the files marked Delete:
    #   RecycleBin  Windows Recycle Bin (local drives only; files on network shares are skipped)
    #   Quarantine  move them to $QuarantinePath, keeping the folder structure (easy to undo)
    #   Permanent   delete immediately, no undo
    [ValidateSet('RecycleBin', 'Quarantine', 'Permanent')]
    [string]$Action          = 'RecycleBin',

    # Folder the files are moved to when $Action = 'Quarantine', e.g. 'D:\DupQuarantine'.
    [string]$QuarantinePath  = '',

    # $true = also remove the subtitle/NFO/artwork files that belong to each deleted video.
    [switch]$IncludeSidecars = $false,

    # $true = afterwards, remove a deleted file's folder if no video is left in it (and under 100 MB remains).
    [switch]$RemoveEmptyFolders = $false,

    # Log of every action. Empty = next to the report.
    [string]$LogPath         = '',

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

    # Only remove the first N items, e.g. 20, to try it out on a few first. 0 = no limit.
    # Also works as -First 20 on the command line.
    [Alias('First')][int]$Limit = 0,

    # Ask you to type YES before changing anything. $false = run without stopping.
    [bool]$AskToConfirm    = $false,

    # ===============================================================================

    # Older command lines: same as -Action RecycleBin / -Action Permanent / -AskToConfirm $false.
    [switch]$RecycleBin,
    [switch]$PermanentDelete,
    [switch]$Force
)

$cmdlet = $PSCmdlet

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

$mode = $Action
if ($PSBoundParameters.ContainsKey('QuarantinePath') -and $QuarantinePath) { $mode = 'Quarantine' }
if ($RecycleBin)      { $mode = 'RecycleBin' }
if ($PermanentDelete) { $mode = 'Permanent' }
if ($mode -eq 'Quarantine' -and -not $QuarantinePath) {
    throw "Action is Quarantine but no quarantine folder is set. Set `$QuarantinePath at the top of $PSCommandPath."
}

if (-not $ReportPath) {
    $latest = Get-ChildItem -LiteralPath $ReportDir -Filter 'MediaDuplicates_*.csv' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch '_actions_' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $latest) {
        throw "No MediaDuplicates_*.csv report found in '$ReportDir'. Run Find-MediaDuplicates.ps1 first, or set `$ReportPath at the top of $PSCommandPath."
    }
    $ReportPath = $latest.FullName
    Write-Host "Using the newest report: $ReportPath"
}
$isWindowsOS = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT

$videoExt = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($e in '.mkv', '.mp4', '.m4v', '.avi', '.mov', '.wmv', '.ts', '.m2ts', '.mts', '.mpg', '.mpeg',
               '.webm', '.flv', '.vob', '.divx', '.ogm') { [void]$videoExt.Add($e) }
$sidecarExt = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($e in '.srt', '.ass', '.ssa', '.sub', '.idx', '.sup', '.vtt', '.smi', '.nfo', '.jpg', '.jpeg',
               '.png', '.tbn', '.txt') { [void]$sidecarExt.Add($e) }

# ---------------- Checks ----------------
if (-not (Test-Path -LiteralPath $ReportPath -PathType Leaf)) { throw "Report not found: $ReportPath" }
$ReportPath = (Resolve-Path -LiteralPath $ReportPath).ProviderPath

if ($mode -eq 'RecycleBin') {
    if (-not $isWindowsOS) { throw '-RecycleBin only works on Windows. Use -QuarantinePath instead.' }
    Add-Type -AssemblyName Microsoft.VisualBasic
}
if ($mode -eq 'Quarantine') {
    $QuarantinePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($QuarantinePath).TrimEnd('\', '/')
    if (-not $WhatIfPreference) { [void][IO.Directory]::CreateDirectory($QuarantinePath) }
}
if (-not $LogPath) {
    $LogPath = [IO.Path]::Combine([IO.Path]::GetDirectoryName($ReportPath),
        [IO.Path]::GetFileNameWithoutExtension($ReportPath) + '_actions_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.csv')
}

$rows = @(Import-Csv -LiteralPath $ReportPath)
foreach ($col in 'GroupId', 'Action', 'Path', 'SizeBytes') {
    if ($rows.Count -gt 0 -and -not ($rows[0].PSObject.Properties.Name -contains $col)) {
        throw "The report has no '$col' column - is it a Find-MediaDuplicates.ps1 CSV?"
    }
}

# ---------------- Helpers ----------------
$log = New-Object System.Collections.Generic.List[object]
function Write-Log([string]$Result, [string]$Path, [string]$Destination, [long]$Size, [string]$Detail) {
    $script:log.Add([pscustomobject]@{
        Time        = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Result      = $Result
        Path        = $Path
        Destination = $Destination
        SizeBytes   = $Size
        Detail      = $Detail
    })
}

function Test-NetworkPath([string]$p) {
    if ($p -match '^[\\/]{2}') { return $true }
    try {
        $root = [IO.Path]::GetPathRoot($p)
        return ([IO.DriveInfo]::new($root).DriveType -eq [IO.DriveType]::Network)
    }
    catch { return $false }
}

function Get-QuarantineDestination([string]$p) {
    # D:\Media\Movies\X\a.mkv -> <Quarantine>\D\Media\Movies\X\a.mkv ; \\nas\share\a.mkv -> <Quarantine>\nas\share\a.mkv
    $rel  = $p -replace '^\\\\\?\\', ''
    $rel  = $rel -replace '^([A-Za-z]):', '$1'
    $rel  = $rel -replace '^[\\/]+', ''
    $dest = [IO.Path]::Combine($script:QuarantinePath, $rel)
    if ([IO.File]::Exists($dest)) {
        $dest = [IO.Path]::Combine([IO.Path]::GetDirectoryName($dest),
            [IO.Path]::GetFileNameWithoutExtension($dest) + '_' + (Get-Date).Ticks + [IO.Path]::GetExtension($dest))
    }
    return $dest
}

function Remove-OneFile([string]$p, [long]$size, [string]$kind) {
    # Returns $true on success. Logs either way.
    try {
        switch ($script:mode) {
            'Quarantine' {
                $dest = Get-QuarantineDestination $p
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
                [IO.File]::Move($p, $dest)     # works across drives (copy + delete)
                Write-Log 'Quarantined' $p $dest $size $kind
            }
            'RecycleBin' {
                [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($p,
                    [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                    [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin)
                Write-Log 'RecycleBin' $p '' $size $kind
            }
            'Permanent' {
                Remove-Item -LiteralPath $p -Force -ErrorAction Stop -WhatIf:$false -Confirm:$false
                Write-Log 'Deleted' $p '' $size $kind
            }
        }
        return $true
    }
    catch {
        Write-Warning "Failed: $p - $($_.Exception.Message)"
        Write-Log 'Failed' $p '' $size "$kind - $($_.Exception.Message)"
        return $false
    }
}

function Get-Sidecars([string]$videoPath) {
    $dir  = [IO.Path]::GetDirectoryName($videoPath)
    $base = [IO.Path]::GetFileNameWithoutExtension($videoPath)
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return @() }
    $all = @(Get-ChildItem -LiteralPath $dir -File -Force -ErrorAction SilentlyContinue)
    $otherBases = @($all | Where-Object { $script:videoExt.Contains($_.Extension) -and $_.FullName -ne $videoPath } |
                    ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_.Name) })
    $result = @()
    foreach ($f in $all) {
        if (-not $script:sidecarExt.Contains($f.Extension)) { continue }
        $n = $f.Name
        $mine = $n.StartsWith($base + '.', [StringComparison]::OrdinalIgnoreCase) -or
                $n.StartsWith($base + '-', [StringComparison]::OrdinalIgnoreCase)
        if (-not $mine) { continue }
        $claimed = $false
        foreach ($ob in $otherBases) {
            if ($n.StartsWith($ob + '.', [StringComparison]::OrdinalIgnoreCase) -or
                $n.StartsWith($ob + '-', [StringComparison]::OrdinalIgnoreCase)) { $claimed = $true; break }
        }
        if (-not $claimed) { $result += $f }
    }
    return $result
}

# ---------------- Build the plan ----------------
$keepAnywhere = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($r in $rows) { if ($r.Action -eq 'Keep') { [void]$keepAnywhere.Add($r.Path) } }

$plan      = New-Object System.Collections.Generic.List[object]
$planned   = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$skipCount = 0

foreach ($g in ($rows | Group-Object GroupId)) {
    $dels = @($g.Group | Where-Object { $_.Action -eq 'Delete' })
    if ($dels.Count -eq 0) { continue }

    $liveKeep = @($g.Group | Where-Object { $_.Action -eq 'Keep' -and (Test-Path -LiteralPath $_.Path -PathType Leaf) })
    if ($liveKeep.Count -eq 0) {
        Write-Warning "Group $($g.Name) ($($dels[0].Title)): no 'Keep' file exists - skipping $($dels.Count) file(s)."
        foreach ($d in $dels) { Write-Log 'Skipped' $d.Path '' 0 'No surviving Keep file in group' }
        $skipCount += $dels.Count
        continue
    }

    foreach ($d in $dels) {
        if ($keepAnywhere.Contains($d.Path)) {
            Write-Warning "Marked Keep elsewhere in the report, not deleting: $($d.Path)"
            Write-Log 'Skipped' $d.Path '' 0 'Marked Keep in another group'
            $skipCount++; continue
        }
        if (-not (Test-Path -LiteralPath $d.Path -PathType Leaf)) {
            Write-Log 'Skipped' $d.Path '' 0 'File no longer exists'
            $skipCount++; continue
        }
        $fi = Get-Item -LiteralPath $d.Path -Force
        if ($d.SizeBytes -and $fi.Length -ne [long]$d.SizeBytes) {
            Write-Warning "Size changed since the report, skipping: $($d.Path)"
            Write-Log 'Skipped' $d.Path '' $fi.Length 'Size changed since report'
            $skipCount++; continue
        }
        if ($mode -eq 'RecycleBin' -and (Test-NetworkPath $fi.FullName)) {
            Write-Warning "Network path has no Recycle Bin, skipping (set `$Action = 'Quarantine'): $($fi.FullName)"
            Write-Log 'Skipped' $fi.FullName '' $fi.Length 'Network path - no Recycle Bin'
            $skipCount++; continue
        }
        if ($planned.Add($fi.FullName)) {
            $plan.Add([pscustomobject]@{ Path = $fi.FullName; SizeBytes = $fi.Length; Title = $d.Title; Keeper = $liveKeep[0].Path })
        }
    }
}

$limitNote = ''
if ($Limit -gt 0 -and $plan.Count -gt $Limit) {
    $limitNote = "  Limited to the first $Limit of $($plan.Count) by `$Limit."
    $plan = @($plan | Select-Object -First $Limit)
}
$totalBytes = [long](($plan | Measure-Object SizeBytes -Sum).Sum)
$verb = switch ($mode) { 'Quarantine' { "Move to $QuarantinePath" } 'RecycleBin' { 'Send to Recycle Bin' } 'Permanent' { 'PERMANENTLY DELETE' } }

Write-Host ''
Write-Host ("{0}: {1} file(s), {2:N1} GB.  Skipped: {3}.{4}" -f $verb, $plan.Count, ($totalBytes / 1GB), $skipCount, $limitNote) -ForegroundColor Cyan
if ($plan.Count -eq 0) {
    if ($log.Count -gt 0 -and -not $WhatIfPreference) { $log | Export-Csv -LiteralPath $LogPath -NoTypeInformation -Encoding UTF8 }
    Write-Host 'Nothing to do.'
    return
}

if ($AskToConfirm -and -not $WhatIfPreference -and -not $Force) {
    $plan | Select-Object -First 15 | ForEach-Object { Write-Host "  - $($_.Path)" }
    if ($plan.Count -gt 15) { Write-Host "  ... and $($plan.Count - 15) more (see the report)" }
    $answer = Read-Host "Type YES to continue"
    if (([string]$answer).Trim() -ne 'YES') { Write-Host 'Cancelled. Nothing was changed.'; return }
}

# ---------------- Execute ----------------
$doneBytes = [long]0
$doneCount = 0
$touchedDirs = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$i = 0
try {
    foreach ($p in $plan) {
        $i++
        Write-Progress -Activity $verb -Status "$i of $($plan.Count): $($p.Title)" -PercentComplete (100 * $i / $plan.Count)

        # Re-check right before acting: the keeper must still be there.
        if (-not (Test-Path -LiteralPath $p.Keeper -PathType Leaf)) {
            Write-Warning "Kept copy disappeared, skipping: $($p.Path)"
            Write-Log 'Skipped' $p.Path '' $p.SizeBytes 'Kept copy no longer exists'
            continue
        }
        if (-not $cmdlet.ShouldProcess($p.Path, $verb)) { continue }

        $sidecars = @()
        if ($IncludeSidecars) { $sidecars = @(Get-Sidecars $p.Path) }

        if (Remove-OneFile $p.Path $p.SizeBytes 'Video') {
            $doneCount++
            $doneBytes += $p.SizeBytes
            [void]$touchedDirs.Add([IO.Path]::GetDirectoryName($p.Path))
            foreach ($s in $sidecars) {
                if ($keepAnywhere.Contains($s.FullName)) { continue }
                [void](Remove-OneFile $s.FullName $s.Length 'Sidecar')
            }
        }
    }
    Write-Progress -Activity $verb -Completed

    if ($RemoveEmptyFolders) {
        foreach ($dir in $touchedDirs) {
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
            $root = [IO.Path]::GetPathRoot($dir)
            $depth = @(($dir.Substring($root.Length)) -split '[\\/]' | Where-Object { $_ }).Count
            if ($depth -lt 2) { continue }      # never touch a drive/share root or a top-level folder
            $left = @(Get-ChildItem -LiteralPath $dir -Recurse -File -Force -ErrorAction SilentlyContinue)
            if (@($left | Where-Object { $videoExt.Contains($_.Extension) }).Count -gt 0) { continue }
            $leftBytes = [long](($left | Measure-Object Length -Sum).Sum)
            if ($leftBytes -gt 100MB) {
                Write-Warning "Folder still has $([Math]::Round($leftBytes / 1MB)) MB of other files, left in place: $dir"
                continue
            }
            if (-not $cmdlet.ShouldProcess($dir, "$verb (leftover folder)")) { continue }
            $ok = $true
            foreach ($f in $left) { if (-not (Remove-OneFile $f.FullName $f.Length 'Leftover')) { $ok = $false } }
            if ($ok) {
                try {
                    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop -WhatIf:$false -Confirm:$false
                    Write-Log 'FolderRemoved' $dir '' 0 'Empty after cleanup'
                }
                catch { Write-Warning "Could not remove folder $dir - $($_.Exception.Message)" }
            }
        }
    }
}
finally {
    if (-not $WhatIfPreference -and $log.Count -gt 0) {
        $log | Export-Csv -LiteralPath $LogPath -NoTypeInformation -Encoding UTF8
        Write-Host "Log: $LogPath"
    }
}

Write-Host ("Done: {0} file(s), {1:N1} GB." -f $doneCount, ($doneBytes / 1GB)) -ForegroundColor Green
if ($mode -eq 'Quarantine' -and $doneCount -gt 0) {
    Write-Host "Files are in $QuarantinePath. Check Plex for a few days, then delete that folder to free the space."
}

# ---------------- Tell Radarr / Sonarr / Plex ----------------
if ($WhatIfPreference -or $doneCount -eq 0) { return }
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

if ($RadarrUrl -and $RadarrApiKey) {
    try {
        Invoke-RestMethod -Method Post -Uri ($RadarrUrl.TrimEnd('/') + '/api/v3/command') -Headers @{ 'X-Api-Key' = $RadarrApiKey } `
            -ContentType 'application/json' -Body '{"name":"RescanMovie"}' | Out-Null
        Write-Host 'Radarr: library rescan started.'
    }
    catch { Write-Warning "Radarr rescan failed: $($_.Exception.Message)" }
}
if ($SonarrUrl -and $SonarrApiKey) {
    try {
        Invoke-RestMethod -Method Post -Uri ($SonarrUrl.TrimEnd('/') + '/api/v3/command') -Headers @{ 'X-Api-Key' = $SonarrApiKey } `
            -ContentType 'application/json' -Body '{"name":"RescanSeries"}' | Out-Null
        Write-Host 'Sonarr: library rescan started.'
    }
    catch { Write-Warning "Sonarr rescan failed: $($_.Exception.Message)" }
}
if ($PlexUrl -and $PlexToken) {
    try {
        Invoke-RestMethod -Method Get -Uri ($PlexUrl.TrimEnd('/') + '/library/sections/all/refresh?X-Plex-Token=' + [uri]::EscapeDataString($PlexToken)) | Out-Null
        Write-Host 'Plex: scan of all libraries started. Empty the trash in Plex afterwards (Library > ... > Empty Trash).'
    }
    catch { Write-Warning "Plex refresh failed: $($_.Exception.Message)" }
}
