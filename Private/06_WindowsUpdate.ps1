# Private\06_WindowsUpdate.ps1

# ---- 01_Backup-UpdateGotcha.ps1 ----
function Backup-UpdateGotcha {
    # Single backup set, overwritten each run
    param($Gotcha)

    if (Test-Path $script:BackupDir) { Get-ChildItem -LiteralPath $script:BackupDir -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $script:BackupDir -Force | Out-Null

    $regKeys = @()
    if ($Gotcha.Policies.Count) { $regKeys += $script:PolicyKey }   # includes the AU subkey
    foreach ($s in $Gotcha.Services) { $regKeys += "$($script:ServicesKey)\$($s.Name)" }

    $n = 0
    foreach ($rk in ($regKeys | Select-Object -Unique)) {
        $n++
        $regPath = $rk -replace '^HKLM:', 'HKLM'   # reg.exe syntax
        $file    = Join-Path $script:BackupDir ('{0:D2}_{1}.reg' -f $n, (Split-Path $rk -Leaf))
        & reg.exe export $regPath $file /y 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0 -and (Test-Path $file)) { Write-Log "BACKUP: exported $regPath to $file" }
        else { Write-Log "WARNING: could not export $regPath" }
    }

    $Gotcha | ConvertTo-Json -Depth 4 | Set-Content -Path (Join-Path $script:BackupDir 'detected.json') -Encoding UTF8
    Write-Log "BACKUP: folder $script:BackupDir"
}

