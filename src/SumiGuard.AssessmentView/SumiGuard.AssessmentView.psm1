Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# Display projection only. This module imports no store, reads no file, does
# not execute a supplied command, and never produces a permission decision.
# Validation establishes a supported shape, not the authenticity of a record.

function Get-SumiGuardViewResult {
    param(
        [Parameter(Mandatory = $true)][string]$Status,
        [AllowNull()]$View = $null
    )

    return [pscustomobject][ordered]@{
        success = $Status -ceq 'CONVERTED'
        status = $Status
        view = $View
    }
}

function Test-SumiGuardViewPropertySet {
    param(
        [AllowNull()]$Value,
        [Parameter(Mandatory = $true)][string[]]$Expected
    )

    if ($null -eq $Value -or $Value -isnot [pscustomobject]) {
        return $false
    }
    $properties = @($Value.PSObject.Properties)
    if ($properties.Count -ne $Expected.Count) {
        return $false
    }
    foreach ($property in $properties) {
        # Inspect metadata before reading any value: ScriptProperty getters
        # must not run during conversion, including on nested findings.
        if ($property -isnot [System.Management.Automation.PSNoteProperty] -or
            $Expected -cnotcontains $property.Name) {
            return $false
        }
    }
    return $true
}

function Test-SumiGuardViewLiteral {
    param(
        [AllowNull()]$Value,
        [Parameter(Mandatory = $true)][string[]]$Allowed
    )

    return ($Value -is [string] -and $Allowed -ccontains $Value)
}

function Test-SumiGuardViewId {
    param([AllowNull()]$Value)

    if ($Value -isnot [string]) { return $false }
    # A String can carry ETS ScriptProperty members such as Length. A cast
    # after checking the base type removes that wrapper without calling it.
    $text = [string]$Value
    return ($text.Length -eq 32 -and $text -cmatch '\A[0-9a-f]{32}\z')
}

function Test-SumiGuardViewUtcTimestamp {
    param([AllowNull()]$Value)

    if ($Value -isnot [string]) { return $false }
    $text = [string]$Value
    if ($text.Length -gt 33 -or
        $text -cnotmatch '\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,7})?(Z|\+00:00)\z') {
        return $false
    }
    $timestamp = [DateTimeOffset]::MinValue
    return [DateTimeOffset]::TryParse(
        $text,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::None,
        [ref]$timestamp)
}

