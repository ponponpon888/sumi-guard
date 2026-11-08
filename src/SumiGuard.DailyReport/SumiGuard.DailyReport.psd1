@{
    RootModule = 'SumiGuard.DailyReport.psm1'
    ModuleVersion = '0.1.0'
    GUID = 'c4a1e8d2-7b3f-4e6a-9d05-2f8b1c6e4a71'
    Author = 'SUMI Guard'
    Description = 'Plain-language daily report built from assessment records already read. Reads and writes nothing; records carry no command text.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('ConvertTo-SumiGuardDailyReport')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
