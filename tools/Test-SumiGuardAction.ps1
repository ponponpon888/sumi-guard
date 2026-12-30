<#
    Issue #3 entry point: any AI or machine passes one action as JSON and gets
    "none" or "deny" back. Read only: no approval is created or used and no
    event is written. For the full stop flow use hooks/Invoke-SumiGuardStopHook.ps1
    with -Agent generic.

      Test-SumiGuardAction.ps1 -ActionJson '{"agent":"drone-sim","kind":"robot_motion","tool":"move","content":"altitude_m=50"}'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$ActionJson,
    [string]$RulesPath
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'src/SumiGuard.Action/SumiGuard.Action.psd1') -Force
Import-Module (Join-Path $root 'src/SumiGuard.StopPolicy/SumiGuard.StopPolicy.psd1') -Force
if ([string]::IsNullOrEmpty($RulesPath)) { $RulesPath = Join-Path $root 'config/stop-rules.default.json' }

$parsed = ConvertFrom-SumiGuardHookEvent -Json $ActionJson -Agent generic
if (-not $parsed.ok) {
    return (ConvertTo-Json -Compress -InputObject ([ordered]@{ ok = $false; error_code = $parsed.error_code }))
}
$decision = Invoke-SumiGuardStopPolicy -Action $parsed.action -Rules (Get-SumiGuardStopRuleSet -Path $RulesPath)
return (ConvertTo-Json -Compress -InputObject ([ordered]@{
            ok = $true
            verdict = $decision.verdict
            rule_id = $decision.rule_id
            approvable = $decision.approvable
            content_hash = $parsed.action.content_hash
        }))
