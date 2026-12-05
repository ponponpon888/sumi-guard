Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# Only the sibling view module and this module's fixed UTF-8 text resource are
# loaded. No caller-selected path, assessment store, hook or network is used.
$script:ViewConverter = $null
$script:TextCatalog = $null

function Test-SumiGuardExplanationPropertySet {
    param(
        [AllowNull()]$Value,
        [Parameter(Mandatory = $true)][string[]]$Expected
    )

    if ($null -eq $Value -or $Value -isnot [pscustomobject]) { return $false }
    $properties = @($Value.PSObject.Properties)
    if ($properties.Count -ne $Expected.Count) { return $false }
    foreach ($property in $properties) {
        if ($property -isnot [System.Management.Automation.PSNoteProperty] -or
            $Expected -cnotcontains $property.Name) { return $false }
    }
    return $true
}

function Test-SumiGuardExplanationText {
    param([AllowNull()]$Value)

    return ($Value -is [string] -and
        -not [string]::IsNullOrWhiteSpace($Value) -and $Value.Length -le 400)
}

function Test-SumiGuardExplanationEntry {
    param(
        [AllowNull()]$Value,
        [Parameter(Mandatory = $true)][string]$HeadingProperty
    )

    if (-not (Test-SumiGuardExplanationPropertySet -Value $Value `
        -Expected @($HeadingProperty, 'description', 'check_points'))) { return $false }
    if (-not (Test-SumiGuardExplanationText -Value $Value.$HeadingProperty) -or
        -not (Test-SumiGuardExplanationText -Value $Value.description) -or
        $Value.check_points -isnot [Array] -or $Value.check_points.Rank -ne 1 -or
        $Value.check_points.Length -lt 1 -or $Value.check_points.Length -gt 4) { return $false }
    foreach ($point in $Value.check_points) {
        if (-not (Test-SumiGuardExplanationText -Value $point)) { return $false }
    }
    return $true
}

function Test-SumiGuardExplanationTextGroup {
    param([AllowNull()]$Value)

    # A group of fixed display texts read by tools (the history section). Each
    # value is either one text or one nested group of texts; nothing deeper.
    if ($null -eq $Value -or $Value -isnot [pscustomobject]) { return $false }
    $properties = @($Value.PSObject.Properties)
    if ($properties.Count -lt 1) { return $false }
    foreach ($property in $properties) {
        if ($property -isnot [System.Management.Automation.PSNoteProperty]) { return $false }
        $item = $property.Value
        if ($item -is [pscustomobject]) {
            $inner = @($item.PSObject.Properties)
            if ($inner.Count -lt 1) { return $false }
            foreach ($innerProperty in $inner) {
                if ($innerProperty -isnot [System.Management.Automation.PSNoteProperty] -or
                    -not (Test-SumiGuardExplanationText -Value $innerProperty.Value)) { return $false }
            }
        }
        elseif (-not (Test-SumiGuardExplanationText -Value $item)) {
            return $false
        }
    }
    return $true
}

function Test-SumiGuardExplanationCatalog {
    param([AllowNull()]$Value)

    if (-not (Test-SumiGuardExplanationPropertySet -Value $Value -Expected @(
        'schema_version', 'locale', 'text_version', 'statuses', 'reasons', 'rules', 'boundaries', 'history'))) {
        return $false
    }
    if (-not (Test-SumiGuardExplanationTextGroup -Value $Value.history)) { return $false }
    if (($Value.schema_version -isnot [int] -and $Value.schema_version -isnot [long]) -or
        $Value.schema_version -ne 1 -or $Value.locale -isnot [string] -or
        $Value.locale -cne 'ja-JP' -or $Value.text_version -isnot [string] -or
        $Value.text_version -cne 'sumi-guard-assessment-ja/1.0.0') { return $false }

    $statuses = @('DETECTED', 'NO_DETECTION', 'UNASSESSABLE', 'EVALUATION_FAILED')
    $reasons = @('CONTENT_UNAVAILABLE', 'UNSUPPORTED_LANGUAGE', 'PARSE_INCOMPLETE',
        'DYNAMIC_COMMAND_TARGET', 'ENCODED_PAYLOAD_NOT_INSPECTED',
        'NOT_EVALUATED_AT_CAPTURE', 'PARTIAL_UNASSESSABLE', 'RULE_ENGINE_ERROR')
    $rules = @('SG-CMD-001', 'SG-CMD-002', 'SG-CMD-003')
    $boundaries = @('policy', 'approval', 'execution', 'source_authenticity')
    if (-not (Test-SumiGuardExplanationPropertySet -Value $Value.statuses -Expected $statuses) -or
        -not (Test-SumiGuardExplanationPropertySet -Value $Value.reasons -Expected $reasons) -or
        -not (Test-SumiGuardExplanationPropertySet -Value $Value.rules -Expected $rules) -or
        -not (Test-SumiGuardExplanationPropertySet -Value $Value.boundaries -Expected $boundaries)) {
        return $false
    }
    foreach ($key in $statuses) {
        if (-not (Test-SumiGuardExplanationEntry -Value $Value.statuses.$key -HeadingProperty 'label')) {
            return $false
        }
    }
    foreach ($key in $reasons) {
        if (-not (Test-SumiGuardExplanationEntry -Value $Value.reasons.$key -HeadingProperty 'label')) {
            return $false
        }
    }
    foreach ($key in $rules) {
        if (-not (Test-SumiGuardExplanationEntry -Value $Value.rules.$key -HeadingProperty 'title')) {
            return $false
        }
    }
    foreach ($key in $boundaries) {
        if (-not (Test-SumiGuardExplanationText -Value $Value.boundaries.$key)) { return $false }
    }
    return $true
}

try {
    $viewDirectory = Join-Path (Split-Path -Parent $PSScriptRoot) 'SumiGuard.AssessmentView'
    $viewManifest = Join-Path $viewDirectory 'SumiGuard.AssessmentView.psd1'
    $viewModule = Import-Module -Name $viewManifest -Scope Local -PassThru -ErrorAction Stop
    # Capture the command from the explicitly located dependency, rather than
    # resolving a same-named command from the caller's global command scope.
    $script:ViewConverter = $viewModule.ExportedCommands['ConvertTo-SumiGuardAssessmentView']
}
catch {
    $script:ViewConverter = $null
}

try {
    $catalogPath = Join-Path $PSScriptRoot 'ja-JP.json'
    $utf8 = New-Object System.Text.UTF8Encoding($false, $true)
    $catalogJson = [System.IO.File]::ReadAllText($catalogPath, $utf8)
    $catalog = ConvertFrom-Json -InputObject $catalogJson -ErrorAction Stop
    if (Test-SumiGuardExplanationCatalog -Value $catalog) {
        $script:TextCatalog = $catalog
    }
}
catch {
    $script:TextCatalog = $null
}

function Get-SumiGuardExplanationResult {
    param(
        [Parameter(Mandatory = $true)][string]$Status,
        [AllowNull()]$Explanation = $null
    )

    return [pscustomobject][ordered]@{
        success = $Status -ceq 'EXPLAINED'
        status = $Status
        explanation = $Explanation
    }
}

function Get-SumiGuardAssessmentExplanation {
    <#
    .SYNOPSIS
    Adds fixed Japanese explanations to a supported assessment record.
    .DESCRIPTION
    Uses AssessmentView to validate and copy metadata, then selects fixed text
    from the bundled Japanese resource. Input text is never interpolated into
    explanations. The result is display data, not an authorization decision.
    Neither the input nor cached text resources are changed by this function.
    .PARAMETER AssessmentRecord
    One plain version 1 AssessmentStore record, not JSON or an entire result.
    Missing or invalid input returns a fixed failure without prompting.
    .EXAMPLE
    Get-SumiGuardAssessmentExplanation -AssessmentRecord $record
    Explains a record already obtained by the caller, without reading a store.
    #>
    [CmdletBinding()]
    param([AllowNull()]$AssessmentRecord = $null)

    try {
        if ($null -eq $script:ViewConverter) {
            return Get-SumiGuardExplanationResult -Status 'DEPENDENCY_UNAVAILABLE'
        }
        $converted = & $script:ViewConverter -AssessmentRecord $AssessmentRecord
        if (-not $converted.success) {
            return Get-SumiGuardExplanationResult -Status ([string]$converted.status)
        }
        if ($null -eq $script:TextCatalog) {
            return Get-SumiGuardExplanationResult -Status 'TEXT_CATALOG_UNAVAILABLE'
        }

        $view = $converted.view
        $statusText = $script:TextCatalog.statuses.($view.assessment_status)
        $reason = $null
        if ($null -ne $view.assessment_reason_code) {
            $reasonText = $script:TextCatalog.reasons.($view.assessment_reason_code)
            $reason = [pscustomobject][ordered]@{
                code = [string]$view.assessment_reason_code
                label = [string]$reasonText.label
                description = [string]$reasonText.description
                check_points = @(foreach ($point in $reasonText.check_points) { [string]$point })
            }
        }
        $findings = New-Object System.Collections.Generic.List[object]
        foreach ($finding in $view.findings) {
            $findingText = $script:TextCatalog.rules.($finding.rule_id)
            $findings.Add([pscustomobject][ordered]@{
                rule_id = [string]$finding.rule_id
                rule_version = [string]$finding.rule_version
                severity = [string]$finding.severity
                reason_code = [string]$finding.reason_code
                title = [string]$findingText.title
                description = [string]$findingText.description
                check_points = @(foreach ($point in $findingText.check_points) { [string]$point })
            })
        }
        $boundaryText = $script:TextCatalog.boundaries
        $explanation = [pscustomobject][ordered]@{
            schema_version = 1
            record_type = 'AssessmentExplanation'
            locale = 'ja-JP'
            text_version = 'sumi-guard-assessment-ja/1.0.0'
            assessment_view = $view
            status_label = [string]$statusText.label
            status_description = [string]$statusText.description
            check_points = @(foreach ($point in $statusText.check_points) { [string]$point })
            reason = $reason
            findings = $findings.ToArray()
            boundaries = [pscustomobject][ordered]@{
                policy = [string]$boundaryText.policy
                approval = [string]$boundaryText.approval
                execution = [string]$boundaryText.execution
                source_authenticity = [string]$boundaryText.source_authenticity
            }
            display_only = $true
            content_included = $false
            source_excerpt_included = $false
        }
        return Get-SumiGuardExplanationResult -Status 'EXPLAINED' -Explanation $explanation
    }
    catch {
        return Get-SumiGuardExplanationResult -Status 'EXPLANATION_FAILED'
    }
}

Export-ModuleMember -Function Get-SumiGuardAssessmentExplanation
