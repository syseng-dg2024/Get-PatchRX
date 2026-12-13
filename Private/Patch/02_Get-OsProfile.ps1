function Get-OsProfile {
    $os = Get-CimInstance Win32_OperatingSystem
    if ($os.Caption -match 'Server (\d{4})') {
        $regex = "Windows Server $($Matches[1])(?! R2)"; $tag = "Windows Server $($Matches[1])"
    } elseif ($os.Caption -match 'Windows (10|11)') {
        $regex = 'Windows (10|11)'; $tag = "Windows $($Matches[1])"
    } else { $regex = 'Windows'; $tag = 'Windows' }
    [pscustomobject]@{ Caption = $os.Caption; Build = $os.BuildNumber; ProductRegex = $regex; CatalogTag = $tag }
}