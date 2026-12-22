function Write-Log {
    param([string]$Message, [switch]$LogOnly)
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    if (-not $LogOnly) { Write-Host $line }
    # While a transcript is running it captures Write-Host, so do not write twice
    if ($script:LogFile -and -not $script:TranscriptActive) { Add-Content -Path $script:LogFile -Value $line }
}

function Show-PatchResult {
    [CmdletBinding()]
    param($Results, $KbTable, [string[]]$CveId, [bool]$DryRun, $Os, [string]$LogFile)

    $status = @{}
    $rows = foreach ($kb in $Results.Keys) {
        $text = [string]$Results[$kb]
        $label = switch -Regex ($text) {
            'already installed' { 'OK, ALREADY HAVE'; break }
            'would install'     { 'WOULD INSTALL'; break }
            'reboot needed'     { 'INSTALLED, REBOOT'; break }
            '^0x00000000'       { 'INSTALLED'; break }
            '^(superseded|declined|wrong)' { 'SKIP'; break }
            'manually'          { 'DO BY HAND'; break }
            default             { 'FAILED' }
        }
        $why = ($text -replace '^0x[0-9A-Fa-f]{8}\s*', '')
        if ($why) { $why = $why.Substring(0, 1).ToUpper() + $why.Substring(1) }
        $status[$kb] = $label
        [pscustomobject]@{ Kb = $kb; Status = $label; Why = $why }
    }
    $color = { param($s) if ($s -match '^(OK|INSTALLED)') { 'Green' } elseif ($s -match 'SKIP|WOULD') { 'Yellow' } else { 'Red' } }

    Write-Host ''
    Write-Host "RESULT FOR $env:COMPUTERNAME ($($Os.Caption), build $($Os.Build))" -ForegroundColor Cyan
    if ($DryRun) { Write-Host 'Mode: DRY RUN, nothing was downloaded or changed' }
    else         { Write-Host 'Mode: REAL RUN' }
    Write-Host ''
    Write-Host ('{0,-12}{1,-20}{2}' -f 'KB', 'STATUS', 'WHY')
    foreach ($r in $rows) {
        Write-Host ('{0,-12}{1,-20}{2}' -f $r.Kb, $r.Status, $r.Why) -ForegroundColor (& $color $r.Status)
    }

    if ($CveId) {
        Write-Host ''
        Write-Host ('{0,-18}{1}' -f 'CVE', 'COVERED BY')
        foreach ($cve in $CveId) {
            $kbs = @($KbTable.Keys | Where-Object { $KbTable[$_].Cves -contains $cve } | Sort-Object)
            if ($kbs) { Write-Host ('{0,-18}{1}' -f $cve, ((($kbs | ForEach-Object { "$_ ($($status[$_]))" })) -join ', ')) }
            else      { Write-Host ('{0,-18}{1}' -f $cve, 'No fix listed for this OS, probably not affected') -ForegroundColor Yellow }
        }
    }

    $labels = @($status.Values)
    $next = if     ($labels -contains 'FAILED')            { 'An install failed. Open the log.' }
            elseif ($labels -match 'REBOOT')               { 'Reboot needed to finish the install.' }
            elseif ($labels -contains 'WOULD INSTALL')     { 'Run again and answer N to the dry run question to install: ' + ((($status.Keys | Where-Object { $status[$_] -eq 'WOULD INSTALL' }) | Sort-Object) -join ', ') }
            elseif ($labels -contains 'DO BY HAND')        { 'Install the DO BY HAND items manually.' }
            else                                           { 'Nothing to install. This server is up to date for these items.' }
    Write-Host ''
    Write-Host "NEXT STEP: $next" -ForegroundColor Cyan
    Write-Host "Log: $LogFile"
}