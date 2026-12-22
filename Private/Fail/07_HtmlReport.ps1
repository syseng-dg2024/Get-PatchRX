# ==============================================================================
# Private\007-HtmlReport.ps1
# HTML report builder - context formatting and grouped table generation
# ==============================================================================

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
        [string]$Health
    )

    $AllFailures = @($AllFailures | Group-Object { "$($_.HRESULTs)|$($_.Section)" } | ForEach-Object {
        $dated = $_.Group | Where-Object { $_.Time } | Sort-Object Time | Select-Object -Last 1
        if ($dated) { $dated } else { $_.Group[0] }
    })

    $RootHtml  = ""
    $RootCause = Get-WUFRootCause $AllFailures
    if ($RootCause) {
        $rc = Resolve-HRESULT $RootCause.Code
        $RootHtml = "<div class='rootcause'><div class='rc-title'>Most Likely Root Cause</div><div class='rc-code'>$($rc.Display)</div><div class='rc-time'>Last seen: $($RootCause.Time.ToString('MM/dd/yyyy HH:mm:ss'))</div><div class='rc-action'>$($rc.Actions)</div></div>"
    }

    $HealthHtml    = if ($Health) { "<div class='health'><b>System checks (problems only)</b><ul>" + (($Health | ForEach-Object { "<li>$([System.Web.HttpUtility]::HtmlEncode($_))</li>" }) -join '') + "</ul></div>" }
    $CBSCount      = ($AllFailures | Where-Object { $_.Section -eq "CBS / Panther" }).Count
    $UpgradeCount  = ($AllFailures | Where-Object { $_.Section -like "Upgrade*" }).Count
    $DiagCount     = ($AllFailures | Where-Object { $_.Section -eq "SetupDiag" }).Count
    $EventLogCount = ($AllFailures | Where-Object { $_.Section -eq "Event Log" }).Count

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
  .badge-cbs      { display:inline-block; background:#2E5C6E; color:white; border-radius:4px; padding:2px 7px; font-size:11px; white-space:nowrap; }
  .badge-upgrade  { display:inline-block; background:#8e44ad; color:white; border-radius:4px; padding:2px 7px; font-size:11px; white-space:nowrap; }
  .badge-diag     { display:inline-block; background:#c0392b; color:white; border-radius:4px; padding:2px 7px; font-size:11px; white-space:nowrap; }
  .badge-eventlog { display:inline-block; background:#d68910; color:white; border-radius:4px; padding:2px 7px; font-size:11px; white-space:nowrap; }
  .summary-boxes { display:flex; gap:16px; margin-bottom:18px; flex-wrap:wrap; }
  .sbox { border-radius:6px; padding:12px 20px; color:white; min-width:160px; }
  .sbox-total    { background:#555; }
  .sbox-cbs      { background:#2E5C6E; }
  .sbox-upgrade  { background:#8e44ad; }
  .sbox-diag     { background:#c0392b; }
  .sbox-eventlog { background:#d68910; }
  .sbox .num { font-size:28px; font-weight:bold; line-height:1.1; }
  .sbox .lbl { font-size:11px; margin-top:2px; opacity:0.9; }
  table { border-collapse:collapse; width:100%; table-layout:fixed; }
  th, td { border:1px solid #aaa; padding:8px; text-align:left; vertical-align:top; word-wrap:break-word; }
  th { background-color:#2E5C6E; color:white; }
  tr:nth-child(even) { background-color:#f5f5f5; }
  tr.row-upgrade  td { border-left:4px solid #8e44ad; }
  tr.row-cbs      td { border-left:4px solid #2E5C6E; }
  tr.row-diag     td { border-left:4px solid #c0392b; }
  tr.row-eventlog td { border-left:4px solid #d68910; }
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
</style>
</head>
<body>
<h1>Invoke-FailureReport Report - Last $DaysBack Days</h1>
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
  <div class='sbox sbox-cbs'><div class='num'>$CBSCount</div><div class='lbl'>CBS / Panther</div></div>
  <div class='sbox sbox-upgrade'><div class='num'>$UpgradeCount</div><div class='lbl'>Upgrade (`$WINDOWS.~BT)</div></div>
  <div class='sbox sbox-diag'><div class='num'>$DiagCount</div><div class='lbl'>SetupDiag</div></div>
  <div class='sbox sbox-eventlog'><div class='num'>$EventLogCount</div><div class='lbl'>Event Log</div></div>
</div>
<table>
<tr>
  <th>Last Seen</th><th>Section</th><th>Log File(s)</th><th>KB</th>
  <th>HRESULT(s)</th><th>Recommended Action</th><th>Log Context</th>
</tr>
"@

$Rows = $AllFailures | Sort-Object { if ($_.Time) { $_.Time } else { [datetime]::MinValue } } -Descending

    foreach ($Sample in $Rows) {
        $LogFiles   = $Sample.LogFile
        $TimeCell   = if ($Sample.Time) { $Sample.Time.ToString("MM/dd/yyyy HH:mm:ss") } else { "<em>See context</em>" }
        $Resolved   = Resolve-HRESULT $Sample.HRESULTs
        $RowClass   = switch -Wildcard ($Sample.Section) {
            "Upgrade*"  { "row-upgrade"  }
            "SetupDiag" { "row-diag"     }
            "Event Log" { "row-eventlog" }
            default     { "row-cbs"      }
        }
        $BadgeClass = switch -Wildcard ($Sample.Section) {
            "Upgrade*"  { "badge-upgrade"  }
            "SetupDiag" { "badge-diag"     }
            "Event Log" { "badge-eventlog" }
            default     { "badge-cbs"      }
        }
        $BadgeLabel = switch -Wildcard ($Sample.Section) {
            "Upgrade*"  { "Upgrade"   }
            "SetupDiag" { "SetupDiag" }
            "Event Log" { "Event Log" }
            default     { "CBS / Panther" }
        }
        $ContextCell = Format-WUFContext $Sample

        $HTML += "<tr class='$RowClass'>"
        $HTML += "<td class='time'>$TimeCell</td>"
        $HTML += "<td class='section'><span class='$BadgeClass'>$BadgeLabel</span></td>"
        $HTML += "<td class='logfile'>$LogFiles</td>"
        $HTML += "<td class='kb'>$($Sample.KB)</td>"
        $HTML += "<td class='hresult'>$($Resolved.Display)</td>"
        $HTML += "<td class='action'>$($Resolved.Actions)</td>"
        $HTML += "<td class='context'>$ContextCell</td>"
        $HTML += "</tr>`n"
    }

    $HTML += "</table></body></html>"
    $HTML | Out-File $ReportPath -Encoding UTF8
}
