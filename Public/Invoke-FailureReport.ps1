# ==============================================================================
# Public\Invoke-FailureReport.ps1
# Exported entry point - background launcher and main orchestration
# ==============================================================================

function Invoke-FailureReport {
<#
.SYNOPSIS
    Scans Windows Update logs and generates a grouped HTML forensics report.

.DESCRIPTION
    Scans CBS.log, Scans CBS.log, Panther logs, $WINDOWS.~BT
    upgrade logs, SetupDiag results, and the Windows Update event log.
    Groups duplicate errors, produces a color-coded collapsible HTML report.

.PARAMETER Background
    Launches the scan as a hidden background process and returns immediately.
    Safe to close or disconnect the calling session after the launcher exits.

.PARAMETER DaysBack
    How many days back to scan.

.PARAMETER OutputFolder
    Folder for the HTML report and progress log. Default: the Logs and Reports folders under the Get-PatchRX folder.

.PARAMETER ContextLines
    Log lines before/after each error captured as context. Default: 5.

.EXAMPLE
    Invoke-FailureReport

.EXAMPLE
    Invoke-FailureReport -DaysBack 30 -OutputFolder D:\Logs

.EXAMPLE
    Invoke-FailureReport -DaysBack 14 -Background
#>
    [CmdletBinding()]
    param(
        [switch]$Background,
        [Parameter(Mandatory)][ValidateRange(1,365)][int]$DaysBack,
        [string]$LogFolder    = '',
        [string]$ReportFolder = '',
        [int]$ContextLines    = 5
    )

    if ([string]::IsNullOrEmpty($LogFolder))    { $LogFolder    = $script:LogDir }
    if ([string]::IsNullOrEmpty($ReportFolder)) { $ReportFolder = $script:ReportDir }

    $Today   = (Get-Date).ToString('MM-dd-yyyy-hh-mmtt', [Globalization.CultureInfo]::InvariantCulture)
    $LogFile = Join-Path $LogFolder "Invoke-FailureReport_Log_$Today.log"

    $script:WUFContextLines = $ContextLines
    if (-not (Test-Path $LogFolder))    { New-Item -Path $LogFolder    -ItemType Directory | Out-Null }
    if (-not (Test-Path $ReportFolder)) { New-Item -Path $ReportFolder -ItemType Directory | Out-Null }
    $script:WUFLogFile = $LogFile
    $Report            = Join-Path $ReportFolder "$($env:COMPUTERNAME)_Windows-Update-Forensics-$Today.html"

    $IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $IsAdmin) {
        Write-WUFLog "ERROR: Not running as Administrator. Exiting."
        return
    }

    if (Test-Path $Report) { Remove-Item $Report -Force }
    $CutoffDate = (Get-Date).AddDays(-$DaysBack)

    $CBSPath        = "C:\Windows\Logs\CBS\CBS.log"
    $PantherFiles   = Get-ChildItem "C:\Windows\Panther\*.log" -ErrorAction SilentlyContinue
    $SetupDiagXml   = "C:\Windows\Logs\SetupDiag\SetupDiagResults.xml"

    $BTRoot = "C:\`$WINDOWS.~BT\Sources"
    $BTLogs = @(
        "$BTRoot\Panther\setupact.log",
        "$BTRoot\Panther\setuperr.log",
        "$BTRoot\Panther\PreGatherPnPList.log",
        "$BTRoot\Panther\PostGatherPnPList.log",
        "$BTRoot\Panther\setupapi\setupapi.dev.log",
        "$BTRoot\Rollback\setupact.log",
        "$BTRoot\Rollback\setuperr.log"
    )

    $AllFailures = @()
    Write-WUFLog "Scanning Windows Update Event Logs..."
    $EventFailures = @(Scan-WUFEventLog -StartDate $CutoffDate -Section "Event Log")
    $AllFailures  += $EventFailures
    $Newest = $EventFailures | Where-Object { $_.HRESULTs } | Sort-Object Time -Descending | Select-Object -First 1
    $script:WUFSeed = if ($Newest) { ($Newest.HRESULTs -split ',')[0].Trim().ToLower() } else { '' }
    if ($script:WUFSeed) { Write-WUFLog "Latest failure code from event log: $script:WUFSeed ($($Newest.Time)) - tracing it through the other logs" }

    Write-WUFLog "Starting CBS / Panther scan..."
    $AllFailures += Scan-WUFLogFile -Path $CBSPath -StartDate $CutoffDate -Section "CBS / Panther"
    $CbsDir = Split-Path $CBSPath
    foreach ($l in Get-ChildItem $CbsDir -Filter 'CBSPersist*.log' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $CutoffDate }) {
        $AllFailures += Scan-WUFLogFile -Path $l.FullName -StartDate $CutoffDate -Section "CBS / Panther"
    }
    foreach ($cab in Get-ChildItem $CbsDir -Filter 'CBSPersist*.cab' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $CutoffDate }) {
        $tmp = Join-Path $script:TempDir "cbs_$($cab.BaseName)"
        New-Item $tmp -ItemType Directory -Force | Out-Null
        expand.exe -F:* $cab.FullName $tmp | Out-Null
        foreach ($l in Get-ChildItem $tmp -Filter '*.log' -ErrorAction SilentlyContinue) {
            $AllFailures += Scan-WUFLogFile -Path $l.FullName -StartDate $CutoffDate -Section "CBS / Panther"
        }
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
    foreach ($f in $PantherFiles) {
        $AllFailures += Scan-WUFLogFile -Path $f.FullName -StartDate $CutoffDate -Section "CBS / Panther"
    }

    Write-WUFLog "Starting `$WINDOWS.~BT upgrade log scan..."
    foreach ($LogPath in $BTLogs) {
        $AllFailures += Scan-WUFSetupLog -Path $LogPath -StartDate $CutoffDate -Section "Upgrade (`$WINDOWS.~BT)"
    }

    Write-WUFLog "Scanning SetupDiag results..."
    $AllFailures += Scan-WUFSetupDiag -Path $SetupDiagXml -Section "SetupDiag"

    Write-WUFLog "Scanning DISM / poqexec / setupapi logs..."
    $AllFailures += Scan-WUFLogFile -Path "C:\Windows\Logs\DISM\dism.log"    -StartDate $CutoffDate -Section "CBS / Panther"
    $AllFailures += Scan-WUFLogFile -Path "C:\Windows\WinSxS\poqexec.log"    -StartDate $CutoffDate -Section "CBS / Panther"
    $AllFailures += Scan-WUFLogFile -Path "C:\Windows\SoftwareDistribution\ReportingEvents.log" -StartDate $CutoffDate -Section "CBS / Panther"
    $AllFailures += Scan-WUFSetupLog -Path "C:\Windows\inf\setupapi.dev.log" -StartDate $CutoffDate -Section "CBS / Panther"
    $AllFailures += Scan-WUFHistory -StartDate $CutoffDate -Section "Event Log"
    foreach ($p in "C:\Windows\WinSxS\pending.xml","C:\Windows\WinSxS\pending.xml.bad") {
        if (Test-Path $p) { Write-WUFLog "NOTE: $p exists (last write $((Get-Item $p).LastWriteTime))" }
    }

    $AllFailures = $AllFailures | Sort-Object @{
        Expression = { if ($_.Time) { $_.Time } else { [datetime]::MinValue } }
        Ascending  = $true
    }

    if (-not $AllFailures -or $AllFailures.Count -eq 0) {
        @"
<html><body style="font-family:Arial,sans-serif;margin:20px;">
<h1>No Windows Update failures found in the last $DaysBack days.</h1>
<p>Logs scanned: CBS.log, Panther, `$WINDOWS.~BT setup logs, SetupDiag, Event Log.</p>
</body></html>
"@ | Out-File $Report -Encoding UTF8
        Write-WUFLog "No failures found. Report saved to: $Report"
        return
    }

    Build-WUFHtmlReport -AllFailures $AllFailures -ReportPath $Report -DaysBack $DaysBack -Today $Today -Health @(Get-WUFHealth $CutoffDate) -Specs @(Get-WUFSpecs)
    Write-WUFLog "Report saved to: $Report"
}
