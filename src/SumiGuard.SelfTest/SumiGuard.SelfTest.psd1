@{
    RootModule = 'SumiGuard.SelfTest.psm1'
    ModuleVersion = '0.1.0'
    GUID = 'e7b2c9a4-3d51-4f86-b0e2-9a6c1d47f358'
    Author = 'SUMI Guard'
    Description = 'Self-test: feeds fixed PreToolUse events to the registered hooks, reads the Claude Code settings without changing them, and records the Claude Code and PowerShell versions. Never calls a model.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Invoke-SumiGuardSelfTest',
        'Read-SumiGuardSelfTestSettingsFile',
        'Test-SumiGuardSelfTestMatcher',
        'Get-SumiGuardSelfTestHookRegistration',
        'Test-SumiGuardSelfTestSetting',
        'Get-SumiGuardSelfTestHookCase'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
