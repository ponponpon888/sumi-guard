[CmdletBinding()]
param()

# Synthetic tests for tools/Show-SumiGuardHistory.ps1 and the History action of
# tools/SumiGuardLite.ps1. Every store is a disposable folder under the temp
# folder, filled only with synthetic records; no real store is opened. The
# assessment store sets a Windows DACL, so the cases that read a real
# AssessmentStore run only on Windows; elsewhere they are reported as not run,
# never as passed. Expected Japanese text is read from the same resource the
# tool uses, so this file stays ASCII.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$srcRoot = Join-Path $projectRoot 'src'
$toolPath = Join-Path (Join-Path $projectRoot 'tools') 'Show-SumiGuardHistory.ps1'
$litePath = Join-Path (Join-Path $projectRoot 'tools') 'SumiGuardLite.ps1'
$assessmentManifest = Join-Path (Join-Path $srcRoot 'SumiGuard.AssessmentStore') 'SumiGuard.AssessmentStore.psd1'
$commandAssessmentManifest = Join-Path (Join-Path $srcRoot 'SumiGuard.CommandAssessment') 'SumiGuard.CommandAssessment.psd1'
$catalogPath = Join-Path (Join-Path $srcRoot 'SumiGuard.AssessmentExplanation') 'ja-JP.json'
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempRoot ('sumi-guard-history-tool-tests-' + [Guid]::NewGuid().ToString('N'))))
$onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
$hostExecutable = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$utf8 = New-Object System.Text.UTF8Encoding($false, $true)
$secretMarker = 'SYNTHETIC_SECRET_HISTORY_4c91e2'
$results = New-Object System.Collections.Generic.List[object]
$notRun = New-Object System.Collections.Generic.List[object]
$outputs = New-Object System.Collections.Generic.List[string]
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

function Invoke-Script {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )

    $all = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $Path) + $Arguments
    $output = & $hostExecutable @all 2>&1
    $text = (@($output | ForEach-Object { [string]$_ }) -join "`n")
    $outputs.Add($text)
    return [pscustomobject]@{ exit_code = $LASTEXITCODE; text = $text }
}

function Invoke-LiteHistory {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)

    return Invoke-Script -Path $litePath -Arguments (@('History') + $Arguments)
}

function Get-TestStoreRoot {
    param([Parameter(Mandatory = $true)][string]$Name)

    # A real assessment store, and marker files for the two stores History does
    # not read, which is what Lite checks before it reads anything.
    $root = Join-Path $testRoot $Name
    foreach ($pair in @(
        @('execution-store', '.sumi-guard-execution-store.json'),
        @('body-store', '.sumi-guard-store.json'))) {
        $folder = Join-Path $root $pair[0]
        $null = New-Item -ItemType Directory -Path $folder -Force
        [IO.File]::WriteAllBytes((Join-Path $folder $pair[1]), $utf8.GetBytes('{}'))
    }
    $created = SumiGuard.AssessmentStore\New-SumiGuardAssessmentStore -StorePath (Join-Path $root 'assessment-store')
    Assert-Test ($created.success) ('Store create failed: ' + $created.status)
    return $root
}

