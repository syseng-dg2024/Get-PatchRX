# ==============================================================================
# Private\003-Helpers.ps1
# Logging, file reading, KB/HRESULT extraction, timestamp parsing
# ==============================================================================

function Write-WUFLog {
    param([string]$Message)
    $Entry = "[$(Get-Date -Format 'HH:mm:ss')] $Message"
    Write-Host $Entry
    if ($script:WUFLogFile) {
        Add-Content -Path $script:WUFLogFile -Value $Entry -ErrorAction SilentlyContinue
    }
}

function Parse-Timestamp {
    param([string]$Line)
    if ($Line -match "(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2}:\d{2})") {
        try { return [datetime]::ParseExact("$($matches[1]) $($matches[2])", "yyyy-MM-dd HH:mm:ss", $null) }
        catch { return $null }
    }
    return $null
}

function Read-WUFFileLines {
    param([string]$Path)
    try { return [System.IO.File]::ReadAllLines($Path) }
    catch { return @() }
}

function Extract-HRESULTs {
    param([string]$Text)
    $CleanText = $Text -replace '\[gle=0x[0-9A-Fa-f]+\]', ''
    $found     = [regex]::Matches($CleanText, "0x[0-9A-Fa-f]{7,8}")
    $codes     = $found | ForEach-Object { $_.Value.ToLower() } |
                 Where-Object { $_ -ne "0x00000000" -and $_ -match "^0x[89cCeE]" } |
                 Select-Object -Unique
    if ($codes) { return $codes -join ", " } else { return "" }
}

function Extract-KB {
    param([string]$Text)
    $found = [regex]::Matches($Text, "KB\d{6,8}")
    if ($found.Count -gt 0) { return ($found | ForEach-Object { $_.Value } | Select-Object -Unique) -join ", " }
    return "N/A"
}
