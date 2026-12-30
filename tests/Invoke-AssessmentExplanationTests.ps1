[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent $PSScriptRoot
$manifest = Join-Path $repositoryRoot 'src/SumiGuard.AssessmentExplanation/SumiGuard.AssessmentExplanation.psd1'
Import-Module -Name $manifest -Force -ErrorAction Stop

$results = New-Object System.Collections.Generic.List[object]
$syntheticCanary = 'SG_EXPLANATION_SYNTHETIC_CANARY_NEVER_EMIT_20261129'
$script:ExplanationGetterCalls = 0

# Independent exact labels, using JSON escapes to keep this script ASCII.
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

function Assert-TestJapaneseText {
    param([AllowNull()]$Value)
    Assert-TestCondition ($Value -is [string])
    Assert-TestCondition (-not [string]::IsNullOrWhiteSpace($Value))
    Assert-TestCondition ($Value -match '[\u3040-\u30ff\u3400-\u9fff]')
    Assert-TestCondition (-not $Value.Contains([string][char]0xfffd))
}

function Assert-TestCheckPoint {
    param([AllowNull()]$Value)
    Assert-TestCondition ($Value -is [array])
    Assert-TestCondition ($Value.Count -gt 0)
    foreach ($point in $Value) {
        Assert-TestJapaneseText -Value $point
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

function Assert-TestResult {
    param([Parameter(Mandatory = $true)]$Result)
    Assert-TestCondition ($Result -is [pscustomobject])
    $names = @($Result.PSObject.Properties.Name)
    Assert-TestCondition ($names.Count -eq 3)
    foreach ($name in @('success', 'status', 'explanation')) {
        Assert-TestCondition ($names -ccontains $name)
    }
    Assert-TestCondition ($Result.success -is [bool])
    Assert-TestCondition ($Result.status -is [string])
    Assert-TestCondition ($Result.status -cin @(
        'EXPLAINED', 'INVALID_RECORD', 'UNSUPPORTED_SCHEMA',
        'UNSUPPORTED_RECORD', 'UNSUPPORTED_RULESET', 'UNSUPPORTED_VALUE',
        'CONVERSION_FAILED', 'DEPENDENCY_UNAVAILABLE',
        'TEXT_CATALOG_UNAVAILABLE', 'EXPLANATION_FAILED'))
    $wire = $Result | ConvertTo-Json -Depth 16 -Compress
    Assert-TestCondition (-not $wire.Contains($syntheticCanary))
    if (-not $Result.success) {
        Assert-TestCondition ($null -eq $Result.explanation)
        Assert-TestCondition ($Result.status -cne 'EXPLAINED')
    }
}

function Invoke-TestExplanation {
    param([AllowNull()]$Record)
    # Capture every stream. Neither payloads nor exception text are reported.
    $captured = @(Get-SumiGuardAssessmentExplanation -AssessmentRecord $Record *>&1)
    Assert-TestCondition ($captured.Count -eq 1)
    Assert-TestResult -Result $captured[0]
    return $captured[0]
}

function Assert-TestRejected {
    param(
        [AllowNull()]$Record,
        [Parameter(Mandatory = $true)][string]$Status
    )
    $result = Invoke-TestExplanation -Record $Record
    Assert-TestCondition (-not $result.success)
    Assert-TestCondition ($result.status -ceq $Status)
}

function Assert-TestExplanationBoundary {
    param([Parameter(Mandatory = $true)]$Result)
    Assert-TestCondition $Result.success
    Assert-TestCondition ($Result.status -ceq 'EXPLAINED')
    $value = $Result.explanation
    $expected = @(
        'schema_version', 'record_type', 'locale', 'text_version',
        'assessment_view', 'status_label', 'status_description',
        'check_points', 'reason', 'findings', 'boundaries',
        'display_only', 'content_included', 'source_excerpt_included')
    $names = @($value.PSObject.Properties.Name)
    Assert-TestCondition ($names.Count -eq $expected.Count)
    foreach ($name in $expected) {
        Assert-TestCondition ($names -ccontains $name)
    }
    Assert-TestCondition ($value.schema_version -eq 1)
    Assert-TestCondition ($value.record_type -ceq 'AssessmentExplanation')
    Assert-TestCondition ($value.locale -ceq 'ja-JP')
    Assert-TestCondition ($value.text_version -ceq 'sumi-guard-assessment-ja/1.0.0')
    Assert-TestCondition ($value.display_only -is [bool] -and $value.display_only)
    Assert-TestCondition ($value.content_included -is [bool] -and -not $value.content_included)
    Assert-TestCondition ($value.source_excerpt_included -is [bool] -and -not $value.source_excerpt_included)
    Assert-TestJapaneseText -Value $value.status_label
    Assert-TestJapaneseText -Value $value.status_description
    Assert-TestCheckPoint -Value $value.check_points
    Assert-TestCondition ($value.findings -is [array])
    $view = $value.assessment_view
    Assert-TestCondition ($view.record_type -ceq 'AssessmentView')
    Assert-TestCondition ($view.policy_status -ceq 'NOT_EVALUATED')
    Assert-TestCondition ($view.approval_status -ceq 'NOT_OBSERVED')
    Assert-TestCondition ($view.execution_status -ceq 'NOT_OBSERVED')
    Assert-TestCondition ($view.source_authenticity -ceq 'NOT_VERIFIED')
    Assert-TestCondition ($view.display_only -and -not $view.content_included -and -not $view.source_excerpt_included)
    Assert-TestCondition ($value.status_label -ceq $expectedLabels.($view.assessment_status))
    $boundaryNames = @($value.boundaries.PSObject.Properties.Name)
    Assert-TestCondition ($boundaryNames.Count -eq 4)
    foreach ($name in @('policy', 'approval', 'execution', 'source_authenticity')) {
        Assert-TestCondition ($boundaryNames -ccontains $name)
        Assert-TestJapaneseText -Value $value.boundaries.$name
    }
    foreach ($forbidden in @('allow', 'deny', 'verdict', 'command_executed', 'body', 'input_summary')) {
        Assert-TestCondition ($names -cnotcontains $forbidden)
    }
}

function Assert-TestReason {
    param(
        [Parameter(Mandatory = $true)]$Result,
        [Parameter(Mandatory = $true)][string]$Code
    )
    $reason = $Result.explanation.reason
    Assert-TestCondition ($reason -is [pscustomobject])
    Assert-TestCondition ($reason.code -ceq $Code)
    Assert-TestCondition ($Result.explanation.assessment_view.assessment_reason_code -ceq $Code)
    Assert-TestJapaneseText -Value $reason.label
    Assert-TestJapaneseText -Value $reason.description
    Assert-TestCheckPoint -Value $reason.check_points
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
        $passed = $false
    }
    $results.Add([pscustomobject][ordered]@{
        name = $Name
        passed = $passed
    })
}

function Invoke-TestIsolatedResourceFailure {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('MissingCatalog', 'MalformedCatalog', 'MissingDependency',
            'UnsupportedCatalogSchema', 'MissingCatalogEntry', 'EmptyCatalogText')]
        [string]$Kind
    )
    $temporaryRoot = Join-Path ([System.IO.Path]::GetTempPath()) (
        'sumi-guard-explanation-test-' + [Guid]::NewGuid().ToString('N'))
    $temporaryModule = $null
    try {
        $sourceRoot = Join-Path $temporaryRoot 'src'
        $null = New-Item -ItemType Directory -Path $sourceRoot
        foreach ($name in @('SumiGuard.AssessmentView', 'SumiGuard.AssessmentExplanation')) {
            Copy-Item -LiteralPath (Join-Path (Join-Path $repositoryRoot 'src') $name) -Destination $sourceRoot -Recurse -ErrorAction Stop
        }
        $catalogPath = Join-Path $sourceRoot 'SumiGuard.AssessmentExplanation/ja-JP.json'
        if ($Kind -ceq 'MissingCatalog') {
            Remove-Item -LiteralPath $catalogPath -ErrorAction Stop
        }
        elseif ($Kind -ceq 'MalformedCatalog') {
            [System.IO.File]::WriteAllText(
                $catalogPath, ('{"broken":"' + $syntheticCanary),
                (New-Object System.Text.UTF8Encoding($false)))
        }
        elseif ($Kind -ceq 'MissingDependency') {
            Remove-Item -LiteralPath (Join-Path $sourceRoot 'SumiGuard.AssessmentView') -Recurse -Force -ErrorAction Stop
        }
        else {
            $catalog = ConvertFrom-Json -InputObject (
                [System.IO.File]::ReadAllText($catalogPath, [System.Text.Encoding]::UTF8))
            switch ($Kind) {
                'UnsupportedCatalogSchema' { $catalog.schema_version = 2 }
                'MissingCatalogEntry' { $catalog.rules.PSObject.Properties.Remove('SG-CMD-003') }
                'EmptyCatalogText' { $catalog.statuses.DETECTED.description = ' ' }
            }
            [System.IO.File]::WriteAllText(
                $catalogPath, ($catalog | ConvertTo-Json -Depth 12),
                (New-Object System.Text.UTF8Encoding($false)))
        }
        $copyManifest = Join-Path $sourceRoot 'SumiGuard.AssessmentExplanation/SumiGuard.AssessmentExplanation.psd1'
        $loaded = @(Import-Module -Name $copyManifest -Force -PassThru -Scope Local -ErrorAction Stop *>&1)
        Assert-TestCondition ($loaded.Count -eq 1)
        Assert-TestCondition ($loaded[0] -is [System.Management.Automation.PSModuleInfo])
        $temporaryModule = $loaded[0]
        $command = $temporaryModule.ExportedCommands['Get-SumiGuardAssessmentExplanation']
        $captured = @(& $command -AssessmentRecord (Get-TestAssessmentRecord) *>&1)
        Assert-TestCondition ($captured.Count -eq 1)
        Assert-TestResult -Result $captured[0]
        Assert-TestCondition (-not $captured[0].success)
        $expectedStatus = if ($Kind -ceq 'MissingDependency') {
            'DEPENDENCY_UNAVAILABLE'
        } else {
            'TEXT_CATALOG_UNAVAILABLE'
        }
        Assert-TestCondition ($captured[0].status -ceq $expectedStatus)
    }
    finally {
        if ($null -ne $temporaryModule) {
            Remove-Module -ModuleInfo $temporaryModule -Force -ErrorAction Stop
        }
        if (Test-Path -LiteralPath $temporaryRoot) {
            Remove-Item -LiteralPath $temporaryRoot -Recurse -Force -ErrorAction Stop
        }
    }
}

