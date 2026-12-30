[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$manifest = Join-Path $repositoryRoot 'src/SumiGuard.AssessmentView/SumiGuard.AssessmentView.psd1'
Import-Module -Name $manifest -Force -ErrorAction Stop

$results = New-Object System.Collections.Generic.List[object]
$syntheticCanary = 'SG_VIEW_SYNTHETIC_CANARY_NEVER_EMIT_20261129'
$script:AssessmentViewGetterCalls = 0

function Assert-TestCondition {
    param([Parameter(Mandatory = $true)][bool]$Condition)

    if (-not $Condition) {
        throw [System.InvalidOperationException]::new('ASSERTION_FAILED')
    }
}

function Get-TestFinding {
    param([ValidateSet('001', '002', '003')][string]$Number = '001')

    $reason = switch ($Number) {
        '001' { 'DOWNLOAD_TO_EXECUTION_FLOW' }
        '002' { 'SECURITY_CONTROL_DISABLE_MUTATION' }
        '003' { 'PERSISTENCE_REGISTRATION_MUTATION' }
    }
    return [pscustomobject][ordered]@{
        rule_id = 'SG-CMD-' + $Number
        rule_version = '1.0.0'
        severity = if ($Number -ceq '003') { 'MEDIUM' } else { 'HIGH' }
        reason_code = $reason
    }
}

function Get-TestAssessmentRecord {
    return [pscustomobject][ordered]@{
        schema_version = 1
        assessment_id = '11111111111111111111111111111111'
        record_type = 'ExecutionSafetyAssessment'
        execution_id = $null
        occurred_at_utc = '2026-11-29T00:00:00.0000000Z'
        assessment_status = 'NO_DETECTION'
        assessment_reason_code = $null
        assessment_scope = 'WINDOWS_POWERSHELL_COMMAND_V1'
        evaluation_origin = 'SYNTHETIC_TEST'
        ruleset_version = 'sumi-guard-command-rules/1.0.0'
        findings = @()
        content_included = $false
        source_excerpt_included = $false
    }
}

function Invoke-TestConversion {
    param([AllowNull()]$Record)

    # Capture every PowerShell stream. Unexpected output is a test failure,
    # and neither captured payloads nor exception messages reach the summary.
    $captured = @(ConvertTo-SumiGuardAssessmentView -AssessmentRecord $Record *>&1)
    Assert-TestCondition ($captured.Count -eq 1)
    $result = $captured[0]
    Assert-TestCondition ($result -is [pscustomobject])
    $names = @($result.PSObject.Properties.Name)
    Assert-TestCondition ($names.Count -eq 3)
    foreach ($name in @('success', 'status', 'view')) {
        Assert-TestCondition ($names -ccontains $name)
    }
    Assert-TestCondition ($result.success -is [bool])
    Assert-TestCondition ($result.status -is [string])
    Assert-TestCondition ($result.status -cin @(
        'CONVERTED', 'INVALID_RECORD', 'UNSUPPORTED_SCHEMA',
        'UNSUPPORTED_RECORD', 'UNSUPPORTED_RULESET', 'UNSUPPORTED_VALUE',
        'CONVERSION_FAILED'))
    $wire = $result | ConvertTo-Json -Depth 12 -Compress
    Assert-TestCondition (-not $wire.Contains($syntheticCanary))
    return $result
}

function Assert-TestRejected {
    param([AllowNull()]$Record)

    $result = Invoke-TestConversion -Record $Record
    Assert-TestCondition (-not $result.success)
    Assert-TestCondition ($result.status -cne 'CONVERTED')
    Assert-TestCondition ($null -eq $result.view)
}

function Assert-TestViewBoundary {
    param([Parameter(Mandatory = $true)]$Result)

    Assert-TestCondition $Result.success
    Assert-TestCondition ($Result.status -ceq 'CONVERTED')
    $view = $Result.view
    Assert-TestCondition ($view -is [pscustomobject])
    $expected = @(
        'schema_version', 'record_type', 'source_record_type',
        'assessment_id', 'execution_id', 'occurred_at_utc',
        'assessment_status', 'assessment_reason_code', 'assessment_scope',
        'evaluation_origin', 'ruleset_version', 'findings',
        'policy_status', 'approval_status', 'execution_status',
        'source_authenticity', 'display_only', 'content_included',
        'source_excerpt_included')
    $names = @($view.PSObject.Properties.Name)
    Assert-TestCondition ($names.Count -eq $expected.Count)
    foreach ($name in $expected) {
        Assert-TestCondition ($names -ccontains $name)
    }
    Assert-TestCondition ($view.schema_version -eq 1)
    Assert-TestCondition ($view.record_type -ceq 'AssessmentView')
    Assert-TestCondition ($view.source_record_type -ceq 'ExecutionSafetyAssessment')
    Assert-TestCondition ($view.policy_status -ceq 'NOT_EVALUATED')
    Assert-TestCondition ($view.approval_status -ceq 'NOT_OBSERVED')
    Assert-TestCondition ($view.execution_status -ceq 'NOT_OBSERVED')
    Assert-TestCondition ($view.source_authenticity -ceq 'NOT_VERIFIED')
    Assert-TestCondition ($view.display_only -is [bool] -and $view.display_only)
    Assert-TestCondition ($view.content_included -is [bool] -and -not $view.content_included)
    Assert-TestCondition ($view.source_excerpt_included -is [bool] -and -not $view.source_excerpt_included)
    Assert-TestCondition ($view.findings -is [array])
    foreach ($forbidden in @('verdict', 'allow', 'deny', 'command_executed', 'input_summary', 'body_sha256')) {
        Assert-TestCondition ($names -cnotcontains $forbidden)
    }
}

function Invoke-TestCase {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )

    $passed = $false
    try {
        $null = & $Body
        $passed = $true
    }
    catch {
        # Only the fixed case name is reported. A failing input, stream or
        # exception may itself contain the privacy canary.
        $passed = $false
    }
    $results.Add([pscustomobject][ordered]@{
        name = $Name
        passed = $passed
    })
}

