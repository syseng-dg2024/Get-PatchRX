function Install-OSUpdate {
    Write-Host "`nUpdating OS - $(Get-Date)"
    $mode = $ExecutionContext.SessionState.LanguageMode
    if ($mode -ne 'FullLanguage') {
        Write-Host "Language mode is $mode. COM is blocked; using UsoClient."
        Write-Host 'No per-update results here. Run the Failure Report afterward.'
        foreach ($a in 'StartScan', 'StartDownload', 'StartInstall') {
            Write-Host "$(Get-Date) - UsoClient $a"
            Start-Process UsoClient.exe -ArgumentList $a -Wait -NoNewWindow
            Start-Sleep -Seconds 5
        }
        Write-Host 'Requests sent. Watch the install with menu option 5.'
        return
    }

    $list = @('IsInstalled=0', 'IsHidden=0')
    if (-not $script:IncludeOptional) {
        $list += 'BrowseOnly=0'; $list += 'AutoSelectOnWebSites=1'
    }
    if (-not $script:IncludeDrivers) { $list += "Type='Software'" }
    $Criteria = $list -join ' AND '
    Write-Host "Include optional updates : $script:IncludeOptional"
    Write-Host "Include driver updates   : $script:IncludeDrivers"

    Write-Host 'Searching for updates...'
    $Searcher = New-Object -ComObject Microsoft.Update.Searcher
    $Found    = $Searcher.Search($Criteria).Updates
    if ($Found.Count -eq 0) { Write-Host 'No updates found.'; return }
    Write-Host "$($Found.Count) update(s) found.`n"

    $Session = New-Object -ComObject Microsoft.Update.Session
    for ($i = 0; $i -lt $Found.Count; $i++) {
        $u = $Found.Item($i)
        $n = "[$($i+1)/$($Found.Count)]"
        if (-not $script:IncludeOptional -and
            ($u.BrowseOnly -or -not $u.AutoSelectOnWebSites)) {
            Write-Host "$n Skipping optional: $($u.Title)"; continue
        }
        if (-not $script:IncludeDrivers -and $u.Driver) {
            Write-Host "$n Skipping driver: $($u.Title)"; continue
        }
        $Coll = New-Object -ComObject Microsoft.Update.UpdateColl
        $Coll.Add($u) | Out-Null

        Write-Host ('-' * 60)
        Write-Host "$n $($u.Title)"
        Write-Host "KB: $($u.KBArticleIDs | Select-Object -First 1)"

        Write-Host "$(Get-Date) - Downloading..."
        $Dl = $Session.CreateUpdateDownloader()
        $Dl.Updates = $Coll
        $DlRes = $Dl.Download()
        Write-Host "Download Result : $(Get-ResultDescription $DlRes.ResultCode)"

        Write-Host "$(Get-Date) - Installing..."
        $Inst = New-Object -ComObject Microsoft.Update.Installer
        $Inst.Updates = $Coll
        $Res  = $Inst.Install()
        $One  = $Res.GetUpdateResult(0)
        Write-Host "Install Result  : $(Get-ResultDescription $One.ResultCode)"
        Write-Host "Install HResult : 0x$($One.HResult.ToString('X8'))"
        if ($Res.RebootRequired) { Write-Host 'Reboot required after this update.' }
        Write-Host "$(Get-Date) - Done.`n"
    }
    Write-Host ('=' * 60)
    Write-Host "All updates processed - $(Get-Date)"
}