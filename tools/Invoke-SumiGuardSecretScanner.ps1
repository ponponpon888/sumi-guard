[CmdletBinding()]
param(
    # Repository whose staged content (Git index) is scanned. Default: the
    # current location.
    [string]$RepositoryPath = '',

    # Text: Japanese report lines. Json: one JSON object (fixed codes, paths,
    # line numbers and rule IDs; never a matched value).
    [ValidateSet('Text', 'Json')][string]$OutputFormat = 'Text',

    # A staged file larger than this is not scanned and makes the result ERROR.
    [ValidateRange(1, 2147483647)][long]$MaxFileBytes = 10485760,

    # git executable. A name is looked up on PATH; a path must exist.
    [string]$GitPath = 'git',

    [ValidateRange(1, 3600)][int]$GitTimeoutSeconds = 60
)

# SUMI Guard Secret Scanner (docs/47-secret-scanner.md), Phase 1.
# Scans what would be committed (the Git index), not the working tree.
# Exit codes: 0 = PASS, 1 = BLOCK (secret found), 2 = ERROR (scan incomplete;
# never treated as PASS). Installs no hook and writes nothing to the repository.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:ScannerManifest = Join-Path (Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'src') 'SumiGuard.SecretScanner') 'SumiGuard.SecretScanner.psd1'

function Invoke-SumiGuardSecretScannerDisplay {
    param(
        [AllowEmptyString()][string]$DisplayRepositoryPath,
        [Parameter(Mandatory = $true)][string]$DisplayOutputFormat,
        [Parameter(Mandatory = $true)][long]$DisplayMaxFileBytes,
        [Parameter(Mandatory = $true)][string]$DisplayGitPath,
        [Parameter(Mandatory = $true)][int]$DisplayGitTimeoutSeconds,
        [Parameter(Mandatory = $true)][ref]$ExitCode
    )

    $ExitCode.Value = 2
    $repository = $DisplayRepositoryPath
    if ([string]::IsNullOrWhiteSpace($repository)) { $repository = (Get-Location).ProviderPath }

    try {
        $null = Import-Module -Name $script:ScannerManifest -Force -ErrorAction Stop
    }
    catch {
        # The messages live next to the module, so this one line is fixed ASCII.
        if ($DisplayOutputFormat -ceq 'Json') {
            [pscustomobject][ordered]@{
                tool = 'sumi-guard-secret-scanner'; status = 'ERROR'; exit_code = 2
                errors = @([pscustomobject]@{ code = 'MODULE_LOAD_FAILED' }); secret_values_included = $false
            } | ConvertTo-Json -Depth 4 -Compress
        }
        else {
            Write-Output 'SUMI Guard Secret Scanner: ERROR [MODULE_LOAD_FAILED]'
        }
        return
    }

    try {
        $result = SumiGuard.SecretScanner\Invoke-SumiGuardSecretScan `
            -RepositoryPath $repository `
            -GitPath $DisplayGitPath `
            -MaxFileBytes $DisplayMaxFileBytes `
            -GitTimeoutSeconds $DisplayGitTimeoutSeconds
        if ($DisplayOutputFormat -ceq 'Json') {
            $result | ConvertTo-Json -Depth 6
        }
        else {
            foreach ($line in (SumiGuard.SecretScanner\Format-SumiGuardSecretScanReport -Result $result)) { Write-Output $line }
        }
        $ExitCode.Value = [int]$result.exit_code
    }
    catch {
        Write-Output ('SUMI Guard Secret Scanner: ERROR [INTERNAL_ERROR ' + $_.Exception.GetType().FullName + ']')
        $ExitCode.Value = 2
    }
}

if ($MyInvocation.InvocationName -cne '.') {
    $scannerExitCode = 2
    Invoke-SumiGuardSecretScannerDisplay `
        -DisplayRepositoryPath $RepositoryPath `
        -DisplayOutputFormat $OutputFormat `
        -DisplayMaxFileBytes $MaxFileBytes `
        -DisplayGitPath $GitPath `
        -DisplayGitTimeoutSeconds $GitTimeoutSeconds `
        -ExitCode ([ref]$scannerExitCode)
    if ($scannerExitCode -eq 0) { exit 0 }
    if ($scannerExitCode -eq 1) { exit 1 }
    exit 2
}
