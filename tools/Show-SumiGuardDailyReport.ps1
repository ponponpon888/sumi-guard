[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$StorePath,
    [string]$Date = '',
    [ValidateRange(-840, 840)][int]$UtcOffsetMinutes = 540,
    [string]$OutputPath = ''
)

# Prints a plain-language daily report of one assessment store.
# Read-only on the store. With -OutputPath it also writes the report as
# BOM-free UTF-8 to a new file and refuses to overwrite an existing one.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:SumiGuardToolRoot = Split-Path -Parent $PSScriptRoot
$script:SumiGuardAssessmentStoreManifest = Join-Path `
    (Join-Path (Join-Path $script:SumiGuardToolRoot 'src') 'SumiGuard.AssessmentStore') `
    'SumiGuard.AssessmentStore.psd1'
$script:SumiGuardDailyReportManifest = Join-Path `
    (Join-Path (Join-Path $script:SumiGuardToolRoot 'src') 'SumiGuard.DailyReport') `
    'SumiGuard.DailyReport.psd1'

function Invoke-SumiGuardDailyReportDisplay {
    param(
        [Parameter(Mandatory = $true)][string]$AssessmentStorePath,
        [AllowEmptyString()][string]$ReportDate,
        [int]$OffsetMinutes,
        [AllowEmptyString()][string]$ReportOutputPath,
        [Parameter(Mandatory = $true)][ref]$ExitCode
    )

    $ExitCode.Value = 1
    if ([string]::IsNullOrWhiteSpace($ReportDate)) {
        $ReportDate = [DateTimeOffset]::UtcNow.ToOffset([TimeSpan]::FromMinutes($OffsetMinutes)).ToString(
            'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    }
    if (-not [string]::IsNullOrWhiteSpace($ReportOutputPath) -and
        (Test-Path -LiteralPath $ReportOutputPath)) {
        Write-Output 'Daily report: refused [OUTPUT_EXISTS]'
        return
    }
    try {
        $null = Import-Module -Name $script:SumiGuardAssessmentStoreManifest -Force -ErrorAction Stop
        $null = Import-Module -Name $script:SumiGuardDailyReportManifest -Force -ErrorAction Stop
        $readResult = SumiGuard.AssessmentStore\Get-SumiGuardAssessmentRecord -StorePath $AssessmentStorePath
    }
    catch {
        Write-Output 'Daily report: failed [CLI_INTERNAL_ERROR]'
        return
    }
    if (-not $readResult.success) {
        Write-Output ('Daily report: failed [' + [string]$readResult.status + ']')
        return
    }
    $report = SumiGuard.DailyReport\ConvertTo-SumiGuardDailyReport `
        -Records @($readResult.records) `
        -Date $ReportDate `
        -UtcOffsetMinutes $OffsetMinutes
    if (-not $report.success) {
        Write-Output ('Daily report: failed [' + [string]$report.status + ']')
        return
    }
    foreach ($line in $report.lines) { Write-Output $line }

    if (-not [string]::IsNullOrWhiteSpace($ReportOutputPath)) {
        try {
            $encoding = New-Object System.Text.UTF8Encoding($false)
            $text = ($report.lines -join "`n") + "`n"
            $stream = New-Object System.IO.FileStream(
                $ReportOutputPath,
                [System.IO.FileMode]::CreateNew,
                [System.IO.FileAccess]::Write,
                [System.IO.FileShare]::None)
            try {
                $bytes = $encoding.GetBytes($text)
                $stream.Write($bytes, 0, $bytes.Length)
            }
            finally {
                $stream.Dispose()
            }
        }
        catch {
            Write-Output 'Daily report: file not written [OUTPUT_WRITE_FAILED]'
            return
        }
    }
    $ExitCode.Value = 0
}

if ($MyInvocation.InvocationName -cne '.') {
    $displayExitCode = 1
    Invoke-SumiGuardDailyReportDisplay `
        -AssessmentStorePath $StorePath `
        -ReportDate $Date `
        -OffsetMinutes $UtcOffsetMinutes `
        -ReportOutputPath $OutputPath `
        -ExitCode ([ref]$displayExitCode)
    exit $displayExitCode
}
