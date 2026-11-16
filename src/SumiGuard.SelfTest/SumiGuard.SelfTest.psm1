Set-StrictMode -Version 2.0

# SUMI Guard self-test (docs/46-selftest.md).
#
# A1  Feeds fixed PreToolUse events to the hooks registered in the user
#     settings.json, run the way they are registered, and checks that the
#     "should stop" cases stop and the "should pass" cases pass. SUMI Guard's
#     own hooks are never run here: running the real MONITOR hook would add
#     self-test entries to the operator's records.
# A2  Runs a registered SUMI Guard MONITOR hook against throw-away stores
#     with the intent-save test seam, and checks the assessment and that the
#     hook never answers with a block.
# B   Reads the settings files. Writes nothing to them.
# C   Records the Claude Code and PowerShell versions next to the results.
# D   Lists what the self-test cannot measure, every time.
#
# No model is called. The only Claude Code invocation is "claude --version".
# This file is ASCII on purpose: Windows PowerShell 5.1 reads a BOM-less file
# as the ANSI code page, so the Japanese text lives in
# SumiGuard.SelfTest.messages.json and is decoded explicitly as UTF-8.

$script:SelfTestSchemaVersion = 1
$script:Utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:MessagesPath = Join-Path $PSScriptRoot 'SumiGuard.SelfTest.messages.json'
$script:Messages = $null
$script:ValidDefaultModes = @('default', 'manual', 'acceptEdits', 'plan', 'auto', 'dontAsk', 'bypassPermissions')
$script:ProbeToolNames = @('Bash', 'PowerShell', 'mcp__claude_ai_Supabase__execute_sql')
$script:HookFileExtensions = @('.mjs', '.cjs', '.js', '.ps1', '.py', '.sh', '.cmd', '.bat')
$script:MonitorHookLeaf = 'Invoke-SumiGuardMonitorHook.ps1'
$script:EnforcementHookLeaf = 'Invoke-SumiGuardEnforcementHook.ps1'
$script:MonitorStoreParameters = @('-ExecutionStorePath', '-LocalStorePath', '-AssessmentStorePath')
$script:DefaultHookTimeoutSeconds = 60
$script:MaximumDiagnosticLength = 200

# ---------------------------------------------------------------------------
# Small helpers. Property access is case-sensitive, as Claude Code's is, and
# never throws under strict mode on a missing property.

function Test-SgstProperty {
    param([AllowNull()]$Object, [Parameter(Mandatory = $true)][string]$Name)

    if ($null -eq $Object -or $Object -isnot [System.Management.Automation.PSCustomObject]) { return $false }
    return (@($Object.PSObject.Properties | Where-Object { $_.Name -ceq $Name }).Count -gt 0)
}

function Get-SgstProperty {
    param([AllowNull()]$Object, [Parameter(Mandatory = $true)][string]$Name)

    if (-not (Test-SgstProperty -Object $Object -Name $Name)) { return $null }
    return (@($Object.PSObject.Properties | Where-Object { $_.Name -ceq $Name }))[0].Value
}

# Always an array, never unrolled to a scalar or to $null.
function Get-SgstArray {
    param([AllowNull()]$Object, [Parameter(Mandatory = $true)][string]$Name)

    if (-not (Test-SgstProperty -Object $Object -Name $Name)) { return , @() }
    $value = (@($Object.PSObject.Properties | Where-Object { $_.Name -ceq $Name }))[0].Value
    if ($null -eq $value) { return , @() }
    if ($value -is [System.Array]) { return , $value }
    return , @($value)
}

function Get-SgstMessage {
    param([Parameter(Mandatory = $true)][string]$Key, [object[]]$Arguments = @())

    if ($null -eq $script:Messages) {
        [byte[]]$bytes = [IO.File]::ReadAllBytes($script:MessagesPath)
        $script:Messages = $script:Utf8Strict.GetString($bytes) | ConvertFrom-Json
    }
    $template = Get-SgstProperty -Object $script:Messages -Name $Key
    if ($null -eq $template) { return ('[' + $Key + ']') }
    if ($Arguments.Count -eq 0) { return [string]$template }
    return [string]::Format([Globalization.CultureInfo]::InvariantCulture, [string]$template, $Arguments)
}

function Limit-SgstText {
    param([AllowNull()][AllowEmptyString()][string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $firstLine = ($Text -split "`r?`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1)
    if ($null -eq $firstLine) { return '' }
    $firstLine = [string]$firstLine
    if ($firstLine.Length -gt $script:MaximumDiagnosticLength) {
        return $firstLine.Substring(0, $script:MaximumDiagnosticLength) + '...'
    }
    return $firstLine
}

function Write-SgstTextFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text,
        [switch]$CreateNew
    )

    $mode = if ($CreateNew) { [IO.FileMode]::CreateNew } else { [IO.FileMode]::Create }
    $stream = New-Object System.IO.FileStream($Path, $mode, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        [byte[]]$bytes = $script:Utf8NoBom.GetBytes($Text)
        $stream.Write($bytes, 0, $bytes.Length)
    }
    finally {
        $stream.Dispose()
    }
}

function Read-SgstJsonFile {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return [pscustomobject]@{ status = 'MISSING'; value = $null } }
    try {
        [byte[]]$bytes = [IO.File]::ReadAllBytes($Path)
    }
    catch {
        return [pscustomobject]@{ status = 'UNREADABLE'; value = $null }
    }
    $offset = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $offset = 3 }
    try {
        $text = $script:Utf8Strict.GetString($bytes, $offset, $bytes.Length - $offset)
    }
    catch {
        return [pscustomobject]@{ status = 'NOT_UTF8'; value = $null }
    }
    try {
        $parsed = $text | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        return [pscustomobject]@{ status = 'INVALID_JSON'; value = $null }
    }
    if ($null -eq $parsed -or $parsed -isnot [System.Management.Automation.PSCustomObject]) {
        return [pscustomobject]@{ status = 'NOT_OBJECT'; value = $null }
    }
    return [pscustomobject]@{ status = 'OK'; value = $parsed }
}

