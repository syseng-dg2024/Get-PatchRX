function Get-KbSupersededBy {
    # Returns the KB(s) that replace the given KB, according to MSRC (CVRF v3.0).
    # Only the newest -Months monthly documents are read. A KB can only be replaced by a later release.
    param([Parameter(Mandatory)][string]$Kb, [int]$Months = 4, [string]$ProductRegex = '.')
    $num = $Kb -replace '\D', ''
    $headers = @{ Accept = 'application/json' }
    if (-not $script:MsrcDocCache) { $script:MsrcDocCache = @{} }
    $results = @()
    for ($i = 0; $i -lt $Months; $i++) {
        $id = (Get-Date).AddMonths(-$i).ToString('yyyy-MMM', [Globalization.CultureInfo]::InvariantCulture)
        try {
            if (-not $script:MsrcDocCache[$id]) {
                $script:MsrcDocCache[$id] = (Invoke-WebRequest -UseBasicParsing "https://api.msrc.microsoft.com/cvrf/v3.0/cvrf/$id" -Headers $headers -TimeoutSec 180).Content | ConvertFrom-Json
            }
        } catch { Write-Log "MSRC $id not available: $($_.Exception.Message)"; continue }
        $doc = $script:MsrcDocCache[$id]
        $names = @{}
        foreach ($p in $doc.ProductTree.FullProductName) { $names[[string]$p.ProductID] = [string]$p.Value }
        foreach ($rem in $doc.Vulnerability.Remediations) {
            if ($rem.Type -ne 2) { continue }
            if (([string]($rem.Supercedence -join ',')) -notmatch $num) { continue }
            $by = ("$($rem.Description.Value)" -replace '\D', '')
            if ($by.Length -lt 6 -or $by -eq $num) { continue }
            if (-not (@($rem.ProductID) | Where-Object { $names["$_"] -match $ProductRegex })) { continue }
            $results += [pscustomobject]@{ SupersededBy = "KB$by"; Month = $id; FixedBuild = "$($rem.FixedBuild)" }
        }
    }
    $results | Sort-Object SupersededBy -Unique | Sort-Object Month -Descending
}