# ==============================================================================
# Public\Get-PatchRX.ps1
# Bootstrap, ALL module variables, and the menu. Loaded by Get-PatchRX.psm1.
# Everything else lives in the numbered files under Private\.
# ==============================================================================

# ---- Bootstrap ----
$script:AppRoot = Split-Path -Path $PSScriptRoot -Parent   # module folder
$script:Work    = Split-Path -Path $script:AppRoot -Parent # folder the .cmd was launched from

# ---- Configuration ----
$script:LogDir    = Join-Path $script:AppRoot 'Logs'
$script:ReportDir = Join-Path $script:AppRoot 'Reports'
$script:TempDir   = Join-Path $script:AppRoot 'Temp'        # downloaded packages
$script:BackupDir = Join-Path $script:AppRoot 'Backup'      # single backup set, overwritten each run
$script:StateDir  = Join-Path $script:AppRoot 'State'
$script:AppFolders = @($script:LogDir, $script:ReportDir, $script:TempDir, $script:BackupDir, $script:StateDir)

$script:ModulePsd1 = Join-Path $script:AppRoot 'Get-PatchRX.psd1'
$script:TaskName   = 'PatchRX-WindowsUpdate'

# Windows locations
$script:WinDir           = $env:SystemRoot
$script:Sys32Dir         = Join-Path $script:WinDir 'System32'
$script:SoftwareDistPath = Join-Path $script:WinDir 'SoftwareDistribution'
$script:CbsLogDir        = Join-Path $script:WinDir 'Logs\CBS'
$script:BitsQueueDir     = Join-Path $env:ALLUSERSPROFILE 'Microsoft\Network\Downloader'

# Clean-up targets: every item in Dir matching a Filter is deleted (files or folders)
$script:CleanTargets = @(
    @{ Dir = (Join-Path $script:SoftwareDistPath 'Download'); Filters = @('*') },
    @{ Dir = $script:SoftwareDistPath;                        Filters = @('DataStore') },
    @{ Dir = $script:Sys32Dir;                                Filters = @('catroot2', 'catroot2.*') },
    @{ Dir = $script:WinDir;                                  Filters = @('SoftwareDistribution.*', 'WindowsUpdate.log') },
    @{ Dir = $script:CbsLogDir;                               Filters = @('CBS.log', 'CbsPersist_*.log', 'CbsPersist_*.cab') },
    @{ Dir = $script:BitsQueueDir;                            Filters = @('qmgr*.dat') })

# Services: stopped in this order, started in reverse order, checked for Disabled
$script:UpdateServices         = @('wuauserv', 'bits', 'cryptSvc', 'msiserver', 'TrustedInstaller')
$script:ServiceStopRetries     = 3
$script:ServiceStopWaitSeconds = 15

# Thresholds and registry
$script:MinFreeGB         = 10
$script:SystemDrive       = $env:SystemDrive.TrimEnd(':')
$script:PolicyKey         = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
$script:PolicyKeyAU       = "$($script:PolicyKey)\AU"
$script:ServicesKey       = 'HKLM:\SYSTEM\CurrentControlSet\Services'
$script:RebootPendingKeys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')

# Update preferences
$script:IncludeOptional = $false   # Recommended/important updates only
$script:IncludeDrivers  = $false   # Hardware driver updates

# Logging state
$script:LogFile          = $null
$script:TranscriptActive = $false


# ---- Failure report / MSRC / HTML variables ----
# from 01_Init.ps1
$script:WUFLogFile      = $null

# from 01_Init.ps1
$script:WUFContextLines = 5

# from 01_Init.ps1
$script:WUFErrRx = '^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d,\s+(Fatal )?Error\s' +
    '|Rolling back|Reboot failed|\tFailure\t' +
    '|Failed to (internally )?open (package|feature)|HRESULT = 0x800f'

# from 01_Init.ps1
$script:WUFRealRx = 'Error|Rolling back|Reboot failed|Fail|!!!'

# from 07_HtmlReport.ps1
$script:WUFSections = [ordered]@{
    cbs      = @{ Label = 'CBS / Panther'; Color = '#2E5C6E' }
    upgrade  = @{ Label = 'Upgrade';       Color = '#8e44ad' }
    diag     = @{ Label = 'SetupDiag';     Color = '#c0392b' }
    eventlog = @{ Label = 'Event Log';     Color = '#d68910' }
}

