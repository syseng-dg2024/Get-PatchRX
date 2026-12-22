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

function Get-WUFHealth {
    param([datetime]$Since)
    $h = @()
    $c = Get-PSDrive C -ErrorAction SilentlyContinue
    if ($c -and $c.Free / 1GB -lt 10) { $h += 'C: free space is low: {0:N1} GB' -f ($c.Free / 1GB) }
    try {
        Get-Partition | Where-Object { $_.IsSystem -or $_.Type -eq 'System' } | ForEach-Object {
            $v = $_ | Get-Volume -ErrorAction SilentlyContinue
            if ($v -and $v.SizeRemaining / 1MB -lt 15) { $h += 'System Reserved/EFI partition is nearly full: {0:N0} MB free' -f ($v.SizeRemaining / 1MB) }
        }
    } catch {}
    if ((Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')) { $h += 'A reboot is pending' }
    if (Test-Path 'C:\Windows\WinSxS\pending.xml') { $h += 'pending.xml exists (an update is stuck mid-install)' }
    Get-Service TrustedInstaller, wuauserv, bits, cryptsvc -ErrorAction SilentlyContinue | Where-Object StartType -eq 'Disabled' |
        ForEach-Object { $h += "Service disabled: $($_.Name)" }
    $n = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41, 6008; StartTime = $Since } -ErrorAction SilentlyContinue).Count
    if ($n) { $h += "$n unexpected shutdown(s) in this period" }
    $rb = Select-String -Path 'C:\Windows\Logs\CBS\CBS.log' -Pattern 'Rolling back|Reboot failed' -ErrorAction SilentlyContinue | Select-Object -Last 1
    if ($rb) {
        $t = Parse-Timestamp $rb.Line
        if ($t -and $t -ge $Since) { $h += "Rollback logged in CBS.log at $($t.ToString('MM/dd HH:mm:ss'))" }
    }
    return $h
}

function Get-WUFSpecs {
    $o  = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    $ub = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue).UBR
    $c  = Get-PSDrive C -ErrorAction SilentlyContinue
    $rb = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
    $hf = Get-HotFix -ErrorAction SilentlyContinue | Sort-Object InstalledOn -Descending | Select-Object -First 3 | ForEach-Object { "$($_.HotFixID) ($($_.InstalledOn.ToString('MM/dd')))" }
    @(
        "Host|$env:COMPUTERNAME"
        "OS|$($o.Caption)"
        "Build|$($o.BuildNumber)"
        "UBR|$ub"
        "Full build|$($o.BuildNumber).$ub"
        "Last boot|$($o.LastBootUpTime)"
        "Free on C:|$(if ($c) { '{0:N1} GB' -f ($c.Free/1GB) } else { 'n/a' })"
        "Reboot pending|$rb"
        "pending.xml|$(Test-Path 'C:\Windows\WinSxS\pending.xml')"
        "Latest hotfixes|$($hf -join ', ')"
    ) + @(Get-Service wuauserv, bits, TrustedInstaller, cryptsvc -ErrorAction SilentlyContinue | ForEach-Object { "Service $($_.Name)|$($_.Status) / $($_.StartType)" })
}