# ==============================================================================
# Private\007-HtmlReport.ps1
# HTML report builder - context formatting and grouped table generation
# ==============================================================================

$script:WUFSections = [ordered]@{
    cbs      = @{ Label = 'CBS / Panther'; Color = '#2E5C6E' }
    upgrade  = @{ Label = 'Upgrade';       Color = '#8e44ad' }
    diag     = @{ Label = 'SetupDiag';     Color = '#c0392b' }
    eventlog = @{ Label = 'Event Log';     Color = '#d68910' }
}

function Get-WUFSectionKey {
    param([string]$Section)
    if ($Section -like 'Upgrade*') { 'upgrade' } elseif ($Section -eq 'SetupDiag') { 'diag' } elseif ($Section -eq 'Event Log') { 'eventlog' } else { 'cbs' }
}

function Format-WUFContext {
    param($M)
    $PreClass = switch -Wildcard ($M.Section) {
        "SetupDiag" { "setupdiag" }
        "Event Log" { "eventlog"  }
        default     { ""          }
    }
    $ContextHTML = [System.Web.HttpUtility]::HtmlEncode($M.Context)
    if ($M.Section -notin @("SetupDiag","Event Log")) {
        $ContextHTML = $ContextHTML -replace '(?m)^(.*,\s+(Error|Fatal Error)\s.*)$',
                                             '<span style="color:#f48771;font-weight:bold">$1</span>'
        $ContextHTML = $ContextHTML -replace '(?m)^(.*,\s+Info\s.*(well-known error|error event|HRESULT|\[0x[89cCeE]).*)$',
                                             '<span style="color:#dcdcaa">$1</span>'
        $ContextHTML = $ContextHTML -replace '(?m)^(!!!.*)$',
                                             '<span style="color:#ffb347;font-weight:bold">$1</span>'
    } elseif ($M.Section -eq "SetupDiag") {
        $ContextHTML = $ContextHTML -replace '(?m)^(Remediation:.*)$',
                                             '<span style="color:#f0c060;font-weight:bold">$1</span>'
    } else {
        $ContextHTML = $ContextHTML -replace '(?m)^(Message:.*)$',
                                             '<span style="color:#f0d4a8;font-weight:bold">$1</span>'
    }
    return "<pre class='$PreClass'>$ContextHTML</pre>"
}

