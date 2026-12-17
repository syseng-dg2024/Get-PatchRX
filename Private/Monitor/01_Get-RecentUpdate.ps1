function Get-RecentUpdate {
<#
.SYNOPSIS
    Lists recently installed updates, newest first (Get-HotFix sorted by InstalledOn).
.PARAMETER Count
    Number of updates to show. Default 25.
#>
    [CmdletBinding()]
    param([int]$Count = 10)

    Get-HotFix |
        Sort-Object -Property InstalledOn -Descending |
        Select-Object -First $Count -Property InstalledOn, HotFixID, Description, InstalledBy |
        Format-Table -AutoSize
}