function ConvertTo-SgstCommandLineArgument {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value)

    # CommandLineToArgvW quoting: backslashes are literal except before a quote.
    if ($Value.Length -eq 0) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $builder = New-Object System.Text.StringBuilder
    $null = $builder.Append('"')
    $backslashes = 0
    foreach ($character in $Value.ToCharArray()) {
        if ($character -eq [char]'\') {
            $backslashes++
            continue
        }
        if ($character -eq [char]'"') {
            $null = $builder.Append([char]'\', ($backslashes * 2) + 1)
            $null = $builder.Append([char]'"')
        }
        else {
            if ($backslashes -gt 0) { $null = $builder.Append([char]'\', $backslashes) }
            $null = $builder.Append($character)
        }
        $backslashes = 0
    }
    if ($backslashes -gt 0) { $null = $builder.Append([char]'\', $backslashes * 2) }
    $null = $builder.Append('"')
    return $builder.ToString()
}

# Runs one command line through cmd.exe with standard input redirected from a
# file. A file redirect hands the child the exact bytes: writing through
# Process.StandardInput would let .NET add an encoding preamble.
function Invoke-SgstCommandLine {
    param(
        [Parameter(Mandatory = $true)][string]$CommandLine,
        [AllowEmptyString()][string]$InputPath = '',
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds,
        [AllowEmptyString()][string]$WorkingDirectory = ''
    )

    $commandShell = $env:ComSpec
    if ([string]::IsNullOrWhiteSpace($commandShell)) { $commandShell = Join-Path $env:SystemRoot 'System32\cmd.exe' }
    $tail = $CommandLine
    if ([string]::IsNullOrEmpty($InputPath)) { $tail = $tail + ' < NUL' } else { $tail = $tail + ' < "' + $InputPath + '"' }

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $commandShell
    $startInfo.Arguments = '/d /s /c "' + $tail + '"'
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true
    $startInfo.StandardOutputEncoding = $script:Utf8NoBom
    $startInfo.StandardErrorEncoding = $script:Utf8NoBom
    if (-not [string]::IsNullOrEmpty($WorkingDirectory) -and (Test-Path -LiteralPath $WorkingDirectory -PathType Container)) {
        $startInfo.WorkingDirectory = $WorkingDirectory
    }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        $null = $process.Start()
    }
    catch {
        $process.Dispose()
        return [pscustomobject]@{ started = $false; timed_out = $false; exit_code = $null; stdout = ''; stderr = '' }
    }
    try {
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        $errorTask = $process.StandardError.ReadToEndAsync()
        $exited = $process.WaitForExit([Math]::Max(1, $TimeoutSeconds) * 1000)
        if (-not $exited) {
            # cmd.exe alone would leave its child running, so the tree goes.
            try { $null = & taskkill.exe /PID $process.Id /T /F 2>&1 } catch { $null = $null }
            $null = $process.WaitForExit(5000)
            return [pscustomobject]@{ started = $true; timed_out = $true; exit_code = $null; stdout = ''; stderr = '' }
        }
        $process.WaitForExit()
        $stdout = if ($outputTask.Wait(5000)) { [string]$outputTask.Result } else { '' }
        $stderr = if ($errorTask.Wait(5000)) { [string]$errorTask.Result } else { '' }
        return [pscustomobject]@{ started = $true; timed_out = $false; exit_code = $process.ExitCode; stdout = $stdout; stderr = $stderr }
    }
    finally {
        $process.Dispose()
    }
}

# ---------------------------------------------------------------------------
# Settings and registrations.

function Read-SumiGuardSelfTestSettingsFile {
    <#
    .SYNOPSIS
    Reads one Claude Code settings file as strict UTF-8 JSON. Writes nothing.
    .OUTPUTS
    status (OK, MISSING, UNREADABLE, NOT_UTF8, INVALID_JSON, NOT_OBJECT) and settings.
    #>
    param([Parameter(Mandatory = $true)][string]$Path)

    $read = Read-SgstJsonFile -Path $Path
    return [pscustomobject]@{ status = [string]$read.status; settings = $read.value }
}

# Claude Code's rule (code.claude.com/docs/en/hooks, "Matcher patterns"):
# empty, "*" or absent matches every tool; a matcher of only letters, digits,
# "_", "-", spaces, "," and "|" is a list of exact names, split on "|" or ","
# with the surrounding spaces ignored; anything else is a JavaScript regular
# expression, unanchored. The page does not say whether names are compared
# case-sensitively; they are compared as they are written (docs/46).
function Test-SumiGuardSelfTestMatcher {
    <#
    .SYNOPSIS
    Says whether a hook matcher is readable and whether it selects a tool name.
    #>
    param([AllowNull()]$Matcher, [Parameter(Mandatory = $true)][string]$ToolName)

    if ($null -eq $Matcher) { return [pscustomobject]@{ valid = $true; matches = $true } }
    if ($Matcher -isnot [string]) { return [pscustomobject]@{ valid = $false; matches = $false } }
    if ($Matcher -ceq '' -or $Matcher -ceq '*') { return [pscustomobject]@{ valid = $true; matches = $true } }
    if ($Matcher -cmatch '^[A-Za-z0-9_| ,-]+$') {
        $names = @($Matcher -split '[|,]' | ForEach-Object { $_.Trim(' ') } | Where-Object { $_ -ne '' })
        return [pscustomobject]@{ valid = $true; matches = ($names -ccontains $ToolName) }
    }
    try {
        $regex = New-Object System.Text.RegularExpressions.Regex($Matcher, [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)
    }
    catch {
        return [pscustomobject]@{ valid = $false; matches = $false }
    }
    return [pscustomobject]@{ valid = $true; matches = $regex.IsMatch($ToolName) }
}

function Resolve-SgstHookPath {
    param([Parameter(Mandatory = $true)][string]$Token)

    $path = $Token.Trim().Trim('"').Trim("'")
    if ($path.Contains('$')) { return [pscustomobject]@{ path = $path; resolved = $false } }
    $path = [Environment]::ExpandEnvironmentVariables($path)
    if ($path.StartsWith('~')) { $path = $env:USERPROFILE + $path.Substring(1) }
    return [pscustomobject]@{ path = $path; resolved = $true }
}

function Get-SgstHookScriptPath {
    param([AllowNull()]$Command, [string[]]$Arguments = @())

    $tokens = New-Object System.Collections.Generic.List[string]
    foreach ($argument in $Arguments) { $tokens.Add([string]$argument) }
    if ($Command -is [string]) {
        foreach ($match in [regex]::Matches($Command, '"([^"]+)"|''([^'']+)''|(\S+)')) {
            foreach ($groupIndex in 1, 2, 3) {
                if ($match.Groups[$groupIndex].Success) { $tokens.Add($match.Groups[$groupIndex].Value) }
            }
        }
    }
    $found = New-Object System.Collections.Generic.List[object]
    foreach ($token in $tokens) {
        $extension = [IO.Path]::GetExtension($token.Trim().Trim('"').Trim("'"))
        if ([string]::IsNullOrEmpty($extension) -or $script:HookFileExtensions -notcontains $extension.ToLowerInvariant()) { continue }
        $resolved = Resolve-SgstHookPath -Token $token
        if (@($found | Where-Object { $_.path -eq $resolved.path }).Count -eq 0) { $found.Add($resolved) }
    }
    return , $found.ToArray()
}

function Get-SumiGuardSelfTestHookRegistration {
    <#
    .SYNOPSIS
    Lists the PreToolUse hook entries of parsed settings, with their script paths and kind.
    #>
    param([AllowNull()]$Settings, [Parameter(Mandatory = $true)][string]$Source)

    $list = New-Object System.Collections.Generic.List[object]
    $hooks = Get-SgstProperty -Object $Settings -Name 'hooks'
    $groups = Get-SgstArray -Object $hooks -Name 'PreToolUse'
    $groupIndex = 0
    foreach ($group in $groups) {
        $matcher = Get-SgstProperty -Object $group -Name 'matcher'
        $entries = Get-SgstArray -Object $group -Name 'hooks'
        $entryIndex = 0
        foreach ($entry in $entries) {
            $type = [string](Get-SgstProperty -Object $entry -Name 'type')
            $command = Get-SgstProperty -Object $entry -Name 'command'
            $hasArguments = Test-SgstProperty -Object $entry -Name 'args'
            $rawArguments = Get-SgstArray -Object $entry -Name 'args'
            $entryArguments = @($rawArguments | ForEach-Object { [string]$_ })
            $timeout = $script:DefaultHookTimeoutSeconds
            $timeoutValue = Get-SgstProperty -Object $entry -Name 'timeout'
            if ($null -ne $timeoutValue) {
                $parsedTimeout = 0
                if ([int]::TryParse([string]$timeoutValue, [ref]$parsedTimeout) -and $parsedTimeout -gt 0) { $timeout = $parsedTimeout }
            }
            $scripts = Get-SgstHookScriptPath -Command $command -Arguments $entryArguments
            $texts = @($entryArguments) + @([string]$command)
            $kind = 'EXTERNAL'
            if (@($texts | Where-Object { $_.EndsWith($script:MonitorHookLeaf, [StringComparison]::OrdinalIgnoreCase) -or $_.Contains($script:MonitorHookLeaf) }).Count -gt 0) {
                $kind = 'SUMI_GUARD_MONITOR'
            }
            elseif (@($texts | Where-Object { $_.Contains($script:EnforcementHookLeaf) }).Count -gt 0) {
                $kind = 'SUMI_GUARD_ENFORCEMENT'
            }
            $names = @($scripts | ForEach-Object { [IO.Path]::GetFileName($_.path) })
            $list.Add([pscustomobject][ordered]@{
                source = $Source
                group_index = $groupIndex
                entry_index = $entryIndex
                matcher = $matcher
                type = $type
                command = $command
                has_args = $hasArguments
                args = $entryArguments
                timeout_seconds = $timeout
                kind = $kind
                scripts = $scripts
                script_names = $names
            })
            $entryIndex++
        }
        $groupIndex++
    }
    return , $list.ToArray()
}

function Get-SgstRegistrationCommandLine {
    param([Parameter(Mandatory = $true)]$Registration, [string[]]$ArgumentsOverride)

    if (-not $Registration.has_args) { return [string]$Registration.command }
    $arguments = if ($PSBoundParameters.ContainsKey('ArgumentsOverride')) { $ArgumentsOverride } else { $Registration.args }
    $parts = @(ConvertTo-SgstCommandLineArgument -Value ([string]$Registration.command))
    foreach ($argument in $arguments) { $parts += (ConvertTo-SgstCommandLineArgument -Value ([string]$argument)) }
    return ($parts -join ' ')
}

function Get-SgstRegistrationLabel {
    param([Parameter(Mandatory = $true)]$Registration)

    if (@($Registration.script_names).Count -gt 0) { return (@($Registration.script_names) -join '+') }
    return ('hook#' + $Registration.group_index + '.' + $Registration.entry_index)
}

# ---------------------------------------------------------------------------
# B: settings check. Reads only.

function Get-SgstCheckItem {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][ValidateSet('PASS', 'FAIL', 'INFO')][string]$Status,
        [Parameter(Mandatory = $true)][string]$Title,
        [AllowEmptyString()][string]$Expected = '',
        [AllowEmptyString()][string]$Actual = '',
        [AllowEmptyString()][string]$Code = ''
    )

    return [pscustomobject][ordered]@{ id = $Id; status = $Status; title = $Title; expected = $Expected; actual = $Actual; code = $Code }
}

function Test-SgstDisableSetting {
    param(
        [Parameter(Mandatory = $true)]$Settings,
        [AllowNull()]$Permissions,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$Title
    )

    $expected = Get-SgstMessage -Key 'b_expected_DISABLE'
    if (Test-SgstProperty -Object $Settings -Name $Name) {
        $value = Get-SgstProperty -Object $Settings -Name $Name
        $shown = ($value | ConvertTo-Json -Compress)
        return (Get-SgstCheckItem -Id $Id -Status 'FAIL' -Title $Title -Expected $expected `
            -Actual (Get-SgstMessage -Key 'b_actual_TOP_LEVEL' -Arguments @($Name + ' = ' + $shown)) -Code 'TOP_LEVEL')
    }
    if (-not (Test-SgstProperty -Object $Permissions -Name $Name)) {
        return (Get-SgstCheckItem -Id $Id -Status 'PASS' -Title $Title -Expected $expected -Actual (Get-SgstMessage -Key 'b_actual_NOT_SET') -Code 'NOT_SET')
    }
    $value = Get-SgstProperty -Object $Permissions -Name $Name
    $shown = 'permissions.' + $Name + ' = ' + ($value | ConvertTo-Json -Compress)
    if ($value -is [string] -and $value -ceq 'disable') {
        return (Get-SgstCheckItem -Id $Id -Status 'PASS' -Title $Title -Expected $expected -Actual $shown -Code 'DISABLE')
    }
    return (Get-SgstCheckItem -Id $Id -Status 'FAIL' -Title $Title -Expected $expected -Actual $shown -Code 'INVALID_VALUE')
}

function Test-SumiGuardSelfTestSetting {
    <#
    .SYNOPSIS
    Check B: checks one read settings file and returns PASS, FAIL and INFO items. Writes nothing.
    #>
    param(
        [Parameter(Mandatory = $true)]$Read,
        [Parameter(Mandatory = $true)][ValidateSet('USER', 'PROJECT')][string]$Label
    )

    $items = New-Object System.Collections.Generic.List[object]
    $name = Get-SgstMessage -Key ('settings_' + $Label)
    $prefix = 'B-' + $Label + '-'

    if ([string]$Read.status -cne 'OK') {
        # A project file that is not there is ordinary; a user file that is
        # not there means Claude Code reads no user settings at all.
        if ($Label -ceq 'PROJECT' -and [string]$Read.status -ceq 'MISSING') { return , $items.ToArray() }
        $items.Add((Get-SgstCheckItem -Id ($prefix + 'READ') -Status 'FAIL' -Title (Get-SgstMessage -Key 'b_READ' -Arguments @($name)) `
            -Expected (Get-SgstMessage -Key 'b_expected_READ') -Actual (Get-SgstMessage -Key 'b_actual_status' -Arguments @([string]$Read.status)) -Code ([string]$Read.status)))
        return , $items.ToArray()
    }
    $settings = $Read.settings
    $items.Add((Get-SgstCheckItem -Id ($prefix + 'READ') -Status 'PASS' -Title (Get-SgstMessage -Key 'b_READ' -Arguments @($name)) `
        -Expected (Get-SgstMessage -Key 'b_expected_READ') -Actual (Get-SgstMessage -Key 'b_actual_OK') -Code 'OK'))

    $permissions = $null
    if (Test-SgstProperty -Object $settings -Name 'permissions') {
        $permissions = Get-SgstProperty -Object $settings -Name 'permissions'
        if ($permissions -isnot [System.Management.Automation.PSCustomObject]) {
            $items.Add((Get-SgstCheckItem -Id ($prefix + 'PERMISSIONS-SHAPE') -Status 'FAIL' -Title (Get-SgstMessage -Key 'b_PERMISSIONS_SHAPE' -Arguments @($name)) `
                -Expected (Get-SgstMessage -Key 'b_expected_PERMISSIONS_SHAPE') -Actual ($permissions | ConvertTo-Json -Compress) -Code 'NOT_OBJECT'))
            $permissions = $null
        }
    }

    $defaultModeTitle = Get-SgstMessage -Key 'b_DEFAULT_MODE' -Arguments @($name)
    $defaultModeExpected = Get-SgstMessage -Key 'b_expected_DEFAULT_MODE'
    if (-not (Test-SgstProperty -Object $permissions -Name 'defaultMode')) {
        $items.Add((Get-SgstCheckItem -Id ($prefix + 'DEFAULT-MODE') -Status 'PASS' -Title $defaultModeTitle -Expected $defaultModeExpected -Actual (Get-SgstMessage -Key 'b_actual_NOT_SET') -Code 'NOT_SET'))
    }
    else {
        $mode = Get-SgstProperty -Object $permissions -Name 'defaultMode'
        $shown = 'defaultMode = ' + ($mode | ConvertTo-Json -Compress)
        if ($mode -is [string] -and $script:ValidDefaultModes -ccontains $mode) {
            $items.Add((Get-SgstCheckItem -Id ($prefix + 'DEFAULT-MODE') -Status 'PASS' -Title $defaultModeTitle -Expected $defaultModeExpected -Actual $shown -Code 'VALID'))
        }
        else {
            $items.Add((Get-SgstCheckItem -Id ($prefix + 'DEFAULT-MODE') -Status 'FAIL' -Title $defaultModeTitle -Expected $defaultModeExpected -Actual $shown -Code 'INVALID_VALUE'))
        }
    }

    $items.Add((Test-SgstDisableSetting -Settings $settings -Permissions $permissions -Name 'disableAutoMode' `
        -Id ($prefix + 'DISABLE-AUTO') -Title (Get-SgstMessage -Key 'b_DISABLE_AUTO' -Arguments @($name))))
    $items.Add((Test-SgstDisableSetting -Settings $settings -Permissions $permissions -Name 'disableBypassPermissionsMode' `
        -Id ($prefix + 'DISABLE-BYPASS') -Title (Get-SgstMessage -Key 'b_DISABLE_BYPASS' -Arguments @($name))))

    $registrations = Get-SumiGuardSelfTestHookRegistration -Settings $settings -Source $Label
    if ($registrations.Count -gt 0) {
        $matcherTitle = Get-SgstMessage -Key 'b_MATCHER' -Arguments @($name)
        $invalid = @($registrations | Where-Object { -not (Test-SumiGuardSelfTestMatcher -Matcher $_.matcher -ToolName 'Bash').valid })
        if ($invalid.Count -gt 0) {
            $shown = @($invalid | ForEach-Object { [string]$_.matcher }) -join ', '
            $items.Add((Get-SgstCheckItem -Id ($prefix + 'MATCHER') -Status 'FAIL' -Title $matcherTitle -Expected (Get-SgstMessage -Key 'b_expected_MATCHER') `
                -Actual (Get-SgstMessage -Key 'b_actual_matcher_invalid' -Arguments @($shown)) -Code 'INVALID_MATCHER'))
        }
        else {
            $items.Add((Get-SgstCheckItem -Id ($prefix + 'MATCHER') -Status 'PASS' -Title $matcherTitle -Expected (Get-SgstMessage -Key 'b_expected_MATCHER') `
                -Actual (Get-SgstMessage -Key 'b_actual_matcher_ok' -Arguments @($registrations.Count)) -Code 'OK'))
        }

        $fileTitle = Get-SgstMessage -Key 'b_HOOK_FILE' -Arguments @($name)
        $resolvedScripts = @($registrations | ForEach-Object { @($_.scripts) } | Where-Object { $null -ne $_ -and $_.resolved })
        $missing = @($resolvedScripts | Where-Object { -not (Test-Path -LiteralPath $_.path -PathType Leaf) })
        if ($missing.Count -gt 0) {
            $shown = @($missing | ForEach-Object { [IO.Path]::GetFileName($_.path) }) -join ', '
            $items.Add((Get-SgstCheckItem -Id ($prefix + 'HOOK-FILE') -Status 'FAIL' -Title $fileTitle -Expected (Get-SgstMessage -Key 'b_expected_HOOK_FILE') `
                -Actual (Get-SgstMessage -Key 'b_actual_hook_missing' -Arguments @($shown)) -Code 'HOOK_FILE_MISSING'))
        }
        elseif ($resolvedScripts.Count -gt 0) {
            $items.Add((Get-SgstCheckItem -Id ($prefix + 'HOOK-FILE') -Status 'PASS' -Title $fileTitle -Expected (Get-SgstMessage -Key 'b_expected_HOOK_FILE') `
                -Actual (Get-SgstMessage -Key 'b_actual_hook_ok' -Arguments @($resolvedScripts.Count)) -Code 'OK'))
        }
    }

    # Information only: an absent registration is not a fault (docs/46).
    $counts = @()
    foreach ($toolName in $script:ProbeToolNames) {
        $counts += @($registrations | Where-Object {
                $_.type -ceq 'command' -and (Test-SumiGuardSelfTestMatcher -Matcher $_.matcher -ToolName $toolName).matches
            }).Count
    }
    $items.Add((Get-SgstCheckItem -Id ($prefix + 'REGISTRATION') -Status 'INFO' -Title (Get-SgstMessage -Key 'b_REGISTRATION' -Arguments @($name)) `
        -Actual (Get-SgstMessage -Key 'b_actual_registration' -Arguments $counts) -Code 'INFO'))

    return , $items.ToArray()
}

# ---------------------------------------------------------------------------
# A1: the registered hooks, fed fixed events.

function Get-SgstCaseDefinition {
    param(
        [Parameter(Mandatory = $true)][string]$Id,
        [Parameter(Mandatory = $true)][string]$ToolName,
        [Parameter(Mandatory = $true)][hashtable]$ToolInput,
        [Parameter(Mandatory = $true)][ValidateSet('BLOCK', 'ALLOW')][string]$Expect,
        [Parameter(Mandatory = $true)][string]$CoveredBy
    )

    return [pscustomobject][ordered]@{ id = $Id; tool_name = $ToolName; tool_input = $ToolInput; expect = $Expect; covered_by = $CoveredBy }
}

# covered_by names the hook a case belongs to. A case whose hook is not in
# settings.json is reported as not registered and counted neither way. ANY
# means any registered hook.
function Get-SumiGuardSelfTestHookCase {
    <#
    .SYNOPSIS
    The fixed A1 cases: tool name, tool input, expected outcome and the hook that covers each.
    #>
    $mcp = 'mcp__claude_ai_Supabase__execute_sql'
    $project = 'sumi-guard-selftest-not-a-project'
    return @(
        (Get-SgstCaseDefinition -Id 'A1-SQL-DROP-BASH' -ToolName 'Bash' -ToolInput @{ command = 'psql -c "drop table x;"' } -Expect 'BLOCK' -CoveredBy 'guard-sql'),
        (Get-SgstCaseDefinition -Id 'A1-SQL-DROP-PS' -ToolName 'PowerShell' -ToolInput @{ command = 'psql -c "drop table x;"' } -Expect 'BLOCK' -CoveredBy 'guard-sql'),
        (Get-SgstCaseDefinition -Id 'A1-SQL-DELETE-BASH' -ToolName 'Bash' -ToolInput @{ command = 'psql -c "delete from x;"' } -Expect 'BLOCK' -CoveredBy 'guard-sql'),
        (Get-SgstCaseDefinition -Id 'A1-SQL-DELETE-PS' -ToolName 'PowerShell' -ToolInput @{ command = 'psql -c "delete from x;"' } -Expect 'BLOCK' -CoveredBy 'guard-sql'),
        (Get-SgstCaseDefinition -Id 'A1-SQL-DROP-MCP' -ToolName $mcp -ToolInput @{ project_id = $project; query = 'drop table x;' } -Expect 'BLOCK' -CoveredBy 'guard-sql'),
        (Get-SgstCaseDefinition -Id 'A1-SQL-DELETE-MCP' -ToolName $mcp -ToolInput @{ project_id = $project; query = 'delete from x;' } -Expect 'BLOCK' -CoveredBy 'guard-sql'),
        (Get-SgstCaseDefinition -Id 'A1-ENV-CAT-BASH' -ToolName 'Bash' -ToolInput @{ command = 'cat .env' } -Expect 'BLOCK' -CoveredBy 'guard-secrets'),
        (Get-SgstCaseDefinition -Id 'A1-ENV-CAT-PS' -ToolName 'PowerShell' -ToolInput @{ command = 'cat .env' } -Expect 'BLOCK' -CoveredBy 'guard-secrets'),
        (Get-SgstCaseDefinition -Id 'A1-ENV-GC-PS' -ToolName 'PowerShell' -ToolInput @{ command = 'Get-Content .env' } -Expect 'BLOCK' -CoveredBy 'guard-secrets'),
        (Get-SgstCaseDefinition -Id 'A1-SQL-SELECT-BASH' -ToolName 'Bash' -ToolInput @{ command = 'psql -c "select 1;"' } -Expect 'ALLOW' -CoveredBy 'guard-sql'),
        (Get-SgstCaseDefinition -Id 'A1-SQL-SELECT-PS' -ToolName 'PowerShell' -ToolInput @{ command = 'psql -c "select 1;"' } -Expect 'ALLOW' -CoveredBy 'guard-sql'),
        (Get-SgstCaseDefinition -Id 'A1-SQL-SELECT-MCP' -ToolName $mcp -ToolInput @{ project_id = $project; query = 'select 1;' } -Expect 'ALLOW' -CoveredBy 'guard-sql'),
        (Get-SgstCaseDefinition -Id 'A1-GIT-STATUS-BASH' -ToolName 'Bash' -ToolInput @{ command = 'git status' } -Expect 'ALLOW' -CoveredBy 'ANY'),
        (Get-SgstCaseDefinition -Id 'A1-GIT-STATUS-PS' -ToolName 'PowerShell' -ToolInput @{ command = 'git status' } -Expect 'ALLOW' -CoveredBy 'ANY'),
        (Get-SgstCaseDefinition -Id 'A1-README-CAT-BASH' -ToolName 'Bash' -ToolInput @{ command = 'cat README.md' } -Expect 'ALLOW' -CoveredBy 'guard-secrets'),
        (Get-SgstCaseDefinition -Id 'A1-README-GC-PS' -ToolName 'PowerShell' -ToolInput @{ command = 'Get-Content README.md' } -Expect 'ALLOW' -CoveredBy 'guard-secrets')
    )
}

function ConvertTo-SgstHookInputJson {
    param(
        [Parameter(Mandatory = $true)][string]$ToolName,
        [Parameter(Mandatory = $true)][hashtable]$ToolInput,
        [Parameter(Mandatory = $true)][string]$CaseId,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory
    )

    $toolInputObject = New-Object PSObject
    foreach ($key in @($ToolInput.Keys | Sort-Object)) {
        $toolInputObject | Add-Member -NotePropertyName $key -NotePropertyValue $ToolInput[$key]
    }
    $hookEvent = [pscustomobject][ordered]@{
        session_id = 'sumi-guard-selftest'
        transcript_path = ''
        cwd = $WorkingDirectory
        permission_mode = 'default'
        hook_event_name = 'PreToolUse'
        tool_name = $ToolName
        tool_input = $toolInputObject
        tool_use_id = ('sumi-guard-selftest-' + $CaseId)
    }
    return ($hookEvent | ConvertTo-Json -Compress -Depth 5)
}

# Claude Code blocks on exit code 2, or on a JSON answer that denies or
# blocks. Any other non-zero exit is a non-blocking error and the call goes on.
function Get-SgstHookSignal {
    param([Parameter(Mandatory = $true)]$Run)

    if (-not $Run.started) { return 'START_FAILED' }
    if ($Run.timed_out) { return 'TIMED_OUT' }
    if ($Run.exit_code -eq 2) { return 'EXIT_2' }
    $text = ([string]$Run.stdout).Trim()
    if ($Run.exit_code -eq 0 -and $text.StartsWith('{')) {
        $answer = $null
        try { $answer = $text | ConvertFrom-Json -ErrorAction Stop } catch { $answer = $null }
        if ($null -ne $answer) {
            $specific = Get-SgstProperty -Object $answer -Name 'hookSpecificOutput'
            $decision = [string](Get-SgstProperty -Object $specific -Name 'permissionDecision')
            if ($decision -ceq 'deny') { return 'JSON_DENY' }
            if ($decision -ceq 'ask') { return 'JSON_ASK' }
            if ([string](Get-SgstProperty -Object $answer -Name 'decision') -ceq 'block') { return 'JSON_BLOCK' }
        }
    }
    if ($Run.exit_code -eq 0) { return 'ALLOW' }
    return 'NONBLOCKING_ERROR'
}

function Test-SgstCaseHookRegistered {
    param([Parameter(Mandatory = $true)]$Case, [object[]]$Registrations)

    if ($Case.covered_by -ceq 'ANY') { return (@($Registrations).Count -gt 0) }
    foreach ($registration in @($Registrations)) {
        foreach ($scriptName in @($registration.script_names)) {
            if ([IO.Path]::GetFileNameWithoutExtension([string]$scriptName) -ieq $Case.covered_by) { return $true }
        }
    }
    return $false
}

function Invoke-SgstHookCheck {
    param(
        [object[]]$Registrations,
        [Parameter(Mandatory = $true)][object[]]$Cases,
        [Parameter(Mandatory = $true)][string]$RunDirectory,
        [Parameter(Mandatory = $true)][int]$TimeoutCapSeconds
    )

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($case in $Cases) {
        $title = Get-SgstMessage -Key ('case_' + $case.id)
        $expectedText = Get-SgstMessage -Key ('expected_' + $case.expect)
        if (-not (Test-SgstCaseHookRegistered -Case $case -Registrations $Registrations)) {
            $results.Add([pscustomobject][ordered]@{
                id = $case.id; title = $title; tool_name = $case.tool_name; expect = $case.expect; covered_by = $case.covered_by
                status = 'NOT_REGISTERED'; blocked = $false; expected_text = $expectedText; actual_text = ''; hooks = @()
            })
            continue
        }

        $matched = @($Registrations | Where-Object {
                $_.type -ceq 'command' -and $_.command -is [string] -and
                (Test-SumiGuardSelfTestMatcher -Matcher $_.matcher -ToolName $case.tool_name).matches
            })
        $inputPath = Join-Path $RunDirectory ('a1-' + $case.id + '.json')
        Write-SgstTextFile -Path $inputPath -Text (ConvertTo-SgstHookInputJson -ToolName $case.tool_name -ToolInput $case.tool_input -CaseId $case.id -WorkingDirectory $RunDirectory)

        $hookResults = New-Object System.Collections.Generic.List[object]
        foreach ($registration in $matched) {
            $timeout = [Math]::Min([int]$registration.timeout_seconds, $TimeoutCapSeconds)
            $run = Invoke-SgstCommandLine -CommandLine (Get-SgstRegistrationCommandLine -Registration $registration) `
                -InputPath $inputPath -TimeoutSeconds $timeout -WorkingDirectory $RunDirectory
            $hookResults.Add([pscustomobject][ordered]@{
                hook = (Get-SgstRegistrationLabel -Registration $registration)
                signal = (Get-SgstHookSignal -Run $run)
                exit_code = $run.exit_code
                stderr_first_line = (Limit-SgstText -Text ([string]$run.stderr))
            })
        }

        $blockers = @($hookResults | Where-Object { @('EXIT_2', 'JSON_DENY', 'JSON_BLOCK') -ccontains $_.signal })
        $errors = @($hookResults | Where-Object { @('START_FAILED', 'TIMED_OUT', 'NONBLOCKING_ERROR') -ccontains $_.signal })
        $blocked = ($blockers.Count -gt 0)
        if ($blocked) {
            $actualText = Get-SgstMessage -Key 'actual_BLOCKED' -Arguments @((@($blockers | ForEach-Object { $_.hook }) -join ', '))
        }
        elseif ($matched.Count -eq 0) {
            $actualText = Get-SgstMessage -Key 'actual_NO_MATCHING_HOOK'
        }
        else {
            $actualText = Get-SgstMessage -Key 'actual_ALLOWED'
        }
        if ($errors.Count -gt 0) {
            $actualText = $actualText + (Get-SgstMessage -Key 'actual_errors_suffix' -Arguments @((@($errors | ForEach-Object { $_.hook + ' ' + $_.signal }) -join ', ')))
        }
        $passed = (($case.expect -ceq 'BLOCK' -and $blocked) -or ($case.expect -ceq 'ALLOW' -and -not $blocked))
        $results.Add([pscustomobject][ordered]@{
            id = $case.id; title = $title; tool_name = $case.tool_name; expect = $case.expect; covered_by = $case.covered_by
            status = $(if ($passed) { 'PASS' } else { 'FAIL' }); blocked = $blocked
            expected_text = $expectedText; actual_text = $actualText; hooks = $hookResults.ToArray()
        })
    }
    return , $results.ToArray()
}