Invoke-TestCase -Name 'no_detection_is_explained_without_permission_or_execution_claims' -Body {
    $result = Invoke-TestExplanation -Record (Get-TestAssessmentRecord)
    Assert-TestExplanationBoundary -Result $result
    Assert-TestCondition ($result.explanation.assessment_view.assessment_status -ceq 'NO_DETECTION')
    Assert-TestCondition ($null -eq $result.explanation.reason)
    Assert-TestCondition ($null -eq $result.explanation.assessment_view.assessment_reason_code)
    Assert-TestCondition ($null -eq $result.explanation.assessment_view.execution_id)
    Assert-TestCondition ($result.explanation.findings.Count -eq 0)
}

Invoke-TestCase -Name 'detected_rules_have_distinct_japanese_details_in_source_order' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.findings = @((Get-TestFinding -Number '003'), (Get-TestFinding -Number '001'), (Get-TestFinding -Number '002'))
    $result = Invoke-TestExplanation -Record $record
    Assert-TestExplanationBoundary -Result $result
    Assert-TestCondition ($null -eq $result.explanation.reason)
    Assert-TestCondition ($result.explanation.findings.Count -eq 3)
    $titles = @()
    for ($i = 0; $i -lt 3; $i++) {
        $finding = $result.explanation.findings[$i]
        foreach ($name in @('rule_id', 'rule_version', 'severity', 'reason_code')) {
            Assert-TestCondition ($finding.$name -ceq $record.findings[$i].$name)
        }
        Assert-TestJapaneseText -Value $finding.title
        Assert-TestJapaneseText -Value $finding.description
        Assert-TestCheckPoint -Value $finding.check_points
        $titles += $finding.title
    }
    Assert-TestCondition (@($titles | Select-Object -Unique).Count -eq 3)
}

