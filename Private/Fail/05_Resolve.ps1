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