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
    # Ranks codes by how often they appear. Servicing codes (0x800f..., 0x80073...) outrank update-check symptoms.
    param([array]$Failures)
    $Codes = @{}
    foreach ($f in $Failures) {
        if (-not $f.HRESULTs) { continue }
        foreach ($c in ($f.HRESULTs -split ',\s*')) {
            $k = $c.Trim().ToLower()
            if (-not $k) { continue }
            if (-not $Codes[$k]) { $Codes[$k] = [PSCustomObject]@{ Code = $k; Count = 0; Time = $null } }
            $Codes[$k].Count++
            if ($f.Time -and (-not $Codes[$k].Time -or $f.Time -gt $Codes[$k].Time)) { $Codes[$k].Time = $f.Time }
        }
    }
    $Score = { $s = $_.Count; if ($_.Code -match '^0x(800f|80073)') { $s += 5 }; if ($script:HRESULTLookup.ContainsKey($_.Code)) { $s++ }; $s }
    $Codes.Values | Sort-Object @{ Expression = $Score; Descending = $true }, @{ Expression = { $_.Time }; Descending = $true } | Select-Object -First 3
}