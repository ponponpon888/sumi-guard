[CmdletBinding()]
param(
    # Claude Code user settings. Read only. Default: %USERPROFILE%\.claude\settings.json
    [string]$SettingsPath = '',

    # Optional project settings (settings.local.json), read only. Used to find a
    # SUMI Guard MONITOR registration made with Lite's Project scope.
    [string]$ProjectSettingsPath = '',

    # Folder holding the hook scripts, listed (not read) to name the ones that
    # are not registered. Default: %USERPROFILE%\.claude\hooks
    [string]$HooksDirectory = '',

    # Where the JSON result, the last versions and each run's inputs are kept.
    # Default: %LOCALAPPDATA%\SumiGuard\lite-stores\selftest
    [string]$RecordRoot = '',

    # Command line that prints the Claude Code version with "--version" added.
    # Only "claude --version" is ever run against Claude Code.
    [string]$ClaudeCommand = 'claude',

    # Upper bound for one hook run, applied on top of each registration's own timeout.
    [ValidateRange(1, 600)][int]$HookTimeoutSeconds = 30
)

# SUMI Guard self-test (docs/46-selftest.md). Feeds fixed PreToolUse events to
# the registered hooks, reads the settings, records the versions. Never calls a
# model, never changes a settings file, never registers a hook.
# Exit codes: 0 = every counted item passed, 1 = something failed or nothing
# could be measured.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:SelfTestManifest = Join-Path (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'src') 'SumiGuard.SelfTest') 'SumiGuard.SelfTest.psd1'

function Resolve-SumiGuardSelfTestDefaultPath {
    param([AllowEmptyString()][string]$Value, [AllowEmptyString()][string]$Base, [string[]]$Parts)

    if (-not [string]::IsNullOrWhiteSpace($Value)) { return [IO.Path]::GetFullPath($Value) }
    if ([string]::IsNullOrWhiteSpace($Base)) { return '' }
    $path = $Base
    foreach ($part in $Parts) { $path = Join-Path $path $part }
    return [IO.Path]::GetFullPath($path)
}

function Invoke-SumiGuardSelfTestDisplay {
    param(
        [AllowEmptyString()][string]$DisplaySettingsPath,
        [AllowEmptyString()][string]$DisplayProjectSettingsPath,
        [AllowEmptyString()][string]$DisplayHooksDirectory,
        [AllowEmptyString()][string]$DisplayRecordRoot,
        [Parameter(Mandatory = $true)][string]$DisplayClaudeCommand,
        [Parameter(Mandatory = $true)][int]$DisplayHookTimeoutSeconds,
        [Parameter(Mandatory = $true)][ref]$ExitCode
    )

    $ExitCode.Value = 1
    $settings = Resolve-SumiGuardSelfTestDefaultPath -Value $DisplaySettingsPath -Base $env:USERPROFILE -Parts @('.claude', 'settings.json')
    $hooks = Resolve-SumiGuardSelfTestDefaultPath -Value $DisplayHooksDirectory -Base $env:USERPROFILE -Parts @('.claude', 'hooks')
    $records = Resolve-SumiGuardSelfTestDefaultPath -Value $DisplayRecordRoot -Base $env:LOCALAPPDATA -Parts @('SumiGuard', 'lite-stores', 'selftest')
    $project = ''
    if (-not [string]::IsNullOrWhiteSpace($DisplayProjectSettingsPath)) { $project = [IO.Path]::GetFullPath($DisplayProjectSettingsPath) }
    if ([string]::IsNullOrWhiteSpace($settings) -or [string]::IsNullOrWhiteSpace($records)) {
        Write-Output 'SUMI Guard self-test: refused [PATH_UNKNOWN]'
        return
    }

    try {
        $null = Import-Module -Name $script:SelfTestManifest -Force -ErrorAction Stop
        $result = SumiGuard.SelfTest\Invoke-SumiGuardSelfTest `
            -SettingsPath $settings `
            -ProjectSettingsPath $project `
            -HooksDirectory $hooks `
            -RecordRoot $records `
            -ClaudeCommand $DisplayClaudeCommand `
            -HookTimeoutSeconds $DisplayHookTimeoutSeconds
    }
    catch {
        Write-Output 'SUMI Guard self-test: failed [SELFTEST_INTERNAL_ERROR]'
        return
    }
    foreach ($line in $result.lines) { Write-Output $line }
    $ExitCode.Value = [int]$result.exit_code
}

if ($MyInvocation.InvocationName -cne '.') {
    $selfTestExitCode = 1
    Invoke-SumiGuardSelfTestDisplay `
        -DisplaySettingsPath $SettingsPath `
        -DisplayProjectSettingsPath $ProjectSettingsPath `
        -DisplayHooksDirectory $HooksDirectory `
        -DisplayRecordRoot $RecordRoot `
        -DisplayClaudeCommand $ClaudeCommand `
        -DisplayHookTimeoutSeconds $HookTimeoutSeconds `
        -ExitCode ([ref]$selfTestExitCode)
    if ($selfTestExitCode -eq 0) { exit 0 }
    exit 1
}
