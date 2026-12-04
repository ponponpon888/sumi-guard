[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$manifest = Join-Path $repositoryRoot 'src/SumiGuard.AssessmentHistory/SumiGuard.AssessmentHistory.psd1'
$historyModule = Import-Module -Name $manifest -Force -PassThru -ErrorAction Stop
$historyCommand = $historyModule.ExportedCommands['Get-SumiGuardAssessmentHistory']
$detailCommand = $historyModule.ExportedCommands['Get-SumiGuardAssessmentHistoryDetail']
$results = New-Object System.Collections.Generic.List[object]
$syntheticCanary = 'SG_HISTORY_SYNTHETIC_CANARY_NEVER_EMIT_20261129'
$script:HistoryGetterCalls = 0

# The expected labels are independent assertions; the test source stays ASCII.
$expectedLabels = ConvertFrom-Json -InputObject @'
{
  "DETECTED": "\u691c\u51fa\u3042\u308a",
  "NO_DETECTION": "\u691c\u51fa\u306a\u3057",
  "UNASSESSABLE": "\u8a55\u4fa1\u3067\u304d\u306a\u3044",
  "EVALUATION_FAILED": "\u8a55\u4fa1\u306b\u5931\u6557"
}
'@

function Assert-TestCondition {
    param([Parameter(Mandatory = $true)][bool]$Condition)
    if (-not $Condition) {
        throw [System.InvalidOperationException]::new('ASSERTION_FAILED')
    }
}

function Assert-TestPropertySet {
    param($Value, [string[]]$Expected)
    Assert-TestCondition ($Value -is [pscustomobject])
    $names = @($Value.PSObject.Properties.Name)
    Assert-TestCondition ($names.Count -eq $Expected.Count)
    foreach ($name in $Expected) {
        Assert-TestCondition ($names -ccontains $name)
    }
}

function Assert-TestJapaneseText {
    param($Value)
    Assert-TestCondition ($Value -is [string])
    Assert-TestCondition ($Value -match '[\u3040-\u30ff\u3400-\u9fff]')
    Assert-TestCondition (-not $Value.Contains([string][char]0xfffd))
}

function Get-TestId {
    param([int]$Number = 1)
    return $Number.ToString('x32', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-TestFinding {
    param([string]$Number = '001')
    return [pscustomobject][ordered]@{
        rule_id = 'SG-CMD-' + $Number
        rule_version = '1.0.0'
        severity = if ($Number -ceq '003') { 'MEDIUM' } else { 'HIGH' }
        reason_code = if ($Number -ceq '003') {
            'PERSISTENCE_REGISTRATION_MUTATION'
        } else {
            'DOWNLOAD_TO_EXECUTION_FLOW'
        }
    }
}

function Get-TestRecord {
    param(
        [int]$Number = 1,
        [string]$Timestamp = '2026-11-29T00:00:00Z',
        [string]$Status = 'NO_DETECTION',
        [string]$Origin = 'SYNTHETIC_TEST'
    )
    return [pscustomobject][ordered]@{
        schema_version = 1
        assessment_id = Get-TestId -Number $Number
        record_type = 'ExecutionSafetyAssessment'
        execution_id = if ($Origin -ceq 'SYNTHETIC_TEST') { $null } else { Get-TestId -Number 100 }
        occurred_at_utc = $Timestamp
        assessment_status = $Status
        assessment_reason_code = switch ($Status) {
            'UNASSESSABLE' { 'CONTENT_UNAVAILABLE' }
            'EVALUATION_FAILED' { 'RULE_ENGINE_ERROR' }
            default { $null }
        }
        assessment_scope = 'WINDOWS_POWERSHELL_COMMAND_V1'
        evaluation_origin = $Origin
        ruleset_version = 'sumi-guard-command-rules/1.0.0'
        findings = @(if ($Status -ceq 'DETECTED') { Get-TestFinding })
        content_included = $false
        source_excerpt_included = $false
    }
}

function Get-TestReadResult {
    param([AllowEmptyCollection()][object[]]$Records = @())
    return [pscustomobject][ordered]@{
        success = $true
        status = 'RECORDS_READ'
        record_count = $Records.Count
        records = $Records
        content_included = $false
    }
}

function Assert-TestResult {
    param($Result, [ValidateSet('history', 'detail')][string]$Payload)
    Assert-TestPropertySet -Value $Result -Expected @('success', 'status', $Payload)
    Assert-TestCondition ($Result.success -is [bool])
    Assert-TestCondition ($Result.status -is [string])
    $successStates = if ($Payload -ceq 'history') { @('LISTED', 'EMPTY', 'NO_MATCH') } else { @('DETAIL_FOUND', 'NOT_FOUND') }
    Assert-TestCondition ($Result.status -cin ($successStates + @(
        'INVALID_READ_RESULT', 'READ_FAILED', 'SOURCE_SCOPE_UNSUPPORTED',
        'INVALID_FILTER', 'INVALID_ASSESSMENT_ID', 'DUPLICATE_ASSESSMENT_ID',
        'INVALID_RECORD', 'UNSUPPORTED_SCHEMA', 'UNSUPPORTED_RECORD',
        'UNSUPPORTED_RULESET', 'UNSUPPORTED_VALUE', 'CONVERSION_FAILED',
        'DEPENDENCY_UNAVAILABLE', 'TEXT_CATALOG_UNAVAILABLE',
        'EXPLANATION_FAILED', 'QUERY_FAILED')))
    Assert-TestCondition ($Result.success -eq ($Result.status -cin $successStates))
    if (-not $Result.success) { Assert-TestCondition ($null -eq $Result.$Payload) }
    $wire = $Result | ConvertTo-Json -Depth 20 -Compress
    Assert-TestCondition (-not $wire.Contains($syntheticCanary))
}

function Invoke-TestHistory {
    param([AllowNull()]$ReadResult, [hashtable]$Options = @{})
    $arguments = @{ ReadResult = $ReadResult }
    foreach ($key in $Options.Keys) { $arguments[$key] = $Options[$key] }
    $captured = @(& $historyCommand @arguments *>&1)
    Assert-TestCondition ($captured.Count -eq 1)
    Assert-TestResult -Result $captured[0] -Payload 'history'
    return $captured[0]
}

function Invoke-TestDetail {
    param([AllowNull()]$ReadResult, [AllowNull()]$AssessmentId = (Get-TestId))
    $captured = @(& $detailCommand -ReadResult $ReadResult -AssessmentId $AssessmentId *>&1)
    Assert-TestCondition ($captured.Count -eq 1)
    Assert-TestResult -Result $captured[0] -Payload 'detail'
    return $captured[0]
}

function Assert-TestRejectedReadResult {
    param([AllowNull()]$ReadResult, [string]$Status)
    foreach ($result in @((Invoke-TestHistory -ReadResult $ReadResult), (Invoke-TestDetail -ReadResult $ReadResult))) {
        Assert-TestCondition (-not $result.success -and $result.status -ceq $Status)
    }
}

function Assert-TestViewBoundary {
    param($View)
    Assert-TestCondition ($View.record_type -ceq 'AssessmentView')
    Assert-TestCondition ($View.policy_status -ceq 'NOT_EVALUATED')
    Assert-TestCondition ($View.approval_status -ceq 'NOT_OBSERVED')
    Assert-TestCondition ($View.execution_status -ceq 'NOT_OBSERVED')
    Assert-TestCondition ($View.source_authenticity -ceq 'NOT_VERIFIED')
    Assert-TestCondition ($View.display_only -and -not $View.content_included -and -not $View.source_excerpt_included)
}

function Assert-TestHistoryBoundary {
    param($Result)
    Assert-TestCondition $Result.success
    $value = $Result.history
    Assert-TestPropertySet -Value $value -Expected @(
        'schema_version', 'record_type', 'total_count', 'matched_count', 'returned_count',
        'limit', 'has_more', 'sort', 'filters', 'items', 'display_only',
        'content_included', 'source_excerpt_included')
    Assert-TestCondition ($value.schema_version -eq 1 -and $value.record_type -ceq 'AssessmentHistory')
    Assert-TestCondition ($value.sort -ceq 'OCCURRED_AT_UTC_DESC_ASSESSMENT_ID_ASC')
    Assert-TestCondition ($value.display_only -is [bool] -and $value.display_only)
    Assert-TestCondition ($value.content_included -is [bool] -and -not $value.content_included)
    Assert-TestCondition ($value.source_excerpt_included -is [bool] -and -not $value.source_excerpt_included)
    Assert-TestCondition ($value.items -is [array])
    Assert-TestCondition ($value.returned_count -eq $value.items.Count)
    Assert-TestCondition ($value.has_more -is [bool] -and $value.has_more -eq ($value.matched_count -gt $value.returned_count))
    Assert-TestPropertySet -Value $value.filters -Expected @('assessment_status', 'evaluation_origin', 'from_utc', 'to_utc')
    foreach ($item in $value.items) {
        Assert-TestPropertySet -Value $item -Expected @('assessment_view', 'status_label', 'reason_label', 'finding_titles')
        Assert-TestViewBoundary -View $item.assessment_view
        Assert-TestCondition ($item.status_label -ceq $expectedLabels.($item.assessment_view.assessment_status))
        Assert-TestCondition ($item.finding_titles -is [array])
        Assert-TestCondition ($item.finding_titles.Count -eq $item.assessment_view.findings.Count)
        foreach ($title in $item.finding_titles) { Assert-TestJapaneseText -Value $title }
        if ($null -ne $item.assessment_view.assessment_reason_code) { Assert-TestJapaneseText -Value $item.reason_label }
        else { Assert-TestCondition ($null -eq $item.reason_label) }
    }
}

function Assert-TestIdOrder {
    param($Result, [int[]]$Numbers)
    $actual = @($Result.history.items | ForEach-Object { $_.assessment_view.assessment_id })
    $expected = @($Numbers | ForEach-Object { Get-TestId -Number $_ })
    Assert-TestCondition (($actual -join ',') -ceq ($expected -join ','))
}

function Invoke-TestCase {
    param([string]$Name, [scriptblock]$Body)
    $passed = $false
    $failureLine = $null
    try { $null = & $Body; $passed = $true }
    catch { $failureLine = $_.InvocationInfo.ScriptLineNumber }
    $results.Add([pscustomobject][ordered]@{ name = $Name; passed = $passed; failure_line = $failureLine })
}

Invoke-TestCase -Name 'empty_snapshot_is_successful_empty_and_detail_is_not_found' -Body {
    $source = Get-TestReadResult
    $result = Invoke-TestHistory -ReadResult $source
    Assert-TestHistoryBoundary -Result $result
    Assert-TestCondition ($result.status -ceq 'EMPTY')
    Assert-TestCondition ($result.history.total_count -eq 0 -and $result.history.matched_count -eq 0)
    Assert-TestCondition ($result.history.returned_count -eq 0 -and -not $result.history.has_more)
    Assert-TestCondition ($result.history.limit -eq 50)
    foreach ($name in @('assessment_status', 'evaluation_origin', 'from_utc', 'to_utc')) {
        Assert-TestCondition ($null -eq $result.history.filters.$name)
    }
    $detail = Invoke-TestDetail -ReadResult $source
    Assert-TestCondition ($detail.success -and $detail.status -ceq 'NOT_FOUND' -and $null -eq $detail.detail)
}

Invoke-TestCase -Name 'single_record_has_japanese_label_and_metadata_boundaries' -Body {
    $record = Get-TestRecord -Origin 'MANAGED_EXECUTION'
    $record.assessment_scope = 'POWERSHELL_COMMAND_V1'
    $result = Invoke-TestHistory -ReadResult (Get-TestReadResult -Records @($record))
    Assert-TestHistoryBoundary -Result $result
    Assert-TestCondition ($result.status -ceq 'LISTED')
    Assert-TestCondition ($result.history.total_count -eq 1 -and $result.history.matched_count -eq 1)
    Assert-TestIdOrder -Result $result -Numbers @(1)
    $view = $result.history.items[0].assessment_view
    foreach ($name in @('assessment_id', 'execution_id', 'occurred_at_utc', 'assessment_scope', 'evaluation_origin', 'ruleset_version')) {
        Assert-TestCondition ($view.$name -ceq $record.$name)
    }
}

Invoke-TestCase -Name 'sort_uses_instants_and_ordinal_ids_for_equal_timestamp_forms' -Body {
    $records = @(
        (Get-TestRecord -Number 4 -Timestamp '2026-11-29T09:59:59.9999999Z'),
        (Get-TestRecord -Number 15 -Timestamp '2026-11-29T10:00:00.1000000+00:00'),
        (Get-TestRecord -Number 1 -Timestamp '2026-11-29T10:00:00Z'),
        (Get-TestRecord -Number 5 -Timestamp '2026-11-29T10:00:00.09+00:00'),
        (Get-TestRecord -Number 10 -Timestamp '2026-11-29T10:00:00.1Z'),
        (Get-TestRecord -Number 9 -Timestamp '2026-11-29T10:00:00.100Z')
    )
    $result = Invoke-TestHistory -ReadResult (Get-TestReadResult -Records $records)
    Assert-TestHistoryBoundary -Result $result
    Assert-TestIdOrder -Result $result -Numbers @(9, 10, 15, 5, 1, 4)
    [Array]::Reverse($records)
    $reversed = Invoke-TestHistory -ReadResult (Get-TestReadResult -Records $records)
    Assert-TestIdOrder -Result $reversed -Numbers @(9, 10, 15, 5, 1, 4)
    Assert-TestCondition (($result | ConvertTo-Json -Depth 20 -Compress) -ceq ($reversed | ConvertTo-Json -Depth 20 -Compress))
}

Invoke-TestCase -Name 'timestamp_order_and_filters_do_not_depend_on_current_culture' -Body {
    $previous = [Threading.Thread]::CurrentThread.CurrentCulture
    try {
        [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('fr-FR')
        $source = Get-TestReadResult -Records @(
            (Get-TestRecord -Number 10 -Timestamp '2026-11-29T10:00:00.1Z'),
            (Get-TestRecord -Number 9 -Timestamp '2026-11-29T10:00:00.100+00:00'),
            (Get-TestRecord -Number 15 -Timestamp '2026-11-29T10:00:00.1000000Z')
        )
        $result = Invoke-TestHistory -ReadResult $source -Options @{ FromUtc = '2026-11-29T10:00:00.1Z' }
        Assert-TestHistoryBoundary -Result $result
        Assert-TestIdOrder -Result $result -Numbers @(9, 10, 15)
    }
    finally { [Threading.Thread]::CurrentThread.CurrentCulture = $previous }
}

Invoke-TestCase -Name 'all_assessment_states_filter_independently_without_relabeling' -Body {
    $states = @('DETECTED', 'NO_DETECTION', 'UNASSESSABLE', 'EVALUATION_FAILED')
    $records = @(for ($i = 0; $i -lt $states.Count; $i++) { Get-TestRecord -Number ($i + 1) -Status $states[$i] })
    foreach ($state in $states) {
        $result = Invoke-TestHistory -ReadResult (Get-TestReadResult -Records $records) -Options @{ AssessmentStatus = $state }
        Assert-TestHistoryBoundary -Result $result
        Assert-TestCondition ($result.history.total_count -eq 4 -and $result.history.matched_count -eq 1)
        Assert-TestCondition ($result.history.filters.assessment_status -ceq $state)
        Assert-TestCondition ($result.history.items[0].assessment_view.assessment_status -ceq $state)
    }
}

Invoke-TestCase -Name 'all_origins_filter_independently_without_proving_execution' -Body {
    $origins = @('SYNTHETIC_TEST', 'MANAGED_EXECUTION', 'CODEX_PRETOOLUSE_HOOK', 'CLAUDE_PRETOOLUSE_HOOK')
    $records = @(for ($i = 0; $i -lt $origins.Count; $i++) { Get-TestRecord -Number ($i + 1) -Origin $origins[$i] })
    foreach ($origin in $origins) {
        $result = Invoke-TestHistory -ReadResult (Get-TestReadResult -Records $records) -Options @{ EvaluationOrigin = $origin }
        Assert-TestHistoryBoundary -Result $result
        Assert-TestCondition ($result.history.total_count -eq 4 -and $result.history.matched_count -eq 1)
        Assert-TestCondition ($result.history.filters.evaluation_origin -ceq $origin)
        Assert-TestCondition ($result.history.items[0].assessment_view.evaluation_origin -ceq $origin)
    }
}

Invoke-TestCase -Name 'inclusive_date_bounds_keep_both_endpoints_and_exclude_adjacent_ticks' -Body {
    $source = Get-TestReadResult -Records @(
        (Get-TestRecord -Number 1 -Timestamp '2026-11-29T09:59:59.9999999Z'),
        (Get-TestRecord -Number 2 -Timestamp '2026-11-29T10:00:00.0000000+00:00'),
        (Get-TestRecord -Number 3 -Timestamp '2026-11-29T10:00:01Z'),
        (Get-TestRecord -Number 4 -Timestamp '2026-11-29T10:00:01.0000001Z')
    )
    $result = Invoke-TestHistory -ReadResult $source -Options @{
        FromUtc = '2026-11-29T10:00:00Z'; ToUtc = '2026-11-29T10:00:01.000+00:00'
    }
    Assert-TestHistoryBoundary -Result $result
    Assert-TestIdOrder -Result $result -Numbers @(3, 2)
    Assert-TestCondition ($result.history.total_count -eq 4 -and $result.history.matched_count -eq 2)
    $exact = Invoke-TestHistory -ReadResult $source -Options @{
        FromUtc = '2026-11-29T10:00:01Z'; ToUtc = '2026-11-29T10:00:01+00:00'
    }
    Assert-TestIdOrder -Result $exact -Numbers @(3)
}

Invoke-TestCase -Name 'open_ended_date_filters_and_combined_filters_are_intersections' -Body {
    $source = Get-TestReadResult -Records @(
        (Get-TestRecord -Number 1 -Timestamp '2026-11-28T23:59:59Z' -Status 'DETECTED'),
        (Get-TestRecord -Number 2 -Timestamp '2026-11-29T00:00:00Z' -Status 'DETECTED' -Origin 'MANAGED_EXECUTION'),
        (Get-TestRecord -Number 3 -Timestamp '2026-11-29T00:00:01Z' -Status 'NO_DETECTION' -Origin 'MANAGED_EXECUTION'),
        (Get-TestRecord -Number 4 -Timestamp '2026-11-29T00:00:02Z' -Status 'DETECTED' -Origin 'MANAGED_EXECUTION')
    )
    Assert-TestIdOrder -Result (Invoke-TestHistory -ReadResult $source -Options @{ FromUtc = '2026-11-29T00:00:00Z' }) -Numbers @(4, 3, 2)
    Assert-TestIdOrder -Result (Invoke-TestHistory -ReadResult $source -Options @{ ToUtc = '2026-11-29T00:00:00Z' }) -Numbers @(2, 1)
    $combined = Invoke-TestHistory -ReadResult $source -Options @{
        AssessmentStatus = 'DETECTED'; EvaluationOrigin = 'MANAGED_EXECUTION'
        FromUtc = '2026-11-29T00:00:00Z'; ToUtc = '2026-11-29T00:00:01Z'
    }
    Assert-TestHistoryBoundary -Result $combined
    Assert-TestIdOrder -Result $combined -Numbers @(2)
}

Invoke-TestCase -Name 'no_match_retains_source_count_and_differs_from_empty' -Body {
    $source = Get-TestReadResult -Records @((Get-TestRecord))
    $result = Invoke-TestHistory -ReadResult $source -Options @{ AssessmentStatus = 'DETECTED' }
    Assert-TestHistoryBoundary -Result $result
    Assert-TestCondition ($result.status -ceq 'NO_MATCH')
    Assert-TestCondition ($result.history.total_count -eq 1 -and $result.history.matched_count -eq 0)
    $empty = Invoke-TestHistory -ReadResult (Get-TestReadResult) -Options @{ AssessmentStatus = 'DETECTED' }
    Assert-TestCondition ($empty.status -ceq 'EMPTY')
}

Invoke-TestCase -Name 'limit_is_applied_after_filter_and_sort_with_separate_counts' -Body {
    $source = Get-TestReadResult -Records @(
        (Get-TestRecord -Number 1 -Timestamp '2026-11-29T01:00:00Z' -Status 'DETECTED'),
        (Get-TestRecord -Number 2 -Timestamp '2026-11-29T02:00:00Z'),
        (Get-TestRecord -Number 3 -Timestamp '2026-11-29T03:00:00Z' -Status 'DETECTED')
    )
    $result = Invoke-TestHistory -ReadResult $source -Options @{ AssessmentStatus = 'DETECTED'; Limit = 1 }
    Assert-TestHistoryBoundary -Result $result
    Assert-TestIdOrder -Result $result -Numbers @(3)
    Assert-TestCondition ($result.history.total_count -eq 3 -and $result.history.matched_count -eq 2)
    Assert-TestCondition ($result.history.returned_count -eq 1 -and $result.history.limit -eq 1 -and $result.history.has_more)
    $exact = Invoke-TestHistory -ReadResult $source -Options @{ AssessmentStatus = 'DETECTED'; Limit = [long]2 }
    Assert-TestCondition ($exact.history.returned_count -eq 2 -and -not $exact.history.has_more)
}

Invoke-TestCase -Name 'default_and_maximum_limits_report_remaining_records' -Body {
    $records = @(for ($i = 1; $i -le 201; $i++) { Get-TestRecord -Number $i })
    $source = Get-TestReadResult -Records $records
    $default = Invoke-TestHistory -ReadResult $source
    Assert-TestHistoryBoundary -Result $default
    Assert-TestCondition ($default.history.total_count -eq 201 -and $default.history.matched_count -eq 201)
    Assert-TestCondition ($default.history.returned_count -eq 50 -and $default.history.has_more)
    $maximum = Invoke-TestHistory -ReadResult $source -Options @{ Limit = 200 }
    Assert-TestHistoryBoundary -Result $maximum
    Assert-TestCondition ($maximum.history.returned_count -eq 200 -and $maximum.history.has_more)
    Assert-TestCondition ($maximum.history.items[199].assessment_view.assessment_id -ceq (Get-TestId -Number 200))
}

Invoke-TestCase -Name 'read_failure_with_zero_count_is_never_empty_or_not_found' -Body {
    $failure = Get-TestReadResult
    $failure.success = $false
    $failure.status = 'STORE_LOCK_MISSING'
    Assert-TestRejectedReadResult -ReadResult $failure -Status 'READ_FAILED'
    Assert-TestRejectedReadResult -ReadResult ([pscustomobject]@{
        success = $false; status = 'INVALID_ASSESSMENT_ID'; records = @()
    }) -Status 'READ_FAILED'
}

Invoke-TestCase -Name 'failed_source_does_not_echo_or_trust_embedded_records' -Body {
    $failure = [pscustomobject]@{
        success = $false; status = $syntheticCanary; record_count = $syntheticCanary
        records = @([pscustomobject]@{ body = $syntheticCanary }); content_included = $true
    }
    Assert-TestRejectedReadResult -ReadResult $failure -Status 'READ_FAILED'
}

Invoke-TestCase -Name 'id_scoped_source_is_not_misrepresented_as_a_complete_snapshot' -Body {
    foreach ($status in @('RECORD_FOUND', 'RECORD_NOT_FOUND')) {
        $source = Get-TestReadResult
        $source.status = $status
        Assert-TestRejectedReadResult -ReadResult $source -Status 'SOURCE_SCOPE_UNSUPPORTED'
    }
}

Invoke-TestCase -Name 'missing_null_json_and_non_plain_source_fail_without_prompting' -Body {
    $missing = @(& $historyCommand *>&1)
    Assert-TestCondition ($missing.Count -eq 1)
    Assert-TestResult -Result $missing[0] -Payload 'history'
    Assert-TestCondition ($missing[0].status -ceq 'INVALID_READ_RESULT')
    Assert-TestRejectedReadResult -ReadResult $null -Status 'INVALID_READ_RESULT'
    Assert-TestRejectedReadResult -ReadResult '{}' -Status 'INVALID_READ_RESULT'
    Assert-TestRejectedReadResult -ReadResult @{ success = $true; status = 'RECORDS_READ' } -Status 'INVALID_READ_RESULT'
}

Invoke-TestCase -Name 'source_shape_status_and_boolean_are_strict' -Body {
    $source = Get-TestReadResult
    $source | Add-Member -MemberType NoteProperty -Name body -Value $syntheticCanary
    Assert-TestRejectedReadResult -ReadResult $source -Status 'INVALID_READ_RESULT'
    $source = Get-TestReadResult
    $source.PSObject.Properties.Remove('records')
    Assert-TestRejectedReadResult -ReadResult $source -Status 'INVALID_READ_RESULT'
    $source = Get-TestReadResult
    $source.success = 'true'
    Assert-TestRejectedReadResult -ReadResult $source -Status 'INVALID_READ_RESULT'
    foreach ($status in @('records_read', 'SAVED', $syntheticCanary, 1)) {
        $source = Get-TestReadResult
        $source.status = $status
        Assert-TestRejectedReadResult -ReadResult $source -Status 'INVALID_READ_RESULT'
    }
}

Invoke-TestCase -Name 'record_count_array_shape_and_content_flag_are_validated' -Body {
    foreach ($count in @(-1, 1, '0', $true, 0.0)) {
        $source = Get-TestReadResult
        $source.record_count = $count
        Assert-TestRejectedReadResult -ReadResult $source -Status 'INVALID_READ_RESULT'
    }
    foreach ($flag in @($true, 'false', 0)) {
        $source = Get-TestReadResult
        $source.content_included = $flag
        Assert-TestRejectedReadResult -ReadResult $source -Status 'INVALID_READ_RESULT'
    }
    $source = Get-TestReadResult
    $source.records = $null
    Assert-TestRejectedReadResult -ReadResult $source -Status 'INVALID_READ_RESULT'
    $source = Get-TestReadResult -Records @((Get-TestRecord))
    $source.records = $source.records[0]
    Assert-TestRejectedReadResult -ReadResult $source -Status 'INVALID_READ_RESULT'
    $source = Get-TestReadResult
    $source.records = [Array]::CreateInstance([object], 0, 0)
    Assert-TestRejectedReadResult -ReadResult $source -Status 'INVALID_READ_RESULT'
    $source = Get-TestReadResult -Records @((Get-TestRecord))
    $source.record_count = [long]1
    Assert-TestHistoryBoundary -Result (Invoke-TestHistory -ReadResult $source)
}

Invoke-TestCase -Name 'invalid_state_origin_and_limit_filters_are_fixed_failures' -Body {
    $source = Get-TestReadResult -Records @((Get-TestRecord))
    $options = @(
        @{ AssessmentStatus = '' }, @{ AssessmentStatus = 'detected' },
        @{ AssessmentStatus = @('DETECTED', 'NO_DETECTION') },
        @{ AssessmentStatus = $syntheticCanary }, @{ EvaluationOrigin = '' },
        @{ EvaluationOrigin = 'synthetic_test' }, @{ EvaluationOrigin = 1 },
        @{ Limit = 0 }, @{ Limit = 201 }, @{ Limit = -1 },
        @{ Limit = '50' }, @{ Limit = $true }, @{ Limit = 50.0 }, @{ Limit = $null }
    )
    foreach ($option in $options) {
        $result = Invoke-TestHistory -ReadResult $source -Options $option
        Assert-TestCondition (-not $result.success -and $result.status -ceq 'INVALID_FILTER')
    }
}

Invoke-TestCase -Name 'invalid_dates_offsets_and_inverted_ranges_are_rejected' -Body {
    $source = Get-TestReadResult -Records @((Get-TestRecord))
    foreach ($value in @('', '2026-11-29', '2026-11-29T00:00:00', '2026-11-29T09:00:00+09:00',
        '2026-02-30T00:00:00Z', '2026-11-29T00:00:00.12345678Z', $syntheticCanary,
        ([DateTime]'2026-11-29T00:00:00Z'))) {
        foreach ($name in @('FromUtc', 'ToUtc')) {
            $option = @{}; $option[$name] = $value
            $result = Invoke-TestHistory -ReadResult $source -Options $option
            Assert-TestCondition ($result.status -ceq 'INVALID_FILTER')
        }
    }
    $inverted = Invoke-TestHistory -ReadResult $source -Options @{
        FromUtc = '2026-11-29T00:00:00.0000001Z'; ToUtc = '2026-11-29T00:00:00Z'
    }
    Assert-TestCondition ($inverted.status -ceq 'INVALID_FILTER')
}

Invoke-TestCase -Name 'duplicate_ids_fail_even_when_not_selected_or_visible' -Body {
    $source = Get-TestReadResult -Records @(
        (Get-TestRecord -Number 1 -Status 'DETECTED'),
        (Get-TestRecord -Number 2 -Timestamp '2026-11-28T00:00:00Z'),
        (Get-TestRecord -Number 2 -Timestamp '2026-11-27T00:00:00Z')
    )
    $result = Invoke-TestHistory -ReadResult $source -Options @{ Limit = 1; AssessmentStatus = 'DETECTED' }
    Assert-TestCondition ($result.status -ceq 'DUPLICATE_ASSESSMENT_ID')
    $detail = Invoke-TestDetail -ReadResult $source -AssessmentId (Get-TestId -Number 1)
    Assert-TestCondition ($detail.status -ceq 'DUPLICATE_ASSESSMENT_ID')
}

Invoke-TestCase -Name 'unsupported_record_beyond_limit_or_filter_is_not_silently_dropped' -Body {
    $bad = Get-TestRecord -Number 2 -Timestamp '2026-11-28T00:00:00Z'
    $bad.schema_version = 2
    $source = Get-TestReadResult -Records @((Get-TestRecord -Status 'DETECTED'), $bad)
    $result = Invoke-TestHistory -ReadResult $source -Options @{ Limit = 1; AssessmentStatus = 'DETECTED' }
    Assert-TestCondition ($result.status -ceq 'UNSUPPORTED_SCHEMA' -and $null -eq $result.history)
    Assert-TestCondition ((Invoke-TestDetail -ReadResult $source).status -ceq 'UNSUPPORTED_SCHEMA')
}

Invoke-TestCase -Name 'invalid_records_and_unsupported_rulesets_keep_distinct_failures' -Body {
    $bad = Get-TestRecord
    $bad | Add-Member -MemberType NoteProperty -Name body -Value $syntheticCanary
    Assert-TestRejectedReadResult -ReadResult (Get-TestReadResult -Records @($bad)) -Status 'INVALID_RECORD'
    $bad = Get-TestRecord
    $bad.ruleset_version = $syntheticCanary
    Assert-TestRejectedReadResult -ReadResult (Get-TestReadResult -Records @($bad)) -Status 'UNSUPPORTED_RULESET'
    $bad = Get-TestRecord
    $bad.assessment_status = $syntheticCanary
    Assert-TestRejectedReadResult -ReadResult (Get-TestReadResult -Records @($bad)) -Status 'UNSUPPORTED_VALUE'
    $bad = Get-TestRecord
    $bad.record_type = $syntheticCanary
    Assert-TestRejectedReadResult -ReadResult (Get-TestReadResult -Records @($bad)) -Status 'UNSUPPORTED_RECORD'
}

Invoke-TestCase -Name 'detail_retains_partial_reason_findings_and_japanese_check_points' -Body {
    $record = Get-TestRecord -Status 'DETECTED'
    $record.assessment_reason_code = 'PARTIAL_UNASSESSABLE'
    $record.findings = @((Get-TestFinding -Number '003'), (Get-TestFinding))
    $source = Get-TestReadResult -Records @($record)
    $list = Invoke-TestHistory -ReadResult $source
    Assert-TestHistoryBoundary -Result $list
    $result = Invoke-TestDetail -ReadResult $source
    Assert-TestCondition ($result.success -and $result.status -ceq 'DETAIL_FOUND')
    $value = $result.detail
    Assert-TestCondition ($value.record_type -ceq 'AssessmentExplanation' -and $value.locale -ceq 'ja-JP')
    Assert-TestViewBoundary -View $value.assessment_view
    Assert-TestCondition ($value.reason.code -ceq 'PARTIAL_UNASSESSABLE')
    Assert-TestCondition ($value.findings.Count -eq 2)
    Assert-TestCondition ($value.findings[0].rule_id -ceq 'SG-CMD-003' -and $value.findings[1].rule_id -ceq 'SG-CMD-001')
    Assert-TestJapaneseText -Value $value.status_description
    Assert-TestJapaneseText -Value $value.reason.description
    Assert-TestCondition ($value.check_points.Count -gt 0 -and $value.reason.check_points.Count -gt 0)
    foreach ($point in $value.check_points) { Assert-TestJapaneseText -Value $point }
    foreach ($finding in $value.findings) {
        Assert-TestJapaneseText -Value $finding.title
        Assert-TestJapaneseText -Value $finding.description
        Assert-TestCondition ($finding.check_points.Count -gt 0)
    }
    foreach ($name in @('policy', 'approval', 'execution', 'source_authenticity')) {
        Assert-TestJapaneseText -Value $value.boundaries.$name
    }
    Assert-TestCondition ($list.history.items[0].reason_label -ceq $value.reason.label)
    Assert-TestCondition ($list.history.items[0].finding_titles[0] -ceq $value.findings[0].title)
}

Invoke-TestCase -Name 'detail_lookup_uses_full_snapshot_and_not_previous_list_limit' -Body {
    $source = Get-TestReadResult -Records @(
        (Get-TestRecord -Number 1 -Timestamp '2026-11-29T00:00:00Z'),
        (Get-TestRecord -Number 2 -Timestamp '2026-11-29T01:00:00Z')
    )
    $list = Invoke-TestHistory -ReadResult $source -Options @{ Limit = 1 }
    Assert-TestIdOrder -Result $list -Numbers @(2)
    $detail = Invoke-TestDetail -ReadResult $source -AssessmentId (Get-TestId -Number 1)
    Assert-TestCondition ($detail.status -ceq 'DETAIL_FOUND' -and $detail.detail.assessment_view.assessment_id -ceq (Get-TestId -Number 1))
    $missing = Invoke-TestDetail -ReadResult $source -AssessmentId (Get-TestId -Number 3)
    Assert-TestCondition ($missing.success -and $missing.status -ceq 'NOT_FOUND' -and $null -eq $missing.detail)
}

Invoke-TestCase -Name 'invalid_or_missing_detail_id_never_prompts_or_looks_like_not_found' -Body {
    $source = Get-TestReadResult
    foreach ($id in @($null, '', '1', ('A' * 32), $syntheticCanary, 1)) {
        $result = Invoke-TestDetail -ReadResult $source -AssessmentId $id
        Assert-TestCondition ($result.status -ceq 'INVALID_ASSESSMENT_ID')
    }
    $missing = @(& $detailCommand -ReadResult $source *>&1)
    Assert-TestCondition ($missing.Count -eq 1)
    Assert-TestResult -Result $missing[0] -Payload 'detail'
    Assert-TestCondition ($missing[0].status -ceq 'INVALID_ASSESSMENT_ID')
}

Invoke-TestCase -Name 'inputs_are_unchanged_and_later_source_edits_do_not_change_output' -Body {
    $record = Get-TestRecord -Status 'DETECTED'
    $source = Get-TestReadResult -Records @($record)
    $before = $source | ConvertTo-Json -Depth 12 -Compress
    $list = Invoke-TestHistory -ReadResult $source
    $detail = Invoke-TestDetail -ReadResult $source
    Assert-TestCondition (($source | ConvertTo-Json -Depth 12 -Compress) -ceq $before)
    $listBefore = $list | ConvertTo-Json -Depth 20 -Compress
    $detailBefore = $detail | ConvertTo-Json -Depth 20 -Compress
    $record.findings[0].reason_code = $syntheticCanary
    $record.assessment_id = Get-TestId -Number 99
    $source.record_count = 99
    Assert-TestCondition (($list | ConvertTo-Json -Depth 20 -Compress) -ceq $listBefore)
    Assert-TestCondition (($detail | ConvertTo-Json -Depth 20 -Compress) -ceq $detailBefore)
}

Invoke-TestCase -Name 'returned_objects_do_not_share_mutable_arrays_or_catalog_text' -Body {
    $record = Get-TestRecord -Status 'DETECTED'
    $record.assessment_reason_code = 'PARTIAL_UNASSESSABLE'
    $source = Get-TestReadResult -Records @($record)
    $list = Invoke-TestHistory -ReadResult $source
    $detail = Invoke-TestDetail -ReadResult $source
    $secondList = Invoke-TestHistory -ReadResult $source
    $secondDetail = Invoke-TestDetail -ReadResult $source
    $beforeList = $secondList | ConvertTo-Json -Depth 20 -Compress
    $beforeDetail = $secondDetail | ConvertTo-Json -Depth 20 -Compress
    $list.history.filters.assessment_status = $syntheticCanary
    $list.history.items[0].finding_titles[0] = $syntheticCanary
    $list.history.items[0].assessment_view.findings[0].reason_code = $syntheticCanary
    $detail.detail.reason.check_points[0] = $syntheticCanary
    $detail.detail.findings[0].title = $syntheticCanary
    $detail.detail.assessment_view.assessment_status = $syntheticCanary
    Assert-TestCondition (($secondList | ConvertTo-Json -Depth 20 -Compress) -ceq $beforeList)
    Assert-TestCondition (($secondDetail | ConvertTo-Json -Depth 20 -Compress) -ceq $beforeDetail)
    Assert-TestCondition (((Invoke-TestHistory -ReadResult $source) | ConvertTo-Json -Depth 20 -Compress) -ceq $beforeList)
    Assert-TestCondition (((Invoke-TestDetail -ReadResult $source) | ConvertTo-Json -Depth 20 -Compress) -ceq $beforeDetail)
    Assert-TestCondition ($record.findings[0].reason_code -ceq 'DOWNLOAD_TO_EXECUTION_FLOW')
}

Invoke-TestCase -Name 'wrapper_and_nested_record_script_properties_are_not_invoked' -Body {
    $script:HistoryGetterCalls = 0
    foreach ($property in @('success', 'records')) {
        $source = Get-TestReadResult
        $source.PSObject.Properties.Remove($property)
        $source | Add-Member -MemberType ScriptProperty -Name $property -Value {
            $script:HistoryGetterCalls++
            throw 'SG_HISTORY_SYNTHETIC_CANARY_NEVER_EMIT_20261129'
        }
        Assert-TestRejectedReadResult -ReadResult $source -Status 'INVALID_READ_RESULT'
    }
    $record = Get-TestRecord
    $record.PSObject.Properties.Remove('assessment_status')
    $record | Add-Member -MemberType ScriptProperty -Name assessment_status -Value {
        $script:HistoryGetterCalls++
        return 'NO_DETECTION'
    }
    Assert-TestRejectedReadResult -ReadResult (Get-TestReadResult -Records @($record)) -Status 'INVALID_RECORD'
    Assert-TestCondition ($script:HistoryGetterCalls -eq 0)
}

Invoke-TestCase -Name 'extended_array_and_string_getters_are_not_used_or_returned' -Body {
    $script:HistoryGetterCalls = 0
    $record = Get-TestRecord
    $source = Get-TestReadResult -Records @($record)
    foreach ($property in @('Rank', 'Length', 'Count')) {
        # Windows PowerShell 5.1 defines Array.Count as a type-level alias of Length that Add-Member -Force cannot replace;
        # skip it there. The overridden Length getter still covers the same read path on 5.1.
        if ($property -ceq 'Count' -and $PSVersionTable.PSVersion.Major -lt 6) { continue }
        Add-Member -InputObject $source.records -MemberType ScriptProperty -Name $property -Value {
            $script:HistoryGetterCalls++
            return 1
        } -Force
    }
    $timestamp = Add-Member -InputObject '2026-11-29T00:00:00Z' -MemberType ScriptProperty -Name Length -Value {
        $script:HistoryGetterCalls++
        return 20
    } -Force -PassThru
    $record.occurred_at_utc = $timestamp
    $id = Add-Member -InputObject (Get-TestId) -MemberType ScriptProperty -Name Length -Value {
        $script:HistoryGetterCalls++
        return 32
    } -Force -PassThru
    $list = Invoke-TestHistory -ReadResult $source -Options @{ FromUtc = $timestamp }
    $detail = Invoke-TestDetail -ReadResult $source -AssessmentId $id
    Assert-TestCondition ($script:HistoryGetterCalls -eq 0)
    Assert-TestHistoryBoundary -Result $list
    Assert-TestCondition ($detail.status -ceq 'DETAIL_FOUND')
    foreach ($value in @($list.history.filters.from_utc, $list.history.items[0].assessment_view.occurred_at_utc)) {
        Assert-TestCondition ($value.PSObject.Properties['Length'].MemberType -ne [System.Management.Automation.PSMemberTypes]::ScriptProperty)
    }
}

Invoke-TestCase -Name 'japanese_output_and_empty_arrays_survive_json_roundtrip' -Body {
    $source = Get-TestReadResult -Records @((Get-TestRecord), (Get-TestRecord -Number 2 -Status 'DETECTED'))
    $result = Invoke-TestHistory -ReadResult $source
    $json = $result | ConvertTo-Json -Depth 20 -Compress
    $options = @{ InputObject = $json; ErrorAction = 'Stop' }
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) { $options.DateKind = 'String' }
    $decoded = ConvertFrom-Json @options
    Assert-TestHistoryBoundary -Result $decoded
    Assert-TestCondition ($decoded.history.items[0].finding_titles -is [array] -and $decoded.history.items[0].finding_titles.Count -eq 0)
    Assert-TestCondition ($decoded.history.items[1].finding_titles[0] -ceq $result.history.items[1].finding_titles[0])
}

Invoke-TestCase -Name 'only_history_list_and_detail_functions_are_exported' -Body {
    $exports = @($historyModule.ExportedFunctions.Keys | Sort-Object)
    Assert-TestCondition ($exports.Count -eq 2)
    Assert-TestCondition ($exports -ccontains 'Get-SumiGuardAssessmentHistory')
    Assert-TestCondition ($exports -ccontains 'Get-SumiGuardAssessmentHistoryDetail')
}

function Invoke-TestResourceFailure {
    param([ValidateSet('MissingDependency', 'MissingCatalog')][string]$Kind)
    $temporaryRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('sumi-guard-history-test-' + [Guid]::NewGuid().ToString('N'))
    $temporaryModule = $null
    try {
        $sourceRoot = Join-Path $temporaryRoot 'src'
        $null = New-Item -ItemType Directory -Path $sourceRoot
        foreach ($name in @('SumiGuard.AssessmentView', 'SumiGuard.AssessmentExplanation', 'SumiGuard.AssessmentHistory')) {
            Copy-Item -LiteralPath (Join-Path (Join-Path $repositoryRoot 'src') $name) -Destination $sourceRoot -Recurse -ErrorAction Stop
        }
        if ($Kind -ceq 'MissingDependency') {
            Remove-Item -LiteralPath (Join-Path $sourceRoot 'SumiGuard.AssessmentExplanation') -Recurse -Force -ErrorAction Stop
        }
        else {
            Remove-Item -LiteralPath (Join-Path $sourceRoot 'SumiGuard.AssessmentExplanation/ja-JP.json') -ErrorAction Stop
        }
        $copyManifest = Join-Path $sourceRoot 'SumiGuard.AssessmentHistory/SumiGuard.AssessmentHistory.psd1'
        $loaded = @(Import-Module -Name $copyManifest -Force -PassThru -Scope Local -ErrorAction Stop *>&1)
        Assert-TestCondition ($loaded.Count -eq 1 -and $loaded[0] -is [System.Management.Automation.PSModuleInfo])
        $temporaryModule = $loaded[0]
        $source = Get-TestReadResult -Records @((Get-TestRecord))
        $expectedStatus = if ($Kind -ceq 'MissingDependency') { 'DEPENDENCY_UNAVAILABLE' } else { 'TEXT_CATALOG_UNAVAILABLE' }
        foreach ($entry in @(
            [pscustomobject]@{ name = 'Get-SumiGuardAssessmentHistory'; payload = 'history'; arguments = @{ ReadResult = $source } },
            [pscustomobject]@{ name = 'Get-SumiGuardAssessmentHistoryDetail'; payload = 'detail'; arguments = @{ ReadResult = $source; AssessmentId = (Get-TestId) } }
        )) {
            $command = $temporaryModule.ExportedCommands[$entry.name]
            $arguments = $entry.arguments
            $captured = @(& $command @arguments *>&1)
            Assert-TestCondition ($captured.Count -eq 1)
            Assert-TestResult -Result $captured[0] -Payload $entry.payload
            Assert-TestCondition ($captured[0].status -ceq $expectedStatus)
        }
    }
    finally {
        if ($null -ne $temporaryModule) { Remove-Module -ModuleInfo $temporaryModule -Force -ErrorAction Stop }
        if (Test-Path -LiteralPath $temporaryRoot) { Remove-Item -LiteralPath $temporaryRoot -Recurse -Force -ErrorAction Stop }
    }
}

Invoke-TestCase -Name 'missing_dependency_is_a_fixed_failure_without_path_output' -Body {
    Invoke-TestResourceFailure -Kind 'MissingDependency'
}

Invoke-TestCase -Name 'unavailable_explanation_text_is_not_a_successful_nonempty_history' -Body {
    Invoke-TestResourceFailure -Kind 'MissingCatalog'
}

$failed = @($results | Where-Object { -not $_.passed } | Select-Object -ExpandProperty name)
$summary = [pscustomobject][ordered]@{
    suite = 'assessment-history-synthetic'
    success = ($failed.Count -eq 0)
    test_count = $results.Count
    passed_count = $results.Count - $failed.Count
    failed_cases = $failed
    results = $results.ToArray()
    host_hook_invoked = $false
    store_used = $false
    windows_operator_verification_performed = $false
}
$summary | ConvertTo-Json -Depth 6
if ($failed.Count -gt 0) { exit 1 }
exit 0
