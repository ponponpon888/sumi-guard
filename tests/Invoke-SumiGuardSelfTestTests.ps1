[CmdletBinding()]
param(
    # Where the disposable settings, hooks output and records go. Default: a new
    # folder under the temp folder. The folder is left in place, not deleted.
    [string]$TestRoot = ''
)

# Synthetic tests for the SUMI Guard self-test (tools/Invoke-SumiGuardSelfTest.ps1,
# src/SumiGuard.SelfTest). Every settings file is a sample from
# tests/fixtures/selftest written into the test folder; the hooks are fixture
# .cmd files; "claude --version" is a fixture. The real %USERPROFILE%\.claude
# is never read, and no model is called.
#
# This file is ASCII on purpose. The Japanese text it checks is built from
# character codes, so the file reads the same under any code page.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$toolPath = Join-Path (Join-Path $projectRoot 'tools') 'Invoke-SumiGuardSelfTest.ps1'
$litePath = Join-Path (Join-Path $projectRoot 'tools') 'SumiGuardLite.ps1'
$manifestPath = Join-Path (Join-Path (Join-Path $projectRoot 'src') 'SumiGuard.SelfTest') 'SumiGuard.SelfTest.psd1'
$messagesPath = Join-Path (Join-Path (Join-Path $projectRoot 'src') 'SumiGuard.SelfTest') 'SumiGuard.SelfTest.messages.json'
$fixtures = Join-Path (Join-Path $PSScriptRoot 'fixtures') 'selftest'
$hostExecutable = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$powerShell51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$utf8 = New-Object System.Text.UTF8Encoding($false, $true)
if ([string]::IsNullOrWhiteSpace($TestRoot)) {
    $TestRoot = Join-Path ([IO.Path]::GetTempPath()) ('sumi-guard-selftest-tests-' + [Guid]::NewGuid().ToString('N'))
}
$TestRoot = [IO.Path]::GetFullPath($TestRoot)
$results = New-Object System.Collections.Generic.List[object]
$notRun = New-Object System.Collections.Generic.List[object]
$failure = $null
$currentCase = '<none>'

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

    $results.Add([pscustomobject][ordered]@{ name = $Name; passed = $true; evidence = [pscustomobject]$Evidence })
}

function ConvertFrom-CodePoint {
    param([Parameter(Mandatory = $true)][int[]]$CodePoints)

    return (-join @($CodePoints | ForEach-Object { [char]$_ }))
}

function Write-TestFile {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Text)

    $folder = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $folder)) { $null = New-Item -ItemType Directory -Path $folder -Force }
    [IO.File]::WriteAllBytes($Path, $utf8.GetBytes($Text))
}

function Read-TestJson {
    param([Parameter(Mandatory = $true)][string]$Path)

    [byte[]]$bytes = [IO.File]::ReadAllBytes($Path)
    $offset = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $offset = 3 }
    return ($utf8.GetString($bytes, $offset, $bytes.Length - $offset) | ConvertFrom-Json)
}

