# Private\04_ManualPatch.ps1
# Manual patching by CVE or KB. MSRC CVRF API for KB/supersedence, Microsoft Update Catalog for download.
# PowerShell 5.1 and Constrained Language Mode safe: avoids New-Object and Add-Type.
# All settings ($script:Msrc*, $script:Catalog*) live at the top of Public\Get-PatchRX.ps1.

function Get-MsrcDocument {
    # Downloads one monthly CVRF document (cached) plus a ProductID -> name map.
    param([Parameter(Mandatory)][string]$Id)
    if (-not $script:MsrcDocCache.ContainsKey($Id)) {
        $uri  = "$($script:MsrcApiBase)/cvrf/$Id"
        $doc  = (Invoke-WebRequest -UseBasicParsing -Uri $uri -Headers $script:MsrcHeaders -TimeoutSec $script:MsrcDocTimeoutSec).Content | ConvertFrom-Json
        $names = @{}
        foreach ($p in $doc.ProductTree.FullProductName) { $names[[string]$p.ProductID] = [string]$p.Value }
        $script:MsrcDocCache[$Id] = @{ Document = $doc; Names = $names }
    }
    return $script:MsrcDocCache[$Id]
}

function Get-OsProfile {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem
    if ($os.Caption -match 'Server (\d{4})') {
        $regex = "Windows Server $($Matches[1])(?! R2)"; $tag = "Windows Server $($Matches[1])"
    } elseif ($os.Caption -match 'Windows (10|11)') {
        $regex = 'Windows (10|11)'; $tag = "Windows $($Matches[1])"
    } else { $regex = 'Windows'; $tag = 'Windows' }
    return [pscustomobject]@{ Caption = $os.Caption; Build = $os.BuildNumber; ProductRegex = $regex; CatalogTag = $tag }
}

function Get-MsrcKbTable {
    # CVE -> KB table for this OS: products, fixed builds and the KBs each KB supersedes.
    param([string[]]$CveId, [string]$ProductRegex)
    $table = @{}
    foreach ($cve in $CveId) {
        try {
            $updates = (Invoke-WebRequest -UseBasicParsing -Uri "$($script:MsrcApiBase)/updates/$cve" -Headers $script:MsrcHeaders -TimeoutSec $script:MsrcLookupTimeoutSec).Content | ConvertFrom-Json
            $docId = @($updates.value)[0].ID
            $msrc  = Get-MsrcDocument -Id $docId
            $vuln  = @($msrc.Document.Vulnerability | Where-Object { $_.CVE -eq $cve })[0]
            if (-not $vuln) { Write-Log "$cve not found in $docId."; continue }
            $hits = 0
            foreach ($rem in @($vuln.Remediations | Where-Object { $_.Type -eq 2 })) {
                $digits = "$($rem.Description.Value)" -replace '\D', ''
                if ($digits.Length -lt 6) { continue }
                foreach ($productId in $rem.ProductID) {
                    $name = $msrc.Names["$productId"]
                    if ($name -notmatch $ProductRegex) { continue }
                    $hits++
                    $kb = "KB$digits"
                    if (-not $table.ContainsKey($kb)) { $table[$kb] = @{ Cves = @(); Products = @(); Fixed = @(); Supersedes = @() } }
                    if ($table[$kb].Cves -notcontains $cve)      { $table[$kb].Cves += $cve }
                    if ($table[$kb].Products -notcontains $name) { $table[$kb].Products += $name }
                    $table[$kb].Fixed      += @([regex]::Matches("$($rem.FixedBuild)", '\d+(\.\d+){3}') | ForEach-Object { $_.Value })
                    $table[$kb].Supersedes += @([regex]::Matches("$($rem.Supercedence)", '\d{6,}') | ForEach-Object { "KB$($_.Value)" })
                }
            }
            if (-not $hits) { Write-Log "$cve : no MSRC fix listed for this OS (may not be affected)." }
        } catch { Write-Log "$cve lookup failed: $($_.Exception.Message)" }
    }
    return $table
}

