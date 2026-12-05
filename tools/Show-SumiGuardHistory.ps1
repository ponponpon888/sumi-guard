[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$StorePath,
    # Japan date yyyy-MM-dd. Default: today in Japan time.
    [string]$Date = '',
    # One assessment status code, exact case. Empty: every status.
    [string]$Status = '',
    # 1 through 200. Default: 20.
    [string]$Limit = '',
    # Lowercase 32-character hexadecimal assessment ID: show one record in detail.
    [string]$Id = ''
)

# Prints the assessment history of one assessment store, newest first, or one
# record in detail. Read-only on the store: it reads through
# Get-SumiGuardAssessmentRecord (without AssessmentId) and never writes,
# creates or repairs anything. The list and the detail come from
# SumiGuard.AssessmentHistory; every Japanese text comes from the history
# section of src/SumiGuard.AssessmentExplanation/ja-JP.json, so this file stays
# ASCII. Command text, paths and exception text are never printed.
# Each run ends with one fixed code in brackets.
# Exit codes: 0 = shown (an empty result included), 1 = refused or failed.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:HistoryToolRoot = Split-Path -Parent $PSScriptRoot
$script:HistorySrcRoot = Join-Path $script:HistoryToolRoot 'src'
$script:HistoryStoreManifest = Join-Path (Join-Path $script:HistorySrcRoot 'SumiGuard.AssessmentStore') 'SumiGuard.AssessmentStore.psd1'
$script:HistoryModuleManifest = Join-Path (Join-Path $script:HistorySrcRoot 'SumiGuard.AssessmentHistory') 'SumiGuard.AssessmentHistory.psd1'
$script:HistoryCatalogPath = Join-Path (Join-Path $script:HistorySrcRoot 'SumiGuard.AssessmentExplanation') 'ja-JP.json'
$script:HistoryJapanOffset = [TimeSpan]::FromMinutes(540)
$script:HistoryDefaultLimit = 20
$script:HistoryStatuses = @('DETECTED', 'NO_DETECTION', 'UNASSESSABLE', 'EVALUATION_FAILED')
$script:HistoryTextKeys = @(
    'list_title', 'date_line', 'status_filter_line', 'count_line', 'item_line',
    'item_reason', 'item_findings', 'item_separator', 'more_line', 'detail_hint',
    'empty', 'no_match', 'detail_title', 'id_line', 'time_line', 'status_line',
    'reason_line', 'findings_heading', 'finding_line', 'check_points_heading',
    'boundaries_heading', 'not_found')
$script:HistoryFailureKeys = @(
    'READ_FAILED', 'INVALID_READ_RESULT', 'DUPLICATE_ASSESSMENT_ID', 'INVALID_RECORD',
    'INVALID_DATE', 'INVALID_STATUS', 'INVALID_LIMIT', 'INVALID_ASSESSMENT_ID', 'OTHER')
# Codes that mean "a record in the store could not be shown as it is".
$script:HistoryRecordFailures = @(
    'INVALID_RECORD', 'UNSUPPORTED_SCHEMA', 'UNSUPPORTED_RECORD',
    'UNSUPPORTED_RULESET', 'UNSUPPORTED_VALUE', 'CONVERSION_FAILED')

function Get-SumiGuardHistoryTextCatalog {
    param([Parameter(Mandatory = $true)][string]$CatalogPath)

    # The whole catalog is validated when SumiGuard.AssessmentExplanation loads;
    # this only makes sure the texts this tool uses are present.
    try {
        $utf8 = New-Object System.Text.UTF8Encoding($false, $true)
        $catalog = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($CatalogPath, $utf8)) -ErrorAction Stop
        $names = @($catalog.PSObject.Properties.Name)
        if ($names -cnotcontains 'history' -or $names -cnotcontains 'statuses' -or $names -cnotcontains 'boundaries') { return $null }
        $history = $catalog.history
        foreach ($key in $script:HistoryTextKeys) {
            if (@($history.PSObject.Properties.Name) -cnotcontains $key -or
                $history.$key -isnot [string] -or [string]::IsNullOrWhiteSpace($history.$key)) { return $null }
        }
        if (@($history.PSObject.Properties.Name) -cnotcontains 'failures') { return $null }
        foreach ($key in $script:HistoryFailureKeys) {
            if (@($history.failures.PSObject.Properties.Name) -cnotcontains $key -or
                $history.failures.$key -isnot [string] -or [string]::IsNullOrWhiteSpace($history.failures.$key)) { return $null }
        }
        foreach ($key in $script:HistoryStatuses) {
            if ($catalog.statuses.$key.label -isnot [string]) { return $null }
        }
        return $catalog
    }
    catch {
        return $null
    }
}

