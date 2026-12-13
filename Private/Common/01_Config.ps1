# ==============================================================================
# Private\Common\000-Config.ps1
# CONFIGURATION - change values here only. $script:Work and $script:AppRoot
# are set by Get-PatchRX.psm1 before this file loads.
#   Work    = folder where the .cmd was launched
#   AppRoot = Work\Get-PatchRX (this module's folder)
# ==============================================================================

# Application folders (created on import)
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
    @{ Dir = $script:CbsLogDir;                               Filters = @('CBS.log') },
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
