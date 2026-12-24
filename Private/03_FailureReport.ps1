# Private\03_FailureReport.ps1

# ---- 01_Init.ps1 ----
# Lines that count as an error in CBS/Panther/setup logs
# A row is the "first real failure" only if its line matches this

# ---- 03_Helpers.ps1 ----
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

# ---- 04_Detectors.ps1 ----
function Is-WUFError {
    param([string]$Line, [string]$FilePath)
    $fn = (Split-Path $FilePath -Leaf).ToLower()
    if ($fn -eq 'setuperr.log')     { return $true }
    if ($fn -eq 'setupapi.dev.log') { return ($Line -match '^!!!') }
    return ($Line -match $script:WUFErrRx)
}

# ---- 05_Resolve.ps1 ----
function Resolve-HRESULT {
    param([string]$HRESULTString)
    if (-not $HRESULTString -or $HRESULTString -eq 'n/a') {
        return @{ Display = 'No code on this line (read the error text)'; Actions = '' }
    }
    $Codes   = $HRESULTString -split ',\s*'
    $Display = @()
    $Actions = @()
    foreach ($Code in $Codes) {
        $Key = $Code.Trim().ToLower()
        if ($script:HRESULTLookup.ContainsKey($Key)) {
            $Entry    = $script:HRESULTLookup[$Key]
            $Display += "<strong>$Key</strong> - $($Entry.Name)"
            $Actions += "<em>$Key :</em> $($Entry.Action)"
        } else {
            $Display += "<strong>$Key</strong> - Unknown"
            $Actions += "<em>$Key :</em> Unknown HRESULT. Cross-reference docs.microsoft.com/windows/win32/debug/system-error-codes or open a support case."
        }
    }
    return @{ Display = $Display -join '<br>'; Actions = $Actions -join '<br><br>' }
}

# ---- 06_Scanners.ps1 ----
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

# ---- 07_HtmlReport.ps1 ----
# A "hard" failure: Error severity, rollback, event-log or history failure

# HTML escape without .NET types (Constrained Language Mode safe)

function Get-WUFSectionKey {
    param([string]$Section)
    if ($Section -like 'Upgrade*') { 'upgrade' }
    elseif ($Section -eq 'SetupDiag') { 'diag' }
    elseif ($Section -eq 'Event Log') { 'eventlog' }
    else { 'cbs' }
}

function Format-WUFContext {
    param($M)
    $Cls = switch ($M.Section) {
        'SetupDiag' { 'setupdiag' }
        'Event Log' { 'eventlog' }
        default     { '' }
    }
    $H = & $script:Esc $M.Context
    if ($Cls -eq '') {
        $H = $H -replace '(?m)^(.*,\s+(Error|Fatal Error)\s.*)$',
            '<span style="color:#f48771;font-weight:bold">$1</span>'
        $H = $H -replace '(?m)^(.*,\s+Info\s.*(error|HRESULT|\[0x[89cCeE]).*)$',
            '<span style="color:#dcdcaa">$1</span>'
        $H = $H -replace '(?m)^(!!!.*)$',
            '<span style="color:#ffb347;font-weight:bold">$1</span>'
    } elseif ($Cls -eq 'setupdiag') {
        $H = $H -replace '(?m)^(Remediation:.*)$',
            '<span style="color:#f0c060;font-weight:bold">$1</span>'
    } else {
        $H = $H -replace '(?m)^(Message:.*)$',
            '<span style="color:#f0d4a8;font-weight:bold">$1</span>'
    }
    "<pre class='$Cls'>$H</pre>"
}

