function Get-KbSupersededBy {
    # Returns the KB(s) that replace the given KB, according to MSRC (CVRF v3.0).
    # Only the newest -Months monthly documents are read. A KB can only be replaced by a later release.
    param([Parameter(Mandatory)][string]$Kb, [int]$Months = 4, [string]$ProductRegex = '.')
    $num = $Kb -replace '\D', ''
    $results = @()
    $script:MsrcFailedMonths = 0
    for ($i = 0; $i -lt $Months; $i++) {
        $id = (Get-Date).AddMonths(-$i).ToString('yyyy-MMM', [Globalization.CultureInfo]::InvariantCulture)
        try { $msrc = Get-MsrcDocument -Id $id } catch { $script:MsrcFailedMonths++; Write-Log "MSRC $id not available: $($_.Exception.Message)"; continue }
        $doc = $msrc.Document; $names = $msrc.Names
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