function Get-KbSupersededBy {
    # KB(s) that replace the given KB per MSRC. Reads the newest -Months monthly documents.
    param([Parameter(Mandatory)][string]$Kb, [int]$Months = $script:MsrcMonths, [string]$ProductRegex = '.')
    $num = $Kb -replace '\D', ''
    $found = @()
    $script:MsrcFailedMonths = 0
    for ($i = 0; $i -lt $Months; $i++) {
        $d  = (Get-Date).AddMonths(-$i)
        $id = '{0}-{1}' -f $d.Year, $script:MsrcMonthNames[$d.Month - 1]
        try { $msrc = Get-MsrcDocument -Id $id }
        catch { $script:MsrcFailedMonths++; Write-Log "MSRC $id not available: $($_.Exception.Message)"; continue }
        foreach ($rem in $msrc.Document.Vulnerability.Remediations) {
            if ($rem.Type -ne 2) { continue }
            if (([string]($rem.Supercedence -join ',')) -notmatch $num) { continue }
            $by = "$($rem.Description.Value)" -replace '\D', ''
            if ($by.Length -lt 6 -or $by -eq $num) { continue }
            if (-not (@($rem.ProductID) | Where-Object { $msrc.Names["$_"] -match $ProductRegex })) { continue }
            $found += [pscustomobject]@{ SupersededBy = "KB$by"; Month = $id; FixedBuild = "$($rem.FixedBuild)" }
        }
    }
    return @($found | Sort-Object SupersededBy -Unique | Sort-Object Month -Descending)
}

function Test-KbInstalled {
    param([string]$Kb, [string[]]$Packages, [string[]]$FixedBuild)
    $cur  = Get-ItemProperty -Path $script:NtVersionKey
    $have = [version]"10.0.$($cur.CurrentBuild).$($cur.UBR)"
    foreach ($build in $FixedBuild) {
        if ($build -like '10.0.*' -and $have -ge [version]$build) { return $true }
    }
    return ((@(Get-HotFix -Id $Kb -ErrorAction SilentlyContinue).Count -gt 0) -or (@($Packages | Where-Object { $_ -match $Kb }).Count -gt 0))
}

function Save-CatalogUpdate {
    # Finds the x64 package for a KB in the Microsoft Update Catalog and downloads it. Returns the file path or $null.
    param([string]$Kb, [string]$OsTag, [string]$Folder)
    $html = (Invoke-WebRequest -UseBasicParsing -Uri "$($script:CatalogBase)/Search.aspx?q=$Kb").Content
    $rows = @([regex]::Matches($html, "<a[^>]*id=['""]([0-9a-fA-F-]{36})_link['""][^>]*>\s*([^<]+?)\s*</a>") |
        ForEach-Object { [pscustomobject]@{ UpdateId = $_.Groups[1].Value; Title = $_.Groups[2].Value.Trim() } } |
        Where-Object { $_.Title -match 'x64' -and $_.Title -notmatch 'Preview' } | Sort-Object UpdateId -Unique)
    if (-not $rows) { Write-Log "No x64 catalog result for $Kb."; return $null }
    $match  = @($rows | Where-Object { $_.Title -match [regex]::Escape($OsTag) })
    $chosen = if ($match) { $match[0] } else { $rows[0] }
    Write-Log "$Kb catalog choice: $($chosen.Title)"
    $body = '[{"size":0,"languages":"","uidInfo":"' + $chosen.UpdateId + '","updateID":"' + $chosen.UpdateId + '"}]'
    $page = (Invoke-WebRequest -UseBasicParsing -Uri "$($script:CatalogBase)/DownloadDialog.aspx" -Method Post -Body @{ updateIDs = $body }).Content
    $url  = [regex]::Matches($page, "https?://[^'""\s]+\.(?:msu|cab|exe|msp)").Value | Where-Object { $_ -match $Kb.ToLower() } | Select-Object -First 1
    if (-not $url) { Write-Log "No download link containing $Kb."; return $null }
    $file = Join-Path $Folder (Split-Path -Path $url -Leaf)

    if ((Test-Path -Path $file) -and (Get-Item -Path $file).Length -gt 0) {
        $sig = Get-AuthenticodeSignature -FilePath $file
        if ($sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match 'Microsoft') {
            Write-Log "Using existing download: $file"; return $file
        }
        Write-Log 'Existing file failed the signature check. Downloading again.'
        Remove-Item -Path $file -Force
    }
    Write-Log "Downloading $url"
    $ProgressPreference = 'Continue'
    try { Start-BitsTransfer -Source $url -Destination $file -DisplayName "Downloading $Kb" }
    catch {
        Write-Log 'BITS failed, using Invoke-WebRequest (no progress).'
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $file
    }
    $ProgressPreference = 'SilentlyContinue'
    Write-Log ('Downloaded {0:N0} MB' -f ((Get-Item -Path $file).Length / 1MB))
    $sig = Get-AuthenticodeSignature -FilePath $file
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
        Write-Log "Bad signature ($($sig.Status)). Not installing."; return $null
    }
    return $file
}

