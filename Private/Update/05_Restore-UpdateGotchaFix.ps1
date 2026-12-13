function Restore-UpdateGotchaFix {
    param($Changes)

    foreach ($p in @($Changes.Policies)) {
        try {
            Set-ItemProperty -Path $p.Key -Name $p.Value -Value ([int]$p.OriginalValue) -Type DWord -Force -ErrorAction Stop
            Write-Log "REVERT: $($p.Label) ($($p.Value)) restored to $($p.OriginalValue)"
        } catch { Write-Log "WARNING: could not restore $($p.Value) - $($_.Exception.Message). Backup: $script:BackupDir" }
    }

    foreach ($s in @($Changes.Services)) {
        try {
            Set-Service -Name $s.Name -StartupType $s.OriginalStartType -ErrorAction Stop
            Write-Log "REVERT: service $($s.Name) restored to $($s.OriginalStartType)"
        } catch { Write-Log "WARNING: could not restore $($s.Name) - $($_.Exception.Message). Backup: $script:BackupDir" }
    }
}
