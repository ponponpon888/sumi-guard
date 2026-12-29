@{
    RootModule = 'SumiGuard.StopPolicy.psm1'
    ModuleVersion = '0.1.0'
    GUID = '81368af1-53cf-4c7d-bc4b-c751a540dcb8'
    Author = 'SUMI Guard'
    Description = 'Stop rules: returns none or deny, never allow.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Get-SumiGuardStopRuleSet', 'Invoke-SumiGuardStopPolicy')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
