Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# Only the fixed sibling explanation dependency is imported. These functions
# process an already-read snapshot; they do not open or repair a store.
$script:ExplanationCommand = $null
try {
    $directory = Join-Path (Split-Path -Parent $PSScriptRoot) 'SumiGuard.AssessmentExplanation'
    $manifest = Join-Path $directory 'SumiGuard.AssessmentExplanation.psd1'
    $module = Import-Module -Name $manifest -Scope Local -PassThru -ErrorAction Stop
    $script:ExplanationCommand = $module.ExportedCommands['Get-SumiGuardAssessmentExplanation']
}
catch {
    $script:ExplanationCommand = $null
}

function Get-SumiGuardHistoryResult {
    param(
        [Parameter(Mandatory = $true)][string]$Status,
        [Parameter(Mandatory = $true)][ValidateSet('history', 'detail')][string]$Slot,
        [AllowNull()]$Value = $null
    )

    $result = [ordered]@{
        success = $Status -cin @('LISTED', 'EMPTY', 'NO_MATCH', 'DETAIL_FOUND', 'NOT_FOUND')
        status = $Status
    }
    $result[$Slot] = $Value
    return [pscustomobject]$result
}

function Get-SumiGuardHistoryUtcInstant {
    param([AllowNull()]$Value)

    if ($Value -isnot [string]) { return $null }
    # A cast after the type check removes caller-added ETS members on strings.
    $text = [string]$Value
    if ($text.Length -gt 33 -or
        $text -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,7})?(Z|\+00:00)\z') {
        return $null
    }
    $timestamp = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse($text,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None, [ref]$timestamp)) { return $null }
    return $timestamp
}

function Get-SumiGuardHistorySnapshot {
    param([AllowNull()]$ReadResult)

    $failure = [pscustomobject]@{ status = 'INVALID_READ_RESULT'; entries = $null }
    if ($null -eq $ReadResult -or $ReadResult -isnot [pscustomobject]) { return $failure }
    $allowed = @('success', 'status', 'record_count', 'records', 'content_included')
    $properties = @($ReadResult.PSObject.Properties)
    $names = @()
    foreach ($property in $properties) {
        if ($property -isnot [System.Management.Automation.PSNoteProperty] -or
            $allowed -cnotcontains $property.Name) { return $failure }
        $names += $property.Name
    }
    if ($names -cnotcontains 'success' -or $names -cnotcontains 'status' -or
        $ReadResult.success -isnot [bool] -or $ReadResult.status -isnot [string]) {
        return $failure
    }

    # Actual read failures may contain the same empty array/count as a healthy
    # empty store. Never infer success from these fields, or echo source errors.
    if (-not $ReadResult.success) {
        return [pscustomobject]@{ status = 'READ_FAILED'; entries = $null }
    }
    $sourceStatus = [string]$ReadResult.status
    if ($sourceStatus -cin @('RECORD_FOUND', 'RECORD_NOT_FOUND')) {
        return [pscustomobject]@{ status = 'SOURCE_SCOPE_UNSUPPORTED'; entries = $null }
    }
    if ($properties.Count -ne 5 -or $sourceStatus -cne 'RECORDS_READ') { return $failure }
    if (($ReadResult.record_count -isnot [int] -and $ReadResult.record_count -isnot [long]) -or
        $ReadResult.record_count -lt 0 -or
        $ReadResult.records -isnot [Array] -or
        $ReadResult.records.PSBase.Rank -ne 1 -or
        $ReadResult.record_count -ne $ReadResult.records.PSBase.Length -or
        $ReadResult.content_included -isnot [bool] -or
        $ReadResult.content_included -ne $false) { return $failure }
    if ($null -eq $script:ExplanationCommand) {
        return [pscustomobject]@{ status = 'DEPENDENCY_UNAVAILABLE'; entries = $null }
    }

    $entries = New-Object System.Collections.Generic.List[object]
    $seenIds = @{}
    foreach ($record in $ReadResult.records) {
        $explained = & $script:ExplanationCommand -AssessmentRecord $record
        if (-not $explained.success) {
            return [pscustomobject]@{ status = [string]$explained.status; entries = $null }
        }
        $view = $explained.explanation.assessment_view
        $id = [string]$view.assessment_id
        if ($seenIds.ContainsKey($id)) {
            return [pscustomobject]@{ status = 'DUPLICATE_ASSESSMENT_ID'; entries = $null }
        }
        $seenIds[$id] = $true
        $instant = Get-SumiGuardHistoryUtcInstant -Value $view.occurred_at_utc
        if ($null -eq $instant) {
            return [pscustomobject]@{ status = 'INVALID_RECORD'; entries = $null }
        }
        $entries.Add([pscustomobject]@{
            assessment_id = $id
            utc_ticks = $instant.UtcDateTime.Ticks
            explanation = $explained.explanation
        })
    }
    return [pscustomobject]@{ status = 'READY'; entries = $entries.ToArray() }
}

