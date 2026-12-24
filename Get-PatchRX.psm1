#Requires -Version 5.1
# MODULE: Get-PatchRX. Written in part by AI. Review before production use.
# Dot-sources Private\*.ps1 recursively in numbered order, then Public\*.ps1.

foreach ($file in (Get-ChildItem -Path (Join-Path $PSScriptRoot 'Private') -Filter *.ps1 -Recurse | Sort-Object FullName)) {
    try { . $file.FullName }
    catch { Write-Error "Failed to load $($file.FullName): $($_.Exception.Message)" }
}
foreach ($file in (Get-ChildItem -Path (Join-Path $PSScriptRoot 'Public') -Filter *.ps1 -Recurse | Sort-Object FullName)) {
    try { . $file.FullName }
    catch { Write-Error "Failed to load $($file.FullName): $($_.Exception.Message)" }
}

Export-ModuleMember -Function 'Get-PatchRX','Invoke-WindowsUpdate','Invoke-FailureReport','Invoke-ManualPatch'
