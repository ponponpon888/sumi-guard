[CmdletBinding()]
param(
    [ValidateSet('Table','Json','Object')]
    [string]$Format = 'Table',
    [string]$CorpusDirectory = (Join-Path $PSScriptRoot '../tests/fixtures/stop-corpus'),
    [string]$RulePath = (Join-Path $PSScriptRoot '../config/stop-rules.default.json')
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
foreach ($module in 'SumiGuard.Action','SumiGuard.StopPolicy') {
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
$fake = 'ghp_' + ('a1B2c3D4e5F6g7H8i9J0' * 2).Substring(0, 36)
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
        $json = ConvertTo-Json -InputObject $eventData -Depth 12 -Compress
        $parsed = ConvertFrom-SumiGuardHookEvent -Agent $case.agent -Json ($json.Replace('@FAKE_TOKEN@', $fake))
        if (-not $parsed.ok) { throw "Invalid event at $location" }
        # Optional: the branch the case assumes. Without it the branch is unknown.
        if ($null -ne $case.PSObject.Properties['git_branch']) {
            $parsed.action | Add-Member -NotePropertyName git_branch -NotePropertyValue $case.git_branch
        }
        $decision = Invoke-SumiGuardStopPolicy -Action $parsed.action -Rules $rules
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
$report = [pscustomobject]@{
    totals = $totals
    rules = @($counts.Values)
    mistakes = $errorsFound.ToArray()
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
