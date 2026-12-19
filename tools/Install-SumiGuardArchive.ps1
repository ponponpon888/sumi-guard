# Packaged at the root of the ZIP as install.ps1. The external command
# verifies the whole ZIP before extraction and checks the entry point.
[CmdletBinding()]
param([Parameter(Mandatory = $true)][string]$Version)
$ErrorActionPreference = 'Stop'
if ([IO.File]::ReadAllText("$PSScriptRoot/VERSION").Trim() -cne $Version) {
    throw 'ZIP version mismatch.'
}
& (Join-Path $PSScriptRoot 'tools/Install-SumiGuard.ps1')
