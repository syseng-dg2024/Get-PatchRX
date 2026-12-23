$script:WUFSections = [ordered]@{
    cbs      = @{ Label = 'CBS / Panther'; Color = '#2E5C6E' }
    upgrade  = @{ Label = 'Upgrade';       Color = '#8e44ad' }
    diag     = @{ Label = 'SetupDiag';     Color = '#c0392b' }
    eventlog = @{ Label = 'Event Log';     Color = '#d68910' }
}

# A "hard" failure: Error severity, rollback, event-log or history failure
$script:WUFHardRx = '^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d,\s+(Fatal )?Error\s' +
    '|Rolling back|Reboot failed|\tFailure\t|^!!!|^Event \d+:|^(Failed|Aborted):'

# HTML escape without .NET types (Constrained Language Mode safe)
$script:Esc = {
    param($s)
    ([string]$s).Replace('&','&amp;').Replace('<','&lt;').Replace('>','&gt;')
}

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

function Build-WUFHtmlReport {
    param(
        [array]$AllFailures, [string]$ReportPath, [int]$DaysBack, [string]$Today,
        [string[]]$Health, [string[]]$Specs, [array]$Anchors
    )
    $enc = $script:Esc
    $fmt = 'MM/dd/yyyy HH:mm:ss'

    # Pick the first Error-severity line after the install trigger
    $Real = @($AllFailures | Where-Object {
        $_.Time -and $_.HRESULTs -and $_.Line -match $script:WUFRealRx })
    $Anc   = @($Anchors | Sort-Object Time)
    $ErrRx  = '^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d,\s+(Fatal )?Error\s'
    $ScanRx = 'AGENT_DETECTION|Software Synchronization|failed to check for updates|^Event 25:'
    $First = $null; $Trig = $null; $Cand = @(); $Label = ''
    foreach ($tier in 1, 2, 3) {
        for ($i = $Anc.Count - 1; $i -ge 0 -and -not $First; $i--) {
            $from = $Anc[$i].Time.AddMinutes(-1)
            $to = if ($i -lt $Anc.Count - 1) { $Anc[$i + 1].Time } else { $Anc[$i].Time.AddHours(6) }
            $c = @($Real | Where-Object { $_.Time -ge $from -and $_.Time -lt $to } |
                   Sort-Object Time)
            $hit = $null
            if ($tier -eq 1) {
                $hit = $c | Where-Object { $_.Section -ne 'Event Log' -and $_.Line -match $ErrRx } |
                       Select-Object -First 1
                $Label = 'First Error-severity line'
            } elseif ($tier -eq 2) {
                $hit = $c | Where-Object { $_.Line -match $script:WUFHardRx -and
                       $_.Line -notmatch $ScanRx } | Select-Object -First 1
                $Label = 'First hard failure'
            } elseif ($c) {
                $hit = $c[0]; $Label = 'First failure (warning level only)'
            }
            if ($hit) { $First = $hit; $Trig = $Anc[$i]; $Cand = $c }
        }
        if ($First) { break }
    }

    $Top = ''
    if ($First) {
        $r = Resolve-HRESULT $First.HRESULTs
        $secs = [int]($First.Time - $Trig.Time).TotalSeconds
        $Warn = @($Cand | Where-Object {
            $_.Time -lt $First.Time -and $_.Line -notmatch $script:WUFHardRx })
        $WarnHtml = ''
        if ($Warn) {
            $w = [string]$Warn[0].Line
            if ($w.Length -gt 150) { $w = $w.Substring(0, 150) + '...' }
            $WarnHtml = "<div class='rc-code'><b>Earlier warnings:</b> $($Warn.Count) " +
                "info-level line(s) before this, first at $($Warn[0].Time.ToString('HH:mm:ss')) " +
                "- $(& $enc $w)</div>"
        }
        $Top = "<div class='rootcause'><div class='rc-title'>$Label after install trigger</div>" +
            "<div class='rc-code'><b>Trigger:</b> $($Trig.Kind) at " +
            "$($Trig.Time.ToString($fmt)) - $(& $enc $Trig.Title)</div>" +
            "<div class='rc-code'><b>Failure:</b> $($First.Time.ToString($fmt)) " +
            "in $(& $enc $First.LogFile) (+$secs s)</div>" +
            "<div class='rc-code'><b>Error:</b> $(& $enc $First.Line)</div>" +
            "<div class='rc-code'><b>Code:</b> $($r.Display)</div>$WarnHtml" +
            "<div class='rc-action'>$($r.Actions)</div></div>"
        $lead = $First.Pre
        if ($lead) { $lead += "`n" }
        $LeadObj = [PSCustomObject]@{ Section = $First.Section; Context = "$lead$($First.Context)" }
        $Top += "<h3>Lead-up in $(& $enc $First.LogFile)</h3>$(Format-WUFContext $LeadObj)"

        # Correlate every dataset around the failure
        $w0 = $First.Time.AddSeconds(-60); $w1 = $First.Time.AddSeconds(120)
        $Near = @($AllFailures | Where-Object { $_.Time -and $_.Time -ge $w0 -and $_.Time -le $w1 } |
            Sort-Object Time)
        $Corr = @($Near | Group-Object { "$($_.LogFile)|$($_.HRESULTs)" } | ForEach-Object {
            $g = @($_.Group)
            [PSCustomObject]@{ Time = $g[0].Time; Log = $g[0].LogFile; Code = $g[0].HRESULTs
                Count = $g.Count; Line = $g[0].Line }
        } | Sort-Object Time | Select-Object -First 30)
        $cr = foreach ($c in $Corr) {
            $ln = [string]$c.Line
            if ($ln.Length -gt 160) { $ln = $ln.Substring(0, 160) + '...' }
            $nm = (Resolve-HRESULT $c.Code).Display
            $mark = ''
            if ($c.Code -eq $First.HRESULTs) { $mark = ' style="background:#ffe9e6"' }
            "<tr$mark><td>$($c.Time.ToString('HH:mm:ss'))</td><td>$(& $enc $c.Log)</td>" +
                "<td>$nm</td><td>$($c.Count)</td><td>$(& $enc $ln)</td></tr>"
        }
        $Same = @($Near | Where-Object { $_.HRESULTs -eq $First.HRESULTs } |
            ForEach-Object { $_.LogFile } | Select-Object -Unique)
        $Top += "<h3>Correlation: 1 min before to 2 min after the failure</h3>" +
            "<p class='summary'>The first code also appears in $($Same.Count) source(s): " +
            "$(& $enc ($Same -join ', '))</p>" +
            "<table><tr><th style='width:70px'>Time</th><th style='width:200px'>Source</th>" +
            "<th style='width:260px'>Code</th><th style='width:50px'>Hits</th><th>First line</th></tr>" +
            ($cr -join '') + '</table>'
    } elseif (-not $Anc) {
        $Top = "<div class='health'>No install trigger found in this window," +
            ' so no first failure was picked.</div>'
    } else {
        $Top = "<div class='health'>Install trigger(s) found but no failure followed them.</div>"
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