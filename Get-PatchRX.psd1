@{
    RootModule        = 'Get-PatchRX.psm1'
    ModuleVersion     = '1.0.13'
    GUID              = '3d6f1c52-8a47-4e0b-b1d9-7c2e5a94f0a8'
    Author            = 'Systems Engineering'
    Description       = 'PatchRX: menu-driven Windows Update repair, update failure report and manual CVE/KB patching.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Get-PatchRX', 'Invoke-WindowsUpdate', 'Invoke-FailureReport', 'Invoke-ManualPatch')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
}
