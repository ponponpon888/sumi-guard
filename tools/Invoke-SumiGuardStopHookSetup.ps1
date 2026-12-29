<#
    Prints the hook registration for the STOP hook. Read only: it never
    writes ~/.claude/settings.json or ~/.codex/hooks.json. A person pastes the
    printed block after reviewing it. Codex also needs the person to trust the
    changed hook in /hooks before it runs (public docs; unmeasured here).

      Invoke-SumiGuardStopHookSetup.ps1 -Agent codex
      Invoke-SumiGuardStopHookSetup.ps1 -Agent claude-code
      Invoke-SumiGuardStopHookSetup.ps1 -Agent codex -Shell pwsh   (Docker / Linux)
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateSet('claude-code', 'codex')][string]$Agent,
    [ValidateSet('windows', 'pwsh')][string]$Shell = 'windows',
    [string]$RepositoryRoot,
    [switch]$PassThru
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrEmpty($RepositoryRoot)) { $RepositoryRoot = Split-Path -Parent $PSScriptRoot }
$hookPath = Join-Path $RepositoryRoot 'hooks/Invoke-SumiGuardStopHook.ps1'
$quoted = "'" + [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($hookPath) + "'"

if ($Shell -ceq 'pwsh') {
    $command = 'pwsh -NoLogo -NoProfile -NonInteractive -File ' + $quoted + ' -Agent ' + $Agent
}
elseif ($Agent -ceq 'codex') {
    # Codex on Windows runs the string with PowerShell -Command when it finds
    # PowerShell (source reading in docs/50; unmeasured), hence & and exit.
    $command = "& 'powershell.exe' -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File " + $quoted + ' -Agent codex; exit $LASTEXITCODE'
}
else {
    $command = 'powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $hookPath + '" -Agent claude-code'
}

if ($Agent -ceq 'codex') { $matcher = '.*' } else { $matcher = 'Bash|PowerShell|Write|Edit|MultiEdit|mcp__.*' }

$block = [ordered]@{
    hooks = [ordered]@{
        PreToolUse = @(
            [ordered]@{
                matcher = $matcher
                hooks = @([ordered]@{ type = 'command'; command = $command; timeout = 30 })
            }
        )
    }
}
if ($Agent -ceq 'codex') { $target = '~/.codex/hooks.json (Codex also needs features.hooks = true in config.toml)' }
else { $target = '~/.claude/settings.json (merge into the existing "hooks" key)' }

if ($PassThru) { return $block.hooks.PreToolUse[0] }
'# Paste into: ' + $target
'# Review first. This script did not change any file.'
ConvertTo-Json -InputObject $block -Depth 8
