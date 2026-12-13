function Set-UpdateGotchaFix {
    param($Gotcha)
    $changes = [pscustomobject]@{ Policies = @(); Services = @() }

    foreach ($p in $Gotcha.Policies) {
        try {
            Set-ItemProperty -Path $p.Key -Name $p.Value -Value 0 -Type DWord -Force -ErrorAction Stop
            Write-Log "FIX: $($p.Label) ($($p.Value)) set to 0 (was $($p.OriginalValue))"
            $changes.Policies += $p
        } catch { Write-Log "WARNING: could not change $($p.Value) - $($_.Exception.Message)" }
    }

    foreach ($s in $Gotcha.Services) {
        try {
            Set-Service -Name $s.Name -StartupType Manual -ErrorAction Stop
            Write-Log "FIX: service $($s.Name) StartType changed from Disabled to Manual"
            $changes.Services += $s
        } catch { Write-Log "WARNING: could not enable $($s.Name) - $($_.Exception.Message)" }
    }

    return $changes
}
