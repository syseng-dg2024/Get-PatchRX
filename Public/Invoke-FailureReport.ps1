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

    # Install triggers: Windows Update (43) or a non-WUA servicing change (manual)
    $Anchors = @()
    $Wu = 'Microsoft-Windows-WindowsUpdateClient/Operational'
    $Q1 = @{ LogName = $Wu; Id = 43; StartTime = $Cutoff }
    foreach ($e in @(Get-WinEvent -FilterHashtable $Q1 -EA SilentlyContinue)) {
        $Anchors += [PSCustomObject]@{ Time = $e.TimeCreated; Kind = 'Windows Update'
            Title = ([string]$e.Message -replace '\s+', ' ') }
    }
    $Q2 = @{ LogName = 'Setup'; ProviderName = 'Microsoft-Windows-Servicing'
             Id = 1; StartTime = $Cutoff }
    foreach ($e in @(Get-WinEvent -FilterHashtable $Q2 -EA SilentlyContinue)) {
        if ($e.Message -notmatch 'WindowsUpdateAgent') {
            $Anchors += [PSCustomObject]@{ Time = $e.TimeCreated; Kind = 'Manual (.msu/DISM)'
                Title = ([string]$e.Message -replace '\s+', ' ') }
        }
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