# ---- 02_Clear-UpdateComponents.ps1 ----
function Clear-UpdateComponents {
    Write-Host 'This stops Windows Update services, deletes folders SoftwareDistribution, Download, DataStore, catroot2, CBS*.logs and BITS queue files, then restarts Windows Update services.' -ForegroundColor Yellow
    if (-not (Read-YesNo 'Reset Windows Update and clear the cache now?' $false)) {
        Write-Log 'Reset cancelled by user.'
        return
    }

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

# ---- 03_Get-ResultDescription.ps1 ----
function Get-ResultDescription ($val) {
    switch ($val) {
        0 { 'Not Started' }
        1 { 'In Progress' }
        2 { 'Succeeded' }
        3 { 'Succeeded With Errors' }
        4 { 'Failed' }
        5 { 'Aborted' }
        default { "Unknown ($val)" }
    }
}

# ---- 04_Install-OSUpdate.ps1 ----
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

# ---- 05_Restore-UpdateGotchaFix.ps1 ----
function Restore-UpdateGotchaFix {
    param($Changes)

    foreach ($p in @($Changes.Policies)) {
        try {
            Set-ItemProperty -Path $p.Key -Name $p.Value -Value ([int]$p.OriginalValue) -Type DWord -Force -ErrorAction Stop
            Write-Log "REVERT: $($p.Label) ($($p.Value)) restored to $($p.OriginalValue)"
        } catch { Write-Log "WARNING: could not restore $($p.Value) - $($_.Exception.Message). Backup: $script:BackupDir" }
    }

    foreach ($s in @($Changes.Services)) {
        try {
            Set-Service -Name $s.Name -StartupType $s.OriginalStartType -ErrorAction Stop
            Write-Log "REVERT: service $($s.Name) restored to $($s.OriginalStartType)"
        } catch { Write-Log "WARNING: could not restore $($s.Name) - $($_.Exception.Message). Backup: $script:BackupDir" }
    }
}

# ---- 06_Set-UpdateGotchaFix.ps1 ----
function Set-UpdateGotchaFix {
    param($Gotcha)
    $changes = [pscustomobject]@{ Policies = @(); Services = @() }

    foreach ($p in $Gotcha.Policies) {
        try {
            Set-ItemProperty -Path $p.Key -Name $p.Value -Value 0 -Type DWord -Force -ErrorAction Stop
            Write-Log "FIX: $($p.Label) ($($p.Value)) set to 0 (was $($p.OriginalValue))"
            $changes.Policies += $p
        } catch { Write-Log "WARNING: could not change $($p.Value) - $($_.Exception.Message)" }
    }

    foreach ($s in $Gotcha.Services) {
        try {
            Set-Service -Name $s.Name -StartupType Manual -ErrorAction Stop
            Write-Log "FIX: service $($s.Name) StartType changed from Disabled to Manual"
            $changes.Services += $s
        } catch { Write-Log "WARNING: could not enable $($s.Name) - $($_.Exception.Message)" }
    }

    return $changes
}

# ---- Invoke-WindowsUpdate.ps1 ----
function Invoke-WindowsUpdate {
<#
.SYNOPSIS
    Resets Windows Update components and installs updates via a scheduled task.
.DESCRIPTION
    Checks for conditions that block Windows Update (policies, disabled
    services, pending reboot, low disk), optionally relaxes them for the run,
    clears update caches and CBS.log, then installs updates as SYSTEM in a
    scheduled task and shows the live log.
.PARAMETER RunTask
    Internal. Used by the scheduled task. Do not specify manually.
.PARAMETER ApplyFix
    Internal. Set by the prompt and passed to the scheduled task.
#>
    [CmdletBinding()]
    param(
        [switch]$RunTask,
        [switch]$ApplyFix
    )

    if (-not (Test-IsAdmin)) { Write-Warning 'Run as Administrator.'; return }

    $LogPath   = Join-Path $script:LogDir   'Invoke-WindowsUpdate.log'
    $StatePath = Join-Path $script:StateDir 'Invoke-WindowsUpdate.gotcha-state.json'

    # MODE 1: check, prompt, register and launch the scheduled task
    if (-not $RunTask) {
        Remove-Item -LiteralPath $LogPath -Force -ErrorAction SilentlyContinue
        New-Item -ItemType File -Path $LogPath -Force | Out-Null
        $script:LogFile = $LogPath
        $interactive = ($Host.Name -ne 'ServerRemoteHost')

        try {
            Write-Log "Application folder: $script:AppRoot"
            Write-Log 'Pre-run gotcha check:'
            $gotcha = Get-UpdateGotcha
            $apply  = $false

            if ($gotcha.Any) {
                Write-Host ''
                Write-Warning 'Issues were detected that can block or delay updates (see GOTCHA lines).'
                if ($gotcha.Policies.Count -or $gotcha.Services.Count) {
                    Write-Host 'The script can temporarily change these and restore them afterward:'
                    $gotcha.Policies | ForEach-Object {
                        Write-Host "  Policy : $($_.Value) = $($_.OriginalValue), will be set to 0" }
                    $gotcha.Services | ForEach-Object {
                        Write-Host "  Service: $($_.Name) Disabled, will be set to Manual" }
                    Write-Host "Affected registry keys are exported to $script:BackupDir first."
                    if ($gotcha.RebootPending -or $gotcha.FreeGB -lt $script:MinFreeGB) {
                        Write-Host 'Pending reboot and low disk space cannot be fixed by the script.'
                    }
                    if ($interactive) {
                        $answer = Read-Host 'Temporarily change these settings for the run? (Y/N)'
                        if ($answer -match '^(y|yes)$') {
                            $apply = $true
                            Write-Log 'User approved temporary changes. They will be reverted.'
                        } else {
                            Write-Log 'User declined changes. Continuing without modifying settings.'
                        }
                    } else {
                        Write-Log 'Non-interactive session. Continuing without modifying settings.'
                    }
                } elseif ($interactive) {
                    Read-Host 'Press Enter to continue anyway' | Out-Null
                }
            } else {
                Write-Log 'No gotchas detected.'
            }

            if (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue) {
                Write-Log "Existing task '$($script:TaskName)' found. Removing..."
                Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false
            }

            $psd1    = $script:ModulePsd1.Replace("'", "''")
            $command = "Import-Module -Force '$psd1'; Invoke-WindowsUpdate -RunTask"
            if ($apply) { $command += ' -ApplyFix' }
            $TaskArgs = "-NonInteractive -NoProfile -ExecutionPolicy Bypass -Command `"$command`""

            $action   = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $TaskArgs
            $trigger  = New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds(10)
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries `
                -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 4)
            $princ    = New-ScheduledTaskPrincipal -UserId 'SYSTEM' `
                -LogonType ServiceAccount -RunLevel Highest
            Register-ScheduledTask -TaskName $script:TaskName -Action $action `
                -Trigger $trigger -Settings $settings -Principal $princ -Force | Out-Null

            Write-Log "Scheduled task '$($script:TaskName)' registered. Updates run in the background."
        } finally {
            $script:LogFile = $null
        }

        Watch-PatchRXLog -Path $LogPath -TaskName $script:TaskName
        return
    }

    # MODE 2: running inside the scheduled task (Start-Transcript writes the log)
    Start-Transcript -Path $LogPath -Append | Out-Null
    $script:TranscriptActive = $true

    $fixState = $null
    try {
        # Recover from an interrupted earlier run (e.g. reboot mid-task)
        if (Test-Path $StatePath) {
            Write-Log 'Leftover gotcha state found from an interrupted run. Restoring it first.'
            Restore-UpdateGotchaFix -Changes (Get-Content -Path $StatePath -Raw | ConvertFrom-Json)
            Remove-Item -Path $StatePath -Force -ErrorAction SilentlyContinue
        }

        $gotcha = Get-UpdateGotcha

        if ($ApplyFix -and ($gotcha.Policies.Count -or $gotcha.Services.Count)) {
            Backup-UpdateGotcha -Gotcha $gotcha
            $fixState = Set-UpdateGotchaFix -Gotcha $gotcha
            $fixState | ConvertTo-Json -Depth 5 | Set-Content -Path $StatePath -Encoding UTF8
        }

        Install-OSUpdate
    }
    finally {
        if ($fixState) {
            Restore-UpdateGotchaFix -Changes $fixState
            Remove-Item -Path $StatePath -Force -ErrorAction SilentlyContinue
            Write-Log "Original settings restored. Backups kept in $script:BackupDir"
        }
        Stop-Transcript | Out-Null
        $script:TranscriptActive = $false
        if (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false
        }
    }
}