Invoke-TestCase -Name 'no_detection_is_not_permission_or_execution_evidence' -Body {
    $record = Get-TestAssessmentRecord
    $result = Invoke-TestConversion -Record $record
    Assert-TestViewBoundary -Result $result
    Assert-TestCondition ($result.view.assessment_status -ceq 'NO_DETECTION')
    Assert-TestCondition ($null -eq $result.view.assessment_reason_code)
    Assert-TestCondition ($null -eq $result.view.execution_id)
    Assert-TestCondition ($result.view.assessment_id -ceq $record.assessment_id)
    Assert-TestCondition ($result.view.occurred_at_utc -ceq $record.occurred_at_utc)
    Assert-TestCondition ($result.view.findings.Count -eq 0)
}

Invoke-TestCase -Name 'detections_preserve_all_known_rules_without_a_deny' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.findings = @((Get-TestFinding -Number '001'), (Get-TestFinding -Number '002'), (Get-TestFinding -Number '003'))
    $result = Invoke-TestConversion -Record $record
    Assert-TestViewBoundary -Result $result
    Assert-TestCondition ($result.view.assessment_status -ceq 'DETECTED')
    Assert-TestCondition ($result.view.findings.Count -eq 3)
    for ($i = 0; $i -lt 3; $i++) {
        $actual = $result.view.findings[$i] | ConvertTo-Json -Compress
        $expected = $record.findings[$i] | ConvertTo-Json -Compress
        Assert-TestCondition ($actual -ceq $expected)
    }
}

