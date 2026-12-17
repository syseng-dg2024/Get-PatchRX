function Invoke-WindowsUpdate {
<#
.SYNOPSIS
    Resets Windows Update components and installs updates through a background scheduled task.

.DESCRIPTION
    Checks for conditions that block Windows Update (policies, disabled services, pending reboot,
    low disk space), optionally relaxes them for the run, clears the update caches and CBS.log,
    then installs updates as SYSTEM in a scheduled task and shows the live log.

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

    # -----------------------------------------------------------
    # MODE 1: check, prompt, register and launch the scheduled task
    # -----------------------------------------------------------
    if (-not $RunTask) {

        Remove-Item -LiteralPath $LogPath -Force -ErrorAction SilentlyContinue
        New-Item -ItemType File -Path $LogPath -Force | Out-Null
        $script:LogFile = $LogPath

        try {
            Write-Log "Application folder: $script:AppRoot"
            Write-Log 'Pre-run gotcha check:'
            $gotcha = Get-UpdateGotcha
            $apply  = $false

            if ($gotcha.Any) {
                Write-Host ''
                Write-Warning 'Issues were detected that can block or delay Windows Updates (see the GOTCHA lines above).'
                if ($gotcha.Policies.Count -or $gotcha.Services.Count) {
                    Write-Host 'The script can temporarily change the following and restore them when it finishes:'
                    $gotcha.Policies | ForEach-Object { Write-Host "  Policy : $($_.Value) = $($_.OriginalValue), will be set to 0" }
                    $gotcha.Services | ForEach-Object { Write-Host "  Service: $($_.Name) Disabled, will be set to Manual" }
                    Write-Host "The affected registry keys are exported to $script:BackupDir before any change."
                    if ($gotcha.RebootPending -or $gotcha.FreeGB -lt $script:MinFreeGB) {
                        Write-Host 'Pending reboot and low disk space cannot be fixed by the script.'
                    }
                    if ([Environment]::UserInteractive) {
                        $answer = Read-Host 'Temporarily change these settings for the update run? (Y/N)'
                        if ($answer -match '^(y|yes)$') {
                            $apply = $true
                            Write-Log 'User approved temporary changes. They will be reverted after the run.'
                        } else {
                            Write-Log 'User declined changes. Continuing without modifying settings.'
                        }
                    } else {
                        Write-Log 'Non-interactive session. No prompt possible, continuing without modifying settings.'
                    }
                } elseif ([Environment]::UserInteractive) {
                    Read-Host 'Press Enter to continue anyway' | Out-Null
                }
            } else {
                Write-Log 'No gotchas detected.'
            }
                        if ($gotcha.Any -and [Environment]::UserInteractive) {
                $proceed = Read-Host "Issues were detected. Proceed with Windows Update? (Y/N)"
                if ($proceed -notmatch '^(y|yes)$') {
                    Write-Log "User chose not to proceed. Exiting without changes."
                    return
                }
                Write-Log "User chose to proceed."
            }

            if (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue) {
                Write-Log "Existing task '$($script:TaskName)' found. Removing..."
                Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false
            }

            $psd1    = $script:ModulePsd1.Replace("'", "''")
            $command = "Import-Module -Force '$psd1'; Invoke-WindowsUpdate -RunTask"
            if ($apply) { $command += ' -ApplyFix' }
            $TaskArgs = "-NonInteractive -NoProfile -ExecutionPolicy Bypass -Command `"$command`""

            Register-ScheduledTask -TaskName $script:TaskName `
                -Action    (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $TaskArgs) `
                -Trigger   (New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds(10)) `
                -Settings  (New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 4)) `
                -Principal (New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest) `
                -Force | Out-Null

            Write-Log "Scheduled task '$($script:TaskName)' registered. Updates will run in the background."
        } finally {
            $script:LogFile = $null
        }

        Watch-PatchRXLog -Path $LogPath -TaskName $script:TaskName
        return
    }

    # -----------------------------------------------------------
    # MODE 2: running inside the scheduled task (Start-Transcript writes the log)
    # -----------------------------------------------------------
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
        if ($gotcha.RebootPending) {
            Write-Log 'Reboot already pending. Skipping the component reset to avoid disturbing staged updates. Reboot and run again.'
            return
        }
        Clear-UpdateComponents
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
