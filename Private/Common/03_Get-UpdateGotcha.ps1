function Get-UpdateGotcha {
    $checks = @(
        @{ Label='Defer quality updates'; Key=$script:PolicyKey;   Value='DeferQualityUpdates' },
        @{ Label='Quality deferral days'; Key=$script:PolicyKey;   Value='DeferQualityUpdatesPeriodInDays' },
        @{ Label='Defer feature updates'; Key=$script:PolicyKey;   Value='DeferFeatureUpdates' },
        @{ Label='Feature deferral days'; Key=$script:PolicyKey;   Value='DeferFeatureUpdatesPeriodInDays' },
        @{ Label='Pause quality updates'; Key=$script:PolicyKey;   Value='PauseQualityUpdates' },
        @{ Label='Block WU internet';     Key=$script:PolicyKey;   Value='DoNotConnectToWindowsUpdateInternetLocations' },
        @{ Label='Use WSUS';              Key=$script:PolicyKeyAU; Value='UseWUServer' },
        @{ Label='Disable WU access';     Key=$script:PolicyKey;   Value='DisableWindowsUpdateAccess' })
    $policies = @(foreach ($check in $checks) {
        $current = (Get-ItemProperty $check.Key -Name $check.Value -ErrorAction SilentlyContinue).($check.Value)
        if ($null -ne $current -and $current -ne 0) {
            Write-Log "GOTCHA: $($check.Label) ($($check.Value)) = $current"
            [pscustomobject]@{ Label=$check.Label; Key=$check.Key; Value=$check.Value; OriginalValue=$current }
        }
    })
    $services = @(foreach ($name in $script:UpdateServices) {
        $service = Get-Service $name -ErrorAction SilentlyContinue
        if ($service -and $service.StartType -eq 'Disabled') {
            Write-Log "GOTCHA: service $name is Disabled"
            [pscustomobject]@{ Name=$name; OriginalStartType='Disabled' }
        }
    })
    $rebootPending = [bool]($script:RebootPendingKeys | Where-Object { Test-Path $_ })
    if ($rebootPending) { Write-Log 'GOTCHA: a reboot is already pending. Installs may fail until you reboot.' }
    $freeGB = [math]::Round((Get-PSDrive $script:SystemDrive).Free / 1GB, 1)
    if ($freeGB -lt $script:MinFreeGB) { Write-Log "GOTCHA: only $freeGB GB free on $($script:SystemDrive):." }
    [pscustomobject]@{
        Policies      = $policies
        Services      = $services
        RebootPending = $rebootPending
        FreeGB        = $freeGB
        Any           = [bool]($policies.Count -or $services.Count -or $rebootPending -or $freeGB -lt $script:MinFreeGB)
    }
}