function ConvertTo-SumiGuardAssessmentView {
    <#
    .SYNOPSIS
    Projects one supported assessment record into metadata-only display data.
    .DESCRIPTION
    Validates a plain record object without reading a store or executing code.
    The resulting view preserves assessment states but establishes neither
    authenticity, authorization, human approval nor observed execution.
    Failure returns a fixed status and a null view, without input or error text.
    .PARAMETER AssessmentRecord
    One plain PSCustomObject in the version 1 AssessmentStore record shape.
    Timestamp values must remain UTC strings when deserializing JSON.
    .EXAMPLE
    ConvertTo-SumiGuardAssessmentView -AssessmentRecord $record
    Converts a record already obtained by the caller without changing it.
    #>
    [CmdletBinding()]
    param(
        # Missing/null input is a fixed failure, never an interactive prompt.
        # Pass a plain record object, not raw JSON or an entire store result.
        [AllowNull()]$AssessmentRecord = $null
    )

    try {
        $expected = @(
            'schema_version', 'assessment_id', 'record_type', 'execution_id',
            'occurred_at_utc', 'assessment_status', 'assessment_reason_code',
            'assessment_scope', 'evaluation_origin', 'ruleset_version',
            'findings', 'content_included', 'source_excerpt_included')
        if (-not (Test-SumiGuardViewPropertySet -Value $AssessmentRecord -Expected $expected)) {
            return Get-SumiGuardViewResult -Status 'INVALID_RECORD'
        }

        # JSON integer types differ across PowerShell versions. Do not accept
        # a string, Boolean or floating-point value through numeric coercion.
        if ($AssessmentRecord.schema_version -isnot [int] -and
            $AssessmentRecord.schema_version -isnot [long]) {
            return Get-SumiGuardViewResult -Status 'INVALID_RECORD'
        }
        if ($AssessmentRecord.schema_version -ne 1) {
            return Get-SumiGuardViewResult -Status 'UNSUPPORTED_SCHEMA'
        }
        if (-not (Test-SumiGuardViewLiteral -Value $AssessmentRecord.record_type `
            -Allowed @('ExecutionSafetyAssessment'))) {
            return Get-SumiGuardViewResult -Status 'UNSUPPORTED_RECORD'
        }
        if (-not (Test-SumiGuardViewId -Value $AssessmentRecord.assessment_id) -or
            -not (Test-SumiGuardViewUtcTimestamp -Value $AssessmentRecord.occurred_at_utc) -or
            $AssessmentRecord.content_included -isnot [bool] -or
            $AssessmentRecord.content_included -ne $false -or
            $AssessmentRecord.source_excerpt_included -isnot [bool] -or
            $AssessmentRecord.source_excerpt_included -ne $false) {
            return Get-SumiGuardViewResult -Status 'INVALID_RECORD'
        }

        if (-not (Test-SumiGuardViewLiteral -Value $AssessmentRecord.ruleset_version `
            -Allowed @('sumi-guard-command-rules/1.0.0'))) {
            return Get-SumiGuardViewResult -Status 'UNSUPPORTED_RULESET'
        }
        if (-not (Test-SumiGuardViewLiteral -Value $AssessmentRecord.assessment_status `
            -Allowed @('DETECTED', 'NO_DETECTION', 'UNASSESSABLE', 'EVALUATION_FAILED')) -or
            -not (Test-SumiGuardViewLiteral -Value $AssessmentRecord.assessment_scope `
                -Allowed @('WINDOWS_POWERSHELL_COMMAND_V1', 'POWERSHELL_COMMAND_V1')) -or
            -not (Test-SumiGuardViewLiteral -Value $AssessmentRecord.evaluation_origin `
                -Allowed @('SYNTHETIC_TEST', 'MANAGED_EXECUTION',
                    'CODEX_PRETOOLUSE_HOOK', 'CLAUDE_PRETOOLUSE_HOOK'))) {
            return Get-SumiGuardViewResult -Status 'UNSUPPORTED_VALUE'
        }

        $origin = [string]$AssessmentRecord.evaluation_origin
        if ($origin -ceq 'SYNTHETIC_TEST') {
            if ($null -ne $AssessmentRecord.execution_id) {
                return Get-SumiGuardViewResult -Status 'INVALID_RECORD'
            }
        }
        elseif (-not (Test-SumiGuardViewId -Value $AssessmentRecord.execution_id)) {
            return Get-SumiGuardViewResult -Status 'INVALID_RECORD'
        }

        # The stored/read record shape always uses an array, including [] and
        # a one-finding array. Do not silently wrap null or a scalar finding.
        if ($AssessmentRecord.findings -isnot [Array] -or
            $AssessmentRecord.findings.PSBase.Rank -ne 1 -or
            $AssessmentRecord.findings.PSBase.Length -gt 16) {
            return Get-SumiGuardViewResult -Status 'INVALID_RECORD'
        }
        $findings = New-Object System.Collections.Generic.List[object]
        $seenRuleIds = @()
        foreach ($finding in $AssessmentRecord.findings) {
            if (-not (Test-SumiGuardViewPropertySet -Value $finding `
                -Expected @('rule_id', 'rule_version', 'severity', 'reason_code'))) {
                return Get-SumiGuardViewResult -Status 'INVALID_RECORD'
            }
            if (-not (Test-SumiGuardViewLiteral -Value $finding.rule_id `
                -Allowed @('SG-CMD-001', 'SG-CMD-002', 'SG-CMD-003'))) {
                return Get-SumiGuardViewResult -Status 'UNSUPPORTED_VALUE'
            }
            if ($seenRuleIds -ccontains $finding.rule_id) {
                return Get-SumiGuardViewResult -Status 'INVALID_RECORD'
            }
            $seenRuleIds += [string]$finding.rule_id
            $expectedFinding = switch -CaseSensitive ([string]$finding.rule_id) {
                'SG-CMD-001' { @('HIGH', 'DOWNLOAD_TO_EXECUTION_FLOW') }
                'SG-CMD-002' { @('HIGH', 'SECURITY_CONTROL_DISABLE_MUTATION') }
                'SG-CMD-003' { @('MEDIUM', 'PERSISTENCE_REGISTRATION_MUTATION') }
            }
            if (-not (Test-SumiGuardViewLiteral -Value $finding.rule_version -Allowed @('1.0.0')) -or
                -not (Test-SumiGuardViewLiteral -Value $finding.severity -Allowed @($expectedFinding[0])) -or
                -not (Test-SumiGuardViewLiteral -Value $finding.reason_code -Allowed @($expectedFinding[1]))) {
                return Get-SumiGuardViewResult -Status 'INVALID_RECORD'
            }
            # Fresh objects prevent a UI from mutating the source findings.
            $findings.Add([pscustomobject][ordered]@{
                rule_id = [string]$finding.rule_id
                rule_version = [string]$finding.rule_version
                severity = [string]$finding.severity
                reason_code = [string]$finding.reason_code
            })
        }

        $status = [string]$AssessmentRecord.assessment_status
        $reason = $AssessmentRecord.assessment_reason_code
        $consistent = $false
        switch -CaseSensitive ($status) {
            'DETECTED' {
                $consistent = $findings.Count -gt 0 -and
                    ($null -eq $reason -or
                        (Test-SumiGuardViewLiteral -Value $reason -Allowed @('PARTIAL_UNASSESSABLE')))
            }
            'NO_DETECTION' {
                $consistent = $findings.Count -eq 0 -and $null -eq $reason
            }
            'UNASSESSABLE' {
                $consistent = $findings.Count -eq 0 -and
                    (Test-SumiGuardViewLiteral -Value $reason -Allowed @(
                        'CONTENT_UNAVAILABLE', 'UNSUPPORTED_LANGUAGE', 'PARSE_INCOMPLETE',
                        'DYNAMIC_COMMAND_TARGET', 'ENCODED_PAYLOAD_NOT_INSPECTED',
                        'NOT_EVALUATED_AT_CAPTURE'))
            }
            'EVALUATION_FAILED' {
                $consistent = $findings.Count -eq 0 -and
                    (Test-SumiGuardViewLiteral -Value $reason -Allowed @('RULE_ENGINE_ERROR'))
            }
        }
        if (-not $consistent) {
            return Get-SumiGuardViewResult -Status 'INVALID_RECORD'
        }

        $view = [pscustomobject][ordered]@{
            schema_version = 1
            record_type = 'AssessmentView'
            source_record_type = 'ExecutionSafetyAssessment'
            assessment_id = [string]$AssessmentRecord.assessment_id
            execution_id = if ($null -eq $AssessmentRecord.execution_id) { $null } else { [string]$AssessmentRecord.execution_id }
            occurred_at_utc = [string]$AssessmentRecord.occurred_at_utc
            assessment_status = $status
            assessment_reason_code = if ($null -eq $reason) { $null } else { [string]$reason }
            assessment_scope = [string]$AssessmentRecord.assessment_scope
            evaluation_origin = $origin
            ruleset_version = [string]$AssessmentRecord.ruleset_version
            findings = $findings.ToArray()
            policy_status = 'NOT_EVALUATED'
            approval_status = 'NOT_OBSERVED'
            execution_status = 'NOT_OBSERVED'
            source_authenticity = 'NOT_VERIFIED'
            display_only = $true
            content_included = $false
            source_excerpt_included = $false
        }
        return Get-SumiGuardViewResult -Status 'CONVERTED' -View $view
    }
    catch {
        # Never return exception text, field values, paths or input excerpts.
        # This converter is not an exception logger or an authorization gate.
        return Get-SumiGuardViewResult -Status 'CONVERSION_FAILED'
    }
}

Export-ModuleMember -Function ConvertTo-SumiGuardAssessmentView
