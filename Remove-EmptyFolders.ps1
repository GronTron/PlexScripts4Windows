<#
  Removes folders under your Plex library roots that contain no video files
  (leftover .nfo/.jpg/.srt-only folders and empty folders). The roots
  themselves are never removed.

  Usage:
    .\Remove-EmptyFolders.ps1 -WhatIf                  # preview, deletes nothing
    .\Remove-EmptyFolders.ps1                          # clean the folders set below
    .\Remove-EmptyFolders.ps1 -Path 'D:\Media\Movies'  # clean other folders
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    # ================= CONFIGURATION: change these for your server =================

    # Library root folder(s) to clean up, e.g. @('D:\Media\TV', 'E:\TV'). Empty = the script stops and asks you to set it.
    [string[]]$Path = @(),

    # Only remove the first N folders, e.g. 20, to try it out on a few first. 0 = no limit.
    # Also works as -First 20 on the command line.
    [Alias('First')][int]$Limit = 0,

    # Ask you to type YES before deleting anything. $false = run without stopping.
    [bool]$AskToConfirm = $false

    # ===============================================================================
)

# File extensions that count as video files
$videoExtensions = @(
    ".mkv", ".mp4", ".m4v", ".avi", ".mov", ".wmv", ".mpg", ".mpeg",
    ".ts", ".m2ts", ".mts", ".flv", ".webm", ".vob", ".divx", ".3gp"
)

# Returns $true if the folder, or any folder below it, contains a video file
Function Test-HasVideo([string]$path)
{
    $video = Get-ChildItem -Force -Recurse -File -LiteralPath $path -ErrorAction SilentlyContinue |
        Where-Object { $videoExtensions -contains $_.Extension.ToLower() } |
        Select-Object -First 1

    return ($null -ne $video)
}

# Remove folders that contain no video files (including empty folders)
Function Remove-FoldersWithoutVideo([string]$path)
{
    Foreach ($subFolder in Get-ChildItem -Force -LiteralPath $path -Directory)
    {
        If (Test-HasVideo -path $subFolder.FullName)
        {
            # This folder has video somewhere inside it, so keep it,
            # but check its subfolders for ones without video
            Remove-FoldersWithoutVideo -path $subFolder.FullName
        }
        Else
        {
            # No video anywhere inside: remove the folder and everything in it
            # Exclude folder: If (-Not($subFolder.FullName.Contains("DfsrPrivate")))
            If ($Limit -gt 0 -and $script:removed -ge $Limit) { $script:skippedByLimit++; Continue }
            Write-Host "Removing folder without video '$($subFolder.FullName)'"
            Remove-Item -Force -Recurse -LiteralPath $subFolder.FullName
            $script:removed++
        }
    }
}

# Run the script
# Stop if no folder has been set, so nothing is cleaned by accident
If (-Not $Path -or @($Path | Where-Object { $_ }).Count -eq 0)
{
    Write-Host "No folder set. Put your library folder(s) in `$Path at the top of $PSCommandPath, or run with -Path 'D:\Media\TV' (try -WhatIf first)." -ForegroundColor Yellow
    Return
}
If ($AskToConfirm -and -not $WhatIfPreference)
{
    $answer = Read-Host "Permanently delete folders without video under $($Path -join ', ')? Type YES to continue"
    If ($answer -cne 'YES') { Write-Host 'Cancelled. Nothing was changed.'; Return }
}
$script:removed = 0; $script:skippedByLimit = 0
Foreach ($root in $Path)
{
    If (-Not (Test-Path -LiteralPath $root -PathType Container))
    {
        Write-Warning "Folder not found, skipped: '$root'. Check -Path at the top of $PSCommandPath."
        Continue
    }
    Remove-FoldersWithoutVideo -path $root
}
If ($script:skippedByLimit -gt 0)
{
    Write-Host "Stopped at `$Limit ($Limit folders). $($script:skippedByLimit) more folder(s) without video were left for the next run." -ForegroundColor Yellow
}
