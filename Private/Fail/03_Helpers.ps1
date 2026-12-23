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
    if ($Line -match '(\d{4}-\d{2}-\d{2})\s+(\d{2}:\d{2}:\d{2})') {
        try { return [datetime]"$($matches[1]) $($matches[2])" }
        catch { return $null }
    }
    return $null
}

function Read-WUFFileLines {
    param([string]$Path)
    try { return @(Get-Content -Path $Path -ReadCount 0 -ErrorAction Stop) }
    catch { Write-WUFLog "WARNING: Could not read $Path"; return @() }
}

function Extract-HRESULTs {
    param([string]$Text)
    $Clean = $Text -replace '\[gle=0x[0-9A-Fa-f]+\]', ''
    $codes = @()
    foreach ($m in [regex]::Matches($Clean, '0x[0-9A-Fa-f]{7,8}')) {
        $v = $m.Value.ToLower()
        if ($v -ne '0x00000000' -and $v -match '^0x[89ce]') { $codes += $v }
    }
    foreach ($m in [regex]::Matches($Clean, 'HRESULT_FROM_WIN32\((\d+)\)')) {
        $n = [int64]$m.Groups[1].Value
        if ($n -gt 0 -and $n -lt 65536) { $codes += ('0x8007{0:x4}' -f $n) }
    }
    $codes = @($codes | Select-Object -Unique)
    if ($codes.Count) { return $codes -join ', ' } else { return '' }
}

function Extract-KB {
    param([string]$Text)
    $found = [regex]::Matches($Text, 'KB\d{6,8}')
    if ($found.Count -gt 0) {
        return ($found | ForEach-Object { $_.Value } | Select-Object -Unique) -join ', '
    }
    return 'N/A'
}

function Get-WUFHealth {
    param([datetime]$Since)
    $h  = @()
    $cbs = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion'
    $c  = Get-PSDrive C -ErrorAction SilentlyContinue
    if ($c -and $c.Free / 1GB -lt 10) {
        $h += 'C: free space is low: {0:N1} GB' -f ($c.Free / 1GB)
    }
    try {
        Get-Partition | Where-Object { $_.IsSystem -or $_.Type -eq 'System' } |
        ForEach-Object {
            $v = $_ | Get-Volume -ErrorAction SilentlyContinue
            if ($v -and $v.SizeRemaining / 1MB -lt 15) {
                $h += 'System/EFI partition nearly full: {0:N0} MB free' -f ($v.SizeRemaining / 1MB)
            }
        }
    } catch {}
    if ((Test-Path "$cbs\Component Based Servicing\RebootPending") -or
        (Test-Path "$cbs\WindowsUpdate\Auto Update\RebootRequired")) {
        $h += 'A reboot is pending'
    }
    if (Test-Path 'C:\Windows\WinSxS\pending.xml') {
        $h += 'pending.xml exists (an update is stuck mid-install)'
    }
    Get-Service TrustedInstaller, wuauserv, bits, cryptsvc -ErrorAction SilentlyContinue |
        Where-Object StartType -eq 'Disabled' |
        ForEach-Object { $h += "Service disabled: $($_.Name)" }
    $q = @{ LogName = 'System'; Id = 41, 6008; StartTime = $Since }
    $n = @(Get-WinEvent -FilterHashtable $q -ErrorAction SilentlyContinue).Count
    if ($n) { $h += "$n unexpected shutdown(s) in this period" }
    $rb = Select-String -Path 'C:\Windows\Logs\CBS\CBS.log' `
          -Pattern 'Rolling back|Reboot failed' -ErrorAction SilentlyContinue |
          Select-Object -Last 1
    if ($rb) {
        $t = Parse-Timestamp $rb.Line
        if ($t -and $t -ge $Since) {
            $h += "Rollback logged in CBS.log at $($t.ToString('MM/dd HH:mm:ss'))"
        }
    }
    return $h
}

function Get-WUFSpecs {
    $o  = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    $nt = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $ub = (Get-ItemProperty $nt -ErrorAction SilentlyContinue).UBR
    $cv = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion'
    $c  = Get-PSDrive C -ErrorAction SilentlyContinue
    $rb = (Test-Path "$cv\Component Based Servicing\RebootPending") -or
          (Test-Path "$cv\WindowsUpdate\Auto Update\RebootRequired")
    $free = 'n/a'
    if ($c) { $free = '{0:N1} GB' -f ($c.Free / 1GB) }
    $hf = Get-HotFix -ErrorAction SilentlyContinue |
          Where-Object InstalledOn | Sort-Object InstalledOn -Descending |
          Select-Object -First 3 |
          ForEach-Object { "$($_.HotFixID) ($($_.InstalledOn.ToString('MM/dd')))" }
    $svc = Get-Service wuauserv, bits, TrustedInstaller, cryptsvc `
           -ErrorAction SilentlyContinue |
           ForEach-Object { "Service $($_.Name)|$($_.Status) / $($_.StartType)" }
    @(
        "Host|$env:COMPUTERNAME"
        "OS|$($o.Caption)"
        "Build|$($o.BuildNumber)"
        "UBR|$ub"
        "Full build|$($o.BuildNumber).$ub"
        "Last boot|$($o.LastBootUpTime)"
        "Free on C:|$free"
        "Reboot pending|$rb"
        "pending.xml|$(Test-Path 'C:\Windows\WinSxS\pending.xml')"
        "Latest hotfixes|$($hf -join ', ')"
    ) + @($svc)
}