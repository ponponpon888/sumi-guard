@{
    RootModule = 'SumiGuard.EventExport.psm1'
    ModuleVersion = '0.1.0'
    GUID = '7f3ea28f-558f-45e3-85c4-5fc28091b802'
    Author = 'SUMI Guard'
    Description = 'Append-only decision/human events for SUMI Orchestrator (S5).'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Write-SumiGuardEvent', 'Test-SumiGuardEventChain', 'Get-SumiGuardDefaultEventsDirectory')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
