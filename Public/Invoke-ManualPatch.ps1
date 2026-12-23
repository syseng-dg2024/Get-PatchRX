function Invoke-ManualPatch {
    <#
    .SYNOPSIS
        Finds, downloads and installs the KBs that fix the given CVEs.
    .PARAMETER CveId
        One or more CVE IDs. If omitted, you are prompted.
    .PARAMETER Path
        Folder for downloaded packages. Default: the Temp folder.
    .PARAMETER DryRun
        Look up and report only. No downloads or changes.
    .PARAMETER Execute
        Download and install. Overrides -DryRun.
    .EXAMPLE
        Invoke-ManualPatch -CveId CVE-2026-142748 -DryRun
    #>
    [CmdletBinding()]
    param(
        [string[]]$CveId,
        [string]$Path = $script:TempDir,
        [switch]$DryRun,
        [switch]$Execute
    )
    $ErrorActionPreference = 'Stop'
    if (-not (Test-IsAdmin)) { throw 'Run as Administrator.' }
    # Blocked in Constrained Language Mode; the system default is used then.
    try { [Net.ServicePointManager]::SecurityProtocol = 'Tls12' } catch { }
    $ProgressPreference = 'SilentlyContinue'

    $workFolder = $Path
    New-Item -ItemType Directory $workFolder -Force | Out-Null
    $script:LogFile = Join-Path $script:LogDir 'Invoke-ManualPatch.log'
    Write-Log ('=' * 20 + ' Invoke-ManualPatch run started ' + '=' * 20)

    $changedPolicies = @(); $changedServices = @()
    $rebootNeeded = $false; $rebootPending = $false; $position = 0
    $results = [ordered]@{}
    try {
        $os = Get-OsProfile
        Write-Log "$env:COMPUTERNAME | $($os.Caption) build $($os.Build) | user $env:USERNAME"

        if (-not $CveId) {
            $typed = (Read-Host 'CVE IDs, comma-separated').Trim()
            $CveId = @($typed -split '[,;\s]+' | Where-Object { $_ })
        }
        $CveId = @($CveId | ForEach-Object { $_.ToUpper() } | Select-Object -Unique)
        if (-not $CveId) { throw 'No CVEs entered.' }
        foreach ($cve in $CveId) {
            if ($cve -notmatch '^CVE-\d{4}-\d{4,}$') { throw "Invalid CVE ID: $cve" }
        }

        $isDryRun = $true
        if ($Execute) { $isDryRun = $false }
        elseif (-not $DryRun) {
            $isDryRun = Read-YesNo 'Dry run (no downloads or changes)?' $true
        }
        $mode = if ($isDryRun) { 'DRY RUN' } else { 'REAL RUN' }
        Write-Log "CVEs: $($CveId -join ', ') | Mode: $mode"

        $kbTable = Get-MsrcKbTable -CveId $CveId -ProductRegex $os.ProductRegex
        if (-not $kbTable.Count) { Write-Log 'No KBs found.'; return }

        # Supersedence from MSRC data, and the newest OS fixed build
        $supersededKbs = @($kbTable.Values | ForEach-Object { $_.Supersedes } |
            Where-Object { $_ } | Sort-Object -Unique)
        $osBuilds = @{}
        foreach ($name in $kbTable.Keys) {
            $topBuild = @($kbTable[$name].Fixed | Where-Object { $_ -like '10.0.*' } |
                ForEach-Object { [version]$_ } | Sort-Object -Descending)[0]
            if ($topBuild) { $osBuilds[$name] = $topBuild }
        }
        $newestOs = $osBuilds.GetEnumerator() | Sort-Object Value -Descending |
            Select-Object -First 1

        # Installed .NET 4.x file version (4.8.1 = build 9000+)
        $dotNetPath = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\mscorlib.dll"
        $dotNetVersion = $null
        if (Test-Path $dotNetPath) {
            $dotNetVersion = (Get-Item $dotNetPath).VersionInfo.FileVersionRaw
        }

        $packages = @()
        try {
            $packages = @(Get-WindowsPackage -Online |
                Where-Object PackageState -eq 'Installed' | ForEach-Object PackageName)
        } catch {}
        $toInstall = @()
        foreach ($kb in ($kbTable.Keys | Sort-Object)) {
            $entry = $kbTable[$kb]
            $fixed = @($entry.Fixed | Select-Object -Unique)
            $installed = Test-KbInstalled -Kb $kb -Packages $packages -FixedBuild $fixed
            $state = if ($installed) { 'INSTALLED' } else { 'not found' }
            Write-Log "$kb | $($entry.Cves -join ', ') | $($entry.Products -join '; ') | $state"
            if ($installed) { $results[$kb] = 'already installed'; continue }
            $isSuperseded = ($supersededKbs -contains $kb) -or
                ($newestOs -and $osBuilds.ContainsKey($kb) -and
                 $osBuilds[$kb] -lt $newestOs.Value)
            if ($isSuperseded) {
                Write-Log "  $kb is superseded by a newer KB in this list. Skipped."
                $results[$kb] = 'superseded (MSRC)'; continue
            }
            if ($dotNetVersion -and ($entry.Products -match '\.NET Framework') -and
                ($entry.Products -match '4\.8')) {
                $installedIs481 = $dotNetVersion.Build -ge 9000
                $packageIs481 = [bool]($entry.Products -match '4\.8\.1')
                if ($installedIs481 -ne $packageIs481) {
                    Write-Log "  $kb targets a different .NET version ($dotNetVersion). Skipped."
                    $results[$kb] = 'wrong .NET version'; continue
                }
            }
            if ($isDryRun -or (Read-YesNo "  Install $kb ?" $true)) { $toInstall += $kb }
            else { $results[$kb] = 'declined' }
        }
        if (-not $toInstall) { Write-Log 'Nothing to install.'; return }

        $gotchas = Get-UpdateGotcha
        $rebootPending = [bool]$gotchas.RebootPending
        if (-not $gotchas.Any) { Write-Log 'No gotchas found.' }
        if ($isDryRun) {
            Write-Log "[DRY RUN] Would download and install: $($toInstall -join ', ')"
            foreach ($kb in $toInstall) { $results[$kb] = 'would install (dry run)' }
            return
        }

        $ask = 'Relax the flagged policies/services for the install and restore them afterward?'
        if (($gotchas.Policies.Count -or $gotchas.Services.Count) -and (Read-YesNo $ask $true)) {
            foreach ($policy in $gotchas.Policies) {
                Set-ItemProperty $policy.Key -Name $policy.Value -Value 0
                $changedPolicies += $policy
                Write-Log "Set $($policy.Value) = 0 (was $($policy.OriginalValue))"
            }
            foreach ($service in $gotchas.Services) {
                $changedServices += $service
                Set-Service $service.Name -StartupType Manual
                Write-Log "Set service $($service.Name) to Manual"
            }
        }

        foreach ($kb in $toInstall) {
            $position++
            $ProgressPreference = 'Continue'
            Write-Progress -Id 1 -Activity 'Invoke-ManualPatch' `
                -Status "Update $position of $($toInstall.Count): $kb" `
                -PercentComplete (($position - 1) / $toInstall.Count * 100)
            $ProgressPreference = 'SilentlyContinue'
            Write-Log "Searching the Microsoft Update Catalog for $kb..."
            $file = Save-CatalogUpdate -Kb $kb -OsTag $os.CatalogTag -Folder $workFolder
            if (-not $file) {
                Write-Log "$kb skipped. Install manually."
                $results[$kb] = 'download failed, install manually'; continue
            }
            if ($file -notmatch '\.msu$') {
                Write-Log "$kb is not an .msu. Verified; install manually: $file"
                $results[$kb] = 'not msu, install manually'; continue
            }
            $exitCode = [int](Install-MsuPackage -Kb $kb -Path $file |
                Select-Object -Last 1)
            $u = [int64]$exitCode
            if ($u -lt 0) { $u += 4294967296 }
            $key = '0x{0:x8}' -f $u
            $meaning = 'not in HRESULT legend, see CBS.log'
            $action  = ''
            if ($script:HRESULTLookup.ContainsKey($key)) {
                $meaning = $script:HRESULTLookup[$key].Name
                $action  = $script:HRESULTLookup[$key].Action
            }
            Write-Log "$kb result $key ($meaning)"
            if ($action) { Write-Log "  Action: $action" }
            $results[$kb] = "$key $meaning"
            if ($exitCode -eq 3010) { $rebootNeeded = $true }
        }
    } catch {
        Write-Log "FATAL: $($_.Exception.Message)"
        Write-Log "At: $($_.InvocationInfo.PositionMessage)"
        throw
    } finally {
        Write-Progress -Id 1 -Activity 'Invoke-ManualPatch' -Completed
        foreach ($policy in $changedPolicies) {
            Set-ItemProperty $policy.Key -Name $policy.Value -Value $policy.OriginalValue
            Write-Log "Restored $($policy.Value) = $($policy.OriginalValue)"
        }
        foreach ($service in $changedServices) {
            Set-Service $service.Name -StartupType $service.OriginalStartType
            Write-Log "Restored service $($service.Name) start type $($service.OriginalStartType)"
        }
        foreach ($kb in $results.Keys) { Write-Log "SUMMARY $kb : $($results[$kb])" }
        Write-Log "Log: $script:LogFile | Downloads: $workFolder"
        $script:LogFile = $null
    }
    if ($rebootNeeded -or $rebootPending) {
        if (Read-YesNo 'Reboot now?' $rebootNeeded) {
            Write-Log 'Rebooting.'; Restart-Computer -Force
        } else { Write-Log 'Reboot later.' }
    }
}