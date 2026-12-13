# ==============================================================================
# Private\001-Init.ps1
# Module-scoped state variables and assembly load
# ==============================================================================

Add-Type -AssemblyName System.Web

$script:WUFLogFile      = $null
$script:WUFContextLines = 5
