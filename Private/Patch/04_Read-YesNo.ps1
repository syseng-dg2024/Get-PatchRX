function Read-YesNo {
    param([string]$Question, [bool]$DefaultYes)
    $label = if ($DefaultYes) { 'Y' } else { 'N' }
    $answer = (Read-Host "$Question (Y/N, Enter = $label)").Trim().ToUpper()
    if (-not $answer) { return $DefaultYes }
    return ($answer -eq 'Y')
}