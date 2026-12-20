# Removes empty folders under a library folder.
# Superseded by ..\Remove-EmptyFolders.ps1, kept for reference.
param(
    # CONFIGURATION: the folder to clean up, e.g. 'D:\Media\Movies'. Empty = the script stops.
    [string]$Path = ''
)
if (-not $Path) { Write-Host "No folder set. Put the folder in `$Path at the top of this script, or run with -Path 'D:\Media\Movies'."; return }

gci -LiteralPath $Path -Recurse | foreach {
   if( $_.psiscontainer -eq $true){
      if((gci -LiteralPath $_.FullName) -eq $null){
         Write-Output "Removing Empty folder $($_.FullName)"
         $_.FullName | Remove-Item -Force
      }
}}