function Format-SumiGuardHistoryText {
    param(
        [Parameter(Mandatory = $true)][string]$Template,
        [AllowEmptyCollection()][object[]]$Values = @()
    )

    # Plain replacement, not -f: a template brace can never become a format error.
    $text = $Template
    for ($index = 0; $index -lt $Values.Length; $index++) {
        $text = $text.Replace('{' + $index + '}', [string]$Values[$index])
    }
    return $text
}

function Get-SumiGuardHistoryFailureLine {
    param(
        [Parameter(Mandatory = $true)]$Catalog,
        [Parameter(Mandatory = $true)][string]$Code
    )

    $failures = $Catalog.history.failures
    $key = if (@($failures.PSObject.Properties.Name) -ccontains $Code) { $Code }
        elseif ($script:HistoryRecordFailures -ccontains $Code) { 'INVALID_RECORD' }
        elseif ($Code -ceq 'SOURCE_SCOPE_UNSUPPORTED') { 'INVALID_READ_RESULT' }
        else { 'OTHER' }
    return ([string]$failures.$key + ' [' + $Code + ']')
}

function Get-SumiGuardHistoryJapanTime {
    param(
        [Parameter(Mandatory = $true)][string]$UtcText,
        [Parameter(Mandatory = $true)][string]$Format
    )

    $instant = [DateTimeOffset]::Parse($UtcText, [Globalization.CultureInfo]::InvariantCulture)
    return $instant.ToOffset($script:HistoryJapanOffset).ToString($Format, [Globalization.CultureInfo]::InvariantCulture)
}

function Get-SumiGuardHistoryDayRange {
    param([Parameter(Mandatory = $true)][string]$JapanDate)

    # A Japan day D runs from (D-1)T15:00:00Z through DT14:59:59.9999999Z.
    $day = [DateTime]::MinValue
    if ($JapanDate -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}\z' -or
        -not [DateTime]::TryParseExact($JapanDate, 'yyyy-MM-dd',
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None, [ref]$day)) {
        return $null
    }
    $start = New-Object DateTimeOffset($day, $script:HistoryJapanOffset)
    $from = $start.UtcDateTime
    $to = $from.AddDays(1).AddTicks(-1)
    return [pscustomobject]@{
        from_utc = $from.ToString('yyyy-MM-ddTHH:mm:ss.fffffffZ', [Globalization.CultureInfo]::InvariantCulture)
        to_utc = $to.ToString('yyyy-MM-ddTHH:mm:ss.fffffffZ', [Globalization.CultureInfo]::InvariantCulture)
    }
}

