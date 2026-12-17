function Get-MsrcDocument {
    # One shared download + product-name map + cache for MSRC CVRF documents.
    param([Parameter(Mandatory)][string]$Id)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if (-not $script:MsrcDocCache) { $script:MsrcDocCache = @{} }
    if (-not $script:MsrcDocCache[$Id]) {
        $doc = (Invoke-WebRequest -UseBasicParsing "https://api.msrc.microsoft.com/cvrf/v3.0/cvrf/$Id" -Headers @{ Accept = 'application/json' } -TimeoutSec 180).Content | ConvertFrom-Json
        $names = @{}
        foreach ($p in $doc.ProductTree.FullProductName) { $names[[string]$p.ProductID] = [string]$p.Value }
        $script:MsrcDocCache[$Id] = @{ Document = $doc; Names = $names }
    }
    $script:MsrcDocCache[$Id]
}