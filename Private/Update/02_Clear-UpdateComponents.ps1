function Clear-UpdateComponents {
    Write-Log 'Resetting Windows Update components'

    # 1. Stop services (retry and verify)
    foreach ($name in $script:UpdateServices) {
        if (-not (Get-Service $name -ErrorAction SilentlyContinue)) { continue }
        for ($try = 1; $try -le $script:ServiceStopRetries -and (Get-Service $name).Status -ne 'Stopped'; $try++) {
            try { Stop-Service -Name $name -Force -ErrorAction Stop } catch { }
            try { (Get-Service $name).WaitForStatus('Stopped', [TimeSpan]::FromSeconds($script:ServiceStopWaitSeconds)) } catch { }
        }
        $state = (Get-Service $name).Status
        if ($state -eq 'Stopped') { Write-Log "Stopped $name" } else { Write-Log "WARNING: $name is still $state" }
    }

    # 2. Delete every item matching the clean-up targets (delete only, nothing renamed or copied)
    foreach ($target in $script:CleanTargets) {
        if (-not (Test-Path -LiteralPath $target.Dir)) { continue }
        foreach ($filter in $target.Filters) {
            foreach ($item in @(Get-ChildItem -LiteralPath $target.Dir -Filter $filter -Force -ErrorAction SilentlyContinue)) {
                Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue
                if (Test-Path -LiteralPath $item.FullName) { Write-Log "WARNING: could not delete $($item.FullName)" }
                else { Write-Log "Deleted $($item.FullName)" }
            }
        }
    }

    # 3. Start services in reverse order (skip any that are still Disabled)
    $startOrder = @($script:UpdateServices)
    [array]::Reverse($startOrder)
    foreach ($name in $startOrder) {
        $svc = Get-Service $name -ErrorAction SilentlyContinue
        if (-not $svc -or $svc.StartType -eq 'Disabled') { continue }
        try { Start-Service -Name $name -ErrorAction Stop; Write-Log "Started $name" }
        catch { Write-Log "WARNING: could not start $name - $($_.Exception.Message)" }
    }

    Write-Log 'Windows Update reset complete.'
}
