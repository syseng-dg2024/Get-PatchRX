# ==============================================================================
# Private\004-Detectors.ps1
# Line-level error detection for CBS and Setup logs
# ==============================================================================

function Is-CBSError {
    param([string]$Line)
    if ($Line -match "^\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2},\s+Error\s") { return $true }
    if ($script:WUFSeed -and $Line.ToLower().Contains($script:WUFSeed))  { return $true }
    return $false
}

function Is-SetupError {
    param([string]$Line, [string]$FilePath)
    $fn = [System.IO.Path]::GetFileName($FilePath).ToLower()
    if ($fn -eq "setuperr.log")      { return $true }
    if ($fn -eq "setupapi.dev.log")  { return ($Line -match "^!!!") }
    if ($Line -match "^\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2},\s+(Error|Fatal Error)\s") { return $true }
    if ($Line -match 'Rolling back|Reboot failed') { return $true }
    if ($Line -match "`tFailure`t") { return $true }
    return $false
}
