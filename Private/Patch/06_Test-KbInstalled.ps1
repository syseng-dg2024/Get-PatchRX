function Test-KbInstalled {
    param([string]$Kb, [string[]]$Packages, [string[]]$FixedBuild)
    $current = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $have = [version]"10.0.$($current.CurrentBuild).$($current.UBR)"
    foreach ($build in $FixedBuild) {
        if ($build -like '10.0.*' -and $have -ge [version]$build) { return $true }
    }
    (@(Get-HotFix -Id $Kb -ErrorAction SilentlyContinue).Count -gt 0) -or (@($Packages | Where-Object { $_ -match $Kb }).Count -gt 0)
}