@{
    RootModule = 'SumiGuard.DefenseInventory.psm1'
    ModuleVersion = '0.1.0'
    GUID = '652ef512-f143-4c41-959a-d6fb9629a710'
    Author = 'SUMI Guard'
    Description = 'Read-only defense inventory; never executes hooks or proves enforcement.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Get-SumiGuardDefenseInventory', 'Format-SumiGuardDefenseInventory')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
