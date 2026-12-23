function Scan-WUFLogFile {
    param([string]$Path, [datetime]$StartDate, [string]$Section)
    if (-not (Test-Path $Path)) { return @() }
    Write-WUFLog "Scanning: $Path"
    $Lines = Read-WUFFileLines $Path
    $Last  = $Lines.Count - 1
    $Skip  = @{}
    $Out   = @()
    for ($i = 0; $i -le $Last; $i++) {
        $Line = $Lines[$i]
        if ([string]::IsNullOrWhiteSpace($Line) -or $Line.Length -gt 2000) { continue }
        if (-not (Is-WUFError $Line $Path)) { continue }
        $Time = Parse-Timestamp $Line
        if ($Time -and $Time -lt $StartDate) { continue }
        if ($Skip.ContainsKey($i)) { continue }
        $a = [Math]::Max(0, $i - $script:WUFContextLines)
        $b = [Math]::Min($Last, $i + $script:WUFContextLines)
        $p = [Math]::Max(0, $a - 10)
        $Pre = ''
        if ($a -gt $p) { $Pre = $Lines[$p..($a - 1)] -join "`n" }
        foreach ($j in $a..$b) { $Skip[$j] = $true }
        $Ctx = $Lines[$a..$b] -join "`n"
        $Own = Extract-HRESULTs $Line
        $Out += [PSCustomObject]@{
            Time     = $Time
            Section  = $Section
            LogFile  = (Split-Path $Path -Leaf)
            KB       = Extract-KB $Ctx
            HRESULTs = if ($Own) { $Own } else {
                $c = Extract-HRESULTs $Ctx
                if ($c) { $c } else { 'n/a' } }
            Line     = $Line.Trim()
            Pre      = $Pre
            Context  = $Ctx
        }
    }
    return $Out
}

function Scan-WUFSetupDiag {
    param([string]$Path, [string]$Section)
    if (-not (Test-Path $Path)) { return @() }
    Write-WUFLog "Scanning: $Path"
    try {
        $x  = [xml](Get-Content -Path $Path -Encoding UTF8 -Raw)
        $ns = @{ sd = 'https://docs.microsoft.com/en-us/windows/deployment/upgrade/setupdiag' }
        $q  = { param($n) @(Select-Xml -Xml $x -Namespace $ns -XPath "//sd:$n").Node.InnerText }
        $Parts = @()
        foreach ($v in & $q 'ProfileName')     { if ($v) { $Parts += "Profile    : $v" } }
        foreach ($v in & $q 'FailureData')     { if ($v) { $Parts += "FailureData: $v" } }
        foreach ($v in & $q 'FailureDetails')  { if ($v) { $Parts += "Details    : $v" } }
        foreach ($v in & $q 'Remediation')     { if ($v) { $Parts += "Remediation: $v" } }
        if (-not $Parts) { return @() }
        $Ctx = $Parts -join "`n"
        return @([PSCustomObject]@{
            Time = $null; Section = $Section; LogFile = 'SetupDiagResults.xml'
            KB = Extract-KB $Ctx; HRESULTs = Extract-HRESULTs $Ctx
            Line = $Parts[0]; Context = $Ctx
        })
    } catch {
        Write-WUFLog "WARNING: Could not parse SetupDiagResults.xml - $_"
        return @()
    }
}

function Scan-WUFEventLog {
    param([datetime]$StartDate, [string]$Section)
    Write-WUFLog 'Scanning: Windows Update / servicing event logs'
    $Out = @()
    $Wu  = 'Microsoft-Windows-WindowsUpdateClient'
    $Queries = @(
        @{ LogName = "$Wu/Operational"; Id = 20,24,25,31,34,35 }
        @{ LogName = 'Setup'; ProviderName = 'Microsoft-Windows-Servicing'; Id = 3 }
        @{ LogName = 'System'; ProviderName = $Wu; Id = 20 }
        @{ LogName = 'Application'; ProviderName = 'MsiInstaller'; Id = 11708,11722,11725 }
    )
    foreach ($q in $Queries) {
        $q.StartTime = $StartDate
        $Events = @(Get-WinEvent -FilterHashtable $q -ErrorAction SilentlyContinue)
        foreach ($e in $Events) {
            $m = [regex]::Match([string]$e.Message, '0x[0-9A-Fa-f]{8}')
            if (-not $m.Success) { continue }
            $First = ([string]$e.Message -split "`n")[0].Trim()
            $Out += [PSCustomObject]@{
                Time     = $e.TimeCreated
                Section  = $Section
                LogFile  = "$($e.LogName) (Id $($e.Id))"
                KB       = Extract-KB $e.Message
                HRESULTs = $m.Value.ToLower()
                Line     = "Event $($e.Id): $First"
                Context  = "Event ID: $($e.Id)`nTime: $($e.TimeCreated)`nMessage: $($e.Message)"
            }
        }
    }
    return $Out
}

function Scan-WUFHistory {
    # COM is blocked in Constrained Language Mode; this then logs a note and returns nothing.
    param([datetime]$StartDate, [string]$Section)
    Write-WUFLog 'Scanning: Windows Update history (QueryHistory)'
    $Out = @()
    try {
        $s = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
        $n = $s.GetTotalHistoryCount()
        if (-not $n) { return @() }
        foreach ($h in $s.QueryHistory(0, [Math]::Min($n, 200))) {
            if ($h.Date.ToLocalTime() -lt $StartDate) { continue }
            if ($h.ResultCode -notin 4, 5) { continue }
            $Code = '0x{0:x8}' -f ([int]$h.HResult)
            $Res  = if ($h.ResultCode -eq 4) { 'Failed' } else { 'Aborted' }
            $Out += [PSCustomObject]@{
                Time     = $h.Date.ToLocalTime()
                Section  = $Section
                LogFile  = 'Update history'
                KB       = Extract-KB $h.Title
                HRESULTs = $Code
                Line     = "${Res}: $($h.Title)"
                Context  = "Title: $($h.Title)`nResult: $Res`nHRESULT: $Code`nMessage: $($h.Description)"
            }
        }
    } catch {
        Write-WUFLog "NOTE: Update history not available: $($_.Exception.Message)"
    }
    return $Out
}