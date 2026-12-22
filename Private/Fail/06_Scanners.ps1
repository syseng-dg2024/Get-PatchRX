# ==============================================================================
# Private\006-Scanners.ps1
# Log file scanning functions - CBS, Setup, SetupDiag, Event Log, Update History
# ==============================================================================

function Scan-WUFLogFile {
    param([string]$Path, [datetime]$StartDate, [string]$Section)
    if (-not (Test-Path $Path)) { return @() }
    Write-WUFLog "Scanning: $Path"
    $Lines            = Read-WUFFileLines $Path
    $Total            = $Lines.Count
    $Results          = @()
    $ProcessedIndices = @{}
    for ($i = 0; $i -lt $Total; $i++) {
        $Line = $Lines[$i]
        if ([string]::IsNullOrWhiteSpace($Line))    { continue }
        if ($Line.Length -gt 2000)                  { continue }
        if (-not (Is-CBSError $Line))               { continue }
        $Time = Parse-Timestamp $Line
        if ($Time -and $Time -lt $StartDate)        { continue }
        if ($ProcessedIndices.ContainsKey($i))      { continue }
        $Start   = [Math]::Max(0, $i - $script:WUFContextLines)
        $End     = [Math]::Min($Total - 1, $i + $script:WUFContextLines)
        $Context = $Lines[$Start..$End]
        for ($j = $Start; $j -le $End; $j++) { $ProcessedIndices[$j] = $true }
        $ContextText = $Context -join "`n"
        $Results += [PSCustomObject]@{
            Time     = $Time
            Section  = $Section
            LogFile  = [System.IO.Path]::GetFileName($Path)
            KB       = Extract-KB $ContextText
            HRESULTs = $(
                $own = Extract-HRESULTs $Line
                if ($own) { $own } else { Extract-HRESULTs $ContextText }
            )
            Context  = $ContextText
        }
    }
    return $Results
}

function Scan-WUFSetupLog {
    param([string]$Path, [datetime]$StartDate, [string]$Section)
    if (-not (Test-Path $Path)) { return @() }
    Write-WUFLog "Scanning: $Path"
    $Lines            = Read-WUFFileLines $Path
    $Total            = $Lines.Count
    $Results          = @()
    $ProcessedIndices = @{}
    for ($i = 0; $i -lt $Total; $i++) {
        $Line = $Lines[$i]
        if ([string]::IsNullOrWhiteSpace($Line))                        { continue }
        if ($Line.Length -gt 2000)                                      { continue }
        if (-not (Is-SetupError -Line $Line -FilePath $Path))           { continue }
        $Time = Parse-Timestamp $Line
        if ($Time -and $Time -lt $StartDate)                            { continue }
        if ($ProcessedIndices.ContainsKey($i))                          { continue }
        $Start   = [Math]::Max(0, $i - $script:WUFContextLines)
        $End     = [Math]::Min($Total - 1, $i + $script:WUFContextLines)
        $Context = $Lines[$Start..$End]
        for ($j = $Start; $j -le $End; $j++) { $ProcessedIndices[$j] = $true }
        $ContextText = $Context -join "`n"
        $Results += [PSCustomObject]@{
            Time     = $Time
            Section  = $Section
            LogFile  = [System.IO.Path]::GetFileName($Path)
            KB       = Extract-KB $ContextText
            HRESULTs = $(
                $own = Extract-HRESULTs $Line
                if ($own) { $own } else { Extract-HRESULTs $ContextText }
            )
            Context  = $ContextText
        }
    }
    return $Results
}

function Scan-WUFSetupDiag {
    param([string]$Path, [string]$Section)
    if (-not (Test-Path $Path)) { return @() }
    Write-WUFLog "Scanning: $Path"
    try {
        $XmlDoc           = [xml](Get-Content -Path $Path -Encoding UTF8 -Raw)
        $NsMgr            = New-Object System.Xml.XmlNamespaceManager($XmlDoc.NameTable)
        $NsMgr.AddNamespace("sd", "https://docs.microsoft.com/en-us/windows/deployment/upgrade/setupdiag")
        $ProfileName      = $XmlDoc.SelectSingleNode("//sd:ProfileName",   $NsMgr).'#text'
        $FailureDetails   = $XmlDoc.SelectSingleNode("//sd:FailureDetails", $NsMgr).'#text'
        $Remediation      = $XmlDoc.SelectSingleNode("//sd:Remediation",    $NsMgr).'#text'
        $FailureDataNodes = $XmlDoc.SelectNodes("//sd:FailureData", $NsMgr)
        $FailureDataLines = $FailureDataNodes | ForEach-Object { $_.InnerText } | Where-Object { $_ }
        $ContextParts     = @()
        if ($ProfileName)      { $ContextParts += "Profile    : $ProfileName" }
        if ($FailureDataLines) { $ContextParts += ($FailureDataLines | ForEach-Object { "FailureData: $_" }) }
        if ($FailureDetails)   { $ContextParts += "Details    : $FailureDetails" }
        if ($Remediation)      { $ContextParts += "Remediation: $Remediation" }
        if (-not $ContextParts) { return @() }
        $ContextText = $ContextParts -join "`n"
        return @([PSCustomObject]@{
            Time     = $null
            Section  = $Section
            LogFile  = "SetupDiagResults.xml"
            KB       = Extract-KB $ContextText
            HRESULTs = Extract-HRESULTs $ContextText
            Context  = $ContextText
        })
    } catch {
        Write-WUFLog "WARNING: Could not parse SetupDiagResults.xml - $_"
        return @()
    }
}

