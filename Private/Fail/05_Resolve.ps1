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
    $Codes = @{}
    foreach ($f in $Failures) {
        if (-not $f.HRESULTs) { continue }
        $minute = if ($f.Time) { $f.Time.ToString('yyyyMMddHHmm') } else { "u$($f.LogFile)" }
        foreach ($c in ($f.HRESULTs -split ',\s*')) {
            $k = $c.Trim().ToLower()
            if (-not $k) { continue }
            if (-not $Codes[$k]) { $Codes[$k] = [PSCustomObject]@{ Code = $k; Count = 0; Time = $null; Kbs = @(); Seen = @{} } }
            $o = $Codes[$k]
            if (-not $o.Seen[$minute]) { $o.Seen[$minute] = $true; $o.Count++ }
            if ($f.KB -and $f.KB -ne 'N/A' -and $o.Kbs -notcontains $f.KB) { $o.Kbs += $f.KB }
            if ($f.Time -and (-not $o.Time -or $f.Time -gt $o.Time)) { $o.Time = $f.Time }
        }
    }
    $Score = {
        $s = [Math]::Min($_.Count, 5)
        if     ($_.Code -match '^0x(800f|80073|8007045b|80070bc9)')              { $s += 10 }
        elseif ($_.Code -match '^0x(80248014|80072f8f|80072ee|8024402c)')        { $s -= 3 }
        if ($_.Kbs.Count) { $s += 3 }
        if ($script:HRESULTLookup.ContainsKey($_.Code)) { $s += 1 }
        $s
    }
    $Codes.Values | Sort-Object @{ Expression = $Score; Descending = $true }, @{ Expression = { $_.Time }; Descending = $true } | Select-Object -First 3
}