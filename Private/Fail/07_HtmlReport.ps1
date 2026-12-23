$script:WUFSections = [ordered]@{
    cbs      = @{ Label = 'CBS / Panther'; Color = '#2E5C6E' }
    upgrade  = @{ Label = 'Upgrade';       Color = '#8e44ad' }
    diag     = @{ Label = 'SetupDiag';     Color = '#c0392b' }
    eventlog = @{ Label = 'Event Log';     Color = '#d68910' }
}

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
    $RootCause = @(Get-WUFRootCause $AllFailures)

    # First real failure after the newest install trigger that has one
    $Real = @($AllFailures | Where-Object {
        $_.Time -and $_.HRESULTs -and $_.Line -match $script:WUFRealRx })
    $Anc   = @($Anchors | Sort-Object Time)
    $First = $null; $Trig = $null
    for ($i = $Anc.Count - 1; $i -ge 0 -and -not $First; $i--) {
        $from = $Anc[$i].Time.AddMinutes(-1)
        $to = if ($i -lt $Anc.Count - 1) { $Anc[$i + 1].Time } else { $Anc[$i].Time.AddHours(6) }
        $hit = $Real | Where-Object { $_.Time -ge $from -and $_.Time -lt $to } |
               Sort-Object Time | Select-Object -First 1
        if ($hit) { $First = $hit; $Trig = $Anc[$i] }
    }
    $FirstHtml = ''
    if ($First) {
        $r  = Resolve-HRESULT $First.HRESULTs
        $tt = $Trig.Time.ToString('MM/dd/yyyy HH:mm:ss')
        $ft = $First.Time.ToString('MM/dd/yyyy HH:mm:ss')
        $FirstHtml = "<div class='rootcause'>" +
            "<div class='rc-title'>First Failure After Install Started</div>" +
            "<div class='rc-code'><b>Trigger:</b> $($Trig.Kind) at $tt - $(& $enc $Trig.Title)</div>" +
            "<div class='rc-code'><b>First failure:</b> $ft in $(& $enc $First.LogFile)</div>" +
            "<div class='rc-code'><b>Error:</b> $(& $enc $First.Line)</div>" +
            "<div class='rc-code'><b>Code:</b> $($r.Display)</div>" +
            "<div class='rc-action'>$($r.Actions)</div></div>"
    } elseif (-not $Anc) {
        $FirstHtml = "<div class='health'>No install trigger found in this window," +
            ' so no first failure was picked.</div>'
    }

    # De-duplicate: latest row per code / section / KB / log
    $AllFailures = @($AllFailures | Group-Object {
        "$($_.HRESULTs)|$($_.Section)|$($_.KB)|$($_.LogFile)" } | ForEach-Object {
        $d = $_.Group | Where-Object Time | Sort-Object Time | Select-Object -Last 1
        if ($d) { $d } else { $_.Group[0] }
    })

    $RootHtml = ''
    if ($RootCause) {
        $rc   = Resolve-HRESULT $RootCause[0].Code
        $seen = 'n/a'
        if ($RootCause[0].Time) { $seen = $RootCause[0].Time.ToString('MM/dd/yyyy HH:mm:ss') }
        $kbs  = if ($RootCause[0].Kbs) { " KB: $($RootCause[0].Kbs -join ', ')." } else { '' }
        $more = ''
        if ($RootCause.Count -gt 1) {
            $list = $RootCause[1..($RootCause.Count - 1)] |
                ForEach-Object { "$($_.Code) ($($_.Count) min)" }
            $more = "<div class='rc-time'>Also seen: $($list -join ', ')</div>"
        }
        $RootHtml = "<div class='rootcause'>" +
            "<div class='rc-title'>Most Frequent Serious Code</div>" +
            "<div class='rc-code'>$($rc.Display)</div><div class='rc-time'>Seen in " +
            "$($RootCause[0].Count) separate minute(s).$kbs Last seen: $seen</div>" +
            "$more<div class='rc-action'>$($rc.Actions)</div></div>"
    }

    $SpecsHtml = ''
    if ($Specs) {
        $rows = foreach ($s in $Specs) {
            $p = $s -split '\|', 2
            "<tr><td><b>$(& $enc $p[0])</b></td><td>$(& $enc $p[1])</td></tr>"
        }
        $SpecsHtml = "<h3>System</h3><table style='width:auto;table-layout:auto'>" +
            ($rows -join '') + '</table>'
    }
    $HealthHtml = ''
    if ($Health) {
        $li = foreach ($h in $Health) { "<li>$(& $enc $h)</li>" }
        $HealthHtml = "<div class='health'><b>System checks (problems only)</b><ul>" +
            ($li -join '') + '</ul></div>'
    }

    $Keys = @($AllFailures | ForEach-Object { Get-WUFSectionKey $_.Section })
    $Css = ($script:WUFSections.GetEnumerator() | ForEach-Object {
        $c = $_.Value.Color; $k = $_.Key
        ".badge-$k{display:inline-block;background:$c;color:#fff;border-radius:4px;" +
        "padding:2px 7px;font-size:11px;white-space:nowrap} .sbox-$k{background:$c} " +
        "tr.row-$k td{border-left:4px solid $c}" }) -join "`n"
    $Boxes = ($script:WUFSections.GetEnumerator() | ForEach-Object {
        $k = $_.Key; $n = @($Keys | Where-Object { $_ -eq $k }).Count
        "<div class='sbox sbox-$k'><div class='num'>$n</div>" +
        "<div class='lbl'>$($_.Value.Label)</div></div>" }) -join "`n"

    $HTML = @"
