function Install-OSUpdate {

    Write-Host "`nUpdating OS - $(Get-Date)"

    $CriteriaList = @('IsInstalled=0', 'IsHidden=0')
    if (-not $script:IncludeOptional) { $CriteriaList += 'BrowseOnly=0'; $CriteriaList += 'AutoSelectOnWebSites=1' }
    if (-not $script:IncludeDrivers)  { $CriteriaList += "Type='Software'" }
    $Criteria = $CriteriaList -join ' AND '

    Write-Host "Include optional updates : $script:IncludeOptional"
    Write-Host "Include driver updates   : $script:IncludeDrivers"

    Write-Host 'Searching for updates...'
    $Searcher     = New-Object -ComObject Microsoft.Update.Searcher
    $SearchResult = $Searcher.Search($Criteria).Updates

    if ($SearchResult.Count -eq 0) {
        Write-Host 'No updates found.'
        return
    }

    Write-Host "$($SearchResult.Count) update(s) found.`n"

    $Session = New-Object -ComObject Microsoft.Update.Session

    for ($i = 0; $i -lt $SearchResult.Count; $i++) {

        $Update = $SearchResult.Item($i)

        if (-not $script:IncludeOptional -and ($Update.BrowseOnly -or -not $Update.AutoSelectOnWebSites)) {
            Write-Host "[$($i+1)/$($SearchResult.Count)] Skipping optional: $($Update.Title)"
            continue
        }
        if (-not $script:IncludeDrivers -and $Update.Driver) {
            Write-Host "[$($i+1)/$($SearchResult.Count)] Skipping driver: $($Update.Title)"
            continue
        }

        $UpdateColl = New-Object -ComObject Microsoft.Update.UpdateColl
        $UpdateColl.Add($Update) | Out-Null

        Write-Host '------------------------------------------------------------'
        Write-Host "[$($i+1)/$($SearchResult.Count)] $($Update.Title)"
        Write-Host "KB: $($Update.KBArticleIDs | Select-Object -First 1)"

        Write-Host "$(Get-Date) - Downloading..."
        $Downloader         = $Session.CreateUpdateDownloader()
        $Downloader.Updates = $UpdateColl
        $DownloadResult     = $Downloader.Download()
        Write-Host "Download Result     : $(Get-ResultDescription $DownloadResult.ResultCode)"

        Write-Host "$(Get-Date) - Installing..."
        $Installer         = New-Object -ComObject Microsoft.Update.Installer
        $Installer.Updates = $UpdateColl
        $InstallResult     = $Installer.Install()

        $UpdateResult = $InstallResult.GetUpdateResult(0)
        Write-Host "Install Result      : $(Get-ResultDescription $UpdateResult.ResultCode)"
        Write-Host "Install HResult     : 0x$($UpdateResult.HResult.ToString('X8'))"

        if ($InstallResult.RebootRequired) { Write-Host 'Reboot required after this update.' }

        Write-Host "$(Get-Date) - Done.`n"
    }

    Write-Host '============================================================'
    Write-Host "All updates processed - $(Get-Date)"
}
