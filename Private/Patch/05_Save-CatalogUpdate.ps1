function Save-CatalogUpdate {
    param([string]$Kb, [string]$OsTag, [string]$Folder)
    $base = 'https://www.catalog.update.microsoft.com'
    $html = (Invoke-WebRequest -UseBasicParsing "$base/Search.aspx?q=$Kb").Content
    $rx = "<a[^>]*id=['""]([0-9a-fA-F-]{36})_link['""][^>]*>\s*([^<]+?)\s*</a>"
    $results = @([regex]::Matches($html, $rx) |
        ForEach-Object {
            [pscustomobject]@{
                UpdateId = $_.Groups[1].Value
                Title    = $_.Groups[2].Value.Trim()
            }
        } |
        Where-Object { $_.Title -match 'x64' -and $_.Title -notmatch 'Preview' } |
        Sort-Object UpdateId -Unique)
    if (-not $results) { Write-Log "No x64 catalog result for $Kb."; return $null }
    $osMatch = @($results | Where-Object { $_.Title -match [regex]::Escape($OsTag) })
    $chosen = if ($osMatch) { $osMatch[0] } else { $results[0] }
    Write-Log "$Kb catalog choice: $($chosen.Title)"
    $id   = $chosen.UpdateId
    $body = '[{"size":0,"languages":"","uidInfo":"' + $id + '","updateID":"' + $id + '"}]'
    $page = (Invoke-WebRequest -UseBasicParsing "$base/DownloadDialog.aspx" `
        -Method Post -Body @{ updateIDs = $body }).Content
    $url = [regex]::Matches($page, "https?://[^'""\s]+\.(?:msu|cab|exe|msp)").Value |
        Where-Object { $_ -match $Kb.ToLower() } | Select-Object -First 1
    if (-not $url) { Write-Log "No download link containing $Kb."; return $null }
    $path = Join-Path $Folder (Split-Path $url -Leaf)

    if ((Test-Path $path) -and (Get-Item $path).Length -gt 0) {
        $old = Get-AuthenticodeSignature $path
        if ($old.Status -eq 'Valid' -and $old.SignerCertificate.Subject -match 'Microsoft') {
            Write-Log "Using existing download: $path"
            return $path
        }
        Write-Log 'Existing file failed the signature check. Downloading again.'
        Remove-Item $path -Force
    }

    Write-Log "Downloading $url"
    $ProgressPreference = 'Continue'
    try { Start-BitsTransfer -Source $url -Destination $path -DisplayName "Downloading $Kb" }
    catch {
        Write-Log 'BITS failed, using Invoke-WebRequest (no progress).'
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $path
    }
    $ProgressPreference = 'SilentlyContinue'
    Write-Log ("Downloaded {0:N0} MB" -f ((Get-Item $path).Length / 1MB))
    $sig = Get-AuthenticodeSignature $path
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
        Write-Log "Bad signature ($($sig.Status)). Not installing."
        return $null
    }
    $path
}