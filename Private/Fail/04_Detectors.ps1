function Is-WUFError {
    param([string]$Line, [string]$FilePath)
    $fn = (Split-Path $FilePath -Leaf).ToLower()
    if ($fn -eq 'setuperr.log')     { return $true }
    if ($fn -eq 'setupapi.dev.log') { return ($Line -match '^!!!') }
    return ($Line -match $script:WUFErrRx)
}