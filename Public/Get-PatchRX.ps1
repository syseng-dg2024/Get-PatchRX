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
        Write-Host '  Q. Quit'
        Write-Host ''

        $choice = (Read-Host 'Select an option').Trim().ToUpper()
        Write-Host ''
        try {
            switch ($choice) {
                '1' { Invoke-WindowsUpdate }
                '2' {
                    $answer = (Read-Host 'Days back to scan (Enter = 14)').Trim()
                    $days = 14
                    if ($answer -match '^\d+$' -and [int]$answer -gt 0) { $days = [int]$answer }
                    Invoke-FailureReport -DaysBack $days
                    $report = (Get-ChildItem $script:ReportDir -Filter '*Windows-Update-Forensics*' | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
                    if ((Test-Path $report) -and (Read-YesNo 'Open the report now?' $true)) { Invoke-Item $report }
                }
                '3' { Invoke-ManualPatch }
                '4' { Get-RecentUpdate }
                '5' { Watch-CbsLog }
                '6' { Get-KbSupersedence }
                'Q' { $quit = $true }
                default { Write-Warning 'Invalid selection.' }
            }
        } catch {
            Write-Warning "Error: $($_.Exception.Message)"
        }
        if (-not $quit) { Read-Host 'Press Enter to return to the menu' | Out-Null }
    }
}