function Save-TestRecord {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$OccurredAt,
        [string]$Status = 'NO_DETECTION',
        [AllowNull()][string]$Reason = $null,
        [string]$RuleId = '',
        [string]$Ruleset = 'sumi-guard-command-rules/1.0.0'
    )

    $script:idCounter++
    $id = ('{0:x8}' -f $script:idCounter) + 'a1b2c3d4e5f60718293a4b5c'
    $findings = @()
    if (-not [string]::IsNullOrEmpty($RuleId)) {
        $expected = switch ($RuleId) {
            'SG-CMD-001' { @('HIGH', 'DOWNLOAD_TO_EXECUTION_FLOW') }
            'SG-CMD-002' { @('HIGH', 'SECURITY_CONTROL_DISABLE_MUTATION') }
            'SG-CMD-003' { @('MEDIUM', 'PERSISTENCE_REGISTRATION_MUTATION') }
        }
        $findings = @([pscustomobject][ordered]@{
            rule_id = $RuleId
            rule_version = '1.0.0'
            severity = $expected[0]
            reason_code = $expected[1]
        })
    }
    $assessment = [pscustomobject][ordered]@{
        schema_version = 1
        record_id = $id
        record_type = 'ExecutionSafetyAssessment'
        execution_id = $id
        occurred_at_utc = $OccurredAt
        assessment_status = $Status
        assessment_reason_code = $Reason
        ruleset_version = $Ruleset
        findings = $findings
        content_included = $false
        source_excerpt_included = $false
        monitor_action = 'WARN_ONLY'
        automatic_deny = $false
    }
    $saved = SumiGuard.AssessmentStore\Save-SumiGuardAssessment `
        -StorePath (Join-Path $Root 'assessment-store') `
        -Assessment $assessment `
        -EvaluationOrigin 'CLAUDE_PRETOOLUSE_HOOK' `
        -AssessmentScope 'POWERSHELL_COMMAND_V1' `
        -RelatedExecutionId $id
    Assert-Test ($saved.success) ('Save failed: ' + $saved.status)
    return $id
}

function Get-FolderHashList {
    param([Parameter(Mandatory = $true)][string]$Root)

    $rows = foreach ($file in @(Get-ChildItem -LiteralPath $Root -Recurse -Force -File | Sort-Object FullName)) {
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        $file.FullName.Substring($Root.Length) + '|' + $file.Length + '|' + $hash
    }
    return (@($rows) -join "`n")
}

function Get-LineIndex {
    param([Parameter(Mandatory = $true)][string]$Text, [Parameter(Mandatory = $true)][string]$Value)

    return $Text.IndexOf($Value, [StringComparison]::Ordinal)
}

