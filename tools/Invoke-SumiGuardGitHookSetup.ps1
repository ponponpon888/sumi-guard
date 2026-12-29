[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Install', 'Status', 'Uninstall')]
    [string]$Action,

    # The work tree whose Git hooks are managed. Required: there is no default,
    # so a hook is never installed into the current folder by accident.
    [Parameter(Mandatory = $true)]
    [string]$RepositoryPath,

    # Install only. The Secret Scanner the hook runs. Default: the one next to
    # this tool.
    [string]$ScannerPath = '',

    # Install only. The PowerShell the hook starts. Default: Windows PowerShell 5.1.
    [string]$PowerShellPath = '',

    # Required when the hooks directory may be used by more than this one work
    # tree (other worktrees of the repository, a core.hooksPath outside it).
    # Never enough for a core.hooksPath from the user or system configuration.
    [switch]$AcceptSharedHooks,

    [ValidateSet('Text', 'Json')][string]$OutputFormat = 'Text',

    [string]$GitPath = 'git'
)

# SUMI Guard Git pre-commit hook setup (docs/48-git-pre-commit-guard.md).
# Exit codes:
#   Install   0 = INSTALLED / ALREADY_INSTALLED / UPDATED, 1 = REFUSED, 2 = ERROR
#   Status    0 = INSTALLED, 1 = any other state, 2 = ERROR
#   Uninstall 0 = REMOVED / NOTHING_TO_REMOVE, 1 = REFUSED, 2 = ERROR
# Never changes Git configuration and never touches a hook it did not write.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:SetupManifest = Join-Path (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'src') 'SumiGuard.GitHookSetup') 'SumiGuard.GitHookSetup.psd1'

function Invoke-SumiGuardGitHookSetupDisplay {
    param(
        [Parameter(Mandatory = $true)][string]$DisplayAction,
        [Parameter(Mandatory = $true)][string]$DisplayRepositoryPath,
        [AllowEmptyString()][string]$DisplayScannerPath,
        [AllowEmptyString()][string]$DisplayPowerShellPath,
        [Parameter(Mandatory = $true)][bool]$DisplayAcceptSharedHooks,
        [Parameter(Mandatory = $true)][string]$DisplayOutputFormat,
        [Parameter(Mandatory = $true)][string]$DisplayGitPath,
        [Parameter(Mandatory = $true)][ref]$ExitCode
    )

    $ExitCode.Value = 2
    try {
        $null = Import-Module -Name $script:SetupManifest -Force -ErrorAction Stop
    }
    catch {
        Write-Output ('SUMI Guard pre-commit hook: ' + $DisplayAction + ' ERROR [MODULE_LOAD_FAILED]')
        return
    }

    try {
        switch ($DisplayAction) {
            'Status' {
                $result = SumiGuard.GitHookSetup\Get-SumiGuardGitHookStatus -RepositoryPath $DisplayRepositoryPath -GitPath $DisplayGitPath
            }
            'Uninstall' {
                $result = SumiGuard.GitHookSetup\Uninstall-SumiGuardGitHook -RepositoryPath $DisplayRepositoryPath -AcceptSharedHooks:$DisplayAcceptSharedHooks -GitPath $DisplayGitPath
            }
            default {
                $installArguments = @{
                    RepositoryPath = $DisplayRepositoryPath
                    AcceptSharedHooks = $DisplayAcceptSharedHooks
                    GitPath = $DisplayGitPath
                }
                if (-not [string]::IsNullOrWhiteSpace($DisplayScannerPath)) { $installArguments['ScannerPath'] = [IO.Path]::GetFullPath($DisplayScannerPath) }
                if (-not [string]::IsNullOrWhiteSpace($DisplayPowerShellPath)) { $installArguments['PowerShellPath'] = [IO.Path]::GetFullPath($DisplayPowerShellPath) }
                $result = SumiGuard.GitHookSetup\Install-SumiGuardGitHook @installArguments
            }
        }
        if ($DisplayOutputFormat -ceq 'Json') {
            $result | ConvertTo-Json -Depth 4
        }
        else {
            foreach ($line in (SumiGuard.GitHookSetup\Format-SumiGuardGitHookReport -Result $result)) { Write-Output $line }
        }
        $ExitCode.Value = [int]$result.exit_code
    }
    catch {
        Write-Output ('SUMI Guard pre-commit hook: ' + $DisplayAction + ' ERROR [INTERNAL_ERROR ' + $_.Exception.GetType().FullName + ']')
        $ExitCode.Value = 2
    }
}

if ($MyInvocation.InvocationName -cne '.') {
    $setupExitCode = 2
    Invoke-SumiGuardGitHookSetupDisplay `
        -DisplayAction $Action `
        -DisplayRepositoryPath $RepositoryPath `
        -DisplayScannerPath $ScannerPath `
        -DisplayPowerShellPath $PowerShellPath `
        -DisplayAcceptSharedHooks ([bool]$AcceptSharedHooks) `
        -DisplayOutputFormat $OutputFormat `
        -DisplayGitPath $GitPath `
        -ExitCode ([ref]$setupExitCode)
    if ($setupExitCode -eq 0) { exit 0 }
    if ($setupExitCode -eq 1) { exit 1 }
    exit 2
}
