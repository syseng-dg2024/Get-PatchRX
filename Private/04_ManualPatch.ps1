# Private\04_ManualPatch.ps1

# ---- 00_Get-MsrcDocument.ps1 ----
function Get-MsrcDocument {
    # One shared download + product-name map + cache for MSRC CVRF documents.
    param([Parameter(Mandatory)][string]$Id)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if (-not $script:MsrcDocCache) { $script:MsrcDocCache = @{} }
    if (-not $script:MsrcDocCache[$Id]) {
        $doc = (Invoke-WebRequest -UseBasicParsing "https://api.msrc.microsoft.com/cvrf/v3.0/cvrf/$Id" -Headers @{ Accept = 'application/json' } -TimeoutSec 180).Content | ConvertFrom-Json
        $names = @{}
        foreach ($p in $doc.ProductTree.FullProductName) { $names[[string]$p.ProductID] = [string]$p.Value }
        $script:MsrcDocCache[$Id] = @{ Document = $doc; Names = $names }
    }
    $script:MsrcDocCache[$Id]
}

# ---- 01_Get-MsrcKbTable.ps1 ----
function Get-MsrcKbTable {
    param([string[]]$CveId, [string]$ProductRegex)
    $headers = @{ Accept = 'application/json' }
    $kbTable = @{}
    foreach ($cve in $CveId) {
        try {
            $updates = (Invoke-WebRequest -UseBasicParsing "https://api.msrc.microsoft.com/cvrf/v3.0/updates/$cve" -Headers $headers -TimeoutSec 60).Content | ConvertFrom-Json
            $docId = @($updates.value)[0].ID
            $msrc = Get-MsrcDocument -Id $docId
            $vuln = @($msrc.Document.Vulnerability | Where-Object { $_.CVE -eq $cve })[0]
            if (-not $vuln) { Write-Log "$cve not found in $docId."; continue }
            $matchCount = 0
            foreach ($rem in $vuln.Remediations | Where-Object { $_.Type -eq 2 }) {
                $digits = "$($rem.Description.Value)" -replace '\D', ''
                if ($digits.Length -lt 6) { continue }
                foreach ($productId in $rem.ProductID) {
                    $name = $msrc.Names["$productId"]
                    if ($name -match $ProductRegex) {
                        $matchCount++; $kb = "KB$digits"
                        if (-not $kbTable[$kb]) { $kbTable[$kb] = @{ Cves = @(); Products = @(); Fixed = @(); Supersedes = @() } }
                        if ($kbTable[$kb].Cves -notcontains $cve) { $kbTable[$kb].Cves += $cve }
                        if ($kbTable[$kb].Products -notcontains $name) { $kbTable[$kb].Products += $name }
                        $kbTable[$kb].Fixed += @([regex]::Matches("$($rem.FixedBuild)", '\d+(\.\d+){3}') | ForEach-Object { $_.Value })
                        $kbTable[$kb].Supersedes += @([regex]::Matches("$($rem.Supercedence)", '\d{6,}') | ForEach-Object { "KB$($_.Value)" })
                    }
                }
            }
            if (-not $matchCount) { Write-Log "$cve : no MSRC fix listed for this OS (may not be affected)." }
        } catch { Write-Log "$cve lookup failed: $($_.Exception.Message)" }
    }
    $kbTable
}

# ---- 02_Get-OsProfile.ps1 ----
function Get-OsProfile {
    $os = Get-CimInstance Win32_OperatingSystem
    if ($os.Caption -match 'Server (\d{4})') {
        $regex = "Windows Server $($Matches[1])(?! R2)"; $tag = "Windows Server $($Matches[1])"
    } elseif ($os.Caption -match 'Windows (10|11)') {
        $regex = 'Windows (10|11)'; $tag = "Windows $($Matches[1])"
    } else { $regex = 'Windows'; $tag = 'Windows' }
    [pscustomobject]@{ Caption = $os.Caption; Build = $os.BuildNumber; ProductRegex = $regex; CatalogTag = $tag }
}

# ---- 03_Install-MsuPackage.ps1 ----
function Install-MsuPackage {
    param([string]$Kb, [string]$Path)
    Write-Log "Installing $Kb (can take 10-30 min; wusa gives no percent)..."
    $process = Start-Process wusa.exe -ArgumentList "`"$Path`" /quiet /norestart" -PassThru
    $start = Get-Date
    $ProgressPreference = 'Continue'
    while (-not $process.HasExited) {
        $span = (Get-Date) - $start
        Write-Progress -Id 2 -ParentId 1 -Activity "Installing $Kb" `
            -Status ("{0:hh\:mm\:ss} elapsed" -f $span) -PercentComplete -1
        Start-Sleep 2
    }
    Write-Progress -Id 2 -Activity "Installing $Kb" -Completed
    $ProgressPreference = 'SilentlyContinue'
    Write-Log "$Kb wusa exit $($process.ExitCode) (0 ok, 3010 ok+reboot, 2359302 already installed, 2149842967 not applicable)"
    $process.ExitCode
}