Invoke-TestCase -Name 'partial_unassessable_detection_remains_partial' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.assessment_reason_code = 'PARTIAL_UNASSESSABLE'
    $record.findings = @((Get-TestFinding))
    $result = Invoke-TestConversion -Record $record
    Assert-TestViewBoundary -Result $result
    Assert-TestCondition ($result.view.assessment_reason_code -ceq 'PARTIAL_UNASSESSABLE')
}

Invoke-TestCase -Name 'unassessable_reasons_are_not_no_detection' -Body {
    foreach ($reason in @('CONTENT_UNAVAILABLE', 'UNSUPPORTED_LANGUAGE', 'PARSE_INCOMPLETE',
        'DYNAMIC_COMMAND_TARGET', 'ENCODED_PAYLOAD_NOT_INSPECTED', 'NOT_EVALUATED_AT_CAPTURE')) {
        $record = Get-TestAssessmentRecord
        $record.assessment_status = 'UNASSESSABLE'
        $record.assessment_reason_code = $reason
        $result = Invoke-TestConversion -Record $record
        Assert-TestViewBoundary -Result $result
        Assert-TestCondition ($result.view.assessment_status -ceq 'UNASSESSABLE')
        Assert-TestCondition ($result.view.assessment_reason_code -ceq $reason)
    }
}

Invoke-TestCase -Name 'evaluation_failure_is_preserved' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'EVALUATION_FAILED'
    $record.assessment_reason_code = 'RULE_ENGINE_ERROR'
    $result = Invoke-TestConversion -Record $record
    Assert-TestViewBoundary -Result $result
    Assert-TestCondition ($result.view.assessment_status -ceq 'EVALUATION_FAILED')
    Assert-TestCondition ($result.view.assessment_reason_code -ceq 'RULE_ENGINE_ERROR')
}

Invoke-TestCase -Name 'recording_allow_is_not_an_assessment' -Body {
    $decisionManifest = Join-Path $repositoryRoot 'src/SumiGuard.EnforcementDecision/SumiGuard.EnforcementDecision.psd1'
    Import-Module -Name $decisionManifest -Force -ErrorAction Stop
    $decision = Get-SumiGuardRecordingDecision
    Assert-TestCondition ($decision.decision -ceq 'ALLOW')
    Assert-TestCondition ($decision.reason_code -ceq 'MONITOR_ONLY')
    Assert-TestRejected -Record $decision
}

Invoke-TestCase -Name 'input_is_unchanged' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.findings = @((Get-TestFinding))
    $before = $record | ConvertTo-Json -Depth 8 -Compress
    $result = Invoke-TestConversion -Record $record
    Assert-TestViewBoundary -Result $result
    $after = $record | ConvertTo-Json -Depth 8 -Compress
    Assert-TestCondition ($before -ceq $after)
}

Invoke-TestCase -Name 'output_findings_are_deep_independent' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.findings = @((Get-TestFinding))
    $first = Invoke-TestConversion -Record $record
    $second = Invoke-TestConversion -Record $record
    Assert-TestViewBoundary -Result $first
    Assert-TestViewBoundary -Result $second
    $first.view.findings[0].severity = 'CHANGED_IN_TEST'
    Assert-TestCondition ($record.findings[0].severity -ceq 'HIGH')
    Assert-TestCondition ($second.view.findings[0].severity -ceq 'HIGH')
    $first.view.findings[0] = Get-TestFinding -Number '003'
    Assert-TestCondition ($record.findings[0].rule_id -ceq 'SG-CMD-001')
    Assert-TestCondition ($second.view.findings[0].rule_id -ceq 'SG-CMD-001')
}

Invoke-TestCase -Name 'json_roundtrip_accepts_int64_and_preserves_utc_text' -Body {
    $record = Get-TestAssessmentRecord
    $record.schema_version = [long]1
    $record.occurred_at_utc = '2026-11-29T00:00:00+00:00'
    $json = $record | ConvertTo-Json -Depth 8 -Compress
    $parameters = @{}
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) {
        # PowerShell 7.5+ otherwise changes ISO strings into DateTime objects.
        $parameters['DateKind'] = 'String'
    }
    $decoded = $json | ConvertFrom-Json @parameters
    $result = Invoke-TestConversion -Record $decoded
    Assert-TestViewBoundary -Result $result
    Assert-TestCondition ($result.view.occurred_at_utc -ceq $record.occurred_at_utc)
}

