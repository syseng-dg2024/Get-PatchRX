# Private\01_Common.ps1

# ---- 02_Write-Log.ps1 ----
function Write-Log {
    param([string]$Message, [switch]$LogOnly)
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    if (-not $LogOnly) { Write-Host $line }
    # While a transcript is running it captures Write-Host, so do not write twice
    if ($script:LogFile -and -not $script:TranscriptActive) { Add-Content -Path $script:LogFile -Value $line }
}

# ---- 03_Get-UpdateGotcha.ps1 ----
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

# ---- 04_Test-IsAdmin.ps1 ----
function Test-IsAdmin {
    $g = (whoami /groups) -join "`n"
    return [bool]($g -match 'S-1-16-(12288|16384)')
}

# ---- 05_Watch-PatchRxLog.ps1 ----
function Watch-PatchRXLog {
    # Streams new log lines until the task finishes or you press Q.
    param([string]$Path, [string]$TaskName)

    Write-Host 'Showing the live log. Press Q to stop; the task keeps running.'
    Write-Host ''

    $read = @(Get-Content -Path $Path -ErrorAction SilentlyContinue).Count
    $started = Get-Date
    $seenRunning = $false
    while ($true) {
        $all = @(Get-Content -Path $Path -ErrorAction SilentlyContinue)
        if ($all.Count -gt $read) {
            $all[$read..($all.Count - 1)] | ForEach-Object { Write-Host $_ }
            $read = $all.Count
        }

        try {
            if ($Host.UI.RawUI.KeyAvailable) {
                $k = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
                if ($k.Character -eq 'q' -or $k.Character -eq 'Q') {
                    Write-Host 'Stopped watching. The task is still running.'
                    return
                }
            }
        } catch { }

        $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($task -and $task.State -eq 'Running') { $seenRunning = $true }
        $secs = ((Get-Date) - $started).TotalSeconds
        $done = (-not $task) -or ($task.State -eq 'Ready' -and ($seenRunning -or $secs -gt 60))
        if ($done) {
            Start-Sleep -Seconds 2
            $all = @(Get-Content -Path $Path -ErrorAction SilentlyContinue)
            if ($all.Count -gt $read) {
                $all[$read..($all.Count - 1)] | ForEach-Object { Write-Host $_ }
            }
            Write-Host 'The update task has finished.'
            return
        }
        Start-Sleep -Milliseconds 1000
    }
}

# ---- 06_ConvertTo-KbList.ps1 ----
function ConvertTo-KbList {
    # Parses "5134786, KB5143581" into validated KB strings. Throws on a bad value.
    param([string[]]$Text)
    $list = @($Text | ForEach-Object { $_ -split '[,;\s]+' } | Where-Object { $_ } |
              ForEach-Object { 'KB' + ($_ -replace '\D', '') } | Select-Object -Unique)
    foreach ($k in $list) { if ($k -notmatch '^KB\d{6,8}$') { throw "Invalid KB: $k" } }
    $list
}

# ---- 04_Read-YesNo.ps1 ----
function Read-YesNo {
    param([string]$Question, [bool]$DefaultYes)
    $label = if ($DefaultYes) { 'Y' } else { 'N' }
    $answer = (Read-Host "$Question (Y/N, Enter = $label)").Trim().ToUpper()
    if (-not $answer) { return $DefaultYes }
    return ($answer -eq 'Y')
}