# from 07_HtmlReport.ps1
$script:WUFHardRx = '^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d,\s+(Fatal )?Error\s' +
    '|Rolling back|Reboot failed|\tFailure\t|^!!!|^Event \d+:|^(Failed|Aborted):'

# from 07_HtmlReport.ps1
$script:Esc = {
    param($s)
    ([string]$s).Replace('&','&amp;').Replace('<','&lt;').Replace('>','&gt;')
}

# ---- Manual patch / MSRC ----
$script:MsrcApiBase          = 'https://api.msrc.microsoft.com/cvrf/v3.0'
$script:MsrcHeaders          = @{ Accept = 'application/json' }
$script:MsrcMonths           = 4          # monthly documents searched for supersedence
$script:MsrcLookupTimeoutSec = 60
$script:MsrcDocTimeoutSec    = 180
$script:MsrcMonthNames       = @('Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec')
$script:MsrcDocCache         = @{}
$script:MsrcFailedMonths     = 0
$script:CatalogBase          = 'https://www.catalog.update.microsoft.com'
$script:NtVersionKey         = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$script:WusaExitText = @{
    '0x00000000' = 'installed'
    '0x00000BC2' = 'installed, reboot needed'
    '0x00240006' = 'already installed'
    '0x80240017' = 'not applicable to this server'
    '0x800F0983' = 'servicing/component store failure'
    '0x800F0922' = 'servicing failure, check free space and CBS.log'
}

# ---- Create application folders ----
foreach ($dir in $script:AppFolders) {
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
}

function Get-PatchRX {
<#
.SYNOPSIS
    Menu front end for PatchRX: Windows Update, failure report, manual CVE patching, recent updates and CBS log monitor.

.EXAMPLE
    Get-PatchRX
#>
    [CmdletBinding()]
    param()

    if (-not (Test-IsAdmin)) { Write-Warning 'Run as Administrator.'; return }
    $version = (Import-PowerShellDataFile (Join-Path $script:AppRoot 'Get-PatchRX.psd1')).ModuleVersion
    $quit = $false
    while (-not $quit) {
        Clear-Host
        Write-Host '=============================================='
        Write-Host "  Get-PatchRX v$version"
        Write-Host "  $env:COMPUTERNAME | $((Get-CimInstance Win32_OperatingSystem).Caption)"
        Write-Host "  Folder: $script:AppRoot"
        Write-Host '=============================================='
        Write-Host '  1. Run Windows Update'
        Write-Host '  2. Windows Failure Report'
        Write-Host '  3. Patch Windows Manually (by CVE or KB)'
        Write-Host '  4. Recently Installed Updates'
        Write-Host '  5. Monitor CBS Log (live)'
        Write-Host '  6. Check KB Supersedence'
        Write-Host '  7. Reset Windows Update and Cache'
        Write-Host '  Q. Quit'
        Write-Host ''

        $choice = (Read-Host 'Select an option').Trim().ToUpper()
        Write-Host ''
        try {
            switch ($choice) {
                '1' { Invoke-WindowsUpdate }
                '2' {
                    do { $answer = (Read-Host 'Days back to scan (required)').Trim() } until ($answer -match '^\d+$' -and [int]$answer -gt 0)
                    $days = [int]$answer
                    Invoke-FailureReport -DaysBack $days
                    $report = (Get-ChildItem $script:ReportDir -Filter '*Windows-Update-Forensics*' | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
                    if ((Test-Path $report) -and (Read-YesNo 'Open the report now?' $true)) { Invoke-Item $report }
                }
                '3' { Invoke-ManualPatch }
                '4' { Get-RecentUpdate }
                '5' { Watch-CbsLog }
                '6' { Get-KbSupersedence }
                '7' { Clear-UpdateComponents }
                'Q' { $quit = $true }
                default { Write-Warning 'Invalid selection.' }
            }
        } catch {
            Write-Warning "Error: $($_.Exception.Message)"
        }
        if (-not $quit) { Read-Host 'Press Enter to return to the menu' | Out-Null }
    }
}
