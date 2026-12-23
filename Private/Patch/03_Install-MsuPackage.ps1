function Install-MsuPackage {
    param([string]$Kb, [string]$Path)
    Write-Log "Installing $Kb (can take 10-30 min; wusa gives no percent)..."
    $process = Start-Process wusa.exe -ArgumentList "`"$Path`" /quiet /norestart" -PassThru
    $start = Get-Date
    $ProgressPreference = 'Continue'
    while (-not $process.HasExited) {
        $span = (Get-Date) - $start
        Write-Progress -Id 2 -ParentId 1 -Activity "Installing $Kb" `
            -Status ("{0:hh\:mm\:ss} elapsed" -f $span) -PercentComplete -1
        Start-Sleep 2
    }
    Write-Progress -Id 2 -Activity "Installing $Kb" -Completed
    $ProgressPreference = 'SilentlyContinue'
    Write-Log "$Kb wusa exit $($process.ExitCode) (0 ok, 3010 ok+reboot, 2359302 already installed, 2149842967 not applicable)"
    $process.ExitCode
}