function New-WUFAttemptHtml {
    param($Trig, [datetime]$To, [array]$AllFailures, [int]$Index)
    $enc = $script:Esc
    $fmt = 'MM/dd/yyyy HH:mm:ss'
    $ErrRx  = '^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d,\s+(Fatal )?Error\s'
    $ScanRx = 'AGENT_DETECTION|Software Synchronization|failed to check for updates|^Event 25:'
    $from = $Trig.Time.AddMinutes(-1)
    $Win = @($AllFailures | Where-Object { $_.Time -and $_.Time -ge $from -and $_.Time -lt $To } |
        Sort-Object Time)
    $First = $Win | Where-Object { $_.Section -ne 'Event Log' -and
        $_.LogFile -notmatch '^dism' -and $_.Line -match $ErrRx } | Select-Object -First 1
    $Label = 'First Error-severity line (CBS)'
    if (-not $First) {
        $First = $Win | Where-Object { $_.HRESULTs -and $_.HRESULTs -ne 'n/a' -and
            $_.Line -match $script:WUFHardRx -and $_.Line -notmatch $ScanRx } |
            Select-Object -First 1
        $Label = 'First hard failure (no CBS Error line)'
    }
    $head = "<h2>Attempt $Index - $($Trig.Time.ToString($fmt))</h2>" +
        "<p class='summary'>$($Trig.Kind): $(& $enc $Trig.Title)</p>"
    if (-not $First) {
        return "<div class='attempt'>$head<div class='health'>No failure found in this attempt's window.</div></div>"
    }
    $r = Resolve-HRESULT $First.HRESULTs
    $secs = [int]($First.Time - $Trig.Time).TotalSeconds
    $box = "<div class='rootcause'><div class='rc-title'>$Label</div>" +
        "<div class='rc-code'><b>Time:</b> $($First.Time.ToString($fmt)) in $(& $enc $First.LogFile) (+$secs s)</div>" +
        "<div class='rc-code'><b>Line:</b> $(& $enc $First.Line)</div>" +
        "<div class='rc-code'><b>Code:</b> $($r.Display)</div>" +
        "<div class='rc-action'>$($r.Actions)</div></div>"
    $lead = $First.Pre
    if ($lead) { $lead += "`n" }
    $LeadObj = [PSCustomObject]@{ Section = $First.Section; Context = "$lead$($First.Context)" }
    $w0 = $First.Time.AddSeconds(-60); $w1 = $First.Time.AddSeconds(120)
    $Near = @($Win | Where-Object { $_.Time -ge $w0 -and $_.Time -le $w1 })
    $Corr = @($Near | Group-Object { "$($_.LogFile)|$($_.HRESULTs)" } | ForEach-Object {
        $g = @($_.Group)
        [PSCustomObject]@{ Time = $g[0].Time; Log = $g[0].LogFile; Code = $g[0].HRESULTs
            Count = $g.Count; Line = $g[0].Line }
    } | Sort-Object Time | Select-Object -First 25)
    $cr = foreach ($c in $Corr) {
        $ln = [string]$c.Line
        if ($ln.Length -gt 160) { $ln = $ln.Substring(0, 160) + '...' }
        $mark = ''
        if ($c.Code -eq $First.HRESULTs) { $mark = ' style="background:#ffe9e6"' }
        "<tr$mark><td>$($c.Time.ToString('HH:mm:ss'))</td><td>$(& $enc $c.Log)</td>" +
            "<td>$((Resolve-HRESULT $c.Code).Display)</td><td>$($c.Count)</td><td>$(& $enc $ln)</td></tr>"
    }
    $tbl = "<table><tr><th style='width:70px'>Time</th><th style='width:200px'>Source</th>" +
        "<th style='width:260px'>Code</th><th style='width:50px'>Hits</th><th>First line</th></tr>" +
        ($cr -join '') + '</table>'
    $open = ''
    if ($Index -eq 1) { $open = ' open' }
    "<div class='attempt'>$head$box<details$open><summary>Lead-up and correlation</summary>" +
        "<h3>Lines around the failure in $(& $enc $First.LogFile)</h3>$(Format-WUFContext $LeadObj)" +
        "<h3>Correlation: 1 min before to 2 min after</h3>$tbl</details></div>"
}