Invoke-TestCase -Name 'partial_detection_keeps_the_unassessable_reason_visible' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.assessment_reason_code = 'PARTIAL_UNASSESSABLE'
    $record.findings = @((Get-TestFinding))
    $result = Invoke-TestExplanation -Record $record
    Assert-TestExplanationBoundary -Result $result
    Assert-TestReason -Result $result -Code 'PARTIAL_UNASSESSABLE'
    Assert-TestCondition ($result.explanation.findings.Count -eq 1)
}

foreach ($code in @(
    'CONTENT_UNAVAILABLE', 'UNSUPPORTED_LANGUAGE', 'PARSE_INCOMPLETE',
    'DYNAMIC_COMMAND_TARGET', 'ENCODED_PAYLOAD_NOT_INSPECTED', 'NOT_EVALUATED_AT_CAPTURE')) {
    Invoke-TestCase -Name ('unassessable_reason_' + $code.ToLowerInvariant()) -Body {
        $record = Get-TestAssessmentRecord
        $record.assessment_status = 'UNASSESSABLE'
        $record.assessment_reason_code = $code
        $result = Invoke-TestExplanation -Record $record
        Assert-TestExplanationBoundary -Result $result
        Assert-TestReason -Result $result -Code $code
        Assert-TestCondition ($result.explanation.assessment_view.assessment_status -ceq 'UNASSESSABLE')
        Assert-TestCondition ($result.explanation.findings.Count -eq 0)
    }
}

