function Get-MsrcKbTable {
    param([string[]]$CveId, [string]$ProductRegex)
    $headers = @{ Accept = 'application/json' }
    $documents = @{}; $kbTable = @{}
    foreach ($cve in $CveId) {
        try {
            $updates = (Invoke-WebRequest -UseBasicParsing "https://api.msrc.microsoft.com/cvrf/v3.0/updates/$cve" -Headers $headers -TimeoutSec 60).Content | ConvertFrom-Json
            $docId = @($updates.value)[0].ID
            if (-not $documents[$docId]) {
                $doc = (Invoke-WebRequest -UseBasicParsing "https://api.msrc.microsoft.com/cvrf/v3.0/cvrf/$docId" -Headers $headers -TimeoutSec 180).Content | ConvertFrom-Json
                $names = @{}
                foreach ($product in $doc.ProductTree.FullProductName) { $names[[string]$product.ProductID] = [string]$product.Value }
                $documents[$docId] = @{ Document = $doc; Names = $names }
            }
            $vuln = @($documents[$docId].Document.Vulnerability | Where-Object { $_.CVE -eq $cve })[0]
            if (-not $vuln) { Write-Log "$cve not found in $docId."; continue }
            $matchCount = 0
            foreach ($rem in $vuln.Remediations | Where-Object { $_.Type -eq 2 }) {
                $digits = "$($rem.Description.Value)" -replace '\D', ''
                if ($digits.Length -lt 6) { continue }
                foreach ($productId in $rem.ProductID) {
                    $name = $documents[$docId].Names["$productId"]
                    if ($name -match $ProductRegex) {
                        $matchCount++; $kb = "KB$digits"
                        if (-not $kbTable[$kb]) { $kbTable[$kb] = @{ Cves = @(); Products = @(); Fixed = @(); Supersedes = @() } }
                        if ($kbTable[$kb].Cves -notcontains $cve) { $kbTable[$kb].Cves += $cve }
                        if ($kbTable[$kb].Products -notcontains $name) { $kbTable[$kb].Products += $name }
                        $kbTable[$kb].Fixed += @([regex]::Matches("$($rem.FixedBuild)", '\d+(\.\d+){3}') | ForEach-Object { $_.Value })
                        $kbTable[$kb].Supersedes += @([regex]::Matches("$($rem.Supercedence)", '\d{6,}') | ForEach-Object { "KB$($_.Value)" })
                    }
                }
            }
            if (-not $matchCount) { Write-Log "$cve : no MSRC fix listed for this OS (may not be affected)." }
        } catch { Write-Log "$cve lookup failed: $($_.Exception.Message)" }
    }
    $kbTable
}