Invoke-TestCase -Name 'unsupported_schema_is_not_success' -Body {
    foreach ($version in @(0, 2, [long]2147483648)) {
        $record = Get-TestAssessmentRecord
        $record.schema_version = $version
        Assert-TestRejected -Record $record
    }
}

Invoke-TestCase -Name 'schema_types_are_not_coerced' -Body {
    foreach ($version in @('1', $true, [double]1, $null)) {
        $record = Get-TestAssessmentRecord
        $record.schema_version = $version
        Assert-TestRejected -Record $record
    }
}

Invoke-TestCase -Name 'every_required_property_is_required' -Body {
    $names = @((Get-TestAssessmentRecord).PSObject.Properties.Name)
    foreach ($name in $names) {
        $record = Get-TestAssessmentRecord
        $record.PSObject.Properties.Remove($name)
        Assert-TestRejected -Record $record
    }
}

Invoke-TestCase -Name 'extra_body_and_approval_properties_are_not_emitted' -Body {
    foreach ($name in @('body', 'input_summary', 'approval_status', 'verdict')) {
        $record = Get-TestAssessmentRecord
        $record | Add-Member -MemberType NoteProperty -Name $name -Value $syntheticCanary
        Assert-TestRejected -Record $record
    }
}

Invoke-TestCase -Name 'record_type_and_property_case_are_exact' -Body {
    foreach ($kind in @('ExecutionIntentRecorded', 'executionsafetyassessment', $syntheticCanary)) {
        $record = Get-TestAssessmentRecord
        $record.record_type = $kind
        Assert-TestRejected -Record $record
    }
    $record = Get-TestAssessmentRecord
    $record.PSObject.Properties.Remove('assessment_id')
    $record | Add-Member -MemberType NoteProperty -Name 'Assessment_Id' -Value '11111111111111111111111111111111'
    Assert-TestRejected -Record $record
}

Invoke-TestCase -Name 'unknown_status_cannot_become_allow' -Body {
    foreach ($state in @('ALLOW', 'allow', 'SAFE', 'no_detection', $syntheticCanary)) {
        $record = Get-TestAssessmentRecord
        $record.assessment_status = $state
        Assert-TestRejected -Record $record
    }
}

Invoke-TestCase -Name 'unknown_ruleset_is_not_relabelled' -Body {
    foreach ($version in @('sumi-guard-command-rules/2.0.0', $syntheticCanary, $null)) {
        $record = Get-TestAssessmentRecord
        $record.ruleset_version = $version
        Assert-TestRejected -Record $record
    }
}

Invoke-TestCase -Name 'scope_and_origin_must_be_known' -Body {
    foreach ($name in @('assessment_scope', 'evaluation_origin')) {
        foreach ($value in @('UNKNOWN', $syntheticCanary, $null)) {
            $record = Get-TestAssessmentRecord
            $record.$name = $value
            Assert-TestRejected -Record $record
        }
    }
    $record = Get-TestAssessmentRecord
    $record.assessment_scope = 'POWERSHELL_COMMAND_V1'
    $result = Invoke-TestConversion -Record $record
    Assert-TestViewBoundary -Result $result
    Assert-TestCondition ($result.view.assessment_scope -ceq 'POWERSHELL_COMMAND_V1')
}

