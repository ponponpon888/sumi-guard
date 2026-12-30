@{
    RootModule = 'SumiGuard.ShellWrite.psm1'
    ModuleVersion = '0.1.0'
    GUID = '0c1f6d0b-5c7e-4f0a-9a53-2f1c7f0f8f41'
    Author = 'SUMI Guard'
    Description = 'Separates text that a shell command only writes to a file from text it runs.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Get-SumiGuardShellView')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
