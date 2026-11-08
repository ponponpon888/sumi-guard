Set-StrictMode -Version 2.0

# Builds a plain-language daily report from assessment records that
# Get-SumiGuardAssessmentRecord already returned. This module reads no file,
# writes no file and never sees command text: assessment records carry none.
# Unknown or malformed records are counted, never guessed into a status.

$script:ReportSchemaVersion = 1
$script:MaximumListedFindings = 50

function Get-SumiGuardDailyReportOriginText {
    param([AllowNull()]$Code)

    switch ([string]$Code) {
        'CLAUDE_PRETOOLUSE_HOOK' { return 'Claude Code' }
        'CODEX_PRETOOLUSE_HOOK' { return 'Codex' }
        'MANAGED_EXECUTION' { return 'SUMI Guard経由の実行' }
        default { return '不明な記録元 [' + [string]$Code + ']' }
    }
}

function Get-SumiGuardDailyReportRuleText {
    param([AllowNull()]$RuleId)

    switch ([string]$RuleId) {
        'SG-CMD-001' { return 'インターネットから取ってきたものを、そのまま実行する流れ' }
        'SG-CMD-002' { return 'セキュリティや記録の仕組みを止める操作' }
        'SG-CMD-003' { return 'パソコンの起動時などに自動で動くよう登録する操作' }
        default { return '説明のないルール [' + [string]$RuleId + ']' }
    }
}

function Get-SumiGuardDailyReportSeverityText {
    param([AllowNull()]$Code)

    switch ([string]$Code) {
        'HIGH' { return '高' }
        'MEDIUM' { return '中' }
        default { return '不明' }
    }
}

function Get-SumiGuardDailyReportReasonText {
    param([AllowNull()]$Code)

    switch ([string]$Code) {
        'UNSUPPORTED_LANGUAGE' { return 'どのシェルで動くか確かめられないため、判定していません（導入時の設定で変わります。docs/45）' }
        'PARSE_INCOMPLETE' { return 'コマンドの書き方を最後まで読み取れませんでした（PowerShell 7 だけの書き方など）' }
        'CONTENT_UNAVAILABLE' { return 'コマンドの中身を受け取れませんでした' }
        'DYNAMIC_COMMAND_TARGET' { return '実行する対象が、実行するまで決まらない書き方でした' }
        'ENCODED_PAYLOAD_NOT_INSPECTED' { return '変換（エンコード）された中身は調べていません' }
        'NOT_EVALUATED_AT_CAPTURE' { return '記録したときに判定していません' }
        'RULE_ENGINE_ERROR' { return '判定の処理でエラーが起きました' }
        'NO_REASON' { return '理由の記録がありません' }
        default { return '説明のない理由 [' + [string]$Code + ']' }
    }
}

function ConvertTo-SumiGuardDailyReportTimestamp {
    param([AllowNull()]$Value)

    if ($Value -is [DateTimeOffset]) { return $Value.ToUniversalTime() }
    if ($Value -is [DateTime]) {
        if ($Value.Kind -eq [DateTimeKind]::Unspecified) { return $null }
        return ([DateTimeOffset]$Value.ToUniversalTime())
    }
    if ($Value -isnot [string] -or $Value.Length -gt 64 -or
        $Value -cnotmatch '(Z|[+-]\d{2}:\d{2})$') {
        # A time without an offset cannot be placed in a local day.
        return $null
    }
    $parsed = [DateTimeOffset]::MinValue
    if (-not [DateTimeOffset]::TryParse(
        $Value,
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind,
        [ref]$parsed)) {
        return $null
    }
    return $parsed.ToUniversalTime()
}

function Test-SumiGuardDailyReportProperty {
    param($Value, [string]$Name)

    return ($null -ne $Value -and $Value.PSObject.Properties.Name -contains $Name)
}

