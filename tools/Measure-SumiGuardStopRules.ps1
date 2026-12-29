[CmdletBinding()]
param(
    [ValidateSet('Table','Json','Object')]
    [string]$Format = 'Table',
    [string]$CorpusDirectory,
    [string]$RulePath,
    [switch]$Baseline
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 leaves $PSScriptRoot empty in param defaults under -File.
if (-not $PSBoundParameters.ContainsKey('CorpusDirectory')) { $CorpusDirectory = Join-Path $PSScriptRoot '../tests/fixtures/stop-corpus' }
if (-not $PSBoundParameters.ContainsKey('RulePath')) { $RulePath = Join-Path $PSScriptRoot '../config/stop-rules.default.json' }
foreach ($module in 'SumiGuard.Action','SumiGuard.StopPolicy','SumiGuard.Inspection') {
    Import-Module (Join-Path $PSScriptRoot "../src/$module/$module.psd1") -Scope Local
}
$rules = Get-SumiGuardStopRuleSet -Path $RulePath
$counts = [ordered]@{}
foreach ($rule in $rules) {
    $counts[$rule.id] = [pscustomobject]@{
        rule = $rule.id
        correct = 0
        missed = 0
        false_positive = 0
    }
}
# An older rule file may lack a rule the corpus expects: count it as missed.
# An ID that the shipped rules do not have either is a typo in the corpus.
$shipped = @(Get-SumiGuardStopRuleSet -Path (Join-Path $PSScriptRoot '../config/stop-rules.default.json') | ForEach-Object { $_.id })
foreach ($id in $shipped) {
    if ($counts.Keys -cnotcontains $id) {
        $counts[$id] = [pscustomobject]@{ rule = $id; correct = 0; missed = 0; false_positive = 0 }
    }
}
$errorsFound = New-Object 'System.Collections.Generic.List[object]'
$totals = [ordered]@{ stop = 0; pass = 0 }
$timings = New-Object 'Collections.Generic.List[long]'
$timeouts = 0
$unverifiedCounts = @{}
$state = Join-Path ([IO.Path]::GetTempPath()) ('sumi-inspection-corpus-' + [guid]::NewGuid().ToString('N'))
$fixture = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../tests/fixtures/script-inspection'))
$fake = 'ghp_' + ('a1B2c3D4e5F6g7H8i9J0' * 2).Substring(0, 36)
try {
foreach ($group in 'stop','pass') {
    $file = "should-$group.jsonl"
    foreach ($line in [IO.File]::ReadLines((Join-Path $CorpusDirectory $file), [Text.Encoding]::UTF8)) {
        $totals[$group]++
        $location = $file + ':' + $totals[$group]
        $case = ConvertFrom-Json -InputObject $line
        $expected = $case.expect_rule
        if (($group -eq 'pass' -and $expected -cne 'none') -or
            ($group -eq 'stop' -and $counts.Keys -cnotcontains $expected)) {
            throw "Invalid expectation at $location"
        }
        $eventData = @{
            hook_event_name = 'PreToolUse'
            tool_name = $case.tool
            tool_input = $case.tool_input
        }
        if ($case.PSObject.Properties['fixture']) { $eventData.cwd = $fixture }
        if ($case.PSObject.Properties['prelude']) {
            $eventData.session_id = $location
            $priorSession = $location
            if ($case.PSObject.Properties['prelude_other_session']) { $priorSession += '-other' }
            foreach ($prior in $case.prelude) {
                $priorEvent = @{ hook_event_name = 'PreToolUse'; tool_name = $prior.tool; tool_input = $prior.tool_input; cwd = $fixture; session_id = $priorSession }
                $priorAction = ConvertFrom-SumiGuardHookEvent -Agent $case.agent -Json (ConvertTo-Json $priorEvent -Depth 12 -Compress)
                if (-not $priorAction.ok) { throw "Invalid prelude at $location" }
                if (-not $Baseline) { $null = Invoke-SumiGuardInspection -Action $priorAction.action -Rules $rules -StateDirectory $state }
            }
        }
        $json = ConvertTo-Json -InputObject $eventData -Depth 12 -Compress
        $parsed = ConvertFrom-SumiGuardHookEvent -Agent $case.agent -Json ($json.Replace('@FAKE_TOKEN@', $fake))
        if (-not $parsed.ok) { throw "Invalid event at $location" }
        # Optional: the branch the case assumes. Without it the branch is unknown.
        if ($null -ne $case.PSObject.Properties['git_branch']) {
            $parsed.action | Add-Member -NotePropertyName git_branch -NotePropertyValue $case.git_branch
        }
        $watch = [Diagnostics.Stopwatch]::StartNew()
        if ($Baseline) { $decision = Invoke-SumiGuardStopPolicy -Action $parsed.action -Rules $rules }
        else {
            $inspection = Invoke-SumiGuardInspection -Action $parsed.action -Rules $rules -StateDirectory $state
            $decision = $inspection.decision
            if ($inspection.timed_out) { $timeouts++ }
            foreach ($code in $inspection.unverified) {
                if (-not $unverifiedCounts.ContainsKey($code)) { $unverifiedCounts[$code] = 0 }
                $unverifiedCounts[$code]++
                if ($code -in 'INSPECTION_FAILED','SESSION_SAVE_FAILED','SESSION_UNAVAILABLE') { throw "Unexpected inspection error $code at $location" }
            }
            if ($case.PSObject.Properties['expect_location'] -and $decision.location -notlike ('*' + $case.expect_location)) { throw "Missing inspection location at $location" }
            if ($case.PSObject.Properties['expect_unverified'] -and $inspection.unverified -notcontains $case.expect_unverified) { throw "Missing unverified reason at $location" }
        }
        $timings.Add($watch.ElapsedMilliseconds)
        $actual = $decision.rule_id
        if ($actual -ceq $expected) {
            if ($actual -cne 'none') { $counts[$actual].correct++ }
            continue
        }
        # A wrong rule misses the expected ID and falsely fires another.
        if ($expected -cne 'none') { $counts[$expected].missed++ }
        if ($actual -cne 'none') { $counts[$actual].false_positive++ }
        $errorsFound.Add([pscustomobject]@{
            case_id = $location
            tool = $case.tool
            expected = $expected
            actual = $actual
            example = $case.tool_input | ConvertTo-Json -Compress -Depth 12
        })
    }
    if ($totals[$group] -eq 0) { throw "Empty corpus file: $file" }
}
}
finally { if ([IO.Directory]::Exists($state)) { [IO.Directory]::Delete($state, $true) } }
$sorted = @($timings | Sort-Object)
$report = [pscustomobject]@{
    totals = $totals
    rules = @($counts.Values)
    mistakes = $errorsFound.ToArray()
    timing = [ordered]@{ count = $sorted.Count; median_ms = $sorted[[int][Math]::Floor(($sorted.Count - 1) * 0.5)]; p95_ms = $sorted[[int][Math]::Floor(($sorted.Count - 1) * 0.95)]; max_ms = $sorted[-1]; timeouts = $timeouts }
    unverified = $unverifiedCounts
}
switch ($Format) {
    'Json' { ConvertTo-Json -InputObject $report -Depth 8 }
    'Object' { $report }
    'Table' {
        [pscustomobject]$totals | Format-Table
        $report.rules | Format-Table -AutoSize
        $report.mistakes | Format-Table -Wrap
    }
}
