function Test-IsAdmin {
    $g = (whoami /groups) -join "`n"
    return [bool]($g -match 'S-1-16-(12288|16384)')
}