# Removes empty folders under a library folder.
# Superseded by ..\Remove-EmptyFolders.ps1, kept for reference.
param(
    # CONFIGURATION: the folder to clean up
    [string]$Path = 'G:\Movies'
)

gci -LiteralPath $Path -Recurse | foreach {
   if( $_.psiscontainer -eq $true){
      if((gci -LiteralPath $_.FullName) -eq $null){
         Write-Output "Removing Empty folder $($_.FullName)"
         $_.FullName | Remove-Item -Force
      }
}}