# ---- 05_Save-CatalogUpdate.ps1 ----
function Save-CatalogUpdate {
    param([string]$Kb, [string]$OsTag, [string]$Folder)
    $base = 'https://www.catalog.update.microsoft.com'
    $html = (Invoke-WebRequest -UseBasicParsing "$base/Search.aspx?q=$Kb").Content
    $rx = "<a[^>]*id=['""]([0-9a-fA-F-]{36})_link['""][^>]*>\s*([^<]+?)\s*</a>"
    $results = @([regex]::Matches($html, $rx) |
        ForEach-Object {
            [pscustomobject]@{
                UpdateId = $_.Groups[1].Value
                Title    = $_.Groups[2].Value.Trim()
            }
        } |
        Where-Object { $_.Title -match 'x64' -and $_.Title -notmatch 'Preview' } |
        Sort-Object UpdateId -Unique)
    if (-not $results) { Write-Log "No x64 catalog result for $Kb."; return $null }
    $osMatch = @($results | Where-Object { $_.Title -match [regex]::Escape($OsTag) })
    $chosen = if ($osMatch) { $osMatch[0] } else { $results[0] }
    Write-Log "$Kb catalog choice: $($chosen.Title)"
    $id   = $chosen.UpdateId
    $body = '[{"size":0,"languages":"","uidInfo":"' + $id + '","updateID":"' + $id + '"}]'
    $page = (Invoke-WebRequest -UseBasicParsing "$base/DownloadDialog.aspx" `
        -Method Post -Body @{ updateIDs = $body }).Content
    $url = [regex]::Matches($page, "https?://[^'""\s]+\.(?:msu|cab|exe|msp)").Value |
        Where-Object { $_ -match $Kb.ToLower() } | Select-Object -First 1
    if (-not $url) { Write-Log "No download link containing $Kb."; return $null }
    $path = Join-Path $Folder (Split-Path $url -Leaf)

    if ((Test-Path $path) -and (Get-Item $path).Length -gt 0) {
        $old = Get-AuthenticodeSignature $path
        if ($old.Status -eq 'Valid' -and $old.SignerCertificate.Subject -match 'Microsoft') {
            Write-Log "Using existing download: $path"
            return $path
        }
        Write-Log 'Existing file failed the signature check. Downloading again.'
        Remove-Item $path -Force
    }

    Write-Log "Downloading $url"
    $ProgressPreference = 'Continue'
    try { Start-BitsTransfer -Source $url -Destination $path -DisplayName "Downloading $Kb" }
    catch {
        Write-Log 'BITS failed, using Invoke-WebRequest (no progress).'
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $path
    }
    $ProgressPreference = 'SilentlyContinue'
    Write-Log ("Downloaded {0:N0} MB" -f ((Get-Item $path).Length / 1MB))
    $sig = Get-AuthenticodeSignature $path
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
        Write-Log "Bad signature ($($sig.Status)). Not installing."
        return $null
    }
    $path
}

# ---- 06_Test-KbInstalled.ps1 ----
function Test-KbInstalled {
    param([string]$Kb, [string[]]$Packages, [string[]]$FixedBuild)
    $current = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $have = [version]"10.0.$($current.CurrentBuild).$($current.UBR)"
    foreach ($build in $FixedBuild) {
        if ($build -like '10.0.*' -and $have -ge [version]$build) { return $true }
    }
    (@(Get-HotFix -Id $Kb -ErrorAction SilentlyContinue).Count -gt 0) -or (@($Packages | Where-Object { $_ -match $Kb }).Count -gt 0)
}

# ---- 07_Get-KbSupersededBy.ps1 ----
function Get-KbSupersededBy {
    # Returns the KB(s) that replace the given KB, according to MSRC (CVRF v3.0).
    # Only the newest -Months monthly documents are read. A KB can only be replaced by a later release.
    param([Parameter(Mandatory)][string]$Kb, [int]$Months = 4, [string]$ProductRegex = '.')
    $num = $Kb -replace '\D', ''
    $results = @()
    $script:MsrcFailedMonths = 0
    for ($i = 0; $i -lt $Months; $i++) {
        $id = (Get-Date).AddMonths(-$i).ToString('yyyy-MMM', [Globalization.CultureInfo]::InvariantCulture)
        try { $msrc = Get-MsrcDocument -Id $id } catch { $script:MsrcFailedMonths++; Write-Log "MSRC $id not available: $($_.Exception.Message)"; continue }
        $doc = $msrc.Document; $names = $msrc.Names
        foreach ($rem in $doc.Vulnerability.Remediations) {
            if ($rem.Type -ne 2) { continue }
            if (([string]($rem.Supercedence -join ',')) -notmatch $num) { continue }
            $by = ("$($rem.Description.Value)" -replace '\D', '')
            if ($by.Length -lt 6 -or $by -eq $num) { continue }
            if (-not (@($rem.ProductID) | Where-Object { $names["$_"] -match $ProductRegex })) { continue }
            $results += [pscustomobject]@{ SupersededBy = "KB$by"; Month = $id; FixedBuild = "$($rem.FixedBuild)" }
        }
    }
    $results | Sort-Object SupersededBy -Unique | Sort-Object Month -Descending
}

# ---- Invoke-ManualPatch.ps1 ----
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