try {
    $null = New-Item -ItemType Directory -Path $testRoot
    $catalog = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($catalogPath, $utf8))
    $text = $catalog.history
    $emptyText = [string]$text.empty
    $noMatchText = [string]$text.no_match

    $currentCase = 'day_range_and_failure_lines'
    . $toolPath -StorePath $testRoot
    $range = Get-SumiGuardHistoryDayRange -JapanDate '2026-12-04'
    Assert-Test ($range.from_utc -ceq '2026-12-03T15:00:00.0000000Z') ('from_utc was ' + $range.from_utc)
    Assert-Test ($range.to_utc -ceq '2026-12-04T14:59:59.9999999Z') ('to_utc was ' + $range.to_utc)
    foreach ($bad in @('2026/12/04', '2026-13-01', '2026-02-30', '20261204', ' 2026-12-04', 'today')) {
        Assert-Test ($null -eq (Get-SumiGuardHistoryDayRange -JapanDate $bad)) ('Bad date was accepted: ' + $bad)
    }
    $toolCatalog = Get-SumiGuardHistoryTextCatalog -CatalogPath $catalogPath
    Assert-Test ($null -ne $toolCatalog) 'The tool could not load its texts.'
    $failureCodes = @('READ_FAILED', 'INVALID_READ_RESULT', 'SOURCE_SCOPE_UNSUPPORTED', 'DUPLICATE_ASSESSMENT_ID',
        'INVALID_RECORD', 'UNSUPPORTED_RULESET', 'CONVERSION_FAILED', 'DEPENDENCY_UNAVAILABLE',
        'TEXT_CATALOG_UNAVAILABLE', 'EXPLANATION_FAILED', 'QUERY_FAILED', 'INVALID_FILTER',
        'CLI_INTERNAL_ERROR', 'SOMETHING_NEW')
    foreach ($code in $failureCodes) {
        $line = Get-SumiGuardHistoryFailureLine -Catalog $toolCatalog -Code $code
        Assert-Test ($line.EndsWith('[' + $code + ']')) ('Failure line has no fixed code: ' + $code)
        Assert-Test (-not $line.Contains($emptyText) -and -not $line.Contains($noMatchText)) ('Failure reads as empty: ' + $code)
    }
    foreach ($code in @('READ_FAILED', 'INVALID_READ_RESULT', 'DUPLICATE_ASSESSMENT_ID', 'INVALID_RECORD', 'OTHER')) {
        Assert-Test ([string]$text.failures.$code -cne $emptyText) ('Failure text equals the empty text: ' + $code)
    }
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ failure_codes = $failureCodes.Count })

    $currentCase = 'lite_history_refuses_without_stores'
    $noStores = Invoke-LiteHistory -Arguments @('-StoreRoot', (Join-Path $testRoot 'no-stores'))
    Assert-Test ($noStores.exit_code -eq 1) ('Exit code was ' + $noStores.exit_code)
    Assert-Test ($noStores.text.Contains('[STORES_NOT_READY]')) 'Missing stores were not reported as STORES_NOT_READY.'
    Assert-Test (-not (Test-Path -LiteralPath (Join-Path $testRoot 'no-stores'))) 'History created the store root.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ exit_code = $noStores.exit_code; created = $false })

    $currentCase = 'tool_read_failure_is_not_empty'
    $missingStore = Join-Path $testRoot 'no-such-store'
    $missing = Invoke-Script -Path $toolPath -Arguments @('-StorePath', $missingStore, '-Date', '2026-12-04')
    Assert-Test ($missing.exit_code -eq 1) ('Exit code was ' + $missing.exit_code)
    Assert-Test ($missing.text.Contains([string]$text.failures.READ_FAILED + ' [READ_FAILED]')) 'Missing store was not READ_FAILED.'
    Assert-Test (-not $missing.text.Contains($emptyText) -and -not $missing.text.Contains('[EMPTY]')) 'Read failure was shown as empty.'
    Assert-Test (-not (Test-Path -LiteralPath $missingStore)) 'The tool created a store.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ exit_code = $missing.exit_code })

    if ($onWindows) {
        Import-Module -Name $assessmentManifest -Force -ErrorAction Stop

        $currentCase = 'empty_store_says_empty'
        $stores = Get-TestStoreRoot -Name 'stores'
        $empty = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Date', '2026-12-04')
        Assert-Test ($empty.exit_code -eq 0) ('Exit code was ' + $empty.exit_code)
        Assert-Test ($empty.text.Contains($emptyText + ' [EMPTY]')) 'Empty store did not say EMPTY.'
        Assert-Test (-not $empty.text.Contains('[NO_MATCH]')) 'Empty store said NO_MATCH.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ exit_code = $empty.exit_code })

        # Japan day 2026-12-04 is 2026-12-03T15:00:00Z through 2026-12-04T14:59:59.9999999Z.
        $previousDay = Save-TestRecord -Root $stores -OccurredAt '2026-12-03T14:59:59Z'
        $firstOfDay = Save-TestRecord -Root $stores -OccurredAt '2026-12-03T15:00:00Z'
        $detected = Save-TestRecord -Root $stores -OccurredAt '2026-12-04T01:00:00Z' -Status 'DETECTED' -RuleId 'SG-CMD-002'
        $unassessable = Save-TestRecord -Root $stores -OccurredAt '2026-12-04T05:00:00Z' -Status 'UNASSESSABLE' -Reason 'DYNAMIC_COMMAND_TARGET'
        $lastOfDay = Save-TestRecord -Root $stores -OccurredAt '2026-12-04T14:59:59Z' -Status 'DETECTED' -RuleId 'SG-CMD-003'
        $nextDay = Save-TestRecord -Root $stores -OccurredAt '2026-12-04T15:00:00Z'
        $hashBefore = Get-FolderHashList -Root $stores

        $currentCase = 'records_but_no_match'
        $noMatch = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Date', '2026-11-01')
        Assert-Test ($noMatch.exit_code -eq 0) ('Exit code was ' + $noMatch.exit_code)
        Assert-Test ($noMatch.text.Contains($noMatchText + ' [NO_MATCH]')) 'Other day did not say NO_MATCH.'
        Assert-Test (-not $noMatch.text.Contains('[EMPTY]')) 'A store with records said EMPTY.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ exit_code = $noMatch.exit_code })

        $currentCase = 'japan_day_boundary_and_newest_first'
        $day = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Date', '2026-12-04')
        Assert-Test ($day.exit_code -eq 0) ('Exit code was ' + $day.exit_code)
        Assert-Test ($day.text.Contains('[LISTED]')) 'The list has no LISTED code.'
        Assert-Test ($day.text.Contains(([string]$text.count_line).Replace('{0}', '4').Replace('{1}', '4').Replace('{2}', '6'))) 'Counts are wrong.'
        Assert-Test ((Get-LineIndex $day.text $previousDay) -lt 0) 'A record from 2026-12-03T14:59:59Z (the previous Japan day) was listed.'
        Assert-Test ((Get-LineIndex $day.text $nextDay) -lt 0) 'A record from the next Japan day was listed.'
        $order = @($lastOfDay, $unassessable, $detected, $firstOfDay) | ForEach-Object { Get-LineIndex $day.text $_ }
        Assert-Test ($order[0] -ge 0 -and $order[0] -lt $order[1] -and $order[1] -lt $order[2] -and $order[2] -lt $order[3]) 'Records are not newest first.'
        Assert-Test ($day.text.Contains('23:59:59 ') -and $day.text.Contains('00:00:00 ')) 'Times are not shown in Japan time.'
        Assert-Test ($day.text.Contains([string]$catalog.rules.'SG-CMD-003'.title)) 'Finding title is missing.'
        Assert-Test ($day.text.Contains([string]$catalog.reasons.DYNAMIC_COMMAND_TARGET.label)) 'Reason label is missing.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ listed = 4; excluded = 2 })

        $currentCase = 'limit_is_applied'
        $limited = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Date', '2026-12-04', '-Limit', '2')
        Assert-Test ($limited.exit_code -eq 0) ('Exit code was ' + $limited.exit_code)
        Assert-Test ((Get-LineIndex $limited.text $lastOfDay) -ge 0 -and (Get-LineIndex $limited.text $unassessable) -ge 0) 'The newest two are missing.'
        Assert-Test ((Get-LineIndex $limited.text $detected) -lt 0 -and (Get-LineIndex $limited.text $firstOfDay) -lt 0) 'Limit was not applied.'
        Assert-Test ($limited.text.Contains(([string]$text.more_line).Replace('{0}', '2'))) 'The rest is not reported.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ shown = 2; more = 2 })

        $currentCase = 'status_filter_is_applied'
        $onlyDetected = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Date', '2026-12-04', '-Status', 'DETECTED')
        Assert-Test ($onlyDetected.exit_code -eq 0) ('Exit code was ' + $onlyDetected.exit_code)
        Assert-Test ((Get-LineIndex $onlyDetected.text $lastOfDay) -ge 0 -and (Get-LineIndex $onlyDetected.text $detected) -ge 0) 'Detected records are missing.'
        Assert-Test ((Get-LineIndex $onlyDetected.text $unassessable) -lt 0 -and (Get-LineIndex $onlyDetected.text $firstOfDay) -lt 0) 'Status filter was not applied.'
        Assert-Test ($onlyDetected.text.Contains(([string]$text.status_filter_line).Replace('{0}', [string]$catalog.statuses.DETECTED.label))) 'The filter is not shown.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ shown = 2 })

        $currentCase = 'invalid_arguments_are_refused'
        $badArguments = @(
            @(@('-Limit', '0'), 'INVALID_LIMIT'),
            @(@('-Limit', '201'), 'INVALID_LIMIT'),
            @(@('-Limit', 'abc'), 'INVALID_LIMIT'),
            @(@('-Status', 'detected'), 'INVALID_STATUS'),
            @(@('-Date', '2026/12/04'), 'INVALID_DATE'),
            @(@('-Id', 'ABC'), 'INVALID_ASSESSMENT_ID'),
            @(@('-Id', $detected.ToUpperInvariant()), 'INVALID_ASSESSMENT_ID'))
        foreach ($pair in $badArguments) {
            $refused = Invoke-LiteHistory -Arguments (@('-StoreRoot', $stores) + $pair[0])
            Assert-Test ($refused.exit_code -eq 1) ('Exit code was ' + $refused.exit_code + ' for ' + ($pair[0] -join ' '))
            Assert-Test ($refused.text.Contains('[' + $pair[1] + ']')) ('Expected ' + $pair[1] + ' for ' + ($pair[0] -join ' '))
        }
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ refused = $badArguments.Count })

        $currentCase = 'detail_shows_reason_and_check_points'
        $detail = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Id', $detected)
        Assert-Test ($detail.exit_code -eq 0) ('Exit code was ' + $detail.exit_code)
        Assert-Test ($detail.text.Contains('[DETAIL_FOUND]')) 'Detail has no DETAIL_FOUND code.'
        $rule = $catalog.rules.'SG-CMD-002'
        Assert-Test ($detail.text.Contains([string]$rule.title) -and $detail.text.Contains([string]$rule.description)) 'Finding is not explained.'
        Assert-Test ($detail.text.Contains([string]$text.check_points_heading)) 'Check points heading is missing.'
        foreach ($point in $rule.check_points) {
            Assert-Test ($detail.text.Contains('- ' + [string]$point)) 'A check point of the finding is missing.'
        }
        Assert-Test ($detail.text.Contains([string]$catalog.boundaries.execution)) 'The limits of the record are missing.'
        Assert-Test ($detail.text.Contains('2026-12-04 10:00:00')) 'Detail time is not Japan time.'
        $reasonDetail = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Id', $unassessable)
        $reasonText = $catalog.reasons.DYNAMIC_COMMAND_TARGET
        Assert-Test ($reasonDetail.exit_code -eq 0) ('Exit code was ' + $reasonDetail.exit_code)
        Assert-Test ($reasonDetail.text.Contains(([string]$text.reason_line).Replace('{0}', [string]$reasonText.label))) 'Reason is not shown.'
        Assert-Test ($reasonDetail.text.Contains('- ' + [string]$reasonText.check_points[0])) 'Reason check point is missing.'
        # The detail does not depend on the day: the previous-day record is found by ID.
        $otherDay = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Id', $previousDay)
        Assert-Test ($otherDay.exit_code -eq 0 -and $otherDay.text.Contains('[DETAIL_FOUND]')) 'A record of another day was not found by ID.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ details = 3 })

        $currentCase = 'unknown_id_is_not_found'
        $unknown = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Id', ('f' * 32))
        Assert-Test ($unknown.exit_code -eq 0) ('Exit code was ' + $unknown.exit_code)
        Assert-Test ($unknown.text.Contains([string]$text.not_found + ' [NOT_FOUND]')) 'Unknown ID was not NOT_FOUND.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ exit_code = $unknown.exit_code })

        $currentCase = 'store_files_are_unchanged'
        $hashAfter = Get-FolderHashList -Root $stores
        Assert-Test ($hashBefore -ceq $hashAfter) 'Store files changed while History ran.'
        Assert-Test (@($hashBefore -split "`n").Count -ge 5) 'The hash list does not cover the store files.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ files = @($hashBefore -split "`n").Count; unchanged = $true })

        $currentCase = 'output_carries_no_command_text_or_path'
        Import-Module -Name $commandAssessmentManifest -Force -ErrorAction Stop
        $real = SumiGuard.CommandAssessment\Invoke-SumiGuardCommandAssessment `
            -CommandText ("Set-MpPreference -DisableRealtimeMonitoring `$true # " + $secretMarker) `
            -ExecutionId '00000000000000000000000000007101' `
            -InterpreterKind 'WINDOWS_POWERSHELL' `
            -InterpreterVerified $true
        $saved = SumiGuard.AssessmentStore\Save-SumiGuardAssessment `
            -StorePath (Join-Path $stores 'assessment-store') -Assessment $real `
            -EvaluationOrigin 'CLAUDE_PRETOOLUSE_HOOK' `
            -RelatedExecutionId '00000000000000000000000000007101'
        Assert-Test ($saved.success) ('Save failed: ' + $saved.status)
        $realDay = ([DateTimeOffset]::Parse([string]$real.occurred_at_utc, [Globalization.CultureInfo]::InvariantCulture)).ToOffset(
            [TimeSpan]::FromMinutes(540)).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
        $realList = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Date', $realDay)
        $realDetail = Invoke-LiteHistory -Arguments @('-StoreRoot', $stores, '-Id', [string]$saved.assessment_id)
        Assert-Test ($realList.exit_code -eq 0 -and $realDetail.exit_code -eq 0) 'The real assessment could not be shown.'
        Assert-Test ($realDetail.text.Contains([string]$catalog.rules.'SG-CMD-002'.title)) 'The real detection is not shown.'
        foreach ($shown in $outputs) {
            Assert-Test (-not $shown.Contains($secretMarker) -and -not $shown.Contains('Set-MpPreference')) 'Output exposed command text.'
            Assert-Test ($shown.IndexOf($testRoot, [StringComparison]::OrdinalIgnoreCase) -lt 0) 'Output exposed a path.'
        }
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ outputs_checked = $outputs.Count; leaks = 0 })

        $currentCase = 'unsupported_record_stops_without_saying_empty'
        $oddStores = Get-TestStoreRoot -Name 'odd-stores'
        $null = Save-TestRecord -Root $oddStores -OccurredAt '2026-12-04T01:00:00Z' -Ruleset 'sumi-guard-command-rules/9.9.9'
        $odd = Invoke-LiteHistory -Arguments @('-StoreRoot', $oddStores, '-Date', '2026-11-01')
        Assert-Test ($odd.exit_code -eq 1) ('Exit code was ' + $odd.exit_code)
        Assert-Test ($odd.text.Contains([string]$text.failures.INVALID_RECORD + ' [UNSUPPORTED_RULESET]')) 'Unsupported record was not reported.'
        Assert-Test (-not $odd.text.Contains($noMatchText) -and -not $odd.text.Contains($emptyText)) 'Unsupported record was hidden as no match.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ exit_code = $odd.exit_code })

        $currentCase = 'broken_store_is_read_failed_not_empty'
        $brokenStores = Get-TestStoreRoot -Name 'broken-stores'
        $brokenMarker = Join-Path (Join-Path $brokenStores 'assessment-store') '.sumi-guard-assessment-store.json'
        [IO.File]::WriteAllBytes($brokenMarker, $utf8.GetBytes('{}'))
        $broken = Invoke-LiteHistory -Arguments @('-StoreRoot', $brokenStores)
        Assert-Test ($broken.exit_code -eq 1) ('Exit code was ' + $broken.exit_code)
        Assert-Test ($broken.text.Contains([string]$text.failures.READ_FAILED + ' [READ_FAILED]')) 'Broken store was not READ_FAILED.'
        Assert-Test (-not $broken.text.Contains($emptyText) -and -not $broken.text.Contains('[EMPTY]')) 'Broken store was shown as empty.'
        $brokenDetail = Invoke-LiteHistory -Arguments @('-StoreRoot', $brokenStores, '-Id', ('f' * 32))
        Assert-Test ($brokenDetail.exit_code -eq 1 -and $brokenDetail.text.Contains('[READ_FAILED]')) 'Broken store detail was not READ_FAILED.'
        Assert-Test (-not $brokenDetail.text.Contains('[NOT_FOUND]')) 'Broken store detail said NOT_FOUND.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ exit_code = $broken.exit_code })
    }
    else {
        foreach ($name in @('empty_store_says_empty', 'records_but_no_match', 'japan_day_boundary_and_newest_first',
            'limit_is_applied', 'status_filter_is_applied', 'invalid_arguments_are_refused',
            'detail_shows_reason_and_check_points', 'unknown_id_is_not_found', 'store_files_are_unchanged',
            'output_carries_no_command_text_or_path', 'unsupported_record_stops_without_saying_empty',
            'broken_store_is_read_failed_not_empty')) {
            $notRun.Add([pscustomobject][ordered]@{
                name = $name
                reason = 'AssessmentStore sets a Windows DACL; this host is not Windows.'
            })
        }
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
            (Split-Path -Leaf $resolvedForDelete) -like 'sumi-guard-history-tool-tests-*') {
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