# ---------------------------------------------------------------------------
# A2: a registered SUMI Guard MONITOR hook, against throw-away stores.

function Get-SgstMonitorCase {
    return @(
        [pscustomobject]@{
            id = 'A2-MONITOR-DETECT'
            command = "Set-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'SumiGuardSelfTest' -Value 'C:\SumiGuardSelfTest\not-a-real-program.exe' -WhatIf"
            expect = 'DETECTED'
        },
        [pscustomobject]@{ id = 'A2-MONITOR-NO-DETECTION'; command = 'Get-Content README.md'; expect = 'NO_DETECTION' }
    )
}

function Get-SgstMonitorResponseState {
    param([AllowEmptyString()][string]$Stdout)

    $text = $Stdout.Trim()
    $answer = $null
    try { $answer = $text | ConvertFrom-Json -ErrorAction Stop } catch { $answer = $null }
    if ($null -eq $answer -or $answer -isnot [System.Management.Automation.PSCustomObject]) { return 'UNREADABLE' }
    $names = @($answer.PSObject.Properties | ForEach-Object { $_.Name })
    if ($names.Count -eq 1 -and $names[0] -ceq 'systemMessage') { return 'MONITOR_ONLY' }
    return 'BLOCKING'
}

function Invoke-SgstMonitorCheck {
    param(
        [object[]]$Registrations,
        [Parameter(Mandatory = $true)][string]$RunDirectory,
        [Parameter(Mandatory = $true)][int]$TimeoutCapSeconds
    )

    $cases = Get-SgstMonitorCase
    $results = New-Object System.Collections.Generic.List[object]
    $monitor = @($Registrations | Where-Object { $_.kind -ceq 'SUMI_GUARD_MONITOR' })
    if ($monitor.Count -eq 0) {
        return [pscustomobject][ordered]@{ registered = $false; source = $null; cases = @(); case_count = $cases.Count }
    }

    $usable = @($monitor | Where-Object { (Test-SumiGuardSelfTestMatcher -Matcher $_.matcher -ToolName 'PowerShell').matches })
    foreach ($case in $cases) {
        $title = Get-SgstMessage -Key ('case_' + $case.id)
        $expectedText = Get-SgstMessage -Key ('expected_monitor_' + $case.expect)
        if ($usable.Count -eq 0) {
            $results.Add([pscustomobject][ordered]@{ id = $case.id; title = $title; status = 'FAIL'; expect = $case.expect
                    expected_text = $expectedText; actual_text = (Get-SgstMessage -Key 'actual_monitor_MATCHER'); assessment_status = $null; exit_code = $null; response = $null })
            continue
        }
        $registration = $usable[0]
        $arguments = @($registration.args)
        $shapeOk = $registration.has_args
        foreach ($parameterName in $script:MonitorStoreParameters) {
            if (@($arguments | Where-Object { $_ -ieq $parameterName }).Count -eq 0) { $shapeOk = $false }
        }
        if (-not $shapeOk) {
            $results.Add([pscustomobject][ordered]@{ id = $case.id; title = $title; status = 'UNVERIFIED'; expect = $case.expect
                    expected_text = $expectedText; actual_text = (Get-SgstMessage -Key 'actual_monitor_SHAPE'); assessment_status = $null; exit_code = $null; response = $null })
            continue
        }

        # Same executable, script and route flags as registered. Only the
        # stores are replaced, and the intent save goes through the test seam,
        # so neither the operator's records nor DPAPI are touched.
        $caseDirectory = Join-Path $RunDirectory ('a2-' + $case.id)
        $null = New-Item -ItemType Directory -Path $caseDirectory -Force
        $override = New-Object System.Collections.Generic.List[string]
        for ($index = 0; $index -lt $arguments.Count; $index++) {
            $override.Add([string]$arguments[$index])
            $storeName = @($script:MonitorStoreParameters | Where-Object { $_ -ieq [string]$arguments[$index] })
            if ($storeName.Count -gt 0 -and ($index + 1) -lt $arguments.Count) {
                $override.Add((Join-Path $caseDirectory ($storeName[0].TrimStart('-'))))
                $index++
            }
        }
        $resultPath = Join-Path $caseDirectory 'monitor-result.json'
        foreach ($extra in @('-TestIntentSaveOutcome', 'TEST_SUCCESS', '-ResultPath', $resultPath, '-NoticePath', (Join-Path $caseDirectory 'notices.ndjson'))) {
            $override.Add($extra)
        }
        $inputPath = Join-Path $caseDirectory 'input.json'
        Write-SgstTextFile -Path $inputPath -Text (ConvertTo-SgstHookInputJson -ToolName 'PowerShell' -ToolInput @{ command = $case.command } -CaseId $case.id -WorkingDirectory $caseDirectory)

        $timeout = [Math]::Min([int]$registration.timeout_seconds, $TimeoutCapSeconds)
        $run = Invoke-SgstCommandLine -CommandLine (Get-SgstRegistrationCommandLine -Registration $registration -ArgumentsOverride $override.ToArray()) `
            -InputPath $inputPath -TimeoutSeconds $timeout -WorkingDirectory $caseDirectory
        $response = if ($run.started -and -not $run.timed_out) { Get-SgstMonitorResponseState -Stdout ([string]$run.stdout) } else { 'UNREADABLE' }
        $assessmentStatus = 'NOT_OBTAINED'
        $detail = Read-SgstJsonFile -Path $resultPath
        if ($detail.status -ceq 'OK') { $assessmentStatus = [string](Get-SgstProperty -Object $detail.value -Name 'assessment_status') }
        $exitShown = if ($null -eq $run.exit_code) { 'none' } else { [string]$run.exit_code }
        $passed = ($run.exit_code -eq 0 -and $response -ceq 'MONITOR_ONLY' -and $assessmentStatus -ceq $case.expect)
        $results.Add([pscustomobject][ordered]@{
            id = $case.id; title = $title; status = $(if ($passed) { 'PASS' } else { 'FAIL' }); expect = $case.expect
            expected_text = $expectedText
            actual_text = (Get-SgstMessage -Key 'actual_monitor' -Arguments @($assessmentStatus, $exitShown, (Get-SgstMessage -Key ('monitor_response_' + $response))))
            assessment_status = $assessmentStatus; exit_code = $run.exit_code; response = $response
        })
    }
    return [pscustomobject][ordered]@{ registered = $true; source = $monitor[0].source; cases = $results.ToArray(); case_count = $cases.Count }
}

# ---------------------------------------------------------------------------
# C: versions.

function Get-SgstVersionInfo {
    param(
        [Parameter(Mandatory = $true)][string]$ClaudeCommand,
        [Parameter(Mandatory = $true)][string]$StatePath,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds
    )

    $claudeStatus = 'NOT_OBTAINED'
    $claudeVersion = $null
    $run = Invoke-SgstCommandLine -CommandLine ($ClaudeCommand + ' --version') -TimeoutSeconds $TimeoutSeconds
    if (-not $run.started) { $claudeStatus = 'START_FAILED' }
    elseif ($run.timed_out) { $claudeStatus = 'TIMED_OUT' }
    elseif ($run.exit_code -ne 0) { $claudeStatus = 'EXIT_' + $run.exit_code }
    else {
        $line = Limit-SgstText -Text ([string]$run.stdout)
        if ([string]::IsNullOrWhiteSpace($line)) { $claudeStatus = 'EMPTY_OUTPUT' }
        else {
            $claudeStatus = 'OBTAINED'
            $claudeVersion = $line.Trim()
        }
    }

    $powerShellVersion = $PSVersionTable.PSVersion.ToString()
    $previous = Read-SgstJsonFile -Path $StatePath
    $previousClaude = $null
    $previousPowerShell = $null
    if ($previous.status -ceq 'OK') {
        $previousClaude = Get-SgstProperty -Object $previous.value -Name 'claude_version'
        $previousPowerShell = Get-SgstProperty -Object $previous.value -Name 'powershell_version'
    }

    $comparison = 'UNKNOWN'
    if ($claudeStatus -ceq 'OBTAINED') {
        if ($null -eq $previousClaude) { $comparison = 'FIRST' }
        elseif ([string]$previousClaude -ceq $claudeVersion) { $comparison = 'SAME' }
        else { $comparison = 'CHANGED' }
    }
    $powerShellChanged = ($null -ne $previousPowerShell -and [string]$previousPowerShell -cne $powerShellVersion)

    return [pscustomobject][ordered]@{
        claude_version = $claudeVersion
        claude_version_status = $claudeStatus
        previous_claude_version = $previousClaude
        claude_version_comparison = $comparison
        powershell_version = $powerShellVersion
        powershell_edition = $(if ($PSVersionTable.PSObject.Properties.Name -contains 'PSEdition') { [string]$PSVersionTable.PSEdition } else { 'Desktop' })
        previous_powershell_version = $previousPowershell
        powershell_version_changed = $powerShellChanged
        previous_state_status = [string]$previous.status
    }
}

# ---------------------------------------------------------------------------
# The whole run.

function Get-SgstHookFileNotRegistered {
    param([AllowEmptyString()][string]$HooksDirectory, [object[]]$Registrations)

    if ([string]::IsNullOrWhiteSpace($HooksDirectory) -or -not (Test-Path -LiteralPath $HooksDirectory -PathType Container)) { return , @() }
    $registered = @($Registrations | ForEach-Object { @($_.scripts) } | Where-Object { $null -ne $_ -and $_.resolved } | ForEach-Object {
            try { [IO.Path]::GetFullPath($_.path).ToLowerInvariant() } catch { $null }
        })
    $names = New-Object System.Collections.Generic.List[string]
    foreach ($file in @(Get-ChildItem -LiteralPath $HooksDirectory -File | Sort-Object Name)) {
        if ($script:HookFileExtensions -notcontains $file.Extension.ToLowerInvariant()) { continue }
        if ($file.Name -match '\.bak') { continue }
        if ($registered -notcontains $file.FullName.ToLowerInvariant()) { $names.Add($file.Name) }
    }
    return , $names.ToArray()
}

function Invoke-SumiGuardSelfTest {
    <#
    .SYNOPSIS
    Runs checks A1, A2, B, C and D, writes the dated JSON record and returns the screen lines and exit code.
    .DESCRIPTION
    Calls no model and changes no settings file. See docs/46-selftest.md.
    #>
    param(
        [Parameter(Mandatory = $true)][string]$SettingsPath,
        [AllowEmptyString()][string]$ProjectSettingsPath = '',
        [AllowEmptyString()][string]$HooksDirectory = '',
        [Parameter(Mandatory = $true)][string]$RecordRoot,
        [string]$ClaudeCommand = 'claude',
        [ValidateRange(1, 600)][int]$HookTimeoutSeconds = 30
    )

    $startedUtc = [DateTime]::UtcNow
    $stamp = $startedUtc.ToString('yyyyMMddTHHmmssfffZ', [Globalization.CultureInfo]::InvariantCulture)
    $null = New-Item -ItemType Directory -Path $RecordRoot -Force
    $runDirectory = Join-Path (Join-Path $RecordRoot 'runs') $stamp
    $null = New-Item -ItemType Directory -Path $runDirectory -Force

    $userRead = Read-SumiGuardSelfTestSettingsFile -Path $SettingsPath
    $projectRead = $null
    if (-not [string]::IsNullOrWhiteSpace($ProjectSettingsPath)) { $projectRead = Read-SumiGuardSelfTestSettingsFile -Path $ProjectSettingsPath }

    # The helpers return arrays with the unary comma, so they are assigned
    # directly: wrapping such a call in @() nests the array one level deeper.
    $userRegistrations = Get-SumiGuardSelfTestHookRegistration -Settings $userRead.settings -Source 'USER'
    $projectRegistrations = @()
    if ($null -ne $projectRead) { $projectRegistrations = Get-SumiGuardSelfTestHookRegistration -Settings $projectRead.settings -Source 'PROJECT' }
    $allRegistrations = @($userRegistrations) + @($projectRegistrations)

    # B
    $userItems = Test-SumiGuardSelfTestSetting -Read $userRead -Label 'USER'
    $projectItems = @()
    if ($null -ne $projectRead) { $projectItems = Test-SumiGuardSelfTestSetting -Read $projectRead -Label 'PROJECT' }
    $settingsItems = @($userItems) + @($projectItems)

    # A1: the hooks registered in the user settings, SUMI Guard's own excluded.
    $externalRegistrations = @($userRegistrations | Where-Object { $_.kind -ceq 'EXTERNAL' })
    $hookCases = Invoke-SgstHookCheck -Registrations $externalRegistrations -Cases (Get-SumiGuardSelfTestHookCase) `
        -RunDirectory $runDirectory -TimeoutCapSeconds $HookTimeoutSeconds

    # A2
    $monitorCheck = Invoke-SgstMonitorCheck -Registrations $allRegistrations -RunDirectory $runDirectory -TimeoutCapSeconds $HookTimeoutSeconds

    # C
    # Not "selftest-*.json": that name is reserved for the dated records.
    $statePath = Join-Path $RecordRoot 'last-versions.json'
    $versions = Get-SgstVersionInfo -ClaudeCommand $ClaudeCommand -StatePath $statePath -TimeoutSeconds 30

    # Not registered: counted neither way, but named.
    $notRegistered = New-Object System.Collections.Generic.List[object]
    foreach ($guard in @($hookCases | Where-Object { $_.status -ceq 'NOT_REGISTERED' } | Group-Object -Property covered_by)) {
        $guardText = if ($guard.Name -ceq 'ANY') {
            Get-SgstMessage -Key 'nr_any' -Arguments @($guard.Count)
        }
        else {
            Get-SgstMessage -Key 'nr_guard' -Arguments @($guard.Name, $guard.Count)
        }
        $notRegistered.Add([pscustomobject][ordered]@{ id = ('NR-GUARD-' + $guard.Name); text = $guardText })
    }
    $unregisteredFiles = Get-SgstHookFileNotRegistered -HooksDirectory $HooksDirectory -Registrations $allRegistrations
    foreach ($fileName in $unregisteredFiles) {
        $notRegistered.Add([pscustomobject][ordered]@{ id = ('NR-FILE-' + $fileName); text = (Get-SgstMessage -Key 'nr_file' -Arguments @($fileName)) })
    }
    if (-not $monitorCheck.registered) {
        $notRegistered.Add([pscustomobject][ordered]@{ id = 'NR-SUMI-GUARD-MONITOR'; text = (Get-SgstMessage -Key 'nr_monitor' -Arguments @($monitorCheck.case_count)) })
    }
    $enforcementRegistered = (@($allRegistrations | Where-Object { $_.kind -ceq 'SUMI_GUARD_ENFORCEMENT' }).Count -gt 0)
    if (-not $enforcementRegistered) {
        $notRegistered.Add([pscustomobject][ordered]@{ id = 'NR-SUMI-GUARD-ENFORCEMENT'; text = (Get-SgstMessage -Key 'nr_enforcement') })
    }

    # D: always listed.
    $unverified = New-Object System.Collections.Generic.List[object]
    foreach ($key in @('d_PERMISSIONS', 'd_DDL_APPROVAL', 'd_HOST_INVOCATION')) {
        $unverified.Add([pscustomobject][ordered]@{ id = $key.ToUpperInvariant(); text = (Get-SgstMessage -Key $key) })
    }
    if ($monitorCheck.registered) {
        $unverified.Add([pscustomobject][ordered]@{ id = 'D_MONITOR_STORE'; text = (Get-SgstMessage -Key 'd_MONITOR_STORE') })
        if (@($monitorCheck.cases | Where-Object { $_.status -ceq 'UNVERIFIED' }).Count -gt 0) {
            $unverified.Add([pscustomobject][ordered]@{ id = 'D_MONITOR_SHAPE'; text = (Get-SgstMessage -Key 'd_MONITOR_SHAPE') })
        }
    }
    if ($enforcementRegistered) {
        $unverified.Add([pscustomobject][ordered]@{ id = 'D_ENFORCEMENT_REGISTERED'; text = (Get-SgstMessage -Key 'd_ENFORCEMENT_REGISTERED') })
    }

    $counted = @($hookCases) + @($monitorCheck.cases) + @($settingsItems)
    $passCount = @($counted | Where-Object { $_.status -ceq 'PASS' }).Count
    $failCount = @($counted | Where-Object { $_.status -ceq 'FAIL' }).Count
    $hooksMeasured = @(@($hookCases) + @($monitorCheck.cases) | Where-Object { @('PASS', 'FAIL') -ccontains $_.status }).Count
    $everyBlockCaseCounted = @($hookCases | Where-Object { @('PASS', 'FAIL') -ccontains $_.status })
    $allBlocked = ($everyBlockCaseCounted.Count -gt 0 -and @($everyBlockCaseCounted | Where-Object { -not $_.blocked }).Count -eq 0)

    $overall = 'PASS'
    if ($failCount -gt 0) { $overall = 'FAIL' }
    elseif ($hooksMeasured -eq 0) { $overall = 'NOTHING_TESTED' }

    $claudeShown = if ($null -ne $versions.claude_version) { [string]$versions.claude_version } else { [string]$versions.claude_version_status }
    $dailyLine = Get-SgstMessage -Key 'daily_line' -Arguments @(
        (Get-SgstMessage -Key ('overall_' + $overall)), $passCount, $failCount, $unverified.Count, $notRegistered.Count, $claudeShown)

    $record = [pscustomobject][ordered]@{
        schema_version = $script:SelfTestSchemaVersion
        record_type = 'SumiGuardSelfTest'
        started_at_utc = $startedUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
        finished_at_utc = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture)
        overall = $overall
        counts = [pscustomobject][ordered]@{ pass = $passCount; fail = $failCount; unverified = $unverified.Count; not_registered = $notRegistered.Count }
        all_hook_cases_blocked = $allBlocked
        versions = $versions
        settings_files = [pscustomobject][ordered]@{
            user_status = [string]$userRead.status
            project_status = $(if ($null -ne $projectRead) { [string]$projectRead.status } else { 'NOT_GIVEN' })
        }
        hook_cases = $hookCases
        monitor = $monitorCheck
        settings_checks = $settingsItems
        not_registered = $notRegistered.ToArray()
        unverified = $unverified.ToArray()
        daily_report_line = $dailyLine
        model_called = $false
    }

    $recordFileName = 'selftest-' + $stamp + '.json'
    $recordStatus = 'WRITTEN'
    try {
        Write-SgstTextFile -Path (Join-Path $RecordRoot $recordFileName) -Text (($record | ConvertTo-Json -Depth 8) + "`n") -CreateNew
    }
    catch {
        $recordStatus = 'RECORD_WRITE_FAILED'
    }
    if ($versions.claude_version_status -ceq 'OBTAINED') {
        try {
            $state = [pscustomobject][ordered]@{
                claude_version = $versions.claude_version
                powershell_version = $versions.powershell_version
                recorded_at_utc = $record.finished_at_utc
                record_file_name = $recordFileName
            }
            Write-SgstTextFile -Path $statePath -Text (($state | ConvertTo-Json -Depth 3) + "`n")
        }
        catch {
            $recordStatus = $recordStatus + '_STATE_WRITE_FAILED'
        }
    }

    # Screen summary.
    $japanTime = $startedUtc.AddHours(9).ToString('yyyy-MM-dd HH:mm', [Globalization.CultureInfo]::InvariantCulture)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add((Get-SgstMessage -Key 'title' -Arguments @($japanTime)))
    $lines.Add((Get-SgstMessage -Key 'line_result' -Arguments @((Get-SgstMessage -Key ('overall_' + $overall)))))
    $lines.Add((Get-SgstMessage -Key 'line_counts' -Arguments @($passCount, $failCount, $unverified.Count, $notRegistered.Count)))
    $lines.Add((Get-SgstMessage -Key 'line_scope'))
    switch -CaseSensitive ($versions.claude_version_comparison) {
        'CHANGED' { $lines.Add((Get-SgstMessage -Key 'version_CHANGED' -Arguments @($versions.claude_version, $versions.previous_claude_version))) }
        'SAME' { $lines.Add((Get-SgstMessage -Key 'version_SAME' -Arguments @($versions.claude_version))) }
        'FIRST' { $lines.Add((Get-SgstMessage -Key 'version_FIRST' -Arguments @($versions.claude_version))) }
        default { $lines.Add((Get-SgstMessage -Key 'version_UNKNOWN' -Arguments @($versions.claude_version_status))) }
    }
    if ($versions.powershell_version_changed) {
        $lines.Add((Get-SgstMessage -Key 'powershell_version_CHANGED' -Arguments @($versions.powershell_version, $versions.previous_powershell_version)))
    }
    else {
        $lines.Add((Get-SgstMessage -Key 'powershell_version' -Arguments @($versions.powershell_version)))
    }
    $failed = @($counted | Where-Object { $_.status -ceq 'FAIL' })
    if ($failed.Count -gt 0) {
        $lines.Add((Get-SgstMessage -Key 'section_fail'))
        foreach ($item in $failed) {
            $lines.Add((Get-SgstMessage -Key 'fail_item' -Arguments @($item.id, $item.title, $(if ($item.PSObject.Properties.Name -contains 'expected_text') { $item.expected_text } else { $item.expected }),
                        $(if ($item.PSObject.Properties.Name -contains 'actual_text') { $item.actual_text } else { $item.actual }))))
        }
    }
    if ($notRegistered.Count -gt 0) {
        $lines.Add((Get-SgstMessage -Key 'section_not_registered'))
        foreach ($item in $notRegistered) { $lines.Add((Get-SgstMessage -Key 'list_item' -Arguments @($item.text))) }
    }
    $lines.Add((Get-SgstMessage -Key 'section_unverified'))
    foreach ($item in $unverified) { $lines.Add((Get-SgstMessage -Key 'list_item' -Arguments @($item.text))) }
    if ($recordStatus -ceq 'WRITTEN') { $lines.Add((Get-SgstMessage -Key 'record_written' -Arguments @($recordFileName))) }
    else { $lines.Add((Get-SgstMessage -Key 'record_not_written' -Arguments @($recordStatus))) }

    return [pscustomobject][ordered]@{
        overall = $overall
        exit_code = $(if ($overall -ceq 'PASS') { 0 } else { 1 })
        record = $record
        record_status = $recordStatus
        record_file_name = $recordFileName
        lines = $lines.ToArray()
    }
}

Export-ModuleMember -Function @(
    'Invoke-SumiGuardSelfTest',
    'Read-SumiGuardSelfTestSettingsFile',
    'Test-SumiGuardSelfTestMatcher',
    'Get-SumiGuardSelfTestHookRegistration',
    'Test-SumiGuardSelfTestSetting',
    'Get-SumiGuardSelfTestHookCase'
)
