function Write-Log {
    param([string]$Message)
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Write-Host $line
    # While a transcript is running it already captures Write-Host, so do not write twice
    if ($script:LogFile -and -not $script:TranscriptActive) { Add-Content -Path $script:LogFile -Value $line }
}
