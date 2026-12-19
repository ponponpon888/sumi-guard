Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# Stop rules: which actions SUMI Guard stops before they run.
#
# A rule file is operator-owned JSON (config/stop-rules.default.json is the
# shipped default). The policy returns only "none" or "deny". It never
# returns allow: an action no rule matches goes on to the host's own
# permission flow, unchanged.
#
# Pure apart from reading the rule file. No hook output, no records.

$script:RegexTimeout = [TimeSpan]::FromMilliseconds(250)
$script:KnownKinds = @('shell', 'file_write', 'mcp', 'sql', 'http', 'robot_motion', 'other')
$script:SecretScannerCommand = $null

# command_regex patterns only start where a shell would start a command, so a
# rule does not fire on the same words inside a message or a search term.
# Wrappers (sudo, npx, sh -c, ssh host "...") are skipped over.
$script:CommandStart = '(?:^|[;&|(){}\r\n\x60])[ \t]*(?:' + (@(
        '(?:sudo|nohup|time|exec|command|then|do|else|!|env|npx|bunx|xargs|wsl|timeout[ \t]+\S+|(?:npm|pnpm|yarn|bun)[ \t]+(?:exec|dlx|x))(?:[ \t]+-\S+)*[ \t]+'
        '\w+=\S*[ \t]+'
        '(?:\S*/)?(?:ba|z|da)?sh[ \t]+(?:-\w+[ \t]+)*-\w*c[ \t]+["'']?'
        'cmd(?:\.exe)?[ \t]+/c[ \t]+["'']?'
        '(?:pwsh|powershell)(?:\.exe)?[ \t][^;&|\r\n"'']*?-c(?:ommand)?[ \t]+["'']?'
        '(?:ssh|docker[ \t]+(?:compose[ \t]+)?exec|kubectl[ \t]+exec)[ \t][^;&|\r\n"'']*["'']'
    ) -join '|') + ')*(?:[\w.~:/\\-]*[/\\])?'