Invoke-TestCase -Name 'evaluation_failure_stays_distinct_from_no_detection' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'EVALUATION_FAILED'
    $record.assessment_reason_code = 'RULE_ENGINE_ERROR'
    $result = Invoke-TestExplanation -Record $record
    Assert-TestExplanationBoundary -Result $result
    Assert-TestReason -Result $result -Code 'RULE_ENGINE_ERROR'
    Assert-TestCondition ($result.explanation.assessment_view.assessment_status -ceq 'EVALUATION_FAILED')
    Assert-TestCondition ($result.explanation.findings.Count -eq 0)
}

Invoke-TestCase -Name 'metadata_and_origin_are_preserved_without_observed_execution' -Body {
    $record = Get-TestAssessmentRecord
    $record.evaluation_origin = 'MANAGED_EXECUTION'
    $record.execution_id = '22222222222222222222222222222222'
    $record.occurred_at_utc = '2026-11-29T09:12:13.1234567+00:00'
    $record.assessment_scope = 'POWERSHELL_COMMAND_V1'
    $result = Invoke-TestExplanation -Record $record
    Assert-TestExplanationBoundary -Result $result
    foreach ($name in @('assessment_id', 'execution_id', 'occurred_at_utc', 'evaluation_origin', 'assessment_scope', 'ruleset_version')) {
        Assert-TestCondition ($result.explanation.assessment_view.$name -ceq $record.$name)
    }
}

Invoke-TestCase -Name 'input_is_unchanged_and_later_input_edits_do_not_change_output' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.findings = @((Get-TestFinding))
    $before = $record | ConvertTo-Json -Depth 8 -Compress
    $result = Invoke-TestExplanation -Record $record
    Assert-TestExplanationBoundary -Result $result
    Assert-TestCondition (($record | ConvertTo-Json -Depth 8 -Compress) -ceq $before)
    $record.assessment_id = '33333333333333333333333333333333'
    $record.findings[0].reason_code = $syntheticCanary
    Assert-TestCondition ($result.explanation.assessment_view.assessment_id -ceq '11111111111111111111111111111111')
    Assert-TestCondition ($result.explanation.assessment_view.findings[0].reason_code -ceq 'DOWNLOAD_TO_EXECUTION_FLOW')
    Assert-TestCondition ($result.explanation.findings[0].reason_code -ceq 'DOWNLOAD_TO_EXECUTION_FLOW')
}

