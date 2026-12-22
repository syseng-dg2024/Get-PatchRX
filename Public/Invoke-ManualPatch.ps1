function Invoke-ManualPatch {
    <#
    .SYNOPSIS
        Finds, downloads and installs the KBs that fix the given CVEs for this OS.
    .PARAMETER CveId
        One or more CVE IDs. If neither -CveId nor -KbId is given, you are prompted.
    .PARAMETER KbId
        One or more KB numbers, with or without the KB prefix.
    .PARAMETER DryRun
        Look up and report only. No downloads or changes. If neither -DryRun nor -Execute is given, you are asked.
    .PARAMETER Execute
        Download and install. Overrides -DryRun.
    .EXAMPLE
        Invoke-ManualPatch -CveId CVE-2026-142748,CVE-2026-145705 -DryRun
    .EXAMPLE
        Invoke-ManualPatch -CveId CVE-2026-142748 -Execute
    #>
    [CmdletBinding()]
    param(
        [string[]]$CveId,
        [string[]]$KbId,
        [string]$Path = $script:TempDir,
        [switch]$DryRun,
        [switch]$Execute
    )
    $ErrorActionPreference = 'Stop'
    $admin = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $admin.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run as Administrator.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'

    $workFolder = $Path
    New-Item -ItemType Directory $workFolder -Force | Out-Null
    $script:LogFile = Join-Path $script:LogDir 'Invoke-ManualPatch.log'
    Write-Log ('=' * 20 + ' Invoke-ManualPatch run started ' + '=' * 20)

    $changedPolicies = @(); $changedServices = @(); $rebootNeeded = $false; $rebootPending = $false; $position = 0
    $results = [ordered]@{}
    try {
        $os = Get-OsProfile
        Write-Log "$env:COMPUTERNAME | $($os.Caption) build $($os.Build) | user $env:USERNAME" -LogOnly

        if (-not $CveId -and -not $KbId) {
            do {
                $mode = (Read-Host 'Patch by (C)VE or (K)B? (Enter = C)').Trim().ToUpper()
                if ($mode -eq '') { $mode = 'C' }
                $validMode = $mode -in 'C', 'CVE', 'K', 'KB'
                if (-not $validMode) { Write-Warning 'Enter C for CVE or K for KB only.' }
            } until ($validMode)
            if ($mode -like 'K*') {
                $KbId = Read-Host 'KB numbers, comma-separated'
            } else {
                $CveId = @((Read-Host 'CVE IDs, comma-separated').Trim() -split '[,;\s]+' | Where-Object { $_ })
            }
        }
        $CveId = @($CveId | Where-Object { $_ } | ForEach-Object { $_.ToUpper() } | Select-Object -Unique)
        $KbId  = @(ConvertTo-KbList $KbId)
        if (-not $CveId -and -not $KbId) { throw 'No CVEs or KBs entered.' }
        foreach ($cve in $CveId) { if ($cve -notmatch '^CVE-\d{4}-\d{4,}$') { throw "Invalid CVE ID: $cve" } }

        $isDryRun = $true
        if ($Execute) { $isDryRun = $false }
        elseif (-not $DryRun) { $isDryRun = Read-YesNo 'Dry run (no downloads or changes)?' $true }
        Write-Log "CVEs: $($CveId -join ', ') | KBs: $($KbId -join ', ') | Mode: $(if ($isDryRun) {'DRY RUN'} else {'REAL RUN'})" -LogOnly

        if ($KbId) {
            $kbTable = @{}
            foreach ($k in $KbId) { $kbTable[$k] = @{ Cves = @('(by KB)'); Products = @(); Fixed = @(); Supersedes = @() } }
        } else {
            $kbTable = Get-MsrcKbTable -CveId $CveId -ProductRegex $os.ProductRegex
        }
        if (-not $kbTable.Count) { Write-Log 'No KBs found.'; return }

        # Supersedence from MSRC data: KBs replaced by another KB in this list, and the newest OS fixed build
        $supersededKbs = @($kbTable.Values | ForEach-Object { $_.Supersedes } | Where-Object { $_ } | Sort-Object -Unique)
        $osBuilds = @{}
        foreach ($name in $kbTable.Keys) {
            $topBuild = @($kbTable[$name].Fixed | Where-Object { $_ -like '10.0.*' } | ForEach-Object { [version]$_ } | Sort-Object -Descending)[0]
            if ($topBuild) { $osBuilds[$name] = $topBuild }
        }
        $newestOs = $osBuilds.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1

        # Installed .NET 4.x file version (4.8.1 = build 9000+)
        $dotNetPath = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\mscorlib.dll"
        $dotNetVersion = if (Test-Path $dotNetPath) { (Get-Item $dotNetPath).VersionInfo.FileVersionRaw } else { $null }

        $packages = @()
        try { $packages = @(Get-WindowsPackage -Online | Where-Object PackageState -eq 'Installed' | ForEach-Object PackageName) } catch {}
        $toInstall = @()
        foreach ($kb in ($kbTable.Keys | Sort-Object)) {
            $entry = $kbTable[$kb]
            $installed = Test-KbInstalled -Kb $kb -Packages $packages -FixedBuild @($entry.Fixed | Select-Object -Unique)
            Write-Log "$kb | $($entry.Cves -join ', ') | $($entry.Products -join '; ') | $(if ($installed) {'INSTALLED'} else {'not found'})" -LogOnly
            if ($installed) { $results[$kb] = 'already installed'; continue }
            $isSuperseded = ($supersededKbs -contains $kb) -or ($newestOs -and $osBuilds.ContainsKey($kb) -and $osBuilds[$kb] -lt $newestOs.Value)
            if ($isSuperseded) {
                Write-Log "  $kb is superseded by a newer KB in this list. Skipped." -LogOnly
                $by = (@($kbTable.Keys | Where-Object { $kbTable[$_].Supersedes -contains $kb }) -join ', ')
                $results[$kb] = if ($by) { "superseded by $by" } else { 'superseded by a newer build' }
                continue
            }
            # KB mode: ask MSRC which KB replaces this one (example: KB5134786 is superseded by KB5143581)
            if ($KbId) {
                $newer = @(Get-KbSupersededBy -Kb $kb -ProductRegex $os.ProductRegex)
                if ($newer) {
                    $newerList = $newer.SupersededBy -join ', '
                    Write-Log "  $kb is superseded by $newerList ($($newer[0].Month))."
                    if ($isDryRun) { $results[$kb] = "superseded by $newerList (dry run)"; continue }
                    if (-not (Read-YesNo "  $kb is superseded by $newerList. Install anyway?" $false)) {
                        $results[$kb] = "superseded by $newerList"; continue
                    }
                } else {
                    Write-Log "  $kb : no superseding KB found in the last 4 MSRC months." -LogOnly
                }
            }
            if ($dotNetVersion -and ($entry.Products -match '\.NET Framework') -and ($entry.Products -match '4\.8')) {
                $installedIs481 = $dotNetVersion.Build -ge 9000
                $packageIs481 = [bool]($entry.Products -match '4\.8\.1')
                if ($installedIs481 -ne $packageIs481) {
                    Write-Log "  $kb targets a different .NET version than installed ($dotNetVersion). Skipped." -LogOnly
                    $results[$kb] = 'wrong .NET version'; continue
                }
            }
            if ($isDryRun -or (Read-YesNo "  Install $kb ?" $true)) { $toInstall += $kb } else { $results[$kb] = 'declined' }
        }
        if (-not $toInstall) { Write-Log 'Nothing to install.' -LogOnly; return }

        $gotchas = Get-UpdateGotcha
        $rebootPending = [bool]$gotchas.RebootPending
        if (-not $gotchas.Any) { Write-Log 'No gotchas found.' }
        if ($isDryRun) {
            Write-Log "[DRY RUN] Would download and install: $($toInstall -join ', ')"
            foreach ($kb in $toInstall) { $results[$kb] = 'would install (dry run)' }
            return
        }

        if (($gotchas.Policies.Count -or $gotchas.Services.Count) -and (Read-YesNo 'Relax the flagged policies/services for the install and restore them afterward?' $true)) {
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
            Write-Progress -Id 1 -Activity 'Invoke-ManualPatch' -Status "Update $position of $($toInstall.Count): $kb" -PercentComplete (($position - 1) / $toInstall.Count * 100)
            $ProgressPreference = 'SilentlyContinue'
            Write-Log "Searching the Microsoft Update Catalog for $kb..."
            $file = Save-CatalogUpdate -Kb $kb -OsTag $os.CatalogTag -Folder $workFolder
            if (-not $file) { Write-Log "$kb skipped. Install manually."; $results[$kb] = 'download failed, install manually'; continue }
            if ($file -notmatch '\.msu$') { Write-Log "$kb is not an .msu. Verified; install manually: $file"; $results[$kb] = 'not msu, install manually'; continue }
            $exitCode = [int](Install-MsuPackage -Kb $kb -Path $file | Select-Object -Last 1)
            $hex = '0x{0:X8}' -f [BitConverter]::ToUInt32([BitConverter]::GetBytes($exitCode), 0)
            $meaning = switch ($hex) {
                '0x00000000' { 'installed' }
                '0x00000BC2' { 'installed, reboot needed' }
                '0x00240006' { 'already installed' }
                '0x80240017' { 'not applicable to this server' }
                '0x800F0983' { 'servicing/component store failure' }
                '0x800F0922' { 'servicing failure, check free space and CBS.log' }
                default      { 'see CBS.log' }
            }
            Write-Log "$kb result $hex ($meaning)"
            $results[$kb] = "$hex $meaning"
            if ($exitCode -in 0, 3010) { $rebootNeeded = $true }
        }
    } catch {
        Write-Log "FATAL: $($_.Exception.Message)"
        Write-Log "At: $($_.InvocationInfo.PositionMessage)"
        throw
    } finally {
        Write-Progress -Id 1 -Activity 'Invoke-ManualPatch' -Completed
        foreach ($policy in $changedPolicies) { Set-ItemProperty $policy.Key -Name $policy.Value -Value $policy.OriginalValue; Write-Log "Restored $($policy.Value) = $($policy.OriginalValue)" }
        foreach ($service in $changedServices) { Set-Service $service.Name -StartupType $service.OriginalStartType; Write-Log "Restored service $($service.Name) start type $($service.OriginalStartType)" }
        foreach ($kb in $results.Keys) { Write-Log "SUMMARY $kb : $($results[$kb])" -LogOnly }
        Write-Log "Downloads: $workFolder" -LogOnly
        Show-PatchResult -Results $results -KbTable $kbTable -CveId $CveId -DryRun $isDryRun -Os $os -LogFile $script:LogFile
        $script:LogFile = $null
    }
    if ($rebootNeeded -or $rebootPending) {
        if (Read-YesNo 'Reboot now?' $rebootNeeded) { Write-Log 'Rebooting.'; Restart-Computer -Force } else { Write-Log 'Reboot later.' }
    }
}