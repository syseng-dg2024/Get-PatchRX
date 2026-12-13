function Save-CatalogUpdate {
    param([string]$Kb, [string]$OsTag, [string]$Folder)
    $html = (Invoke-WebRequest -UseBasicParsing "https://www.catalog.update.microsoft.com/Search.aspx?q=$Kb").Content
    $results = @([regex]::Matches($html, "<a[^>]*id=['""]([0-9a-fA-F-]{36})_link['""][^>]*>\s*([^<]+?)\s*</a>") |
        ForEach-Object { [pscustomobject]@{ UpdateId=$_.Groups[1].Value; Title=$_.Groups[2].Value.Trim() } } |
        Where-Object { $_.Title -match 'x64' -and $_.Title -notmatch 'Preview' } | Sort-Object UpdateId -Unique)
    if (-not $results) { Write-Log "No x64 catalog result for $Kb."; return $null }
    $osMatch = @($results | Where-Object { $_.Title -match [regex]::Escape($OsTag) })
    $chosen = if ($osMatch) { $osMatch[0] } else { $results[0] }
    Write-Log "$Kb catalog choice: $($chosen.Title)"
    $body = '[{"size":0,"languages":"","uidInfo":"' + $chosen.UpdateId + '","updateID":"' + $chosen.UpdateId + '"}]'
    $page = (Invoke-WebRequest -UseBasicParsing 'https://www.catalog.update.microsoft.com/DownloadDialog.aspx' -Method Post -Body @{ updateIDs = $body }).Content
    $url = [regex]::Matches($page, "https?://[^'""\s]+\.(?:msu|cab|exe|msp)").Value | Where-Object { $_ -match $Kb.ToLower() } | Select-Object -First 1
    if (-not $url) { Write-Log "No download link containing $Kb."; return $null }
    $path = Join-Path $Folder ([IO.Path]::GetFileName($url))

    if ((Test-Path $path) -and (Get-Item $path).Length -gt 0) {
    $existing = Get-AuthenticodeSignature $path
    if ($existing.Status -eq 'Valid' -and $existing.SignerCertificate.Subject -match 'Microsoft') {
        Write-Log "Using existing download: $path"
        return $path
    }
    Write-Log 'Existing file failed the signature check. Downloading again.'
    Remove-Item $path -Force
    }

    Write-Log "Downloading $url"
    $ProgressPreference = 'Continue'
    try { Start-BitsTransfer -Source $url -Destination $path -DisplayName "Downloading $Kb" }
    catch { Write-Log 'BITS failed, using WebClient (no progress).'; (New-Object Net.WebClient).DownloadFile($url, $path) }
    $ProgressPreference = 'SilentlyContinue'
    Write-Log ("Downloaded {0:N0} MB" -f ((Get-Item $path).Length / 1MB))
    $signature = Get-AuthenticodeSignature $path
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Microsoft') { Write-Log "Bad signature ($($signature.Status)). Not installing."; return $null }
    $path
}