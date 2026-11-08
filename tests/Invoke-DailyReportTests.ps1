[CmdletBinding()]
param()

# Synthetic tests for SumiGuard.DailyReport and tools/Show-SumiGuardDailyReport.ps1.
# The report cases feed hand-built records to the pure function and run on any
# host. The end-to-end case uses a real AssessmentStore and runs only on
# Windows because that store sets a Windows DACL; elsewhere it is reported as
# not run, never as passed.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$srcRoot = Join-Path $projectRoot 'src'
$reportManifest = Join-Path (Join-Path $srcRoot 'SumiGuard.DailyReport') 'SumiGuard.DailyReport.psd1'
$assessmentManifest = Join-Path (Join-Path $srcRoot 'SumiGuard.AssessmentStore') 'SumiGuard.AssessmentStore.psd1'
$commandAssessmentManifest = Join-Path (Join-Path $srcRoot 'SumiGuard.CommandAssessment') 'SumiGuard.CommandAssessment.psd1'
$toolPath = Join-Path (Join-Path $projectRoot 'tools') 'Show-SumiGuardDailyReport.ps1'
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempRoot ('sumi-guard-daily-report-tests-' + [Guid]::NewGuid().ToString('N'))))
$onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
$hostExecutable = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$secretMarker = 'SYNTHETIC_SECRET_REPORT_7d20b4'
$results = New-Object System.Collections.Generic.List[object]
$notRun = New-Object System.Collections.Generic.List[object]
$failure = $null
$currentCase = '<none>'
$idCounter = 0

function Assert-Test {
    param(
        [Parameter(Mandatory = $true)][bool]$Condition,
        [Parameter(Mandatory = $true)][string]$Message
    )

    if (-not $Condition) {
        throw [InvalidOperationException]::new($Message)
    }
}

function Add-TestResult {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Evidence
    )

    $results.Add([pscustomobject][ordered]@{
        name = $Name
        passed = $true
        evidence = [pscustomobject]$Evidence
    })
}

function Get-TestRecord {
    param(
        [Parameter(Mandatory = $true)]$OccurredAt,
        [string]$Status = 'NO_DETECTION',
        [string]$Origin = 'CLAUDE_PRETOOLUSE_HOOK',
        [object[]]$Findings = @()
    )

    $script:idCounter++
    $id = $script:idCounter.ToString('x32')
    return [pscustomobject][ordered]@{
        schema_version = 1
        assessment_id = $id
        record_type = 'ExecutionSafetyAssessment'
        execution_id = $id
        occurred_at_utc = $OccurredAt
        assessment_status = $Status
        assessment_reason_code = $null
        assessment_scope = 'WINDOWS_POWERSHELL_COMMAND_V1'
        evaluation_origin = $Origin
        ruleset_version = 'sumi-guard-command-rules/1.0.0'
        findings = $Findings
        content_included = $false
        source_excerpt_included = $false
    }
}

function Get-TestFinding {
    param([string]$RuleId = 'SG-CMD-002', [string]$Severity = 'HIGH')

    return [pscustomobject][ordered]@{
        rule_id = $RuleId
        rule_version = '1.0.0'
        severity = $Severity
        reason_code = 'SECURITY_CONTROL_DISABLE_MUTATION'
    }
}

function Get-ReportText {
    param([Parameter(Mandatory = $true)]$Report)

    return ($Report.lines -join "`n")
}

function Invoke-Tool {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)

    $all = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $toolPath) + $Arguments
    $output = & $hostExecutable @all 2>&1
    return [pscustomobject]@{
        exit_code = $LASTEXITCODE
        text = (@($output | ForEach-Object { [string]$_ }) -join "`n")
    }
}