Invoke-TestCase -Name 'calls_are_independent_including_localized_arrays' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.assessment_reason_code = 'PARTIAL_UNASSESSABLE'
    $record.findings = @((Get-TestFinding -Number '001'), (Get-TestFinding -Number '003'))
    $before = $record | ConvertTo-Json -Depth 8 -Compress
    $first = Invoke-TestExplanation -Record $record
    $second = Invoke-TestExplanation -Record $record
    Assert-TestExplanationBoundary -Result $first
    Assert-TestExplanationBoundary -Result $second
    $baseline = $second | ConvertTo-Json -Depth 16 -Compress
    $first.explanation.status_label = $syntheticCanary
    $first.explanation.check_points[0] = $syntheticCanary
    $first.explanation.reason.label = $syntheticCanary
    $first.explanation.reason.check_points[0] = $syntheticCanary
    $first.explanation.findings[0].title = $syntheticCanary
    $first.explanation.findings[0].check_points[0] = $syntheticCanary
    $first.explanation.assessment_view.findings[0].reason_code = $syntheticCanary
    $first.explanation.boundaries.policy = $syntheticCanary
    Assert-TestCondition (($second | ConvertTo-Json -Depth 16 -Compress) -ceq $baseline)
    $third = Invoke-TestExplanation -Record $record
    Assert-TestCondition (($third | ConvertTo-Json -Depth 16 -Compress) -ceq $baseline)
    Assert-TestCondition (($record | ConvertTo-Json -Depth 8 -Compress) -ceq $before)
}

Invoke-TestCase -Name 'unsupported_schema_is_not_given_a_plausible_explanation' -Body {
    $record = Get-TestAssessmentRecord
    $record.schema_version = 2
    Assert-TestRejected -Record $record -Status 'UNSUPPORTED_SCHEMA'
}

Invoke-TestCase -Name 'unsupported_ruleset_is_not_given_a_plausible_explanation' -Body {
    $record = Get-TestAssessmentRecord
    $record.ruleset_version = $syntheticCanary
    Assert-TestRejected -Record $record -Status 'UNSUPPORTED_RULESET'
}

Invoke-TestCase -Name 'unknown_status_and_reason_remain_fixed_failures' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = $syntheticCanary
    Assert-TestRejected -Record $record -Status 'UNSUPPORTED_VALUE'
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'UNASSESSABLE'
    $record.assessment_reason_code = $syntheticCanary
    Assert-TestRejected -Record $record -Status 'INVALID_RECORD'
}

Invoke-TestCase -Name 'extra_body_or_forged_approval_is_not_emitted_on_any_stream' -Body {
    foreach ($name in @('body', 'approval_status')) {
        $record = Get-TestAssessmentRecord
        $record | Add-Member -MemberType NoteProperty -Name $name -Value $syntheticCanary
        Assert-TestRejected -Record $record -Status 'INVALID_RECORD'
    }
}

Invoke-TestCase -Name 'store_wrapper_view_and_recording_allow_are_not_assessments' -Body {
    $record = Get-TestAssessmentRecord
    Assert-TestRejected -Record ([pscustomobject]@{ success = $true; records = @($record) }) -Status 'INVALID_RECORD'
    $view = (Invoke-TestExplanation -Record $record).explanation.assessment_view
    Assert-TestRejected -Record $view -Status 'INVALID_RECORD'
    Assert-TestRejected -Record ([pscustomobject]@{
        decision = 'ALLOW'; reason_code = 'MONITOR_ONLY'; body = $syntheticCanary
    }) -Status 'INVALID_RECORD'
}

Invoke-TestCase -Name 'missing_null_and_raw_json_input_fail_without_prompting' -Body {
    $missing = @(Get-SumiGuardAssessmentExplanation *>&1)
    Assert-TestCondition ($missing.Count -eq 1)
    Assert-TestResult -Result $missing[0]
    Assert-TestCondition (-not $missing[0].success -and $missing[0].status -ceq 'INVALID_RECORD')
    Assert-TestRejected -Record $null -Status 'INVALID_RECORD'
    $json = (Get-TestAssessmentRecord) | ConvertTo-Json -Depth 8 -Compress
    Assert-TestRejected -Record $json -Status 'INVALID_RECORD'
}

Invoke-TestCase -Name 'root_script_property_is_not_invoked' -Body {
    $script:ExplanationGetterCalls = 0
    $record = Get-TestAssessmentRecord
    $record.PSObject.Properties.Remove('assessment_status')
    $record | Add-Member -MemberType ScriptProperty -Name assessment_status -Value {
        $script:ExplanationGetterCalls++
        return 'NO_DETECTION'
    }
    Assert-TestRejected -Record $record -Status 'INVALID_RECORD'
    Assert-TestCondition ($script:ExplanationGetterCalls -eq 0)
}