function Get-SumiGuardAssessmentHistory {
    <#
    .SYNOPSIS
    Lists a validated assessment snapshot with fixed Japanese summary text.
    .DESCRIPTION
    Validates every record before filtering or limiting. Sorts by UTC instant
    descending, then assessment ID ascending with an ordinal comparison.
    Empty, no match, read failure and invalid records have different statuses.
    Counts describe only the supplied snapshot, not its completeness or trust.
    .PARAMETER ReadResult
    The complete RECORDS_READ result from Get-SumiGuardAssessmentRecord without
    AssessmentId. This function does not call the store reader itself.
    .PARAMETER AssessmentStatus
    One exact assessment status, or null for any status. Empty text is invalid.
    .PARAMETER EvaluationOrigin
    One exact evaluation origin, or null for any origin.
    .PARAMETER FromUtc
    Inclusive UTC timestamp string (Z or +00:00), or null for no lower bound.
    .PARAMETER ToUtc
    Inclusive UTC timestamp string (Z or +00:00), or null for no upper bound.
    .PARAMETER Limit
    Integer 1 through 200; defaults to 50. has_more reports omitted matches.
    .EXAMPLE
    Get-SumiGuardAssessmentHistory -ReadResult $readResult -AssessmentStatus 'DETECTED'
    Lists matching records from a snapshot already obtained by the caller.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]$ReadResult = $null,
        [AllowNull()]$AssessmentStatus = $null,
        [AllowNull()]$EvaluationOrigin = $null,
        [AllowNull()]$FromUtc = $null,
        [AllowNull()]$ToUtc = $null,
        [AllowNull()]$Limit = 50
    )

    try {
        if (($null -ne $AssessmentStatus -and
            ($AssessmentStatus -isnot [string] -or
                @('DETECTED', 'NO_DETECTION', 'UNASSESSABLE', 'EVALUATION_FAILED') -cnotcontains [string]$AssessmentStatus)) -or
            ($null -ne $EvaluationOrigin -and
            ($EvaluationOrigin -isnot [string] -or
                @('SYNTHETIC_TEST', 'MANAGED_EXECUTION', 'CODEX_PRETOOLUSE_HOOK', 'CLAUDE_PRETOOLUSE_HOOK') -cnotcontains [string]$EvaluationOrigin)) -or
            ($Limit -isnot [int] -and $Limit -isnot [long]) -or
            $Limit -lt 1 -or $Limit -gt 200) {
            return Get-SumiGuardHistoryResult -Slot 'history' -Status 'INVALID_FILTER'
        }
        $fromInstant = Get-SumiGuardHistoryUtcInstant -Value $FromUtc
        $toInstant = Get-SumiGuardHistoryUtcInstant -Value $ToUtc
        if (($null -ne $FromUtc -and $null -eq $fromInstant) -or
            ($null -ne $ToUtc -and $null -eq $toInstant) -or
            ($null -ne $fromInstant -and $null -ne $toInstant -and $fromInstant -gt $toInstant)) {
            return Get-SumiGuardHistoryResult -Slot 'history' -Status 'INVALID_FILTER'
        }
        $snapshot = Get-SumiGuardHistorySnapshot -ReadResult $ReadResult
        if ($snapshot.status -cne 'READY') {
            return Get-SumiGuardHistoryResult -Slot 'history' -Status $snapshot.status
        }

        $matchingEntries = New-Object System.Collections.Generic.List[object]
        foreach ($entry in $snapshot.entries) {
            $view = $entry.explanation.assessment_view
            if ($null -ne $AssessmentStatus -and $view.assessment_status -cne [string]$AssessmentStatus) { continue }
            if ($null -ne $EvaluationOrigin -and $view.evaluation_origin -cne [string]$EvaluationOrigin) { continue }
            if ($null -ne $fromInstant -and $entry.utc_ticks -lt $fromInstant.UtcDateTime.Ticks) { continue }
            if ($null -ne $toInstant -and $entry.utc_ticks -gt $toInstant.UtcDateTime.Ticks) { continue }
            $matchingEntries.Add($entry)
        }
        $sorted = $matchingEntries.ToArray()
        if ($sorted.Length -gt 1) {
            [Array]::Sort($sorted, [System.Comparison[object]]{
                param($left, $right)
                $timeOrder = $right.utc_ticks.CompareTo($left.utc_ticks)
                if ($timeOrder -ne 0) { return $timeOrder }
                return [StringComparer]::Ordinal.Compare($left.assessment_id, $right.assessment_id)
            })
        }
        $items = New-Object System.Collections.Generic.List[object]
        $returnedCount = [Math]::Min([int]$Limit, $sorted.Length)
        for ($index = 0; $index -lt $returnedCount; $index++) {
            $explanation = $sorted[$index].explanation
            $items.Add([pscustomobject][ordered]@{
                assessment_view = $explanation.assessment_view
                status_label = [string]$explanation.status_label
                reason_label = if ($null -eq $explanation.reason) { $null } else { [string]$explanation.reason.label }
                finding_titles = @(foreach ($finding in $explanation.findings) { [string]$finding.title })
            })
        }
        $status = if ($snapshot.entries.Length -eq 0) { 'EMPTY' }
            elseif ($sorted.Length -eq 0) { 'NO_MATCH' }
            else { 'LISTED' }
        $history = [pscustomobject][ordered]@{
            schema_version = 1
            record_type = 'AssessmentHistory'
            total_count = $snapshot.entries.Length
            matched_count = $sorted.Length
            returned_count = $returnedCount
            limit = [int]$Limit
            has_more = $sorted.Length -gt $returnedCount
            sort = 'OCCURRED_AT_UTC_DESC_ASSESSMENT_ID_ASC'
            filters = [pscustomobject][ordered]@{
                assessment_status = if ($null -eq $AssessmentStatus) { $null } else { [string]$AssessmentStatus }
                evaluation_origin = if ($null -eq $EvaluationOrigin) { $null } else { [string]$EvaluationOrigin }
                from_utc = if ($null -eq $FromUtc) { $null } else { [string]$FromUtc }
                to_utc = if ($null -eq $ToUtc) { $null } else { [string]$ToUtc }
            }
            items = $items.ToArray()
            display_only = $true
            content_included = $false
            source_excerpt_included = $false
        }
        return Get-SumiGuardHistoryResult -Slot 'history' -Status $status -Value $history
    }
    catch {
        return Get-SumiGuardHistoryResult -Slot 'history' -Status 'QUERY_FAILED'
    }
}

