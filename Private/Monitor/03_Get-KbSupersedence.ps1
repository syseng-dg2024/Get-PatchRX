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