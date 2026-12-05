[CmdletBinding()]
param(
    [string]$UserProfilePath = $env:USERPROFILE,
    [string]$ProjectPath = '',
    [string]$CodexHome = '',
    [string]$ClaudeConfigDirectory = '',
    [ValidateSet('Text', 'Json')][string]$OutputFormat = 'Text'
)

# S1 never invokes SelfTest, hooks, AI CLIs, MCP or record writers.
# Exit 0: inventory completed, including missing/unknown. NOT protected.
# Exit 2: inventory failed. No result files are written.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
try {
    if ([string]::IsNullOrWhiteSpace($ProjectPath)) { $ProjectPath = (Get-Location).ProviderPath }
    if (-not $PSBoundParameters.ContainsKey('UserProfilePath')) {
        if (-not $PSBoundParameters.ContainsKey('CodexHome')) { $CodexHome = $env:CODEX_HOME }
        if (-not $PSBoundParameters.ContainsKey('ClaudeConfigDirectory')) { $ClaudeConfigDirectory = $env:CLAUDE_CONFIG_DIR }
    }
    $manifest = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/SumiGuard.DefenseInventory/SumiGuard.DefenseInventory.psd1'
    Import-Module $manifest -Force -ErrorAction Stop
    $result = Get-SumiGuardDefenseInventory -UserProfilePath $UserProfilePath -ProjectPath $ProjectPath -CodexHome $CodexHome -ClaudeConfigDirectory $ClaudeConfigDirectory
    if ($OutputFormat -ieq 'Json') { $result | ConvertTo-Json -Depth 12 }
    else { Format-SumiGuardDefenseInventory -Result $result }
    if ($result.completed) { exit 0 }
    exit 2
}
catch {
    if ($OutputFormat -ieq 'Json') { Write-Output '{"completed":false,"reason":"INVENTORY_FAILED","secret_values_included":false}' }
    else { Write-Output 'SUMI Guard S1: UNKNOWN [INVENTORY_FAILED]' }
    exit 2
}
