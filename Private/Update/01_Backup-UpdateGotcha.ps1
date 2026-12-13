function Backup-UpdateGotcha {
    # Single backup set, overwritten each run
    param($Gotcha)

    if (Test-Path $script:BackupDir) { Get-ChildItem -LiteralPath $script:BackupDir -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Directory -Path $script:BackupDir -Force | Out-Null

    $regKeys = @()
    if ($Gotcha.Policies.Count) { $regKeys += $script:PolicyKey }   # includes the AU subkey
    foreach ($s in $Gotcha.Services) { $regKeys += "$($script:ServicesKey)\$($s.Name)" }

    $n = 0
    foreach ($rk in ($regKeys | Select-Object -Unique)) {
        $n++
        $regPath = $rk -replace '^HKLM:', 'HKLM'   # reg.exe syntax
        $file    = Join-Path $script:BackupDir ('{0:D2}_{1}.reg' -f $n, (Split-Path $rk -Leaf))
        & reg.exe export $regPath $file /y 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0 -and (Test-Path $file)) { Write-Log "BACKUP: exported $regPath to $file" }
        else { Write-Log "WARNING: could not export $regPath" }
    }

    $Gotcha | ConvertTo-Json -Depth 4 | Set-Content -Path (Join-Path $script:BackupDir 'detected.json') -Encoding UTF8
    Write-Log "BACKUP: folder $script:BackupDir"
}
