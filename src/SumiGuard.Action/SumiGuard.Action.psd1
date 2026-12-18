@{
    RootModule = 'SumiGuard.Action.psm1'
    ModuleVersion = '0.1.0'
    GUID = '7b1159af-615d-4d8a-89a1-7e6bd4b7b9a9'
    Author = 'SUMI Guard'
    Description = 'Common action shape from Claude Code, Codex or generic action JSON. Pure.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('ConvertFrom-SumiGuardHookEvent', 'Get-SumiGuardContentHash')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