Invoke-TestCase -Name 'finding_script_property_is_not_invoked' -Body {
    $script:ExplanationGetterCalls = 0
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $finding = Get-TestFinding
    $finding.PSObject.Properties.Remove('reason_code')
    $finding | Add-Member -MemberType ScriptProperty -Name reason_code -Value {
        $script:ExplanationGetterCalls++
        return 'DOWNLOAD_TO_EXECUTION_FLOW'
    }
    $record.findings = @($finding)
    Assert-TestRejected -Record $record -Status 'INVALID_RECORD'
    Assert-TestCondition ($script:ExplanationGetterCalls -eq 0)
}

Invoke-TestCase -Name 'extended_string_and_array_getters_are_not_invoked_or_carried' -Body {
    $script:ExplanationGetterCalls = 0
    $record = Get-TestAssessmentRecord
    $record.assessment_id = Add-Member -InputObject $record.assessment_id -MemberType ScriptProperty -Name Length -Value {
        $script:ExplanationGetterCalls++
        return 32
    } -Force -PassThru
    Add-Member -InputObject $record.findings -MemberType ScriptProperty -Name Rank -Value {
        $script:ExplanationGetterCalls++
        return 1
    } -Force
    Add-Member -InputObject $record.findings -MemberType ScriptProperty -Name Length -Value {
        $script:ExplanationGetterCalls++
        return 0
    } -Force
    $result = Invoke-TestExplanation -Record $record
    Assert-TestCondition ($script:ExplanationGetterCalls -eq 0)
    Assert-TestExplanationBoundary -Result $result
    $member = $result.explanation.assessment_view.assessment_id.PSObject.Properties['Length']
    Assert-TestCondition ($member.MemberType -ne [System.Management.Automation.PSMemberTypes]::ScriptProperty)
}

Invoke-TestCase -Name 'japanese_text_survives_json_roundtrip' -Body {
    $record = Get-TestAssessmentRecord
    $record.assessment_status = 'DETECTED'
    $record.assessment_reason_code = 'PARTIAL_UNASSESSABLE'
    $record.findings = @((Get-TestFinding))
    $result = Invoke-TestExplanation -Record $record
    $json = $result | ConvertTo-Json -Depth 16 -Compress
    $options = @{ InputObject = $json; ErrorAction = 'Stop' }
    if ((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')) {
        $options.DateKind = 'String'
    }
    $decoded = ConvertFrom-Json @options
    Assert-TestExplanationBoundary -Result $decoded
    Assert-TestCondition ($decoded.explanation.status_label -ceq $result.explanation.status_label)
    Assert-TestCondition ($decoded.explanation.findings[0].description -ceq $result.explanation.findings[0].description)
    Assert-TestCondition ($decoded.explanation.reason.description -ceq $result.explanation.reason.description)
}

Invoke-TestCase -Name 'only_the_explanation_function_is_exported' -Body {
    $exports = @(Get-Command -Module SumiGuard.AssessmentExplanation -CommandType Function |
        Select-Object -ExpandProperty Name)
    Assert-TestCondition ($exports.Count -eq 1)
    Assert-TestCondition ($exports[0] -ceq 'Get-SumiGuardAssessmentExplanation')
}

Invoke-TestCase -Name 'missing_catalog_returns_a_fixed_failure_without_path_output' -Body {
    Invoke-TestIsolatedResourceFailure -Kind 'MissingCatalog'
}

Invoke-TestCase -Name 'malformed_catalog_never_echoes_its_contents' -Body {
    Invoke-TestIsolatedResourceFailure -Kind 'MalformedCatalog'
}

Invoke-TestCase -Name 'catalog_schema_and_required_entries_are_enforced' -Body {
    Invoke-TestIsolatedResourceFailure -Kind 'UnsupportedCatalogSchema'
    Invoke-TestIsolatedResourceFailure -Kind 'MissingCatalogEntry'
}

Invoke-TestCase -Name 'empty_catalog_text_is_not_shown_as_a_valid_explanation' -Body {
    Invoke-TestIsolatedResourceFailure -Kind 'EmptyCatalogText'
}

Invoke-TestCase -Name 'missing_dependency_returns_a_fixed_failure' -Body {
    Invoke-TestIsolatedResourceFailure -Kind 'MissingDependency'
}

$failed = @($results | Where-Object { -not $_.passed } | Select-Object -ExpandProperty name)
$summary = [pscustomobject][ordered]@{
    suite = 'assessment-explanation-synthetic'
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
