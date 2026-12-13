function Watch-CbsLog {
<#
.SYNOPSIS
    Follows CBS.log in real time (like Get-Content -Tail 25 -Wait). Press Q to return to the menu.
.PARAMETER Tail
    Number of existing lines to show first. Default 25.
#>
    [CmdletBinding()]
    param([int]$Tail = 25)

    $path = Join-Path $script:CbsLogDir 'CBS.log'
    if (-not (Test-Path -LiteralPath $path)) { Write-Warning "$path not found."; return }

    Write-Host "Following $path. Press Q to stop."
    Write-Host ''

    $stream = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]'ReadWrite,Delete')
    try {
        $position = $stream.Length
        Get-Content -LiteralPath $path -Tail $Tail -ErrorAction SilentlyContinue | ForEach-Object { Write-Host $_ }
        $stream.Seek($position, [IO.SeekOrigin]::Begin) | Out-Null
        $reader = New-Object IO.StreamReader($stream, [Text.Encoding]::UTF8, $true)
        while ($true) {
            if ($stream.Length -lt $stream.Position) {            # log was rotated or cleared
                $stream.Seek(0, [IO.SeekOrigin]::Begin) | Out-Null
                $reader.DiscardBufferedData()
            }
            while ($null -ne ($line = $reader.ReadLine())) { Write-Host $line }
            try {
                if ([Console]::KeyAvailable -and ([Console]::ReadKey($true).Key -eq 'Q')) {
                    Write-Host 'Stopped watching CBS.log.'
                    return
                }
            } catch { }
            Start-Sleep -Milliseconds 500
        }
    } finally {
        $stream.Dispose()
    }
}
