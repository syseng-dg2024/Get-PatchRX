function Watch-PatchRXLog {
    # Streams new lines from a log file until the scheduled task is finished, or the user presses Q.
    param([string]$Path, [string]$TaskName)

    Write-Host 'Showing the live log below. Press Q to stop watching; the task keeps running.'
    Write-Host ''

    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite,Delete')
    $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::UTF8, $true)
    try {
        $null = $reader.ReadToEnd()      # already shown by Write-Log
        $started = Get-Date
        $seenRunning = $false
        while ($true) {
            while ($null -ne ($line = $reader.ReadLine())) { Write-Host $line }

            try {
                if ([Console]::KeyAvailable -and ([Console]::ReadKey($true).Key -eq 'Q')) {
                    Write-Host 'Stopped watching. The task is still running in the background.'
                    return
                }
            } catch { }

            $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
            if ($task -and $task.State -eq 'Running') { $seenRunning = $true }
            $finished = (-not $task) -or ($task.State -eq 'Ready' -and ($seenRunning -or ((Get-Date) - $started).TotalSeconds -gt 60))
            if ($finished) {
                Start-Sleep -Seconds 2
                while ($null -ne ($line = $reader.ReadLine())) { Write-Host $line }
                Write-Host 'The update task has finished.'
                return
            }
            Start-Sleep -Milliseconds 1000
        }
    } finally {
        $reader.Dispose()
        $stream.Dispose()
    }
}
