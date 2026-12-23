# ==============================================================================
# Private\001-Init.ps1
# Module-scoped state variables and assembly load
# ==============================================================================

$script:WUFLogFile      = $null
$script:WUFContextLines = 5
# Lines that count as an error in CBS/Panther/setup logs
$script:WUFErrRx = '^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d,\s+(Fatal )?Error\s' +
    '|Rolling back|Reboot failed|\tFailure\t' +
    '|Failed to (internally )?open (package|feature)|HRESULT = 0x800f'
# A row is the "first real failure" only if its line matches this
$script:WUFRealRx = 'Error|Rolling back|Reboot failed|Fail|!!!'