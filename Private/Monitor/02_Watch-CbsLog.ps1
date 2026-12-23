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