function ConvertTo-SumiGuardDailyReport {
    <#
    .SYNOPSIS
    Builds a plain-language daily report from assessment records.

    .DESCRIPTION
    Takes the records array returned by Get-SumiGuardAssessmentRecord and the
    local date to report. Records outside that local day are skipped. Test
    records (SYNTHETIC_TEST) are counted apart and never mixed into the totals.
    Returns counts and Markdown lines. Reads and writes nothing.

    .PARAMETER Records
    Records returned by Get-SumiGuardAssessmentRecord. May be empty.

    .PARAMETER Date
    Local date to report, as yyyy-MM-dd.

    .PARAMETER UtcOffsetMinutes
    Offset of the local day from UTC in minutes. Default 540 (Japan).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyCollection()][object[]]$Records = @(),
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Date,
        [ValidateRange(-840, 840)][int]$UtcOffsetMinutes = 540
    )

    $day = [DateTime]::MinValue
    if ($Date -cnotmatch '^\d{4}-\d{2}-\d{2}$' -or
        -not [DateTime]::TryParseExact(
            $Date, 'yyyy-MM-dd',
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::None,
            [ref]$day)) {
        return [pscustomobject][ordered]@{
            success = $false
            status = 'INVALID_DATE'
            lines = @()
        }
    }

    $offset = [TimeSpan]::FromMinutes($UtcOffsetMinutes)
    $dayStart = New-Object DateTimeOffset ($day.Year, $day.Month, $day.Day, 0, 0, 0, $offset)
    $dayEnd = $dayStart.AddDays(1)

    $checked = 0
    $detected = 0
    $noDetection = 0
    $unassessable = 0
    $evaluationFailed = 0
    $unknownStatus = 0
    $unreadable = 0
    $syntheticSkipped = 0
    $byOrigin = [ordered]@{}
    $unassessedReasons = [ordered]@{}
    $findingRows = New-Object System.Collections.Generic.List[object]

    foreach ($record in @($Records)) {
        if ($null -eq $record) { continue }
        if (-not (Test-SumiGuardDailyReportProperty $record 'occurred_at_utc') -or
            -not (Test-SumiGuardDailyReportProperty $record 'assessment_status') -or
            -not (Test-SumiGuardDailyReportProperty $record 'evaluation_origin')) {
            $unreadable++
            continue
        }
        $at = ConvertTo-SumiGuardDailyReportTimestamp -Value $record.occurred_at_utc
        if ($null -eq $at) {
            $unreadable++
            continue
        }
        if ($at -lt $dayStart -or $at -ge $dayEnd) { continue }

        $origin = [string]$record.evaluation_origin
        if ($origin -ceq 'SYNTHETIC_TEST') {
            $syntheticSkipped++
            continue
        }

        $checked++
        $originText = Get-SumiGuardDailyReportOriginText -Code $origin
        if (-not $byOrigin.Contains($originText)) { $byOrigin[$originText] = 0 }
        $byOrigin[$originText] = $byOrigin[$originText] + 1

        switch -CaseSensitive ([string]$record.assessment_status) {
            'DETECTED' {
                $detected++
                $findings = @()
                if (Test-SumiGuardDailyReportProperty $record 'findings') {
                    $findings = @($record.findings | Where-Object { $null -ne $_ })
                }
                $localTime = $at.ToOffset($offset).ToString('HH:mm', [Globalization.CultureInfo]::InvariantCulture)
                if ($findings.Count -eq 0) {
                    $findingRows.Add([pscustomobject]@{
                        at = $at; time = $localTime; origin = $originText
                        rule = '内容の分からない検知'; severity = '不明'
                    })
                }
                foreach ($finding in $findings) {
                    $ruleId = if (Test-SumiGuardDailyReportProperty $finding 'rule_id') { $finding.rule_id } else { $null }
                    $severity = if (Test-SumiGuardDailyReportProperty $finding 'severity') { $finding.severity } else { $null }
                    $findingRows.Add([pscustomobject]@{
                        at = $at; time = $localTime; origin = $originText
                        rule = Get-SumiGuardDailyReportRuleText -RuleId $ruleId
                        severity = Get-SumiGuardDailyReportSeverityText -Code $severity
                    })
                }
            }
            'NO_DETECTION' { $noDetection++ }
            'UNASSESSABLE' { $unassessable++ }
            'EVALUATION_FAILED' { $evaluationFailed++ }
            default { $unknownStatus++ }
        }
        if ([string]$record.assessment_status -cnotin @('DETECTED', 'NO_DETECTION')) {
            $reasonCode = if (Test-SumiGuardDailyReportProperty $record 'assessment_reason_code') {
                [string]$record.assessment_reason_code
            }
            else {
                ''
            }
            if ([string]::IsNullOrEmpty($reasonCode)) { $reasonCode = 'NO_REASON' }
            if ([string]$record.assessment_status -cnotin @('UNASSESSABLE', 'EVALUATION_FAILED')) {
                $reasonCode = 'UNKNOWN_STATUS:' + [string]$record.assessment_status
            }
            if (-not $unassessedReasons.Contains($reasonCode)) { $unassessedReasons[$reasonCode] = 0 }
            $unassessedReasons[$reasonCode] = $unassessedReasons[$reasonCode] + 1
        }
    }

    $sortedRows = @($findingRows | Sort-Object at)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# SUMI Guard 日報 ' + $Date + '（UTC' + $(if ($UtcOffsetMinutes -ge 0) { '+' } else { '-' }) +
        ([TimeSpan]::FromMinutes([Math]::Abs($UtcOffsetMinutes))).ToString('hh\:mm') + '）')
    $lines.Add('')
    $lines.Add('## まとめ')
    $lines.Add('')
    if ($checked -eq 0) {
        $lines.Add('- この日、SUMI Guardが確認したAIのコマンドはありませんでした。')
    }
    else {
        $lines.Add('- AIが実行しようとしたコマンドのうち、SUMI Guardが確認したもの: ' + $checked + '件')
        $lines.Add('- 注意が必要なもの: ' + $detected + '件')
        $lines.Add('- 確認しきれなかったもの: ' + ($unassessable + $evaluationFailed + $unknownStatus) + '件')
        foreach ($reasonKey in $unassessedReasons.Keys) {
            $reasonText = if ($reasonKey.StartsWith('UNKNOWN_STATUS:')) {
                '知らない判定 [' + $reasonKey.Substring(15) + ']'
            }
            else {
                Get-SumiGuardDailyReportReasonText -Code $reasonKey
            }
            $lines.Add('  - ' + $reasonText + ': ' + $unassessedReasons[$reasonKey] + '件')
        }
        $lines.Add('- 確認した範囲では問題が見つからなかったもの: ' + $noDetection + '件')
        $originParts = @($byOrigin.Keys | ForEach-Object { $_ + ' ' + $byOrigin[$_] + '件' })
        $lines.Add('- 記録元: ' + ($originParts -join '、'))
    }
    if ($unreadable -gt 0) {
        $lines.Add('- 形式が読めず数に入れなかった記録: ' + $unreadable + '件')
    }
    if ($syntheticSkipped -gt 0) {
        $lines.Add('- 試験データ（数に入れていません）: ' + $syntheticSkipped + '件')
    }

    if ($sortedRows.Count -gt 0) {
        $lines.Add('')
        $lines.Add('## 注意が必要だったもの')
        $lines.Add('')
        $shown = 0
        foreach ($row in $sortedRows) {
            if ($shown -ge $script:MaximumListedFindings) { break }
            $lines.Add('- ' + $row.time + ' ' + $row.origin + ' — ' + $row.rule + '（重大度: ' + $row.severity + '）')
            $shown++
        }
        if ($sortedRows.Count -gt $shown) {
            $lines.Add('- ほか ' + ($sortedRows.Count - $shown) + '件（Show-SumiGuardAssessments.ps1 で一覧を確認できます）')
        }
    }

    $lines.Add('')
    $lines.Add('## この日報で分からないこと')
    $lines.Add('')
    $lines.Add('- 実行する前に確認した記録です。実際に実行されたか、止められたかは、この日報では分かりません。')
    $lines.Add('- 確認しているのは Windows PowerShell のコマンドと、決められた数種類の危ない操作だけです。「問題が見つからなかった」は安全の保証ではありません。')
    $lines.Add('- コマンドの中身は保存していないので、この日報にも載りません。')

    return [pscustomobject][ordered]@{
        success = $true
        status = 'REPORT_BUILT'
        report_schema_version = $script:ReportSchemaVersion
        date = $Date
        utc_offset_minutes = $UtcOffsetMinutes
        checked_count = $checked
        detected_count = $detected
        no_detection_count = $noDetection
        unassessable_count = $unassessable
        evaluation_failed_count = $evaluationFailed
        unknown_status_count = $unknownStatus
        unreadable_count = $unreadable
        synthetic_skipped_count = $syntheticSkipped
        finding_count = $sortedRows.Count
        unassessed_reasons = [pscustomobject]$unassessedReasons
        content_included = $false
        lines = $lines.ToArray()
    }
}

Export-ModuleMember -Function @('ConvertTo-SumiGuardDailyReport')