Invoke-TestCase -Name 'status_reason_combinations_are_checked' -Body {
    foreach ($pair in @(
        @('NO_DETECTION', 'RULE_ENGINE_ERROR'),
        @('NO_DETECTION', ''),
        @('UNASSESSABLE', $null),
        @('UNASSESSABLE', 'RULE_ENGINE_ERROR'),
        @('EVALUATION_FAILED', 'PARSE_INCOMPLETE'),
        @('EVALUATION_FAILED', $null))) {
        $record = Get-TestAssessmentRecord
        $record.assessment_status = $pair[0]
        $record.assessment_reason_code = $pair[1]
        Assert-TestRejected -Record $record
    }
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.findings = @((Get-TestFinding))
    $record.assessment_reason_code = $syntheticCanary
    Assert-TestRejected -Record $record
}

Invoke-TestCase -Name 'privacy_flags_require_boolean_false' -Body {
    foreach ($name in @('content_included', 'source_excerpt_included')) {
        foreach ($value in @('false', 0, $true, $null)) {
            $record = Get-TestAssessmentRecord
            $record.$name = $value
            Assert-TestRejected -Record $record
        }
    }
}

Invoke-TestCase -Name 'identifiers_reject_case_length_and_trailing_newline' -Body {
    foreach ($value in @('ABCDEF0123456789ABCDEF0123456789', 'short',
        "11111111111111111111111111111111`n", $syntheticCanary, $null)) {
        $record = Get-TestAssessmentRecord
        $record.assessment_id = $value
        Assert-TestRejected -Record $record
        $record = Get-TestAssessmentRecord
        $record.evaluation_origin = 'CLAUDE_PRETOOLUSE_HOOK'
        $record.execution_id = $value
        Assert-TestRejected -Record $record
    }
}

Invoke-TestCase -Name 'timestamps_must_be_real_utc_strings' -Body {
    foreach ($value in @('2026-02-30T00:00:00Z', '2026-11-29T09:00:00+09:00',
        '2026-11-29T00:00:00', '2026-11-29T00:00:00.12345678Z',
        "2026-11-29T00:00:00Z`n", [datetime]'2026-11-29', $null)) {
        $record = Get-TestAssessmentRecord
        $record.occurred_at_utc = $value
        Assert-TestRejected -Record $record
    }
}

Invoke-TestCase -Name 'origin_execution_link_cannot_be_fabricated_or_lost' -Body {
    $record = Get-TestAssessmentRecord
    $record.execution_id = '22222222222222222222222222222222'
    Assert-TestRejected -Record $record
    foreach ($origin in @('MANAGED_EXECUTION', 'CODEX_PRETOOLUSE_HOOK', 'CLAUDE_PRETOOLUSE_HOOK')) {
        $record = Get-TestAssessmentRecord
        $record.evaluation_origin = $origin
        Assert-TestRejected -Record $record
        $record.execution_id = '22222222222222222222222222222222'
        $result = Invoke-TestConversion -Record $record
        Assert-TestViewBoundary -Result $result
        Assert-TestCondition ($result.view.evaluation_origin -ceq $origin)
        Assert-TestCondition ($result.view.execution_id -ceq $record.execution_id)
    }
}

Invoke-TestCase -Name 'findings_must_be_an_array_of_records' -Body {
    foreach ($value in @($null, 'text', $true, (Get-TestFinding), @(7), @($null))) {
        $record = Get-TestAssessmentRecord
        $record.assessment_status = 'DETECTED'
        $record.findings = $value
        Assert-TestRejected -Record $record
    }
}

Invoke-TestCase -Name 'finding_tuple_and_property_shape_are_checked' -Body {
    foreach ($name in @('rule_id', 'rule_version', 'severity', 'reason_code')) {
        $record = Get-TestAssessmentRecord
        $record.assessment_status = 'DETECTED'
        $finding = Get-TestFinding
        $finding.$name = $syntheticCanary
        $record.findings = @($finding)
        Assert-TestRejected -Record $record
        $finding = Get-TestFinding
        $finding.PSObject.Properties.Remove($name)
        $record.findings = @($finding)
        Assert-TestRejected -Record $record
    }
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $finding = Get-TestFinding
    $finding | Add-Member -MemberType NoteProperty -Name 'excerpt' -Value $syntheticCanary
    $record.findings = @($finding)
    Assert-TestRejected -Record $record
}