try {
    $null = New-Item -ItemType Directory -Path $testRoot
    Import-Module -Name $reportManifest -Force -ErrorAction Stop

    $currentCase = 'invalid_date_is_refused'
    $bad = @('2026-13-01', '2026/11/08', '', 'yesterday') | ForEach-Object {
        SumiGuard.DailyReport\ConvertTo-SumiGuardDailyReport -Records @() -Date $_
    }
    Assert-Test (@($bad | Where-Object { $_.success -or $_.status -cne 'INVALID_DATE' }).Count -eq 0) (
        'An invalid date was accepted.')
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ refused = @($bad).Count })

    $currentCase = 'empty_day_says_nothing_checked'
    $empty = SumiGuard.DailyReport\ConvertTo-SumiGuardDailyReport -Records @() -Date '2026-11-08'
    $emptyText = Get-ReportText $empty
    Assert-Test ($empty.success -and $empty.checked_count -eq 0) 'Empty report did not build.'
    Assert-Test ($emptyText.Contains('確認したAIのコマンドはありませんでした')) 'Empty report has no empty-day line.'
    Assert-Test ($emptyText.Contains('この日報で分からないこと')) 'Empty report dropped the limits section.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ lines = $empty.lines.Count })

    $currentCase = 'local_day_boundary_and_counts'
    # Japan day 2026-11-08 runs 2026-11-07T15:00Z (inclusive) to 2026-11-08T15:00Z (exclusive).
    $records = @(
        (Get-TestRecord -OccurredAt '2026-11-07T14:59:59.9990000Z' -Status 'DETECTED' -Findings @(Get-TestFinding)),
        (Get-TestRecord -OccurredAt '2026-11-07T15:00:00.0000000Z'),
        (Get-TestRecord -OccurredAt '2026-11-08T05:02:00.0000000Z' -Status 'DETECTED' -Findings @(Get-TestFinding -RuleId 'SG-CMD-003' -Severity 'MEDIUM')),
        (Get-TestRecord -OccurredAt '2026-11-08T01:00:00.0000000Z' -Status 'DETECTED' -Origin 'CODEX_PRETOOLUSE_HOOK' -Findings @(Get-TestFinding -RuleId 'SG-CMD-001')),
        (Get-TestRecord -OccurredAt '2026-11-08T06:00:00.0000000Z' -Status 'UNASSESSABLE'),
        (Get-TestRecord -OccurredAt '2026-11-08T07:00:00.0000000Z' -Status 'EVALUATION_FAILED'),
        (Get-TestRecord -OccurredAt '2026-11-08T08:00:00.0000000Z' -Status 'DETECTED' -Origin 'SYNTHETIC_TEST' -Findings @(Get-TestFinding)),
        (Get-TestRecord -OccurredAt '2026-11-08T15:00:00.0000000Z' -Status 'DETECTED' -Findings @(Get-TestFinding))
    )
    $day = SumiGuard.DailyReport\ConvertTo-SumiGuardDailyReport -Records $records -Date '2026-11-08'
    $dayText = Get-ReportText $day
    Assert-Test ($day.checked_count -eq 5) ('checked_count was ' + $day.checked_count)
    Assert-Test ($day.detected_count -eq 2) ('detected_count was ' + $day.detected_count)
    Assert-Test ($day.no_detection_count -eq 1) ('no_detection_count was ' + $day.no_detection_count)
    Assert-Test ($day.unassessable_count -eq 1 -and $day.evaluation_failed_count -eq 1) 'Unassessed counts are wrong.'
    Assert-Test ($day.synthetic_skipped_count -eq 1) 'Synthetic record was not set apart.'
    Assert-Test ($dayText.Contains('確認しきれなかったもの: 2件')) 'Unassessed total line is wrong.'
    $codexAt = $dayText.IndexOf('- 10:00 Codex — インターネットから取ってきたもの', [StringComparison]::Ordinal)
    $claudeAt = $dayText.IndexOf('- 14:02 Claude Code — パソコンの起動時などに自動で動くよう登録する操作（重大度: 中）', [StringComparison]::Ordinal)
    Assert-Test ($codexAt -ge 0 -and $claudeAt -gt $codexAt) 'Findings are missing or not in time order.'
    Assert-Test ($dayText.Contains('記録元: Claude Code 4件、Codex 1件') -or $dayText.Contains('記録元: Codex 1件、Claude Code 4件')) 'Origin line is wrong.'
    Assert-Test (-not $dayText.Contains('23:59')) 'A record from the previous local day leaked in.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{
        checked = $day.checked_count
        detected = $day.detected_count
        synthetic_skipped = $day.synthetic_skipped_count
    })

    $currentCase = 'unknown_and_malformed_records_are_counted_not_guessed'
    $odd = @(
        (Get-TestRecord -OccurredAt '2026-11-08T02:00:00Z' -Status 'SOMETHING_NEW'),
        (Get-TestRecord -OccurredAt '2026-11-08T02:00:00Z' -Origin 'FUTURE_HOST'),
        (Get-TestRecord -OccurredAt '2026-11-08T02:00:00Z' -Status 'DETECTED' -Findings @(Get-TestFinding -RuleId 'SG-CMD-999' -Severity 'WEIRD')),
        (Get-TestRecord -OccurredAt '2026-11-08T02:00:00Z' -Status 'DETECTED'),
        (Get-TestRecord -OccurredAt 'not-a-time'),
        (Get-TestRecord -OccurredAt '2026-11-08T02:00:00'),
        [pscustomobject]@{ assessment_status = 'DETECTED' },
        $null
    )
    $oddReport = SumiGuard.DailyReport\ConvertTo-SumiGuardDailyReport -Records $odd -Date '2026-11-08'
    $oddText = Get-ReportText $oddReport
    Assert-Test ($oddReport.success) 'Odd records broke the report.'
    Assert-Test ($oddReport.unknown_status_count -eq 1) 'Unknown status was not counted apart.'
    Assert-Test ($oddReport.unreadable_count -eq 3) ('unreadable_count was ' + $oddReport.unreadable_count)
    Assert-Test ($oddReport.no_detection_count -eq 1) 'Unknown origin record lost its status.'
    Assert-Test ($oddText.Contains('不明な記録元 [FUTURE_HOST]')) 'Unknown origin is not shown as unknown.'
    Assert-Test ($oddText.Contains('説明のないルール [SG-CMD-999]（重大度: 不明）')) 'Unknown rule is not shown as unknown.'
    Assert-Test ($oddText.Contains('内容の分からない検知')) 'Detection without findings was dropped.'
    Assert-Test ($oddText.Contains('形式が読めず数に入れなかった記録: 3件')) 'Unreadable line is missing.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{
        unknown_status = $oddReport.unknown_status_count
        unreadable = $oddReport.unreadable_count
    })

    $currentCase = 'unassessed_reasons_are_explained'
    $why = @(
        (Get-TestRecord -OccurredAt '2026-11-08T02:00:00Z' -Status 'UNASSESSABLE'),
        (Get-TestRecord -OccurredAt '2026-11-08T02:01:00Z' -Status 'UNASSESSABLE'),
        (Get-TestRecord -OccurredAt '2026-11-08T02:02:00Z' -Status 'UNASSESSABLE'),
        (Get-TestRecord -OccurredAt '2026-11-08T02:03:00Z' -Status 'EVALUATION_FAILED'),
        (Get-TestRecord -OccurredAt '2026-11-08T02:04:00Z' -Status 'BRAND_NEW'),
        (Get-TestRecord -OccurredAt '2026-11-08T02:05:00Z' -Status 'UNASSESSABLE')
    )
    $why[0].assessment_reason_code = 'UNSUPPORTED_LANGUAGE'
    $why[1].assessment_reason_code = 'UNSUPPORTED_LANGUAGE'
    $why[2].assessment_reason_code = 'PARSE_INCOMPLETE'
    $why[3].assessment_reason_code = 'RULE_ENGINE_ERROR'
    $why[5].assessment_reason_code = 'SOMETHING_ELSE'
    $whyReport = SumiGuard.DailyReport\ConvertTo-SumiGuardDailyReport -Records $why -Date '2026-11-08'
    $whyText = Get-ReportText $whyReport
    Assert-Test ($whyText.Contains('確認しきれなかったもの: 6件')) 'Unassessed total is wrong.'
    Assert-Test ($whyText.Contains('  - どのシェルで動くか確かめられないため、判定していません') -and $whyText.Contains('docs/45）: 2件')) 'Unsupported-language reason is missing.'
    Assert-Test ($whyText.Contains('PowerShell 7 だけの書き方など）: 1件')) 'Parse reason is missing.'
    Assert-Test ($whyText.Contains('判定の処理でエラーが起きました: 1件')) 'Engine error reason is missing.'
    Assert-Test ($whyText.Contains('知らない判定 [BRAND_NEW]: 1件')) 'Unknown status is not shown as unknown.'
    Assert-Test ($whyText.Contains('説明のない理由 [SOMETHING_ELSE]: 1件')) 'Unknown reason is not shown as unknown.'
    Assert-Test ([int]$whyReport.unassessed_reasons.UNSUPPORTED_LANGUAGE -eq 2) 'unassessed_reasons is wrong.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ reasons = @($whyReport.unassessed_reasons.PSObject.Properties).Count })

    $currentCase = 'datetime_typed_timestamp_is_accepted'
    # PowerShell 7 ConvertFrom-Json turns ISO strings into DateTime (Kind Utc).
    $typed = Get-TestRecord -OccurredAt ([DateTime]::SpecifyKind([DateTime]'2026-11-08T03:00:00', [DateTimeKind]::Utc))
    $typedReport = SumiGuard.DailyReport\ConvertTo-SumiGuardDailyReport -Records @($typed) -Date '2026-11-08'
    Assert-Test ($typedReport.checked_count -eq 1 -and $typedReport.unreadable_count -eq 0) 'DateTime timestamp was not read.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ checked = $typedReport.checked_count })

    $currentCase = 'finding_list_is_capped'
    $many = @(1..60 | ForEach-Object {
        Get-TestRecord -OccurredAt ('2026-11-08T03:{0:00}:00Z' -f ($_ % 60)) -Status 'DETECTED' -Findings @(Get-TestFinding)
    })
    $manyReport = SumiGuard.DailyReport\ConvertTo-SumiGuardDailyReport -Records $many -Date '2026-11-08'
    $listed = @($manyReport.lines | Where-Object { $_ -like '- ??:?? Claude Code —*' }).Count
    Assert-Test ($listed -eq 50) ('Listed ' + $listed + ' findings.')
    Assert-Test ((Get-ReportText $manyReport).Contains('ほか 10件')) 'Overflow line is missing.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ listed = $listed; finding_count = $manyReport.finding_count })

    $currentCase = 'offset_changes_the_day_and_label'
    $edge = Get-TestRecord -OccurredAt '2026-11-08T02:00:00Z'
    $utcMinus = SumiGuard.DailyReport\ConvertTo-SumiGuardDailyReport -Records @($edge) -Date '2026-11-07' -UtcOffsetMinutes -300
    Assert-Test ($utcMinus.checked_count -eq 1) 'Negative offset did not move the record to the previous day.'
    Assert-Test ($utcMinus.lines[0].Contains('UTC-05:00')) ('Header was ' + $utcMinus.lines[0])
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ header_has_offset = $true })

    $currentCase = 'report_carries_no_command_text'
    Import-Module -Name $commandAssessmentManifest -Force -ErrorAction Stop
    $real = SumiGuard.CommandAssessment\Invoke-SumiGuardCommandAssessment `
        -CommandText ("Set-MpPreference -DisableRealtimeMonitoring `$true # " + $secretMarker) `
        -ExecutionId '00000000000000000000000000006101' `
        -InterpreterKind 'WINDOWS_POWERSHELL' `
        -InterpreterVerified $true
    $realRecord = Get-TestRecord -OccurredAt ([string]$real.occurred_at_utc) -Status ([string]$real.assessment_status) -Findings @($real.findings)
    $todayLocal = ([DateTimeOffset]::Parse([string]$real.occurred_at_utc, [Globalization.CultureInfo]::InvariantCulture)).ToOffset(
        [TimeSpan]::FromMinutes(540)).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $realReport = SumiGuard.DailyReport\ConvertTo-SumiGuardDailyReport -Records @($realRecord) -Date $todayLocal
    $realJson = $realReport | ConvertTo-Json -Depth 6 -Compress
    Assert-Test ($realReport.detected_count -eq 1) 'Real assessment was not reported as detected.'
    Assert-Test (-not $realJson.Contains($secretMarker) -and -not $realJson.Contains('Set-MpPreference')) 'Report exposed command text.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ detected = $realReport.detected_count; leaks = 0 })

    $currentCase = 'tool_reports_failure_for_missing_store'
    $missing = Invoke-Tool -Arguments @('-StorePath', (Join-Path $testRoot 'no-such-store'), '-Date', '2026-11-08')
    Assert-Test ($missing.exit_code -eq 1) ('Exit code was ' + $missing.exit_code)
    Assert-Test ($missing.text.StartsWith('Daily report: failed [')) 'Missing store did not report a fixed failure.'
    Assert-Test ($missing.text.IndexOf($testRoot, [StringComparison]::OrdinalIgnoreCase) -lt 0) 'Failure output exposed a path.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ exit_code = $missing.exit_code })

    $currentCase = 'tool_end_to_end_with_assessment_store'
    if ($onWindows) {
        Import-Module -Name $assessmentManifest -Force -ErrorAction Stop
        $store = Join-Path $testRoot 'assessment-store'
        $created = SumiGuard.AssessmentStore\New-SumiGuardAssessmentStore -StorePath $store
        Assert-Test ($created.success) ('Store create failed: ' + $created.status)
        $saved = SumiGuard.AssessmentStore\Save-SumiGuardAssessment `
            -StorePath $store -Assessment $real `
            -EvaluationOrigin 'CLAUDE_PRETOOLUSE_HOOK' `
            -RelatedExecutionId '00000000000000000000000000006101'
        Assert-Test ($saved.success) ('Save failed: ' + $saved.status)
        $outFile = Join-Path $testRoot 'report.md'
        $run = Invoke-Tool -Arguments @('-StorePath', $store, '-Date', $todayLocal, '-OutputPath', $outFile)
        Assert-Test ($run.exit_code -eq 0) ('Tool exit code was ' + $run.exit_code)
        [byte[]]$bytes = [IO.File]::ReadAllBytes($outFile)
        Assert-Test ($bytes.Length -gt 3 -and -not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'Report file has a BOM.'
        $fileText = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes)
        Assert-Test ($fileText.Contains('注意が必要なもの: 1件')) 'Report file lacks the detected count.'
        Assert-Test ($fileText.Contains('セキュリティや記録の仕組みを止める操作')) 'Report file lacks the finding.'
        Assert-Test (-not $fileText.Contains($secretMarker)) 'Report file exposed command text.'
        $again = Invoke-Tool -Arguments @('-StorePath', $store, '-Date', $todayLocal, '-OutputPath', $outFile)
        Assert-Test ($again.exit_code -eq 1 -and $again.text.Contains('[OUTPUT_EXISTS]')) 'Existing report file was not protected.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ file_bytes = $bytes.Length; overwrite_refused = $true })
    }
    else {
        $notRun.Add([pscustomobject][ordered]@{
            name = $currentCase
            reason = 'AssessmentStore sets a Windows DACL; this host is not Windows.'
        })
    }
}
catch {
    $ownAssertion = $_.Exception -is [InvalidOperationException] -and
        $_.Exception.GetType() -eq [InvalidOperationException]
    $failure = [pscustomobject][ordered]@{
        failure_stage = $currentCase
        failure_line = $_.InvocationInfo.ScriptLineNumber
        type = $_.Exception.GetType().FullName
        message = if ($ownAssertion) { $_.Exception.Message } else { '<withheld>' }
    }
}
finally {
    if (Test-Path -LiteralPath $testRoot) {
        $resolvedForDelete = [IO.Path]::GetFullPath($testRoot)
        if ($resolvedForDelete.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and
            (Split-Path -Leaf $resolvedForDelete) -like 'sumi-guard-daily-report-tests-*') {
            Remove-Item -LiteralPath $resolvedForDelete -Recurse -Force
        }
    }
}

$summary = [pscustomobject][ordered]@{
    success = $null -eq $failure
    powershell_version = $PSVersionTable.PSVersion.ToString()
    test_count = $results.Count
    results = $results.ToArray()
    not_run = $notRun.ToArray()
    failure = $failure
    failure_stage = if ($null -ne $failure) { $failure.failure_stage } else { $null }
    failure_line = if ($null -ne $failure) { $failure.failure_line } else { $null }
    failure_exception_type = if ($null -ne $failure) { $failure.type } else { $null }
    failed_cases = if ($null -ne $failure) { @($failure.failure_stage + ': ' + $failure.message) } else { @() }
    test_root_cleaned = -not (Test-Path -LiteralPath $testRoot)
}
$summary | ConvertTo-Json -Depth 10
if ($null -ne $failure) { exit 1 }
