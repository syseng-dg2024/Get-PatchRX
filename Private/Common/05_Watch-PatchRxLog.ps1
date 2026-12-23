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