function Scan-WUFEventLog {
    param([datetime]$StartDate, [string]$Section)
    Write-WUFLog "Scanning: Windows Update Event Log (Microsoft-Windows-WindowsUpdateClient/Operational)"
    $Results = @()
    try {
        $LogName     = "Microsoft-Windows-WindowsUpdateClient/Operational"
        $FilterXPath = "*[System[(EventID=20 or EventID=24 or EventID=25 or EventID=31 or EventID=34 or EventID=35) and TimeCreated[@SystemTime > '$($StartDate.ToUniversalTime().ToString('o'))']]]"
        $Events = Get-WinEvent -FilterXPath $FilterXPath -LogName $LogName -ErrorAction SilentlyContinue
        if ($Events) {
            foreach ($Event in $Events) {
                $EventXml  = [xml]$Event.ToXml()
                $EventData = $EventXml.Event.EventData.Data
                $ErrorCode = $null
                foreach ($DataNode in $EventData) {
                    if ($DataNode.Name -eq "errorCode") { $ErrorCode = $DataNode.'#text'; break }
                }
                if ($ErrorCode) {
                    $ContextText = "Event ID: $($Event.Id)`nTime: $($Event.TimeCreated)`nMessage: $($Event.Message)"
                    $Results += [PSCustomObject]@{
                        Time     = $Event.TimeCreated
                        Section  = $Section
                        LogFile  = "WindowsUpdateClient-Operational"
                        KB       = Extract-KB $Event.Message
                        HRESULTs = $ErrorCode.ToLower()
                        Context  = $ContextText
                    }
                }
            }
        }
    } catch {
        Write-WUFLog "WARNING: Could not read Windows Update Event Log - $_"
    }
    try {
        $Svc = Get-WinEvent -FilterHashtable @{ LogName = 'Setup'; ProviderName = 'Microsoft-Windows-Servicing'; Id = 3; StartTime = $StartDate } -ErrorAction SilentlyContinue
        $Sys = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WindowsUpdateClient'; Id = 20; StartTime = $StartDate } -ErrorAction SilentlyContinue
        $App = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'MsiInstaller'; Id = 11708, 11722, 11725; StartTime = $StartDate } -ErrorAction SilentlyContinue
        foreach ($e in (@($Svc) + @($Sys) + @($App))) {
            if (-not $e) { continue }
            $m = [regex]::Match($e.Message, '0x[0-9A-Fa-f]{8}')
            if ($m.Success) {
                $Results += [PSCustomObject]@{
                    Time     = $e.TimeCreated
                    Section  = $Section
                    LogFile  = "$($e.LogName) log (Id $($e.Id))"
                    KB       = Extract-KB $e.Message
                    HRESULTs = $m.Value.ToLower()
                    Context  = "Event ID: $($e.Id)`nTime: $($e.TimeCreated)`nMessage: $($e.Message)"
                }
            }
        }
    } catch {
        Write-WUFLog "WARNING: Could not read Setup/System log - $_"
    }
    return $Results
}

function Scan-WUFHistory {
    # Update history from the Windows Update Agent. Catches installs that rolled back after the reboot.
    param([datetime]$StartDate, [string]$Section)
    Write-WUFLog "Scanning: Windows Update history (QueryHistory)"
    $Results = @()
    try {
        $Searcher = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
        $Count    = $Searcher.GetTotalHistoryCount()
        if (-not $Count) { return @() }
        foreach ($h in $Searcher.QueryHistory(0, [Math]::Min($Count, 200))) {
            if ($h.Date.ToLocalTime() -lt $StartDate) { continue }
            if ($h.ResultCode -notin 4, 5) { continue }    # 4 = failed, 5 = aborted
            $Code = '0x{0:x8}' -f ([int]$h.HResult)
            $Results += [PSCustomObject]@{
                Time     = $h.Date.ToLocalTime()
                Section  = $Section
                LogFile  = 'Update history'
                KB       = Extract-KB $h.Title
                HRESULTs = $Code
                Context  = "Title: $($h.Title)`nResult: $(if ($h.ResultCode -eq 4) {'Failed'} else {'Aborted'})`nHRESULT: $Code`nMessage: $($h.Description)"
            }
        }
    } catch {
        Write-WUFLog "NOTE: Update history not available (blocked or error): $($_.Exception.Message)"
    }
    return $Results
}