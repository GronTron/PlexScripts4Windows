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

    # Library root folder(s) to clean up. Add more separated by commas.
    [string[]]$Path = @('G:\TV'),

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
            Write-Host "Removing folder without video '$($subFolder.FullName)'"
            Remove-Item -Force -Recurse -LiteralPath $subFolder.FullName
        }
    }
}

# Run the script
If ($AskToConfirm -and -not $WhatIfPreference)
{
    $answer = Read-Host "Permanently delete folders without video under $($Path -join ', ')? Type YES to continue"
    If ($answer -cne 'YES') { Write-Host 'Cancelled. Nothing was changed.'; Return }
}
Foreach ($root in $Path)
{
    If (-Not (Test-Path -LiteralPath $root -PathType Container))
    {
        Write-Warning "Folder not found, skipped: '$root'. Check -Path at the top of $PSCommandPath."
        Continue
    }
    Remove-FoldersWithoutVideo -path $root
}