function Build-WUFHtmlReport {
    param(
        [array]$AllFailures, [string]$ReportPath, [int]$DaysBack, [string]$Today,
        [string[]]$Health, [string[]]$Specs, [array]$Anchors
    )
    $enc = $script:Esc
    $fmt = 'MM/dd/yyyy HH:mm:ss'

    # Merge triggers that fire within 10 minutes of each other (one per package)
    $Anc = @()
    foreach ($a in @($Anchors | Sort-Object Time)) {
        if ($Anc.Count -and ($a.Time - $Anc[$Anc.Count - 1].Time).TotalMinutes -lt 10) { continue }
        $Anc += $a
    }
    $Top = ''
    if (-not $Anc) {
        $Top = "<div class='health'>No install attempts found in this window.</div>"
    }
    for ($i = 0; $i -lt $Anc.Count; $i++) {
        $to = $Anc[$i].Time.AddHours(6)
        if ($i -lt $Anc.Count - 1 -and $Anc[$i + 1].Time -lt $to) { $to = $Anc[$i + 1].Time }
        $Top += New-WUFAttemptHtml -Trig $Anc[$i] -To $to -AllFailures $AllFailures -Index ($i + 1)
    }

    # Scan failures: one summary instead of one block per scan
    $ScanF = @($AllFailures | Where-Object { $_.Time -and
        $_.Line -match 'AGENT_DETECTION|failed to check for updates|^Event 25:' })
    if ($ScanF) {
        $sr = foreach ($g in ($ScanF | Group-Object HRESULTs)) {
            $t = @($g.Group | Sort-Object Time)
            "<tr><td>$((Resolve-HRESULT $g.Name).Display)</td><td>$($g.Count)</td>" +
                "<td>$($t[0].Time.ToString($fmt))</td><td>$($t[$t.Count - 1].Time.ToString($fmt))</td></tr>"
        }
        $Top += "<details><summary>Scan (check for updates) failures: $($ScanF.Count)</summary>" +
            "<table><tr><th>Code</th><th>Count</th><th>First</th><th>Last</th></tr>" +
            ($sr -join '') + '</table></details>'
    }

    $HealthHtml = ''
    if ($Health) {
        $li = foreach ($h in $Health) { "<li>$(& $enc $h)</li>" }
        $HealthHtml = "<div class='health'><b>System checks (problems only)</b><ul>" +
            ($li -join '') + '</ul></div>'
    }
    $SpecsHtml = ''
    if ($Specs) {
        $sr = foreach ($s in $Specs) {
            $p = $s -split '\|', 2
            "<tr><td><b>$(& $enc $p[0])</b></td><td>$(& $enc $p[1])</td></tr>"
        }
        $SpecsHtml = "<h3>System</h3><table style='width:auto;table-layout:auto'>" +
            ($sr -join '') + '</table>'
    }

    # De-duplicate the full list: latest row per code / section / KB / log
    $All2 = @($AllFailures | Group-Object {
        "$($_.HRESULTs)|$($_.Section)|$($_.KB)|$($_.LogFile)" } | ForEach-Object {
        $d = $_.Group | Where-Object Time | Sort-Object Time | Select-Object -Last 1
        if ($d) { $d } else { $_.Group[0] }
    })
    $Css = ($script:WUFSections.GetEnumerator() | ForEach-Object {
        $c = $_.Value.Color; $k = $_.Key
        ".badge-$k{display:inline-block;background:$c;color:#fff;border-radius:4px;" +
        "padding:2px 7px;font-size:11px;white-space:nowrap} tr.row-$k td{border-left:4px solid $c}"
    }) -join "`n"

    $HTML = @"
<html>
<head>
<meta charset='UTF-8'>
<title>Windows Update Forensics - $env:COMPUTERNAME - $Today</title>
<style>
  body { font-family: Arial, sans-serif; margin: 20px; font-size: 13px; }
  h1 { color: #2E5C6E; margin-bottom: 4px; }
  h2 { color: #2E5C6E; margin: 10px 0 2px; }
  h3 { color: #2E5C6E; margin: 18px 0 6px; }
  .disclaimer { background:#fff3cd; border:1px solid #ffc107; border-radius:5px; padding:8px 14px; margin-bottom:12px; font-size:12px; color:#555; }
  p.summary { color: #555; margin: 4px 0 8px; }
  table { border-collapse:collapse; width:100%; table-layout:fixed; }
  th, td { border:1px solid #aaa; padding:6px; text-align:left; vertical-align:top; word-wrap:break-word; }
  th { background-color:#2E5C6E; color:white; }
  td.time { width:150px; white-space:nowrap; }
  td.section { width:110px; }
  td.logfile { width:140px; }
  td.kb { width:90px; }
  td.hresult { width:200px; }
  td.action { width:240px; }
  pre { max-height:300px; overflow:auto; background:#1e1e1e; color:#d4d4d4; padding:8px; white-space:pre-wrap; font-size:11px; border-radius:4px; margin:0; }
  pre.setupdiag { background:#2b1a1a; color:#f0c0c0; border-left:3px solid #c0392b; }
  pre.eventlog { background:#3d2817; color:#f0d4a8; border-left:3px solid #d68910; }
  .rootcause { background:#2b1a1a; border:2px solid #c0392b; border-radius:6px; padding:14px 18px; margin-bottom:12px; color:#f0c0c0; }
  .rc-title { font-size:14px; font-weight:bold; color:#e74c3c; margin-bottom:6px; }
  .rc-code { font-size:13px; margin-bottom:4px; }
  .rc-action { font-size:12px; color:#f0d4a8; border-top:1px solid #555; padding-top:8px; margin-top:6px; }
  .health { background:#fff3cd; border:2px solid #d68910; border-radius:6px; padding:8px 18px; margin-bottom:12px; }
  .health ul { margin:4px 0 0 0; }
  .attempt { border-top:3px solid #2E5C6E; margin-top:24px; padding-top:6px; }
  details { margin-top:20px; } summary { cursor:pointer; font-weight:bold; color:#2E5C6E; }
$Css
</style>
</head>
<body>
<h1>Windows Update Forensics - $env:COMPUTERNAME - Last $DaysBack Days</h1>
<div class='disclaimer'><strong>Disclaimer:</strong> Script written in part by AI.
  Review all findings and actions before making changes to this system.</div>
<p class='summary'>Report generated: $(Get-Date -Format 'MM/dd/yyyy HH:mm:ss')</p>
$Top
$HealthHtml
<details>
<summary>All other failures in the window ($($All2.Count), includes subsequent cascading errors)</summary>
<table>
<tr><th>Last Seen</th><th>Section</th><th>Log File(s)</th><th>KB</th>
<th>HRESULT(s)</th><th>Recommended Action</th><th>Log Context</th></tr>
"@
    $Rows = $All2 |
        Sort-Object { if ($_.Time) { $_.Time } else { [datetime]::MinValue } } -Descending
    foreach ($s in $Rows) {
        $k = Get-WUFSectionKey $s.Section
        $t = '<em>See context</em>'
        if ($s.Time) { $t = $s.Time.ToString($fmt) }
        $r = Resolve-HRESULT $s.HRESULTs
        $HTML += "<tr class='row-$k'><td class='time'>$t</td>" +
            "<td class='section'><span class='badge-$k'>$($script:WUFSections[$k].Label)</span></td>" +
            "<td class='logfile'>$($s.LogFile)</td><td class='kb'>$($s.KB)</td>" +
            "<td class='hresult'>$($r.Display)</td><td class='action'>$($r.Actions)</td>" +
            "<td class='context'>$(Format-WUFContext $s)</td></tr>`n"
    }
    $HTML += "</table></details>$SpecsHtml</body></html>"
    $HTML | Out-File $ReportPath -Encoding UTF8
}

# ---- Invoke-FailureReport.ps1 ----
function Invoke-FailureReport {
<#
.SYNOPSIS
    Scans Windows Update logs and builds an HTML forensics report.
.DESCRIPTION
    Scans CBS (incl. CBSPersist), DISM, Panther, $WINDOWS.~BT, SetupDiag,
    event logs and update history. Finds the install trigger (Windows Update
    or manual) and reports the first real failure after it.
.PARAMETER DaysBack
    How many days back to scan. Required.
.PARAMETER ContextLines
    Log lines before/after each error kept as context. Default: 5.
.EXAMPLE
    Invoke-FailureReport -DaysBack 7
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateRange(1,365)][int]$DaysBack,
        [string]$LogFolder    = '',
        [string]$ReportFolder = '',
        [int]$ContextLines    = 5
    )
    if (-not (Test-IsAdmin)) { Write-Warning 'Run as Administrator.'; return }
    if (-not $LogFolder)    { $LogFolder    = $script:LogDir }
    if (-not $ReportFolder) { $ReportFolder = $script:ReportDir }
    foreach ($d in $LogFolder, $ReportFolder) {
        if (-not (Test-Path $d)) { New-Item $d -ItemType Directory | Out-Null }
    }
    $Today = Get-Date -Format 'MM-dd-yyyy-hh-mmtt'
    $script:WUFContextLines = $ContextLines
    $script:WUFLogFile = Join-Path $LogFolder "Invoke-FailureReport_Log_$Today.log"
    $Report = Join-Path $ReportFolder "${env:COMPUTERNAME}_Windows-Update-Forensics-$Today.html"

    $Cutoff = (Get-Date).AddDays(-$DaysBack)
    $Cbs    = 'C:\Windows\Logs\CBS'
    $BT     = 'C:\$WINDOWS.~BT\Sources'

    $Logs = @("$Cbs\CBS.log", 'C:\Windows\Logs\DISM\dism.log',
              'C:\Windows\WinSxS\poqexec.log', 'C:\Windows\inf\setupapi.dev.log',
              'C:\Windows\SoftwareDistribution\ReportingEvents.log')
    $Logs += (Get-ChildItem 'C:\Windows\Panther\*.log' -EA SilentlyContinue).FullName
    $Logs += (Get-ChildItem "$Cbs\CBSPersist*.log" -EA SilentlyContinue |
              Where-Object LastWriteTime -ge $Cutoff).FullName
    # Extract rotated CBSPersist cabs that fall inside the window
    $Tmp = @()
    $Cabs = Get-ChildItem "$Cbs\CBSPersist*.cab" -EA SilentlyContinue |
            Where-Object LastWriteTime -ge $Cutoff
    foreach ($c in $Cabs) {
        $t = Join-Path $script:TempDir "cbs_$($c.BaseName)"
        New-Item $t -ItemType Directory -Force | Out-Null
        expand.exe -F:* $c.FullName $t | Out-Null
        $Tmp  += $t
        $Logs += (Get-ChildItem $t -Filter *.log -EA SilentlyContinue).FullName
    }
    $Logs = @($Logs | Where-Object { $_ })
    $BTLogs = foreach ($f in 'Panther\setupact.log', 'Panther\setuperr.log',
        'Panther\setupapi\setupapi.dev.log', 'Rollback\setupact.log',
        'Rollback\setuperr.log') { "$BT\$f" }

    $All  = @(Scan-WUFEventLog -StartDate $Cutoff -Section 'Event Log')
    $All += Scan-WUFHistory -StartDate $Cutoff -Section 'Event Log'
    foreach ($p in $Logs)   { $All += Scan-WUFLogFile $p $Cutoff 'CBS / Panther' }
    foreach ($p in $BTLogs) { $All += Scan-WUFLogFile $p $Cutoff 'Upgrade ($WINDOWS.~BT)' }
    $Diag = 'C:\Windows\Logs\SetupDiag\SetupDiagResults.xml'
    $All += Scan-WUFSetupDiag -Path $Diag -Section 'SetupDiag'
    $Tmp | Remove-Item -Recurse -Force -EA SilentlyContinue

    # Install triggers: Setup event 1 with target state Installed
    $Anchors = @()
    $Q = @{ LogName = 'Setup'; ProviderName = 'Microsoft-Windows-Servicing'
            Id = 1; StartTime = $Cutoff }
    foreach ($e in @(Get-WinEvent -FilterHashtable $Q -EA SilentlyContinue)) {
        $m = [string]$e.Message
        if ($m -notmatch 'Target state is Installed') { continue }
        $kind = 'Manual (.msu/DISM)'
        if ($m -match 'Client id: WindowsUpdateAgent') { $kind = 'Windows Update' }
        $Anchors += [PSCustomObject]@{ Time = $e.TimeCreated; Kind = $kind
            Title = ($m -replace '\s+', ' ') }
    }

    if (-not $All) {
        $Msg = "<html><body><h1>No failures found in the last $DaysBack days.</h1></body></html>"
        $Msg | Out-File $Report -Encoding UTF8
        Write-WUFLog "No failures found. Report saved to: $Report"
        return
    }
    Build-WUFHtmlReport -AllFailures $All -ReportPath $Report -DaysBack $DaysBack `
        -Today $Today -Health @(Get-WUFHealth $Cutoff) -Specs @(Get-WUFSpecs) `
        -Anchors $Anchors
    Write-WUFLog "Report saved to: $Report"
}
