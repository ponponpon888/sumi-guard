@{
    RootModule = 'SumiGuard.SecretScanner.psm1'
    ModuleVersion = '0.1.0'
    GUID = '5d0f3a8e-6c21-4b7a-9e44-2f81c6b0d913'
    Author = 'SUMI Guard'
    Description = 'Secret scanner for the staged content (Git index): PASS, BLOCK or ERROR, with file, line, rule and kind only. Never outputs a matched value. No external dependency.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Invoke-SumiGuardSecretScan',
        'Find-SumiGuardSecretInText',
        'Find-SumiGuardSecretInPath',
        'Get-SumiGuardSecretScannerRule',
        'Format-SumiGuardSecretScanReport'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
