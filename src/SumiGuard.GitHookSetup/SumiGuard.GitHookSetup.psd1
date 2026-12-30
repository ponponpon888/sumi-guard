@{
    RootModule = 'SumiGuard.GitHookSetup.psm1'
    ModuleVersion = '0.1.0'
    GUID = '8a3e5c71-2f94-4d0b-b6a8-1c7e9d240f56'
    Author = 'SUMI Guard'
    Description = 'Installs, reports and removes the SUMI Guard Git pre-commit hook that runs the Secret Scanner. Ownership by exact content; never changes Git configuration.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Get-SumiGuardPreCommitHookText',
        'Get-SumiGuardGitHookTarget',
        'Get-SumiGuardGitHookStatus',
        'Install-SumiGuardGitHook',
        'Uninstall-SumiGuardGitHook',
        'Format-SumiGuardGitHookReport'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}
