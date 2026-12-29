<#
    Entry point of docker/Dockerfile. Runs, in order:
      1. syntax and encoding check (.github/scripts)
      2. PSScriptAnalyzer against the baseline (.github/scripts). Not required
         here: on Linux the counts differ from the Windows baseline even on
         master (2026-12-18: PSUseSingularNouns 17 vs 16). Read its output.
      3. tests/Invoke-StopPipelineTests.ps1
      4. with -All: every tests/Invoke-*Tests.ps1, not required (some tests
         depend on Windows or DPAPI and are expected to fail on Linux)
    Prints one JSON summary. Exit 1 when a required step fails.
    A green run here is Linux PowerShell 7, not a measurement record.
#>
[CmdletBinding()]
param([switch]$All)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$steps = New-Object 'System.Collections.Generic.List[object]'

function Invoke-Step {
    param([string]$Name, [string]$Script, [string[]]$Arguments, [bool]$Required)
    $path = Join-Path $root $Script
    $output = & pwsh -NoLogo -NoProfile -File $path @Arguments 2>&1 | Out-String
    $code = $LASTEXITCODE
    $steps.Add([pscustomobject][ordered]@{ step = $Name; exit = $code; required = $Required; passed = ($code -eq 0) })
    [Console]::Error.WriteLine('===== ' + $Name + ' (exit ' + $code + ') =====')
    [Console]::Error.WriteLine($output)
}

Invoke-Step -Name 'syntax' -Script '.github/scripts/Invoke-SumiGuardSyntaxCheck.ps1' -Arguments @() -Required $true
Invoke-Step -Name 'analyzer' -Script '.github/scripts/Invoke-SumiGuardAnalyzerCheck.ps1' -Arguments @('-FailOnSeverity', 'Error') -Required $false
Invoke-Step -Name 'stop-pipeline' -Script 'tests/Invoke-StopPipelineTests.ps1' -Arguments @() -Required $true
if ($All) {
    # The CI suite runner itself is Windows-only, so each test file runs
    # directly. Not required: Windows/DPAPI-bound tests fail on Linux.
    foreach ($file in @(Get-ChildItem -Path (Join-Path $root 'tests') -Filter 'Invoke-*Tests.ps1' | Sort-Object Name)) {
        if ($file.Name -ceq 'Invoke-StopPipelineTests.ps1') { continue }
        Invoke-Step -Name $file.BaseName -Script ('tests/' + $file.Name) -Arguments @() -Required $false
    }
}

$requiredFailed = @($steps | Where-Object { $_.required -and -not $_.passed })
ConvertTo-Json -Depth 3 -InputObject ([ordered]@{
        check = 'docker'
        success = ($requiredFailed.Count -eq 0)
        powershell = $PSVersionTable.PSVersion.ToString()
        steps = $steps
    })
if ($requiredFailed.Count -gt 0) { exit 1 }
exit 0