Invoke-TestCase -Name 'duplicate_and_oversized_findings_are_rejected' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.findings = @((Get-TestFinding), (Get-TestFinding))
    Assert-TestRejected -Record $record
    $record.findings = @(1..17 | ForEach-Object { Get-TestFinding })
    Assert-TestRejected -Record $record
}

Invoke-TestCase -Name 'finding_count_agrees_with_assessment_status' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    Assert-TestRejected -Record $record
    foreach ($status in @('NO_DETECTION', 'UNASSESSABLE', 'EVALUATION_FAILED')) {
        $record = Get-TestAssessmentRecord
        $record.assessment_status = $status
        $record.assessment_reason_code = switch ($status) {
            'UNASSESSABLE' { 'PARSE_INCOMPLETE' }
            'EVALUATION_FAILED' { 'RULE_ENGINE_ERROR' }
            default { $null }
        }
        $record.findings = @((Get-TestFinding))
        Assert-TestRejected -Record $record
    }
}

Invoke-TestCase -Name 'root_script_property_is_rejected_without_invoking_getter' -Body {
    $script:AssessmentViewGetterCalls = 0
    $record = Get-TestAssessmentRecord
    $record.PSObject.Properties.Remove('assessment_status')
    $record | Add-Member -MemberType ScriptProperty -Name 'assessment_status' -Value {
        $script:AssessmentViewGetterCalls++
        return 'NO_DETECTION'
    }
    Assert-TestRejected -Record $record
    Assert-TestCondition ($script:AssessmentViewGetterCalls -eq 0)
}

Invoke-TestCase -Name 'finding_script_property_is_rejected_without_invoking_getter' -Body {
    $script:AssessmentViewGetterCalls = 0
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $finding = Get-TestFinding
    $finding.PSObject.Properties.Remove('reason_code')
    $finding | Add-Member -MemberType ScriptProperty -Name 'reason_code' -Value {
        $script:AssessmentViewGetterCalls++
        return 'DOWNLOAD_TO_EXECUTION_FLOW'
    }
    $record.findings = @($finding)
    Assert-TestRejected -Record $record
    Assert-TestCondition ($script:AssessmentViewGetterCalls -eq 0)
}

Invoke-TestCase -Name 'null_scalar_array_and_hashtable_are_not_records' -Body {
    Assert-TestRejected -Record $null
    Assert-TestRejected -Record $syntheticCanary
    Assert-TestRejected -Record 1
    Assert-TestRejected -Record @((Get-TestAssessmentRecord))
    Assert-TestRejected -Record @{}
}

Invoke-TestCase -Name 'extended_identifier_getter_is_not_invoked_or_copied' -Body {
    $script:AssessmentViewGetterCalls = 0
    $record = Get-TestAssessmentRecord
    $extended = Add-Member -InputObject $record.assessment_id -MemberType ScriptProperty -Name Length -Value {
        $script:AssessmentViewGetterCalls++
        return 32
    } -Force -PassThru
    $record.assessment_id = $extended
    $result = Invoke-TestConversion -Record $record
    Assert-TestCondition ($script:AssessmentViewGetterCalls -eq 0)
    Assert-TestViewBoundary -Result $result
    Assert-TestCondition ($result.view.assessment_id -ceq '11111111111111111111111111111111')
    $lengthMember = $result.view.assessment_id.PSObject.Properties['Length']
    Assert-TestCondition ($lengthMember.MemberType -ne [System.Management.Automation.PSMemberTypes]::ScriptProperty)
}