function Install-MsuPackage {
    # Runs wusa and returns its exit code as an int64 (unsigned form of the HRESULT).
    param([string]$Kb, [string]$Path)
    Write-Log "Installing $Kb (can take 10-30 min; wusa gives no percent)..."
    $proc  = Start-Process -FilePath 'wusa.exe' -ArgumentList "`"$Path`" /quiet /norestart" -PassThru
    $start = Get-Date
    $ProgressPreference = 'Continue'
    while (-not $proc.HasExited) {
        Write-Progress -Id 2 -ParentId 1 -Activity "Installing $Kb" -Status ('{0} elapsed' -f ((Get-Date) - $start).ToString('hh\:mm\:ss')) -PercentComplete -1
        Start-Sleep -Seconds 2
    }
    Write-Progress -Id 2 -Activity "Installing $Kb" -Completed
    $ProgressPreference = 'SilentlyContinue'
    [int64]$code = $proc.ExitCode
    if ($code -lt 0) { $code += 4294967296 }
    return $code
}

function Get-PatchExitMeaning {
    param([int64]$Code)
    $hex = '0x{0:X8}' -f $Code
    $text = $script:WusaExitText[$hex]
    if (-not $text) { $text = 'see CBS.log' }
    return "$hex $text"
}

function Write-PatchSummary {
    param($Results, $KbTable, [bool]$DryRun)
    Write-Log ('-' * 60)
    Write-Log "SUMMARY ($(if ($DryRun) { 'DRY RUN' } else { 'REAL RUN' }))"
    foreach ($kb in $Results.Keys) {
        $cves = if ($KbTable.ContainsKey($kb)) { ($KbTable[$kb].Cves -join ', ') } else { '' }
        Write-Log ("  {0,-10} {1}  [{2}]" -f $kb, $Results[$kb], $cves)
    }
    if ($script:LogFile) { Write-Log "Log: $($script:LogFile)" }
}

function Read-PatchTargets {
    # Asks (C)VE or (K)B, then the list. Returns @{ Cve = @(); Kb = @() }.
    $mode = ''
    while ($mode -notin 'C', 'K') {
        $mode = (Read-Host 'Patch by (C)VE or (K)B? (Enter = C)').Trim().ToUpper()
        if ($mode -eq '') { $mode = 'C' }
        if ($mode.Length -gt 1) { $mode = $mode.Substring(0, 1) }
        if ($mode -notin 'C', 'K') { Write-Warning 'Enter C for CVE or K for KB only.' }
    }
    if ($mode -eq 'K') { return @{ Cve = @(); Kb = @(ConvertTo-KbList (Read-Host 'KB numbers, comma-separated')) } }
    $cves = @((Read-Host 'CVE IDs, comma-separated').Trim() -split '[,;\s]+' | Where-Object { $_ })
    return @{ Cve = $cves; Kb = @() }
}

function Invoke-ManualPatch {
<#
.SYNOPSIS
    Finds, downloads and installs the KBs that fix the given CVEs, or installs given KBs, skipping superseded ones.
.PARAMETER CveId
    One or more CVE IDs. If neither -CveId nor -KbId is given, you are asked (C)VE or (K)B.
.PARAMETER KbId
    One or more KB numbers, with or without the KB prefix.
.PARAMETER Path
    Download folder. Default is the module Temp folder.
.PARAMETER DryRun
    Look up and report only. If neither -DryRun nor -Execute is given, you are asked.
.PARAMETER Execute
    Download and install. Overrides -DryRun.
.EXAMPLE
    Invoke-ManualPatch -CveId CVE-2026-142748 -DryRun
.EXAMPLE
    Invoke-ManualPatch -KbId KB5143581 -Execute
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
    if (-not (Test-IsAdmin)) { throw 'Run as Administrator.' }
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }   # blocked in CLM; OS default then applies
    $ProgressPreference = 'SilentlyContinue'

    $null = New-Item -ItemType Directory -Path $Path -Force
    $script:LogFile = Join-Path $script:LogDir 'Invoke-ManualPatch.log'
    Write-Log ('=' * 20 + ' Invoke-ManualPatch run started ' + '=' * 20)

    $changedPolicies = @(); $changedServices = @()
    $rebootNeeded = $false; $rebootPending = $false
    $results = [ordered]@{}
    $kbTable = @{}
    $isDryRun = $true
    try {
        $os = Get-OsProfile
        Write-Log "$env:COMPUTERNAME | $($os.Caption) build $($os.Build) | user $env:USERNAME" -LogOnly

        if (-not $CveId -and -not $KbId) {
            $t = Read-PatchTargets
            $CveId = $t.Cve; $KbId = $t.Kb
        }
        $CveId = @($CveId | Where-Object { $_ } | ForEach-Object { $_.ToUpper() } | Select-Object -Unique)
        $KbId  = @(ConvertTo-KbList $KbId)
        if (-not $CveId -and -not $KbId) { throw 'No CVEs or KBs entered.' }
        foreach ($cve in $CveId) { if ($cve -notmatch '^CVE-\d{4}-\d{4,}$') { throw "Invalid CVE ID: $cve" } }

        if ($Execute) { $isDryRun = $false }
        elseif (-not $DryRun) { $isDryRun = Read-YesNo 'Dry run (no downloads or changes)?' $true }
        Write-Log "CVEs: $($CveId -join ', ') | KBs: $($KbId -join ', ') | Mode: $(if ($isDryRun) { 'DRY RUN' } else { 'REAL RUN' })" -LogOnly

        # ---- Build the KB table ----
        if ($KbId) {
            foreach ($k in $KbId) { $kbTable[$k] = @{ Cves = @('(by KB)'); Products = @(); Fixed = @(); Supersedes = @() } }
        } else {
            $kbTable = Get-MsrcKbTable -CveId $CveId -ProductRegex $os.ProductRegex
        }
        if (-not $kbTable.Count) { Write-Log 'No KBs found.'; return }

        # ---- Supersedence inside this list (MSRC data) and newest fixed OS build ----
        $supersededKbs = @($kbTable.Values | ForEach-Object { $_.Supersedes } | Where-Object { $_ } | Sort-Object -Unique)
        $osBuilds = @{}
        foreach ($name in $kbTable.Keys) {
            $top = @($kbTable[$name].Fixed | Where-Object { $_ -like '10.0.*' } | ForEach-Object { [version]$_ } | Sort-Object -Descending)[0]
            if ($top) { $osBuilds[$name] = $top }
        }
        $newestOs = $osBuilds.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1

        $dotNetFile = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\mscorlib.dll'
        $dotNet = $null
        if (Test-Path -Path $dotNetFile) { $dotNet = (Get-Item -Path $dotNetFile).VersionInfo.FileBuildPart }

        $packages = @()
        try { $packages = @(Get-WindowsPackage -Online | Where-Object PackageState -eq 'Installed' | ForEach-Object PackageName) } catch { }

        # ---- Decide what to install ----
        $toInstall = @()
        foreach ($kb in ($kbTable.Keys | Sort-Object)) {
            $entry = $kbTable[$kb]
            $installed = Test-KbInstalled -Kb $kb -Packages $packages -FixedBuild @($entry.Fixed | Select-Object -Unique)
            Write-Log "$kb | $($entry.Cves -join ', ') | $($entry.Products -join '; ') | $(if ($installed) { 'INSTALLED' } else { 'not found' })" -LogOnly
            if ($installed) { $results[$kb] = 'already installed'; continue }

            $isSuperseded = ($supersededKbs -contains $kb) -or ($newestOs -and $osBuilds.ContainsKey($kb) -and $osBuilds[$kb] -lt $newestOs.Value)
            if ($isSuperseded) {
                $by = (@($kbTable.Keys | Where-Object { $kbTable[$_].Supersedes -contains $kb }) -join ', ')
                Write-Log "  $kb is superseded by a newer KB in this list. Skipped."
                $results[$kb] = if ($by) { "superseded by $by" } else { 'superseded by a newer build' }
                continue
            }
            if ($KbId) {
                # KB mode: ask MSRC whether a newer KB replaces this one
                $newer = @(Get-KbSupersededBy -Kb $kb -ProductRegex $os.ProductRegex)
                if ($newer) {
                    $list = $newer.SupersededBy -join ', '
                    Write-Log "  $kb is superseded by $list ($($newer[0].Month))."
                    if ($isDryRun) { $results[$kb] = "superseded by $list (dry run)"; continue }
                    if (-not (Read-YesNo "  $kb is superseded by $list. Install anyway?" $false)) { $results[$kb] = "superseded by $list"; continue }
                } elseif ($script:MsrcFailedMonths -ge $script:MsrcMonths) {
                    Write-Log "  $kb : MSRC lookup failed for all $($script:MsrcMonths) months. Supersedence unknown."
                } else {
                    Write-Log "  $kb : no superseding KB found in the last $($script:MsrcMonths) MSRC months." -LogOnly
                }
            }
            if ($dotNet -and ($entry.Products -match '\.NET Framework') -and ($entry.Products -match '4\.8')) {
                $is481 = $dotNet -ge 9000
                $pkg481 = [bool]($entry.Products -match '4\.8\.1')
                if ($is481 -ne $pkg481) {
                    Write-Log "  $kb targets a different .NET version than installed. Skipped."
                    $results[$kb] = 'wrong .NET version'; continue
                }
            }
            if ($isDryRun -or (Read-YesNo "  Install $kb ?" $true)) { $toInstall += $kb } else { $results[$kb] = 'declined' }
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

        if (($gotchas.Policies.Count -or $gotchas.Services.Count) -and (Read-YesNo 'Relax the flagged policies/services for the install and restore them afterward?' $true)) {
            foreach ($p in $gotchas.Policies) {
                Set-ItemProperty -Path $p.Key -Name $p.Value -Value 0
                $changedPolicies += $p
                Write-Log "Set $($p.Value) = 0 (was $($p.OriginalValue))"
            }
            foreach ($s in $gotchas.Services) {
                $changedServices += $s
                Set-Service -Name $s.Name -StartupType Manual
                Write-Log "Set service $($s.Name) to Manual"
            }
        }

        # ---- Download and install ----
        $position = 0
        foreach ($kb in $toInstall) {
            $position++
            $ProgressPreference = 'Continue'
            Write-Progress -Id 1 -Activity 'Invoke-ManualPatch' -Status "Update $position of $($toInstall.Count): $kb" -PercentComplete (($position - 1) / $toInstall.Count * 100)
            $ProgressPreference = 'SilentlyContinue'
            Write-Log "Searching the Microsoft Update Catalog for $kb..."
            $file = Save-CatalogUpdate -Kb $kb -OsTag $os.CatalogTag -Folder $Path
            if (-not $file) { Write-Log "$kb skipped. Install manually."; $results[$kb] = 'download failed, install manually'; continue }
            if ($file -notmatch '\.msu$') { Write-Log "$kb is not an .msu. Install manually: $file"; $results[$kb] = 'not msu, install manually'; continue }
            $code = Install-MsuPackage -Kb $kb -Path $file
            $text = Get-PatchExitMeaning -Code $code
            Write-Log "$kb result $text"
            $results[$kb] = $text
            if ($code -eq 0 -or $code -eq 3010) { $rebootNeeded = $true }
        }
    } catch {
        Write-Log "FATAL: $($_.Exception.Message)"
        Write-Log "At: $($_.InvocationInfo.PositionMessage)"
        throw
    } finally {
        Write-Progress -Id 1 -Activity 'Invoke-ManualPatch' -Completed
        foreach ($p in $changedPolicies) { Set-ItemProperty -Path $p.Key -Name $p.Value -Value $p.OriginalValue; Write-Log "Restored $($p.Value) = $($p.OriginalValue)" }
        foreach ($s in $changedServices) { Set-Service -Name $s.Name -StartupType $s.OriginalStartType; Write-Log "Restored service $($s.Name) start type $($s.OriginalStartType)" }
        Write-PatchSummary -Results $results -KbTable $kbTable -DryRun $isDryRun
        $script:LogFile = $null
    }
    if ($rebootNeeded -or $rebootPending) {
        if (Read-YesNo 'Reboot now?' $rebootNeeded) { Write-Log 'Rebooting.'; Restart-Computer -Force } else { Write-Log 'Reboot later.' }
    }
}
