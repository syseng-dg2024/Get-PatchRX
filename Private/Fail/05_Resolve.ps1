# ==============================================================================
# Private\005-Resolve.ps1
# HRESULT resolution - maps codes to names and recommended actions
# ==============================================================================

function Resolve-HRESULT {
    param([string]$HRESULTString)
    if (-not $HRESULTString -or $HRESULTString -eq "") { return @{ Display = "N/A"; Actions = "" } }
    $Codes   = $HRESULTString -split ",\s*"
    $Display = @()
    $Actions = @()
    foreach ($Code in $Codes) {
        $Key = $Code.Trim().ToLower()
        if ($script:HRESULTLookup.ContainsKey($Key)) {
            $Entry    = $script:HRESULTLookup[$Key]
            $Display += "<strong>$Key</strong> - $($Entry.Name)"
            $Actions += "<em>$Key :</em> $($Entry.Action)"
        } else {
            $Display += "<strong>$Key</strong> - Unknown"
            $Actions += "<em>$Key :</em> Unknown HRESULT. Cross-reference docs.microsoft.com/windows/win32/debug/system-error-codes or open a support case."
        }
    }
    return @{ Display = $Display -join "<br>"; Actions = $Actions -join "<br><br>" }
}

function Get-WUFRootCause {
    param([array]$Failures)
    if ($script:WUFSeed) {
        $m = $Failures | Where-Object { $_.Time -and $_.HRESULTs -match [regex]::Escape($script:WUFSeed) } |
             Sort-Object Time -Descending | Select-Object -First 1
        if ($m) { return [PSCustomObject]@{ Code = $script:WUFSeed; Time = $m.Time } }
    }
    $Dated = @($Failures | Where-Object { $_.Time -and $_.HRESULTs } | Sort-Object Time -Descending)
    foreach ($f in $Dated) {
        foreach ($c in ($f.HRESULTs -split ',\s*')) {
            $k = $c.Trim().ToLower()
            if ($script:HRESULTLookup.ContainsKey($k)) {
                return [PSCustomObject]@{ Code = $k; Time = $f.Time }
            }
        }
    }
    if ($Dated.Count -gt 0) {
        $k = ($Dated[0].HRESULTs -split ',\s*')[0].Trim().ToLower()
        return [PSCustomObject]@{ Code = $k; Time = $Dated[0].Time }
    }
    return $null
}