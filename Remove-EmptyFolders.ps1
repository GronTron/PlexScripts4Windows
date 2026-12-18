# Set to $true to test the script (shows what would be removed, deletes nothing)
$whatIf = $false

# Root folder to clean up. The root itself is never removed.
$rootPath = "G:\TV"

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
            Remove-Item -Force -Recurse -LiteralPath $subFolder.FullName -WhatIf:$whatIf
        }
    }
}

# Run the script
Remove-FoldersWithoutVideo -path $rootPath
