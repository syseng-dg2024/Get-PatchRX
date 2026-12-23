function Test-IsAdmin {
    return [bool]((whoami /groups) -match 'S-1-16-12288')
}