Invoke-TestCase -Name 'extended_timestamp_getter_is_not_invoked_or_copied' -Body {
    $script:AssessmentViewGetterCalls = 0
    $record = Get-TestAssessmentRecord
    $extended = Add-Member -InputObject $record.occurred_at_utc -MemberType ScriptProperty -Name Length -Value {
        $script:AssessmentViewGetterCalls++
        return 28
    } -Force -PassThru
    $record.occurred_at_utc = $extended
    $result = Invoke-TestConversion -Record $record
    Assert-TestCondition ($script:AssessmentViewGetterCalls -eq 0)
    Assert-TestViewBoundary -Result $result
    Assert-TestCondition ($result.view.occurred_at_utc -ceq '2026-11-29T00:00:00.0000000Z')
    $lengthMember = $result.view.occurred_at_utc.PSObject.Properties['Length']
    Assert-TestCondition ($lengthMember.MemberType -ne [System.Management.Automation.PSMemberTypes]::ScriptProperty)
}

Invoke-TestCase -Name 'extended_findings_array_getters_are_not_invoked' -Body {
    $script:AssessmentViewGetterCalls = 0
    $record = Get-TestAssessmentRecord
    Add-Member -InputObject $record.findings -MemberType ScriptProperty -Name Rank -Value {
        $script:AssessmentViewGetterCalls++
        return 1
    } -Force
    Add-Member -InputObject $record.findings -MemberType ScriptProperty -Name Length -Value {
        $script:AssessmentViewGetterCalls++
        return 0
    } -Force
    $result = Invoke-TestConversion -Record $record
    Assert-TestCondition ($script:AssessmentViewGetterCalls -eq 0)
    Assert-TestViewBoundary -Result $result
    Assert-TestCondition ($result.view.findings.Count -eq 0)
}

Invoke-TestCase -Name 'all_output_strings_drop_extended_properties' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.assessment_reason_code = 'PARTIAL_UNASSESSABLE'
    $record.evaluation_origin = 'CLAUDE_PRETOOLUSE_HOOK'
    $record.execution_id = '22222222222222222222222222222222'
    $record.findings = @((Get-TestFinding))
    $sourceFields = @('record_type', 'assessment_id', 'execution_id', 'occurred_at_utc',
        'assessment_status', 'assessment_reason_code', 'assessment_scope', 'evaluation_origin', 'ruleset_version')
    foreach ($name in $sourceFields) {
        $record.$name = Add-Member -InputObject $record.$name -MemberType NoteProperty -Name SyntheticEtsMarker -Value 'TEST_ONLY' -PassThru -Force
    }
    foreach ($name in @('rule_id', 'rule_version', 'severity', 'reason_code')) {
        $record.findings[0].$name = Add-Member -InputObject $record.findings[0].$name -MemberType NoteProperty -Name SyntheticEtsMarker -Value 'TEST_ONLY' -PassThru -Force
    }
    $result = Invoke-TestConversion -Record $record
    Assert-TestViewBoundary -Result $result
    foreach ($property in $result.view.PSObject.Properties) {
        if ($property.Value -is [string]) {
            Assert-TestCondition (@($property.Value.PSObject.Properties.Name) -cnotcontains 'SyntheticEtsMarker')
        }
    }
    foreach ($property in $result.view.findings[0].PSObject.Properties) {
        Assert-TestCondition (@($property.Value.PSObject.Properties.Name) -cnotcontains 'SyntheticEtsMarker')
    }
}

Invoke-TestCase -Name 'only_the_converter_is_exported' -Body {
    $exports = @(Get-Command -Module SumiGuard.AssessmentView -CommandType Function |
        Select-Object -ExpandProperty Name)
    Assert-TestCondition ($exports.Count -eq 1)
    Assert-TestCondition ($exports[0] -ceq 'ConvertTo-SumiGuardAssessmentView')
}

$failed = @($results | Where-Object { -not $_.passed } | Select-Object -ExpandProperty name)
$summary = [pscustomobject][ordered]@{
    suite = 'assessment-view-synthetic'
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