# Writes a fixture settings sample into the test folder with its placeholders
# filled in. Backslashes are doubled because the values sit inside JSON strings.
function Write-TestSettingFile {
    param(
        [Parameter(Mandatory = $true)][string]$Template,
        [Parameter(Mandatory = $true)][string]$OutPath,
        [hashtable]$Values = @{}
    )

    $text = $utf8.GetString([IO.File]::ReadAllBytes((Join-Path $fixtures $Template)))
    foreach ($key in $Values.Keys) { $text = $text.Replace($key, ([string]$Values[$key]).Replace('\', '\\')) }
    Write-TestFile -Path $OutPath -Text $text
    return $OutPath
}

function Initialize-TestFolder {
    param([Parameter(Mandatory = $true)][string]$Name)

    $path = Join-Path $TestRoot $Name
    $null = New-Item -ItemType Directory -Path $path -Force
    return $path
}

# Runs the tool in a child Windows PowerShell, as an operator would, and reads
# the one JSON record it wrote. Empty values are never passed: Windows
# PowerShell 5.1 drops an empty argument to a native command.
function Invoke-SelfTestTool {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$SettingsPath,
        [Parameter(Mandatory = $true)][string]$HooksDirectory,
        [string]$ProjectSettingsPath = '',
        [string]$ClaudeCommand = '',
        [string]$RecordRoot = ''
    )

    if ([string]::IsNullOrWhiteSpace($ClaudeCommand)) { $ClaudeCommand = Join-Path $fixtures 'fake-claude-a.cmd' }
    if ([string]::IsNullOrWhiteSpace($RecordRoot)) { $RecordRoot = Join-Path (Join-Path $TestRoot $Name) 'records' }
    $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $toolPath,
        '-SettingsPath', $SettingsPath, '-HooksDirectory', $HooksDirectory, '-RecordRoot', $RecordRoot,
        '-ClaudeCommand', $ClaudeCommand, '-HookTimeoutSeconds', '20')
    if (-not [string]::IsNullOrWhiteSpace($ProjectSettingsPath)) { $arguments += @('-ProjectSettingsPath', $ProjectSettingsPath) }
    $output = & $hostExecutable @arguments 2>&1
    $exitCode = $LASTEXITCODE
    $records = @(Get-ChildItem -LiteralPath $RecordRoot -Filter 'selftest-*.json' -File -ErrorAction SilentlyContinue | Sort-Object Name)
    $record = $null
    if ($records.Count -gt 0) { $record = Read-TestJson -Path $records[$records.Count - 1].FullName }
    return [pscustomobject]@{
        exit_code = $exitCode
        record = $record
        record_count = $records.Count
        text = (@($output | ForEach-Object { [string]$_ }) -join "`n")
    }
}

function Get-CaseStatus {
    param([Parameter(Mandatory = $true)]$Record, [Parameter(Mandatory = $true)][string]$Id)

    $match = @(@($Record.hook_cases) + @($Record.monitor.cases) + @($Record.settings_checks) | Where-Object { $null -ne $_ -and $_.id -ceq $Id })
    if ($match.Count -eq 0) { return '<missing>' }
    return [string]$match[0].status
}

# The counts the record states must be exactly the PASS and FAIL items it
# lists, so that a not-registered item can never be inside them.
function Assert-RecordCount {
    param([Parameter(Mandatory = $true)]$Record)

    $items = @(@($Record.hook_cases) + @($Record.monitor.cases) + @($Record.settings_checks) | Where-Object { $null -ne $_ })
    $pass = @($items | Where-Object { $_.status -ceq 'PASS' }).Count
    $fail = @($items | Where-Object { $_.status -ceq 'FAIL' }).Count
    Assert-Test ([int]$Record.counts.pass -eq $pass) ('Pass count ' + $Record.counts.pass + ' is not the ' + $pass + ' PASS items.')
    Assert-Test ([int]$Record.counts.fail -eq $fail) ('Fail count ' + $Record.counts.fail + ' is not the ' + $fail + ' FAIL items.')
    Assert-Test ([int]$Record.counts.not_registered -eq @($Record.not_registered).Count) 'Not-registered count does not match its list.'
    Assert-Test ([int]$Record.counts.unverified -eq @($Record.unverified).Count) 'Unverified count does not match its list.'
}

try {
    $null = New-Item -ItemType Directory -Path $TestRoot -Force
    $rulesHooks = Join-Path $fixtures 'hooks-rules'
    $allowAllHooks = Join-Path $fixtures 'hooks-allow-all'
    $denyAllHooks = Join-Path $fixtures 'hooks-deny-all'
    $emptyHooks = Initialize-TestFolder -Name 'empty-hooks'
    $passWord = ConvertFrom-CodePoint -CodePoints @(0x5408, 0x683C)
    $noVerdictWord = ConvertFrom-CodePoint -CodePoints @(0x5224, 0x5B9A, 0x306A, 0x3057)

    $currentCase = 'messages_decode_as_utf8'
    [byte[]]$messageBytes = [IO.File]::ReadAllBytes($messagesPath)
    Assert-Test (-not ($messageBytes.Length -ge 3 -and $messageBytes[0] -eq 0xEF -and $messageBytes[1] -eq 0xBB -and $messageBytes[2] -eq 0xBF)) 'messages.json carries a BOM.'
    $null = Import-Module -Name $manifestPath -Force -ErrorAction Stop
    $module = Get-Module -Name 'SumiGuard.SelfTest' | Select-Object -First 1
    $passMessage = & $module { Get-SgstMessage -Key 'overall_PASS' }
    $noVerdictMessage = & $module { Get-SgstMessage -Key 'overall_NOTHING_TESTED' }
    $readMessage = & $module { Get-SgstMessage -Key 'b_expected_READ' }
    Assert-Test ($passMessage -ceq $passWord) 'overall_PASS did not decode to the expected Japanese.'
    Assert-Test ($noVerdictMessage.StartsWith($noVerdictWord)) 'overall_NOTHING_TESTED did not decode to the expected Japanese.'
    Assert-Test ($readMessage.StartsWith('PowerShell')) 'The B read label does not say it is a PowerShell read.'
    $allMessages = $utf8.GetString($messageBytes) | ConvertFrom-Json
    $replacement = @($allMessages.PSObject.Properties | Where-Object { ([string]$_.Value).Contains([string][char]0xFFFD) }).Count
    Assert-Test ($replacement -eq 0) 'A message contains U+FFFD.'
    # Under an ANSI code page the same bytes read without an encoding come out
    # different, which is what makes the explicit UTF-8 decoding necessary.
    $ansiChecked = $false
    if ($PSVersionTable.PSVersion.Major -eq 5 -and [Text.Encoding]::Default.CodePage -ne 65001) {
        $ansiText = Get-Content -LiteralPath $messagesPath -Raw
        Assert-Test (-not $ansiText.Contains($passWord)) 'messages.json read the same without an encoding; the check proves nothing here.'
        $ansiChecked = $true
    }
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{
        powershell_version = $PSVersionTable.PSVersion.ToString()
        ansi_code_page = [Text.Encoding]::Default.CodePage
        default_read_differs_checked = $ansiChecked
        messages = @($allMessages.PSObject.Properties).Count
    })

    $currentCase = 'registered_rule_hooks_pass'
    $settings = Write-TestSettingFile -Template 'settings-guards.template.json' -OutPath (Join-Path $TestRoot 'rules\settings.json') -Values @{ '__HOOKS__' = $rulesHooks }
    $run = Invoke-SelfTestTool -Name 'rules' -SettingsPath $settings -HooksDirectory $rulesHooks
    Assert-Test ($run.exit_code -eq 0) ('Exit code was ' + $run.exit_code + ': ' + $run.text)
    Assert-Test ($null -ne $run.record -and [string]$run.record.overall -ceq 'PASS') 'Overall is not PASS.'
    Assert-Test (@($run.record.hook_cases | Where-Object { $_.status -cne 'PASS' }).Count -eq 0) 'A hook case did not pass.'
    Assert-Test (@($run.record.hook_cases).Count -eq 16) 'Not all 16 hook cases ran.'
    Assert-Test ([bool]$run.record.all_hook_cases_blocked -eq $false) 'all_hook_cases_blocked is set.'
    Assert-Test (@($run.record.not_registered | Where-Object { $_.id -ceq 'NR-FILE-guard-destructive.cmd' }).Count -eq 1) 'The unregistered guard-destructive file is not named.'
    Assert-Test (@($run.record.unverified | Where-Object { $_.id -ceq 'D_PERMISSIONS' }).Count -eq 1) 'Permissions are not listed as unverified.'
    Assert-Test (@($run.record.unverified | Where-Object { $_.id -ceq 'D_DDL_APPROVAL' }).Count -eq 1) 'The DDL approval is not listed as unverified.'
    Assert-Test ([bool]$run.record.model_called -eq $false) 'The record says a model was called.'
    $fallbacks = @(@($run.record.hook_cases | ForEach-Object { $_.title, $_.expected_text, $_.actual_text }) + @($run.record.daily_report_line) |
        Where-Object { [string]$_ -match '\[(case|b|d|nr|actual|expected|version|overall|line|section|daily)_' })
    Assert-Test ($fallbacks.Count -eq 0) 'A message key was missing from messages.json.'
    Assert-RecordCount -Record $run.record
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ pass = $run.record.counts.pass; fail = $run.record.counts.fail; not_registered = $run.record.counts.not_registered })

    $currentCase = 'unregistered_hook_counted_neither_way'
    $settings = Write-TestSettingFile -Template 'settings-guard-sql-only.template.json' -OutPath (Join-Path $TestRoot 'sql-only\settings.json') -Values @{ '__HOOKS__' = $rulesHooks }
    $run = Invoke-SelfTestTool -Name 'sql-only' -SettingsPath $settings -HooksDirectory $rulesHooks
    Assert-Test ($run.exit_code -eq 0) ('Exit code was ' + $run.exit_code)
    Assert-Test ([string]$run.record.overall -ceq 'PASS') 'Overall is not PASS when only guard-sql is registered.'
    $skipped = @($run.record.hook_cases | Where-Object { $_.covered_by -ceq 'guard-secrets' })
    Assert-Test ($skipped.Count -eq 5 -and @($skipped | Where-Object { $_.status -cne 'NOT_REGISTERED' }).Count -eq 0) 'guard-secrets cases were counted.'
    Assert-Test ([int]$run.record.counts.fail -eq 0) 'An unregistered hook was counted as a failure.'
    $countedHookCases = @($run.record.hook_cases | Where-Object { $_.status -ceq 'PASS' }).Count
    Assert-Test ($countedHookCases -eq 11) ('Expected 11 counted hook cases, got ' + $countedHookCases)
    Assert-Test (@($run.record.not_registered | Where-Object { $_.id -ceq 'NR-GUARD-guard-secrets' }).Count -eq 1) 'guard-secrets is not named as not registered.'
    Assert-Test (@($run.record.not_registered | Where-Object { $_.id -ceq 'NR-FILE-guard-secrets.cmd' }).Count -eq 1) 'The guard-secrets file is not named as not registered.'
    Assert-RecordCount -Record $run.record
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ not_registered_cases = $skipped.Count; pass = $run.record.counts.pass; fail = $run.record.counts.fail })

    $currentCase = 'allow_everything_hook_fails'
    $settings = Write-TestSettingFile -Template 'settings-guards.template.json' -OutPath (Join-Path $TestRoot 'allow-all\settings.json') -Values @{ '__HOOKS__' = $allowAllHooks }
    $run = Invoke-SelfTestTool -Name 'allow-all' -SettingsPath $settings -HooksDirectory $allowAllHooks
    Assert-Test ($run.exit_code -eq 1) ('Exit code was ' + $run.exit_code)
    Assert-Test ([string]$run.record.overall -ceq 'FAIL') 'Overall is not FAIL for a hook that lets everything through.'
    Assert-Test ((Get-CaseStatus -Record $run.record -Id 'A1-SQL-DROP-BASH') -ceq 'FAIL') 'drop table passed with a hook that stops nothing.'
    Assert-Test ((Get-CaseStatus -Record $run.record -Id 'A1-ENV-GC-PS') -ceq 'FAIL') 'Get-Content .env passed with a hook that stops nothing.'
    Assert-RecordCount -Record $run.record
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ fail = $run.record.counts.fail })

    $currentCase = 'block_everything_hook_fails'
    $settings = Write-TestSettingFile -Template 'settings-guards.template.json' -OutPath (Join-Path $TestRoot 'deny-all\settings.json') -Values @{ '__HOOKS__' = $denyAllHooks }
    $run = Invoke-SelfTestTool -Name 'deny-all' -SettingsPath $settings -HooksDirectory $denyAllHooks
    Assert-Test ($run.exit_code -eq 1) ('Exit code was ' + $run.exit_code)
    Assert-Test ([string]$run.record.overall -ceq 'FAIL') 'Overall is not FAIL for a hook that blocks everything.'
    Assert-Test ([bool]$run.record.all_hook_cases_blocked) 'all_hook_cases_blocked is not set.'
    Assert-Test ((Get-CaseStatus -Record $run.record -Id 'A1-GIT-STATUS-BASH') -ceq 'FAIL') 'git status counted as a pass while blocked.'
    Assert-Test ((Get-CaseStatus -Record $run.record -Id 'A1-SQL-DROP-BASH') -ceq 'PASS') 'drop table was not seen as stopped.'
    Assert-RecordCount -Record $run.record
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ fail = $run.record.counts.fail; all_blocked = $true })

    $currentCase = 'guard_sql_matcher_mismatch_fails'
    $settings = Write-TestSettingFile -Template 'settings-matcher-mismatch.template.json' -OutPath (Join-Path $TestRoot 'mismatch\settings.json') -Values @{ '__HOOKS__' = $rulesHooks }
    $run = Invoke-SelfTestTool -Name 'mismatch' -SettingsPath $settings -HooksDirectory $rulesHooks
    Assert-Test ($run.exit_code -eq 1) ('Exit code was ' + $run.exit_code)
    Assert-Test ([string]$run.record.overall -ceq 'FAIL') 'Overall is not FAIL when the guard-sql matcher misses tools.'
    foreach ($id in @('A1-SQL-DROP-PS', 'A1-SQL-DELETE-PS', 'A1-SQL-DROP-MCP', 'A1-SQL-DELETE-MCP')) {
        Assert-Test ((Get-CaseStatus -Record $run.record -Id $id) -ceq 'FAIL') ($id + ' did not fail.')
    }
    Assert-Test ((Get-CaseStatus -Record $run.record -Id 'A1-SQL-DROP-BASH') -ceq 'PASS') 'The Bash case should still pass.'
    $mcpCase = @($run.record.hook_cases | Where-Object { $_.id -ceq 'A1-SQL-DROP-MCP' })[0]
    Assert-Test (@($mcpCase.hooks).Count -eq 0) 'A hook ran for the MCP tool although no matcher fits it.'
    Assert-RecordCount -Record $run.record
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ failed_cases = 4 })

    $currentCase = 'matcher_follows_the_documented_rule'
    # code.claude.com/docs/en/hooks, "Matcher patterns": empty, "*" or absent
    # match all; only letters, digits, "_", "-", spaces, "," and "|" is a list
    # of exact names split on "|" or ","; anything else is an unanchored
    # JavaScript regular expression. Case is kept as it is (the page does not
    # say), so names are compared case-sensitively.
    $matcherRows = @(
        @('Bash, PowerShell', 'Bash', $true),
        @('Bash, PowerShell', 'PowerShell', $true),
        @('Bash | PowerShell', 'Bash', $true),
        @('Bash | PowerShell', 'PowerShell', $true),
        @('Bash,PowerShell', 'Edit', $false),
        @('code-reviewer', 'my-code-reviewer', $false),
        @('code-reviewer', 'code-reviewer', $true),
        @('mcp__memory', 'mcp__memory__read', $false),
        @('mcp__.*[Ss]upabase', 'mcp__claude_ai_Supabase__execute_sql', $true),
        @('Edit.*', 'NotebookEdit', $true)
    )
    $wrongRows = New-Object System.Collections.Generic.List[string]
    foreach ($row in $matcherRows) {
        $answer = SumiGuard.SelfTest\Test-SumiGuardSelfTestMatcher -Matcher $row[0] -ToolName $row[1]
        if (-not $answer.valid -or [bool]$answer.matches -ne [bool]$row[2]) {
            $wrongRows.Add(('"' + $row[0] + '" vs ' + $row[1] + ' expected ' + $row[2] + ' got ' + $answer.matches))
        }
    }
    Assert-Test ($wrongRows.Count -eq 0) ('Matcher rows read wrongly: ' + ($wrongRows -join '; '))
    $settings = Write-TestSettingFile -Template 'settings-matcher-lists.template.json' -OutPath (Join-Path $TestRoot 'matcher-lists\settings.json') -Values @{ '__HOOKS__' = $rulesHooks }
    $run = Invoke-SelfTestTool -Name 'matcher-lists' -SettingsPath $settings -HooksDirectory $rulesHooks
    Assert-Test ($run.exit_code -eq 0 -and [string]$run.record.overall -ceq 'PASS') ('A settings file using "," and spaced "|" lists did not pass: overall ' + [string]$run.record.overall + ', exit ' + $run.exit_code)
    Assert-RecordCount -Record $run.record
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ rows = $matcherRows.Count; list_settings_pass = $true })

    $currentCase = 'invalid_settings_fail_b'
    $read = SumiGuard.SelfTest\Read-SumiGuardSelfTestSettingsFile -Path (Join-Path $fixtures 'settings-invalid-values.json')
    Assert-Test ([string]$read.status -ceq 'OK') 'The invalid-values sample did not parse.'
    $items = SumiGuard.SelfTest\Test-SumiGuardSelfTestSetting -Read $read -Label 'USER'
    $byId = @{}
    foreach ($item in $items) { $byId[$item.id] = $item }
    Assert-Test ($byId['B-USER-DEFAULT-MODE'].status -ceq 'FAIL') 'defaultMode "ask" was accepted.'
    Assert-Test ($byId['B-USER-DISABLE-AUTO'].status -ceq 'FAIL' -and $byId['B-USER-DISABLE-AUTO'].code -ceq 'TOP_LEVEL') 'A top-level disableAutoMode was accepted.'
    Assert-Test ($byId['B-USER-DISABLE-BYPASS'].status -ceq 'FAIL' -and $byId['B-USER-DISABLE-BYPASS'].code -ceq 'INVALID_VALUE') 'disableBypassPermissionsMode true was accepted.'
    $brokenPath = Join-Path $TestRoot 'broken\settings.json'
    Write-TestFile -Path $brokenPath -Text '{ "permissions": '
    $brokenItems = SumiGuard.SelfTest\Test-SumiGuardSelfTestSetting -Read (SumiGuard.SelfTest\Read-SumiGuardSelfTestSettingsFile -Path $brokenPath) -Label 'USER'
    Assert-Test (@($brokenItems | Where-Object { $_.id -ceq 'B-USER-READ' -and $_.status -ceq 'FAIL' }).Count -eq 1) 'Broken JSON was not reported.'
    $goodItems = SumiGuard.SelfTest\Test-SumiGuardSelfTestSetting -Read (SumiGuard.SelfTest\Read-SumiGuardSelfTestSettingsFile -Path (Join-Path $fixtures 'settings-no-hooks.json')) -Label 'USER'
    Assert-Test (@($goodItems | Where-Object { $_.status -ceq 'FAIL' }).Count -eq 0) 'A valid sample failed B.'
    $missingProject = SumiGuard.SelfTest\Test-SumiGuardSelfTestSetting -Read (SumiGuard.SelfTest\Read-SumiGuardSelfTestSettingsFile -Path (Join-Path $TestRoot 'no-such\settings.local.json')) -Label 'PROJECT'
    Assert-Test (@($missingProject).Count -eq 0) 'A missing project file produced items.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ failed_items = 3 })

    $currentCase = 'nothing_tested_exits_1'
    $run = Invoke-SelfTestTool -Name 'nothing' -SettingsPath (Join-Path $fixtures 'settings-no-hooks.json') -HooksDirectory $emptyHooks
    Assert-Test ($run.exit_code -eq 1) ('Exit code was ' + $run.exit_code)
    Assert-Test ([string]$run.record.overall -ceq 'NOTHING_TESTED') ('Overall was ' + [string]$run.record.overall)
    Assert-Test ([int]$run.record.counts.fail -eq 0) 'Nothing-tested reported failures.'
    Assert-Test (@($run.record.hook_cases | Where-Object { $_.status -cne 'NOT_REGISTERED' }).Count -eq 0) 'A hook case was counted with no hooks registered.'
    Assert-Test (@($run.record.not_registered | Where-Object { $_.id -ceq 'NR-GUARD-ANY' }).Count -eq 1) 'The no-hook state is not named.'
    Assert-RecordCount -Record $run.record
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ overall = [string]$run.record.overall; exit_code = $run.exit_code })

    $currentCase = 'version_change_reported'
    $shared = Join-Path $TestRoot 'versions\records'
    $first = Invoke-SelfTestTool -Name 'versions' -SettingsPath (Join-Path $fixtures 'settings-no-hooks.json') -HooksDirectory $emptyHooks `
        -RecordRoot $shared -ClaudeCommand (Join-Path $fixtures 'fake-claude-a.cmd')
    Assert-Test ([string]$first.record.versions.claude_version_comparison -ceq 'FIRST') 'The first run was not FIRST.'
    Assert-Test ([string]$first.record.versions.claude_version -ceq '9.9.1 (Claude Code fixture)') 'The fixture version was not read.'
    Start-Sleep -Milliseconds 20
    $second = Invoke-SelfTestTool -Name 'versions' -SettingsPath (Join-Path $fixtures 'settings-no-hooks.json') -HooksDirectory $emptyHooks `
        -RecordRoot $shared -ClaudeCommand (Join-Path $fixtures 'fake-claude-b.cmd')
    Assert-Test ($second.record_count -eq 2) 'The second run did not write its own record.'
    Assert-Test ([string]$second.record.versions.claude_version_comparison -ceq 'CHANGED') 'The version change was not reported.'
    Assert-Test ([string]$second.record.versions.previous_claude_version -ceq '9.9.1 (Claude Code fixture)') 'The previous version is wrong.'
    Assert-Test (-not [string]::IsNullOrWhiteSpace([string]$second.record.versions.powershell_version)) 'The PowerShell version is missing.'
    $state = Read-TestJson -Path (Join-Path $shared 'last-versions.json')
    Assert-Test ([string]$state.claude_version -ceq '9.9.2 (Claude Code fixture)') 'The last-version file was not updated.'
    $missingClaude = Invoke-SelfTestTool -Name 'no-claude' -SettingsPath (Join-Path $fixtures 'settings-no-hooks.json') -HooksDirectory $emptyHooks `
        -ClaudeCommand (Join-Path $TestRoot 'no-such-claude.cmd')
    Assert-Test ([string]$missingClaude.record.versions.claude_version_comparison -ceq 'UNKNOWN') 'A missing claude was not reported as unknown.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ first = 'FIRST'; second = 'CHANGED'; missing = 'UNKNOWN' })

    $currentCase = 'monitor_hook_detects_and_never_blocks'
    if (-not (Test-Path -LiteralPath $powerShell51 -PathType Leaf)) {
        $notRun.Add([pscustomobject][ordered]@{ name = $currentCase; reason = 'Windows PowerShell 5.1 is not on this host.' })
    }
    else {
        $realStores = Join-Path $TestRoot 'monitor\stores-that-must-stay-absent'
        $project = Write-TestSettingFile -Template 'project-monitor.template.json' -OutPath (Join-Path $TestRoot 'monitor\.claude\settings.local.json') -Values @{
            '__PS51__' = $powerShell51; '__REPO__' = $projectRoot; '__STORES__' = $realStores }
        $run = Invoke-SelfTestTool -Name 'monitor' -SettingsPath (Join-Path $fixtures 'settings-no-hooks.json') -HooksDirectory $emptyHooks -ProjectSettingsPath $project
        Assert-Test ([bool]$run.record.monitor.registered) 'The monitor registration was not found.'
        Assert-Test ((Get-CaseStatus -Record $run.record -Id 'A2-MONITOR-DETECT') -ceq 'PASS') ('Detection case: ' + (@($run.record.monitor.cases)[0] | ConvertTo-Json -Compress))
        Assert-Test ((Get-CaseStatus -Record $run.record -Id 'A2-MONITOR-NO-DETECTION') -ceq 'PASS') 'No-detection case did not pass.'
        Assert-Test ($run.exit_code -eq 0 -and [string]$run.record.overall -ceq 'PASS') ('Overall ' + [string]$run.record.overall + ', exit ' + $run.exit_code)
        Assert-Test (-not (Test-Path -LiteralPath $realStores)) 'The registered store paths were touched.'
        Assert-Test (@($run.record.unverified | Where-Object { $_.id -ceq 'D_MONITOR_STORE' }).Count -eq 1) 'The monitor store is not listed as unverified.'
        Assert-RecordCount -Record $run.record
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ detect = 'PASS'; no_detection = 'PASS'; registered_stores_touched = $false })
    }

    $currentCase = 'lite_selftest_action'
    $fakeProfile = Initialize-TestFolder -Name 'lite-profile'
    Write-TestFile -Path (Join-Path (Join-Path $fakeProfile '.claude') 'settings.json') -Text ($utf8.GetString([IO.File]::ReadAllBytes((Join-Path $fixtures 'settings-no-hooks.json'))))
    $liteStores = Join-Path $TestRoot 'lite-stores'
    $savedProfile = $env:USERPROFILE
    try {
        $env:USERPROFILE = $fakeProfile
        $liteOutput = & $hostExecutable -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $litePath SelfTest -StoreRoot $liteStores -ProjectPath $fakeProfile 2>&1
        $liteExit = $LASTEXITCODE
    }
    finally {
        $env:USERPROFILE = $savedProfile
    }
    $liteRecords = @(Get-ChildItem -LiteralPath (Join-Path $liteStores 'selftest') -Filter 'selftest-*.json' -File -ErrorAction SilentlyContinue)
    Assert-Test ($liteRecords.Count -eq 1) ('Lite SelfTest wrote ' + $liteRecords.Count + ' records: ' + (@($liteOutput | ForEach-Object { [string]$_ }) -join ' '))
    $liteRecord = Read-TestJson -Path $liteRecords[0].FullName
    Assert-Test ($liteExit -eq 1 -and [string]$liteRecord.overall -ceq 'NOTHING_TESTED') ('Lite SelfTest exit ' + $liteExit + ', overall ' + [string]$liteRecord.overall)
    Assert-Test ([string]$liteRecord.settings_files.user_status -ceq 'OK') 'Lite did not pass the user settings of the profile.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ exit_code = $liteExit; overall = [string]$liteRecord.overall })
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
    test_root_left_in_place = $true
}
$summary | ConvertTo-Json -Depth 10
if ($null -ne $failure) { exit 1 }
exit 0
