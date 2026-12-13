#Requires -Version 5.1
# ==============================================================================
# MODULE : Get-PatchRX
# DISCLAIMER: Written in part by AI. Review carefully before use in production.
# ==============================================================================

# $Work    = folder where the .cmd was launched
# $AppRoot = Work\Get-PatchRX (this module's folder)
$script:AppRoot = $PSScriptRoot
$script:Work    = Split-Path -Path $script:AppRoot -Parent

foreach ($file in (Get-ChildItem -Path (Join-Path $PSScriptRoot 'Private') -Filter *.ps1 -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName)) {
    try { . $file.FullName }
    catch { Write-Error "Failed to load $($file.FullName): $($_.Exception.Message)" }
}

$publicFiles = @(Get-ChildItem -Path (Join-Path $PSScriptRoot 'Public') -Filter *.ps1 -ErrorAction SilentlyContinue)
foreach ($file in $publicFiles) {
    try { . $file.FullName }
    catch { Write-Error "Failed to load $($file.FullName): $($_.Exception.Message)" }
}

foreach ($dir in $script:AppFolders) {
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
}

Export-ModuleMember -Function $publicFiles.BaseName