function Get-SumiGuardAssessmentHistoryDetail {
    <#
    .SYNOPSIS
    Finds one assessment and returns its fixed Japanese explanation.
    .DESCRIPTION
    Validates the entire supplied snapshot, including records with other IDs.
    A missing ID in a healthy snapshot is NOT_FOUND, not a read failure. No
    input, error text or partial detail is returned when validation fails.
    .PARAMETER ReadResult
    The same complete RECORDS_READ snapshot accepted by the history list.
    .PARAMETER AssessmentId
    The exact lowercase 32-character hexadecimal assessment ID. Missing input
    returns INVALID_ASSESSMENT_ID without an interactive prompt.
    .EXAMPLE
    Get-SumiGuardAssessmentHistoryDetail -ReadResult $readResult -AssessmentId $id
    Returns display data only; it does not approve or execute the assessment.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]$ReadResult = $null,
        [AllowNull()]$AssessmentId = $null
    )

    try {
        if ($AssessmentId -isnot [string]) {
            return Get-SumiGuardHistoryResult -Slot 'detail' -Status 'INVALID_ASSESSMENT_ID'
        }
        $id = [string]$AssessmentId
        if ($id.Length -ne 32 -or $id -cnotmatch '\A[0-9a-f]{32}\z') {
            return Get-SumiGuardHistoryResult -Slot 'detail' -Status 'INVALID_ASSESSMENT_ID'
        }
        $snapshot = Get-SumiGuardHistorySnapshot -ReadResult $ReadResult
        if ($snapshot.status -cne 'READY') {
            return Get-SumiGuardHistoryResult -Slot 'detail' -Status $snapshot.status
        }
        foreach ($entry in $snapshot.entries) {
            if ($entry.assessment_id -ceq $id) {
                return Get-SumiGuardHistoryResult -Slot 'detail' -Status 'DETAIL_FOUND' -Value $entry.explanation
            }
        }
        return Get-SumiGuardHistoryResult -Slot 'detail' -Status 'NOT_FOUND'
    }
    catch {
        return Get-SumiGuardHistoryResult -Slot 'detail' -Status 'QUERY_FAILED'
    }
}

Export-ModuleMember -Function @('Get-SumiGuardAssessmentHistory', 'Get-SumiGuardAssessmentHistoryDetail')
