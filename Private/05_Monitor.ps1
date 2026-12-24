# Private\05_Monitor.ps1

# ---- 01_Get-RecentUpdate.ps1 ----
function Get-RecentUpdate {
<#
.SYNOPSIS
    Lists recently installed updates, newest first (Get-HotFix sorted by InstalledOn).
.PARAMETER Count
    Number of updates to show. Default 25.
#>
    [CmdletBinding()]
    param([int]$Count = 10)

    Get-HotFix |
        Sort-Object -Property InstalledOn -Descending |
        Select-Object -First $Count -Property InstalledOn, HotFixID, Description, InstalledBy |
        Format-Table -AutoSize
}

# ---- 02_Watch-CbsLog.ps1 ----
function Watch-CbsLog {
<#
.SYNOPSIS
    Follows CBS.log live. Press Q to return to the menu.
.PARAMETER Tail
    Number of existing lines to show first. Default 25.
#>
    [CmdletBinding()]
    param([int]$Tail = 25)

    $path = Join-Path $script:CbsLogDir 'CBS.log'
    if (-not (Test-Path -LiteralPath $path)) {
        Write-Warning "$path not found."
        return
    }
    Write-Host "Following $path. Press Q to stop."
    Write-Host ''

    $read = @(Get-Content -LiteralPath $path -ErrorAction SilentlyContinue).Count
    $first = [Math]::Max(0, $read - $Tail)
    if ($read -gt 0) {
        @(Get-Content -LiteralPath $path -ErrorAction SilentlyContinue)[$first..($read - 1)] |
            ForEach-Object { Write-Host $_ }
    }
    while ($true) {
        $all = @(Get-Content -LiteralPath $path -ErrorAction SilentlyContinue)
        if ($all.Count -lt $read) { $read = 0 }   # log rotated or cleared
        if ($all.Count -gt $read) {
            $all[$read..($all.Count - 1)] | ForEach-Object { Write-Host $_ }
            $read = $all.Count
        }
        try {
            if ($Host.UI.RawUI.KeyAvailable) {
                $k = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
                if ($k.Character -eq 'q' -or $k.Character -eq 'Q') {
                    Write-Host 'Stopped watching CBS.log.'
                    return
                }
            }
        } catch { }
        Start-Sleep -Milliseconds 1000
    }
}

# ---- 03_Get-KbSupersedence.ps1 ----
function Get-KbSupersedence {
    [CmdletBinding()]
    param()
    $kbs = ConvertTo-KbList (Read-Host 'KB numbers, comma-separated')
    if (-not $kbs) { Write-Warning 'No KBs entered.'; return }
    $m = (Read-Host 'Months of MSRC data to search (Enter = 4)').Trim()
    $months = 4
    if ($m -match '^\d+$' -and [int]$m -gt 0) { $months = [int]$m }
    Write-Host "Searching the last $months MSRC month(s). This can take a few minutes..."
    foreach ($k in $kbs) {
        $newer = @(Get-KbSupersededBy -Kb $k -Months $months)
        Write-Host ''
        if ($newer) {
            Write-Host "$k is SUPERSEDED by:" -ForegroundColor Yellow
            $newer | Format-Table SupersededBy, Month, FixedBuild -AutoSize | Out-Host
        } elseif ($script:MsrcFailedMonths -ge $months) {
            Write-Host "$k : MSRC lookup FAILED for all $months month(s). Result unknown." -ForegroundColor Red
        } else {
            Write-Host "$k : no superseding KB found in the last $months MSRC month(s)." -ForegroundColor Green
        }
    }
}