function Get-SgpProperty {
    param($Object, [string]$Name)
    if ($null -eq $Object -or $Object -isnot [pscustomobject]) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

# Optional "fragments" in a rule file: named pieces written {{NAME}} in patterns.
# A fragment may use the ones above it. An unknown name throws.
function Expand-SgpFragment {
    param([string]$Pattern, [Collections.IDictionary]$Fragments)
    foreach ($name in [regex]::Matches($Pattern, '\{\{([A-Z_]+)\}\}') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique) {
        if (-not $Fragments.Contains($name)) { throw ('STOP_RULE_FRAGMENT_UNKNOWN:' + $name) }
        $Pattern = $Pattern.Replace('{{' + $name + '}}', $Fragments[$name])
    }
    return $Pattern
}

function Get-SumiGuardStopRuleSet {
    <#
    .SYNOPSIS
    Reads and validates a rule file. Throws on any invalid rule, so a broken
    file is never read as "no rules".
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][string]$Path)

    $text = [IO.File]::ReadAllText($Path, (New-Object System.Text.UTF8Encoding($false, $true)))
    $data = ConvertFrom-Json -InputObject $text
    if ((Get-SgpProperty $data 'schema_version') -ne 1) { throw 'STOP_RULES_SCHEMA_UNSUPPORTED' }
    $fragments = $null
    $fragmentData = Get-SgpProperty $data 'fragments'
    if ($null -ne $fragmentData) {
        if ($fragmentData -isnot [pscustomobject]) { throw 'STOP_RULE_FRAGMENTS_INVALID' }
        $fragments = [ordered]@{}
        foreach ($item in $fragmentData.PSObject.Properties) {
            if ($item.Name -cnotmatch '^[A-Z_]+$' -or $item.Value -isnot [string]) { throw 'STOP_RULE_FRAGMENTS_INVALID' }
            $fragments[$item.Name] = Expand-SgpFragment -Pattern $item.Value -Fragments $fragments
        }
    }
    $rules = New-Object System.Collections.Generic.List[object]
    $ids = @{}
    foreach ($raw in @(Get-SgpProperty $data 'rules')) {
        if ($null -eq $raw) { continue }
        $id = Get-SgpProperty $raw 'id'
        if ($id -isnot [string] -or $id -notmatch '^[A-Za-z0-9_.\-/]{1,64}$') { throw 'STOP_RULE_ID_INVALID' }
        if ($ids.ContainsKey($id)) { throw ('STOP_RULE_ID_DUPLICATE:' + $id) }
        $ids[$id] = $true
        $enabled = Get-SgpProperty $raw 'enabled'
        if ($null -ne $enabled -and $enabled -isnot [bool]) { throw ('STOP_RULE_ENABLED_INVALID:' + $id) }
        if ($enabled -eq $false) { continue }
        $kinds = @(Get-SgpProperty $raw 'kinds' | Where-Object { $null -ne $_ })
        if ($kinds.Count -eq 0) { throw ('STOP_RULE_KINDS_MISSING:' + $id) }
        foreach ($k in $kinds) { if ($script:KnownKinds -cnotcontains $k) { throw ('STOP_RULE_KIND_UNKNOWN:' + $id) } }
        $match = Get-SgpProperty $raw 'match'
        if ($match -isnot [string] -or @('regex', 'command_regex', 'sql_regex', 'secret_scan') -cnotcontains $match) { throw ('STOP_RULE_MATCH_INVALID:' + $id) }
        $regex = $null
        if ($match -in 'regex','command_regex','sql_regex') {
            $pattern = Get-SgpProperty $raw 'pattern'
            if ($pattern -isnot [string] -or $pattern.Length -eq 0) { throw ('STOP_RULE_PATTERN_MISSING:' + $id) }
            if ($null -ne $fragments) { $pattern = Expand-SgpFragment -Pattern $pattern -Fragments $fragments }
            $options = [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
            if ($match -ceq 'command_regex') { $pattern = $script:CommandStart + '(?:' + $pattern + ')' }
            $regex = New-Object Text.RegularExpressions.Regex($pattern, $options, $script:RegexTimeout)
        }
        # Optional. Words one of which must appear before the pattern is tried, so
        # long unrelated input is not scanned and cannot run into the timeout.
        $keywords = @(Get-SgpProperty $raw 'keywords' | Where-Object { $null -ne $_ })
        foreach ($word in $keywords) {
            if ($word -isnot [string] -or $word.Length -eq 0 -or $null -eq $regex) { throw ('STOP_RULE_KEYWORDS_INVALID:' + $id) }
        }
        # Optional, for MCP actions only. mcp_pattern sees "<tool>\n<input JSON>".
        # mcp_command applies the shell pattern to a command passed to the tool.
        $mcpRegex = $null
        $mcpPattern = Get-SgpProperty $raw 'mcp_pattern'
        $mcpCommand = Get-SgpProperty $raw 'mcp_command'
        if ($null -ne $mcpCommand -and $mcpCommand -isnot [bool]) { throw ('STOP_RULE_MCP_COMMAND_INVALID:' + $id) }
        if ($null -ne $mcpPattern) {
            if ($mcpPattern -isnot [string] -or $mcpPattern.Length -eq 0) { throw ('STOP_RULE_MCP_PATTERN_INVALID:' + $id) }
            $options = [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
            $mcpRegex = New-Object Text.RegularExpressions.Regex($mcpPattern, $options, $script:RegexTimeout)
        }
        if (($null -ne $mcpRegex -or $mcpCommand) -and ($match -notin 'regex','command_regex' -or $kinds -cnotcontains 'mcp')) {
            throw ('STOP_RULE_MCP_FIELDS_UNUSED:' + $id)
        }
        $approvable = Get-SgpProperty $raw 'approvable'
        if ($approvable -isnot [bool]) { $approvable = $false }
        $reason = Get-SgpProperty $raw 'reason_ja'
        if ($reason -isnot [string]) { $reason = '' }
        $rules.Add([pscustomobject][ordered]@{
                id = $id
                kinds = $kinds
                match = $match
                regex = $regex
                keywords = $keywords
                mcp_regex = $mcpRegex
                mcp_command = ($mcpCommand -eq $true)
                approvable = $approvable
                reason_ja = $reason
            })
    }
    return , $rules.ToArray()
}

function Test-SgpSecret {
    param([string]$Text)
    # Loaded on first use only, so shell-only calls do not pay for it.
    if ($null -eq $script:SecretScannerCommand) {
        $modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'SumiGuard.SecretScanner/SumiGuard.SecretScanner.psd1'
        $module = Import-Module $modulePath -PassThru
        $script:SecretScannerCommand = $module.ExportedFunctions['Find-SumiGuardSecretInText']
    }
    $hits = @(& $script:SecretScannerCommand -Text $Text -Path 'action-content')
    return ($hits.Count -gt 0)
}

# Only opt-in SQL rules use this view. Keep the original action and hash intact.
function Get-SgpSqlText {
    param($Action)
    $text = [string]$Action.content
    $timeout = $script:RegexTimeout
    $options = [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
    if ($Action.kind -eq 'shell') {
        # A quoted delimiter disables shell expansion. Keep subsequent commands.
        $literalFile = '\A\s*cat[ \t]+>[>]?[\t ]*[\w./-]+[ \t]+<<[ \t]*''(\w+)''[ \t]*\r?\n(?s:.*?)^\1\r?$'
        $text = [regex]::Replace($text, $literalFile, '', [Text.RegularExpressions.RegexOptions]::Multiline, $timeout)
        if ([regex]::IsMatch($text, '\A\s*(?:#[^\r\n]*|echo\s+"[^"$\x60\\\r\n]*")\s*\z', $options, $timeout)) { return '' }
        # Only strip SQL comments/literals in a single psql argument.
        # Ambiguous shell programs still get the original broad scan.
        $arg = [regex]::Match($text, '\A\s*psql\s+(?:-c|--command(?:=|\s))\s*(?:"([^"]*)"|''([^'']*)'')\s*\z', $options, $timeout)
        if (-not $arg.Success) { return $text }
        $text = $arg.Groups[1].Value + $arg.Groups[2].Value
    }
    elseif ($Action.kind -eq 'mcp') {
        # Decode the single string argument used by common SQL tools.
        # Preserve the broad scan for other payloads.
        if (-not $text.TrimStart().StartsWith('{')) { return $text }
        try { $inputData = ConvertFrom-Json -InputObject $text -ErrorAction Stop }
        catch { return $text }
        $fields = @($inputData.PSObject.Properties)
        if ($fields.Count -ne 1 -or $fields[0].Value -isnot [string]) { return $text }
        $text = $fields[0].Value
    }
    $tokens = '--[^\r\n]*|/\*(?s:.*?)\*/|''(?>[^'']|'''')*'''
    return [regex]::Replace($text, $tokens, ' ', $options, $timeout)
}

# The view command_regex rules match. Text that is only data is dropped: a file
# written by a quoted here-document, and the value of a message option.
# Values that the shell would expand ($, backtick) are kept.
function Get-SgpCommandText {
    param([string]$Text)
    $options = [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
    $multiline = $options -bor [Text.RegularExpressions.RegexOptions]::Multiline
    $flag = '(?<=\s(?:-a?m|--message|--title|--body|--description|--notes)[ \t=]+)'
    $steps = @(
        @('\A\s*cat[ \t]+>[>]?[\t ]*[\w./-]+[ \t]+<<[ \t]*''(\w+)''[ \t]*\r?\n(?s:.*?)^\1\r?$', '', $multiline),
        @(($flag + '"\$\(cat[ \t]+<<-?[ \t]*''(\w+)''[ \t]*\r?\n(?s:.*?)^[ \t]*\1\r?\n[ \t]*\)"'), 'MESSAGE', $multiline),
        @(($flag + '(?:"[^"$\x60]*"|''[^'']*'')'), 'MESSAGE', $options),
        @('[\\\x60]\r?\n', ' ', $options)
    )
    foreach ($step in $steps) { $Text = [regex]::Replace($Text, $step[0], $step[1], $step[2], $script:RegexTimeout) }
    return $Text
}

# Commands handed to an MCP terminal or cloud CLI tool.
function Get-SgpMcpCommand {
    param([string]$Content)
    if (-not $Content.TrimStart().StartsWith('{')) { return @() }
    try { $inputData = ConvertFrom-Json -InputObject $Content -ErrorAction Stop }
    catch { return @() }
    $commands = @()
    foreach ($name in 'command', 'cmd', 'cli_command', 'script') {
        $value = Get-SgpProperty $inputData $name
        if ($value -isnot [string] -and $value -isnot [array]) { continue }
        $parts = @($value) + @(Get-SgpProperty $inputData 'args' | Where-Object { $null -ne $_ })
        $commands += (@($parts | ForEach-Object { [string]$_ }) -join ' ')
    }
    return $commands
}

function Test-SgpKeyword {
    param([object[]]$Keywords, [string]$Text)
    if ($Keywords.Count -eq 0) { return $true }
    foreach ($word in $Keywords) {
        if ($Text.IndexOf($word, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}

function Test-SgpPattern {
    param($Rule, $Action)
    $content = [string]$Action.content
    $texts = @($content)
    if ($Action.kind -ceq 'mcp' -and ($null -ne $Rule.mcp_regex -or $Rule.mcp_command)) {
        if ($null -ne $Rule.mcp_regex -and $Rule.mcp_regex.IsMatch([string]$Action.tool + "`n" + $content)) { return $true }
        if (-not $Rule.mcp_command) { return $false }
        $texts = @(Get-SgpMcpCommand $content)
    }
    foreach ($text in $texts) {
        if (-not (Test-SgpKeyword -Keywords $Rule.keywords -Text $text)) { continue }
        if ($Rule.match -ceq 'command_regex') { $text = Get-SgpCommandText $text }
        if ($Rule.regex.IsMatch($text)) { return $true }
    }
    return $false
}

function Invoke-SumiGuardStopPolicy {
    <#
    .SYNOPSIS
    Evaluates one action against the rules. The first matching rule wins.
    .OUTPUTS
    { verdict = none|deny, rule_id, reason_ja, approvable }.
    A regex timeout or scanner error throws; the hook treats that as deny
    for the action (fail closed once a rule is being evaluated).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Action,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Rules
    )

    $sqlText = $null
    foreach ($rule in $Rules) {
        if ($rule.kinds -cnotcontains $Action.kind) { continue }
        $hit = $false
        if ($rule.match -in 'regex','command_regex') { $hit = Test-SgpPattern -Rule $rule -Action $Action }
        elseif ($rule.match -ceq 'sql_regex') {
            if ($null -eq $sqlText) { $sqlText = Get-SgpSqlText $Action }
            $hit = $rule.regex.IsMatch($sqlText)
        }
        elseif ($rule.match -ceq 'secret_scan') { $hit = Test-SgpSecret -Text ([string]$Action.content) }
        if ($hit) {
            return [pscustomobject][ordered]@{
                verdict = 'deny'
                rule_id = $rule.id
                reason_ja = $rule.reason_ja
                approvable = [bool]$rule.approvable
            }
        }
    }
    return [pscustomobject][ordered]@{
        verdict = 'none'
        rule_id = 'none'
        reason_ja = ''
        approvable = $false
    }
}

Export-ModuleMember -Function Get-SumiGuardStopRuleSet, Invoke-SumiGuardStopPolicy