function Write-SumiGuardHistoryList {
    param(
        [Parameter(Mandatory = $true)]$Catalog,
        [Parameter(Mandatory = $true)]$Result,
        [Parameter(Mandatory = $true)][string]$JapanDate,
        [AllowEmptyString()][string]$StatusFilter
    )

    $text = $Catalog.history
    Write-Output ([string]$text.list_title)
    Write-Output (Format-SumiGuardHistoryText -Template $text.date_line -Values @($JapanDate))
    if (-not [string]::IsNullOrEmpty($StatusFilter)) {
        Write-Output (Format-SumiGuardHistoryText -Template $text.status_filter_line `
            -Values @([string]$Catalog.statuses.$StatusFilter.label))
    }
    if ($Result.status -ceq 'EMPTY') {
        Write-Output ([string]$text.empty + ' [EMPTY]')
        return
    }
    if ($Result.status -ceq 'NO_MATCH') {
        Write-Output ([string]$text.no_match + ' [NO_MATCH]')
        return
    }
    $history = $Result.history
    Write-Output ((Format-SumiGuardHistoryText -Template $text.count_line -Values @(
        $history.matched_count, $history.returned_count, $history.total_count)) + ' [LISTED]')
    foreach ($item in $history.items) {
        $view = $item.assessment_view
        $reason = if ($null -eq $item.reason_label) { '' }
            else { Format-SumiGuardHistoryText -Template $text.item_reason -Values @([string]$item.reason_label) }
        $titles = @($item.finding_titles)
        $findings = if ($titles.Count -eq 0) { '' }
            else { Format-SumiGuardHistoryText -Template $text.item_findings -Values @($titles -join [string]$text.item_separator) }
        Write-Output (Format-SumiGuardHistoryText -Template $text.item_line -Values @(
            (Get-SumiGuardHistoryJapanTime -UtcText ([string]$view.occurred_at_utc) -Format 'HH:mm:ss'),
            [string]$item.status_label, $reason, $findings, [string]$view.assessment_id))
    }
    if ($history.has_more) {
        Write-Output (Format-SumiGuardHistoryText -Template $text.more_line -Values @(
            ($history.matched_count - $history.returned_count)))
    }
    Write-Output ([string]$text.detail_hint)
}

function Write-SumiGuardHistoryDetail {
    param(
        [Parameter(Mandatory = $true)]$Catalog,
        [Parameter(Mandatory = $true)]$Explanation
    )

    $text = $Catalog.history
    $view = $Explanation.assessment_view
    Write-Output ([string]$text.detail_title)
    Write-Output ((Format-SumiGuardHistoryText -Template $text.id_line -Values @([string]$view.assessment_id)) + ' [DETAIL_FOUND]')
    Write-Output (Format-SumiGuardHistoryText -Template $text.time_line -Values @(
        (Get-SumiGuardHistoryJapanTime -UtcText ([string]$view.occurred_at_utc) -Format 'yyyy-MM-dd HH:mm:ss')))
    Write-Output (Format-SumiGuardHistoryText -Template $text.status_line -Values @([string]$Explanation.status_label))
    Write-Output ('  ' + [string]$Explanation.status_description)
    $points = New-Object System.Collections.Generic.List[string]
    foreach ($point in $Explanation.check_points) { $points.Add([string]$point) }
    if ($null -ne $Explanation.reason) {
        Write-Output (Format-SumiGuardHistoryText -Template $text.reason_line -Values @([string]$Explanation.reason.label))
        Write-Output ('  ' + [string]$Explanation.reason.description)
        foreach ($point in $Explanation.reason.check_points) { $points.Add([string]$point) }
    }
    $findings = @($Explanation.findings)
    if ($findings.Count -gt 0) {
        Write-Output ([string]$text.findings_heading)
        foreach ($finding in $findings) {
            Write-Output (Format-SumiGuardHistoryText -Template $text.finding_line -Values @(
                [string]$finding.title, [string]$finding.rule_id, [string]$finding.severity))
            Write-Output ('  ' + [string]$finding.description)
            foreach ($point in $finding.check_points) { $points.Add([string]$point) }
        }
    }
    Write-Output ([string]$text.check_points_heading)
    $shown = @{}
    foreach ($point in $points) {
        if ($shown.ContainsKey($point)) { continue }
        $shown[$point] = $true
        Write-Output ('- ' + $point)
    }
    Write-Output ([string]$text.boundaries_heading)
    foreach ($name in @('policy', 'approval', 'execution', 'source_authenticity')) {
        Write-Output ('- ' + [string]$Explanation.boundaries.$name)
    }
}

function Invoke-SumiGuardHistoryDisplay {
    param(
        [Parameter(Mandatory = $true)][string]$AssessmentStorePath,
        [AllowEmptyString()][string]$JapanDate,
        [AllowEmptyString()][string]$StatusFilter,
        [AllowEmptyString()][string]$LimitText,
        [AllowEmptyString()][string]$AssessmentId,
        [Parameter(Mandatory = $true)][ref]$ExitCode
    )

    $ExitCode.Value = 1
    $catalog = Get-SumiGuardHistoryTextCatalog -CatalogPath $script:HistoryCatalogPath
    if ($null -eq $catalog) {
        Write-Output 'History: failed [TEXT_CATALOG_UNAVAILABLE]'
        return
    }

    $detailMode = -not [string]::IsNullOrEmpty($AssessmentId)
    $range = $null
    $limitValue = $script:HistoryDefaultLimit
    if ($detailMode) {
        if ($AssessmentId -cnotmatch '\A[0-9a-f]{32}\z') {
            Write-Output (Get-SumiGuardHistoryFailureLine -Catalog $catalog -Code 'INVALID_ASSESSMENT_ID')
            return
        }
    }
    else {
        if ([string]::IsNullOrEmpty($JapanDate)) {
            $JapanDate = [DateTimeOffset]::UtcNow.ToOffset($script:HistoryJapanOffset).ToString(
                'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
        }
        $range = Get-SumiGuardHistoryDayRange -JapanDate $JapanDate
        if ($null -eq $range) {
            Write-Output (Get-SumiGuardHistoryFailureLine -Catalog $catalog -Code 'INVALID_DATE')
            return
        }
        if (-not [string]::IsNullOrEmpty($StatusFilter) -and $script:HistoryStatuses -cnotcontains $StatusFilter) {
            Write-Output (Get-SumiGuardHistoryFailureLine -Catalog $catalog -Code 'INVALID_STATUS')
            return
        }
        if (-not [string]::IsNullOrEmpty($LimitText)) {
            if ($LimitText -cnotmatch '\A[0-9]{1,3}\z' -or [int]$LimitText -lt 1 -or [int]$LimitText -gt 200) {
                Write-Output (Get-SumiGuardHistoryFailureLine -Catalog $catalog -Code 'INVALID_LIMIT')
                return
            }
            $limitValue = [int]$LimitText
        }
    }

    try {
        $null = Import-Module -Name $script:HistoryStoreManifest -Force -ErrorAction Stop
        $null = Import-Module -Name $script:HistoryModuleManifest -Force -ErrorAction Stop
        # Read every record once; the store is not opened again.
        $readResult = SumiGuard.AssessmentStore\Get-SumiGuardAssessmentRecord -StorePath $AssessmentStorePath
        if ($detailMode) {
            $result = SumiGuard.AssessmentHistory\Get-SumiGuardAssessmentHistoryDetail `
                -ReadResult $readResult -AssessmentId $AssessmentId
        }
        else {
            $statusArgument = if ([string]::IsNullOrEmpty($StatusFilter)) { $null } else { $StatusFilter }
            $result = SumiGuard.AssessmentHistory\Get-SumiGuardAssessmentHistory `
                -ReadResult $readResult `
                -AssessmentStatus $statusArgument `
                -FromUtc $range.from_utc `
                -ToUtc $range.to_utc `
                -Limit $limitValue
        }
    }
    catch {
        Write-Output (Get-SumiGuardHistoryFailureLine -Catalog $catalog -Code 'CLI_INTERNAL_ERROR')
        return
    }

    $resultStatus = [string]$result.status
    if (-not $result.success) {
        Write-Output (Get-SumiGuardHistoryFailureLine -Catalog $catalog -Code $resultStatus)
        return
    }
    try {
        if ($detailMode) {
            if ($resultStatus -ceq 'NOT_FOUND') {
                Write-Output ([string]$catalog.history.detail_title)
                Write-Output ([string]$catalog.history.not_found + ' [NOT_FOUND]')
            }
            else {
                Write-SumiGuardHistoryDetail -Catalog $catalog -Explanation $result.detail
            }
        }
        else {
            Write-SumiGuardHistoryList -Catalog $catalog -Result $result -JapanDate $JapanDate -StatusFilter $StatusFilter
        }
    }
    catch {
        Write-Output (Get-SumiGuardHistoryFailureLine -Catalog $catalog -Code 'CLI_INTERNAL_ERROR')
        return
    }
    $ExitCode.Value = 0
}

if ($MyInvocation.InvocationName -cne '.') {
    $historyExitCode = 1
    Invoke-SumiGuardHistoryDisplay `
        -AssessmentStorePath $StorePath `
        -JapanDate $Date `
        -StatusFilter $Status `
        -LimitText $Limit `
        -AssessmentId $Id `
        -ExitCode ([ref]$historyExitCode)
    exit $historyExitCode
}