<html>
<head>
<meta charset='UTF-8'>
<title>Windows Update Forensics - $env:COMPUTERNAME - $Today</title>
<style>
  body { font-family: Arial, sans-serif; margin: 20px; font-size: 13px; }
  h1 { color: #2E5C6E; margin-bottom: 4px; }
  .disclaimer { background:#fff3cd; border:1px solid #ffc107; border-radius:5px; padding:10px 14px; margin-bottom:16px; font-size:12px; color:#555; }
  p.summary { color: #555; margin: 4px 0 16px; }
  .summary-boxes { display:flex; gap:16px; margin-bottom:18px; flex-wrap:wrap; }
  .sbox { border-radius:6px; padding:12px 20px; color:white; min-width:160px; }
  .sbox-total { background:#555; }
  .sbox .num { font-size:28px; font-weight:bold; line-height:1.1; }
  .sbox .lbl { font-size:11px; margin-top:2px; opacity:0.9; }
  table { border-collapse:collapse; width:100%; table-layout:fixed; }
  th, td { border:1px solid #aaa; padding:8px; text-align:left; vertical-align:top; word-wrap:break-word; }
  th { background-color:#2E5C6E; color:white; }
  tr:nth-child(even) { background-color:#f5f5f5; }
  td.time { width:150px; white-space:nowrap; }
  td.section { width:110px; }
  td.logfile { width:140px; }
  td.kb { width:90px; }
  td.hresult { width:200px; }
  td.action { width:240px; }
  pre { max-height:300px; overflow:auto; background:#1e1e1e; color:#d4d4d4; padding:8px; white-space:pre-wrap; font-size:11px; border-radius:4px; margin:0; }
  pre.setupdiag { background:#2b1a1a; color:#f0c0c0; border-left:3px solid #c0392b; }
  pre.eventlog { background:#3d2817; color:#f0d4a8; border-left:3px solid #d68910; }
  .rootcause { background:#2b1a1a; border:2px solid #c0392b; border-radius:6px; padding:14px 18px; margin-bottom:18px; color:#f0c0c0; }
  .rc-title { font-size:14px; font-weight:bold; color:#e74c3c; margin-bottom:6px; }
  .rc-code { font-size:13px; margin-bottom:4px; }
  .rc-time { font-size:11px; color:#aaa; margin-bottom:8px; }
  .rc-action { font-size:12px; color:#f0d4a8; border-top:1px solid #555; padding-top:8px; }
  .health { background:#fff3cd; border:2px solid #d68910; border-radius:6px; padding:8px 18px; margin-bottom:18px; }
  .health ul { margin:4px 0 0 0; }
$Css
</style>
</head>
<body>
<h1>Windows Update Forensics Report - Last $DaysBack Days</h1>
<div class='disclaimer'><strong>Disclaimer:</strong> Script written in part by AI.
  Review all findings and actions before making changes to this system.</div>
<p class='summary'>Report generated: $(Get-Date -Format 'MM/dd/yyyy HH:mm:ss')</p>
$FirstHtml
$RootHtml
$HealthHtml
<div class='summary-boxes'>
  <div class='sbox sbox-total'><div class='num'>$($AllFailures.Count)</div><div class='lbl'>Total Failures</div></div>
$Boxes
</div>
<table>
<tr><th>Last Seen</th><th>Section</th><th>Log File(s)</th><th>KB</th>
<th>HRESULT(s)</th><th>Recommended Action</th><th>Log Context</th></tr>
"@
    $Rows = $AllFailures |
        Sort-Object { if ($_.Time) { $_.Time } else { [datetime]::MinValue } } -Descending
    foreach ($s in $Rows) {
        $k = Get-WUFSectionKey $s.Section
        $t = '<em>See context</em>'
        if ($s.Time) { $t = $s.Time.ToString('MM/dd/yyyy HH:mm:ss') }
        $r = Resolve-HRESULT $s.HRESULTs
        $HTML += "<tr class='row-$k'><td class='time'>$t</td>" +
            "<td class='section'><span class='badge-$k'>$($script:WUFSections[$k].Label)</span></td>" +
            "<td class='logfile'>$($s.LogFile)</td><td class='kb'>$($s.KB)</td>" +
            "<td class='hresult'>$($r.Display)</td><td class='action'>$($r.Actions)</td>" +
            "<td class='context'>$(Format-WUFContext $s)</td></tr>`n"
    }
    $HTML += "</table>$SpecsHtml</body></html>"
    $HTML | Out-File $ReportPath -Encoding UTF8
}