function Build-WUFHtmlReport {
    param(
        [array]$AllFailures,
        [string]$ReportPath,
        [int]$DaysBack,
        [string]$Today,
        [string[]]$Health,
        [string[]]$Specs
    )
    $RootCause = @(Get-WUFRootCause $AllFailures)

    $AllFailures = @($AllFailures | Group-Object { "$($_.HRESULTs)|$($_.Section)|$($_.KB)|$($_.LogFile)" } | ForEach-Object {
        $dated = $_.Group | Where-Object { $_.Time } | Sort-Object Time | Select-Object -Last 1
        if ($dated) { $dated } else { $_.Group[0] }
    })

    $RootHtml = ""
    if ($RootCause) {
        $rc    = Resolve-HRESULT $RootCause[0].Code
        $seen  = if ($RootCause[0].Time) { $RootCause[0].Time.ToString('MM/dd/yyyy HH:mm:ss') } else { 'n/a' }
        $kbs = if ($RootCause[0].Kbs) { " KB: $($RootCause[0].Kbs -join ', ')." }
        $other = if ($RootCause.Count -gt 1) { "<div class='rc-time'>Also seen: " + (($RootCause[1..($RootCause.Count-1)] | ForEach-Object { "$($_.Code) ($($_.Count) min)" }) -join ', ') + "</div>" }
        $RootHtml = "<div class='rootcause'><div class='rc-title'>Most Likely Root Cause</div><div class='rc-code'>$($rc.Display)</div><div class='rc-time'>Seen in $($RootCause[0].Count) separate minute(s).$kbs Last seen: $seen</div>$other<div class='rc-action'>$($rc.Actions)</div></div>"
    }

    $SpecsHtml = if ($Specs) { "<h3>System</h3><table style='width:auto;table-layout:auto'>" + (($Specs | ForEach-Object { $p = $_ -split '\|', 2; "<tr><td><b>$([System.Web.HttpUtility]::HtmlEncode($p[0]))</b></td><td>$([System.Web.HttpUtility]::HtmlEncode($p[1]))</td></tr>" }) -join '') + "</table>" }
    $HealthHtml = if ($Health) { "<div class='health'><b>System checks (problems only)</b><ul>" + (($Health | ForEach-Object { "<li>$([System.Web.HttpUtility]::HtmlEncode($_))</li>" }) -join '') + "</ul></div>" }

    $Keys     = @($AllFailures | ForEach-Object { Get-WUFSectionKey $_.Section })
    $SecCss   = ($script:WUFSections.GetEnumerator() | ForEach-Object { ".badge-$($_.Key){display:inline-block;background:$($_.Value.Color);color:white;border-radius:4px;padding:2px 7px;font-size:11px;white-space:nowrap} .sbox-$($_.Key){background:$($_.Value.Color)} tr.row-$($_.Key) td{border-left:4px solid $($_.Value.Color)}" }) -join "`n"
    $SecBoxes = ($script:WUFSections.GetEnumerator() | ForEach-Object { $k = $_.Key; "<div class='sbox sbox-$k'><div class='num'>$(@($Keys | Where-Object { $_ -eq $k }).Count)</div><div class='lbl'>$($_.Value.Label)</div></div>" }) -join "`n"

    $HTML = @"
<html>
<head>
<meta charset='UTF-8'>
<title>Windows Update Forensics - $env:COMPUTERNAME - $Today</title>
<style>
  body { font-family: Arial, sans-serif; margin: 20px; font-size: 13px; }
  h1 { color: #2E5C6E; margin-bottom: 4px; }
  .disclaimer { background:#fff3cd; border:1px solid #ffc107; border-radius:5px; padding:10px 14px; margin-bottom:16px; font-size:12px; color:#555; }
  .disclaimer strong { color:#b8860b; }
  p.summary { color: #555; margin-top: 4px; margin-bottom: 16px; }
  .summary-boxes { display:flex; gap:16px; margin-bottom:18px; flex-wrap:wrap; }
  .sbox { border-radius:6px; padding:12px 20px; color:white; min-width:160px; }
  .sbox-total    { background:#555; }
  .sbox .num { font-size:28px; font-weight:bold; line-height:1.1; }
  .sbox .lbl { font-size:11px; margin-top:2px; opacity:0.9; }
  table { border-collapse:collapse; width:100%; table-layout:fixed; }
  th, td { border:1px solid #aaa; padding:8px; text-align:left; vertical-align:top; word-wrap:break-word; }
  th { background-color:#2E5C6E; color:white; }
  tr:nth-child(even) { background-color:#f5f5f5; }
  td.time    { width:150px; white-space:nowrap; }
  td.section { width:110px; }
  td.logfile { width:140px; }
  td.kb      { width:90px; }
  td.hresult { width:200px; }
  td.action  { width:240px; }
  pre { max-height:300px; overflow:auto; background-color:#1e1e1e; color:#d4d4d4; padding:8px; white-space:pre-wrap; word-wrap:break-word; font-size:11px; border-radius:4px; margin:0; }
  pre.setupdiag { background-color:#2b1a1a; color:#f0c0c0; border-left:3px solid #c0392b; }
  pre.eventlog  { background-color:#3d2817; color:#f0d4a8; border-left:3px solid #d68910; }
  details > summary { cursor:pointer; color:#2E5C6E; font-weight:bold; padding:3px 0; }
  details > summary:hover { text-decoration:underline; }
  .occurrence { border-top:1px solid #333; margin-top:6px; padding-top:6px; }
  .occ-time { font-size:11px; color:#aaa; margin-bottom:3px; }
  .count-badge { display:inline-block; background:#555; color:white; border-radius:10px; padding:1px 7px; font-size:10px; margin-top:4px; }
  .rootcause { background:#2b1a1a; border:2px solid #c0392b; border-radius:6px; padding:14px 18px; margin-bottom:18px; color:#f0c0c0; }
  .rc-title  { font-size:14px; font-weight:bold; color:#e74c3c; margin-bottom:6px; }
  .rc-code   { font-size:13px; margin-bottom:4px; }
  .rc-time   { font-size:11px; color:#aaa; margin-bottom:8px; }
  .rc-action { font-size:12px; color:#f0d4a8; border-top:1px solid #555; padding-top:8px; }
  .health { background:#fff3cd; border:2px solid #d68910; border-radius:6px; padding:8px 18px; margin-bottom:18px; } .health ul { margin:4px 0 0 0; }
$SecCss
</style>
</head>
<body>
<h1>Windows Update Forensics Report - Last $DaysBack Days</h1>
<div class='disclaimer'>
  <strong>Disclaimer:</strong> This report was generated by a script written in part by AI.
  Review all findings and recommended actions carefully before making changes to this system.
  Validate any suggested registry edits, file deletions, or repair commands in your environment.
</div>
<p class='summary'>Report generated: $(Get-Date -Format "MM/dd/yyyy HH:mm:ss")</p>
$RootHtml
$HealthHtml
<div class='summary-boxes'>
  <div class='sbox sbox-total'><div class='num'>$($AllFailures.Count)</div><div class='lbl'>Total Failures</div></div>
$SecBoxes
</div>
<table>
<tr>
  <th>Last Seen</th><th>Section</th><th>Log File(s)</th><th>KB</th>
  <th>HRESULT(s)</th><th>Recommended Action</th><th>Log Context</th>
</tr>
"@

    $Rows = $AllFailures | Sort-Object { if ($_.Time) { $_.Time } else { [datetime]::MinValue } } -Descending

    foreach ($Sample in $Rows) {
        $k        = Get-WUFSectionKey $Sample.Section
        $TimeCell = if ($Sample.Time) { $Sample.Time.ToString("MM/dd/yyyy HH:mm:ss") } else { "<em>See context</em>" }
        $Resolved = Resolve-HRESULT $Sample.HRESULTs

        $HTML += "<tr class='row-$k'>"
        $HTML += "<td class='time'>$TimeCell</td>"
        $HTML += "<td class='section'><span class='badge-$k'>$($script:WUFSections[$k].Label)</span></td>"
        $HTML += "<td class='logfile'>$($Sample.LogFile)</td>"
        $HTML += "<td class='kb'>$($Sample.KB)</td>"
        $HTML += "<td class='hresult'>$($Resolved.Display)</td>"
        $HTML += "<td class='action'>$($Resolved.Actions)</td>"
        $HTML += "<td class='context'>$(Format-WUFContext $Sample)</td>"
        $HTML += "</tr>`n"
    }

    $HTML += "</table>$SpecsHtml</body></html>"
    $HTML | Out-File $ReportPath -Encoding UTF8
}