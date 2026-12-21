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
$script:ShellViewCommand = $null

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
        '(?:docker|podman)[ \t]+(?:compose[ \t]+)?(?:exec|run)(?:[ \t]+-\S+(?:[ \t]+[^\s-]\S*)?)*[ \t]+[^\s-]\S*[ \t]+'
        'kubectl[ \t]+exec[ \t][^;&|\r\n]*?[ \t]--[ \t]+'
    ) -join '|') + ')*(?:[\w.~:/\\-]*[/\\])?'

# The real home directory is written as ~ in the text that rules see, so one
# pattern covers "~/x", "/home/me/x" and "C:\Users\me\x".
$script:HomePattern = $null
$script:HomeDirectory = [Environment]::GetFolderPath('UserProfile')
if ([string]::IsNullOrEmpty($script:HomeDirectory)) { $script:HomeDirectory = [string]$env:HOME }
$parts = @($script:HomeDirectory -split '[\\/]+' | Where-Object { $_ } | ForEach-Object { [regex]::Escape($_) })
if ($parts.Count -gt 0) {
    $lead = ''
    if ($script:HomeDirectory.StartsWith('/')) { $lead = '/' }
    $script:HomePattern = '(?<![\w.~/\\-])' + $lead + ($parts -join '[/\\]+') + '(?![\w.-])'
}

# git reset --hard is stopped on these branches only (shared_branch_pattern).
$script:SharedBranch = '^(?:main|master|trunk|develop|development|production|staging|release(?:[/-].*)?)$'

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
        if ($match -isnot [string] -or @('regex', 'command_regex', 'sql_regex', 'secret_scan', 'inspection') -cnotcontains $match) { throw ('STOP_RULE_MATCH_INVALID:' + $id) }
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
            if ($null -ne $fragments) { $mcpPattern = Expand-SgpFragment -Pattern $mcpPattern -Fragments $fragments }
            $mcpRegex = New-Object Text.RegularExpressions.Regex($mcpPattern, $options, $script:RegexTimeout)
        }
        # Optional, for file writes. Sees "<tool>\n<path>\n<replaced>\n<new text>".
        $fileRegex = $null
        $filePattern = Get-SgpProperty $raw 'file_pattern'
        if ($null -ne $filePattern) {
            if ($filePattern -isnot [string] -or $filePattern.Length -eq 0 -or $null -eq $regex -or $kinds -cnotcontains 'file_write') { throw ('STOP_RULE_FILE_PATTERN_INVALID:' + $id) }
            if ($null -ne $fragments) { $filePattern = Expand-SgpFragment -Pattern $filePattern -Fragments $fragments }
            $options = [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
            $fileRegex = New-Object Text.RegularExpressions.Regex($filePattern, $options, $script:RegexTimeout)
        }
        # Optional. Like pattern, but only counts on a shared or unknown branch.
        $branchRegex = $null
        $branchPattern = Get-SgpProperty $raw 'shared_branch_pattern'
        if ($null -ne $branchPattern) {
            if ($branchPattern -isnot [string] -or $branchPattern.Length -eq 0 -or $match -cne 'command_regex') { throw ('STOP_RULE_SHARED_BRANCH_PATTERN_INVALID:' + $id) }
            if ($null -ne $fragments) { $branchPattern = Expand-SgpFragment -Pattern $branchPattern -Fragments $fragments }
            $options = [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
            $branchRegex = New-Object Text.RegularExpressions.Regex(($script:CommandStart + '(?:' + $branchPattern + ')'), $options, $script:RegexTimeout)
        }
        if (($null -ne $mcpRegex -or $mcpCommand) -and ($match -notin 'regex','command_regex' -or $kinds -cnotcontains 'mcp')) {
            throw ('STOP_RULE_MCP_FIELDS_UNUSED:' + $id)
        }
        # Optional, for shell actions. A match inside text that the command only
        # writes to a file does not count (see SumiGuard.ShellWrite).
        $skipWritten = Get-SgpProperty $raw 'skip_written_data'
        if ($null -ne $skipWritten -and ($skipWritten -isnot [bool] -or $kinds -cnotcontains 'shell')) { throw ('STOP_RULE_SKIP_WRITTEN_DATA_INVALID:' + $id) }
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
                file_regex = $fileRegex
                branch_regex = $branchRegex
                skip_written = ($skipWritten -eq $true)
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

# A tool that stores text (a commit, a file, an issue, a message) does not run
# the SQL inside it. Only the text fields of such tools are left out. A database
# tool, a tool with an SQL argument and any unknown tool are scanned in full.
$script:McpDatabase = '(?:sql|postgres|maria|mongo|redis|supabase|neon|planetscale|bigquery|snowflake|redshift|duckdb|clickhouse|oracle|cockroach|turso|prisma|database|warehouse|(?:^|_)(?:db|d1|query|execute|exec|run|migration|migrate)(?:_|$))'
$script:McpStore = '(?:^|_)(?:add|create|update|edit|write|save|push|put|upload|append|insert|post|reply)(?:_\w+)*_(?:commits?|files?|blobs?|snippets?|issues?|work_items?|merge_requests?|pull_requests?|reviews?|comments?|notes?|pages?|docs?|documents?|wikis?|gists?|releases?|messages?)(?:_|$)'
$script:McpTextField = @('content', 'contents', 'file_content', 'file_text', 'new_content', 'old_content', 'new_string', 'old_string', 'new_text', 'old_text', 'text', 'body', 'description', 'title', 'message', 'commit_message', 'diff', 'patch')

function Get-SgpMcpRest {
    param($Value, [int]$Depth = 0)
    if ($Depth -gt 8) { return $Value }
    if ($Value -is [array]) { return , @($Value | ForEach-Object { Get-SgpMcpRest -Value $_ -Depth ($Depth + 1) }) }
    if ($Value -isnot [pscustomobject]) { return $Value }
    $rest = [ordered]@{}
    foreach ($field in $Value.PSObject.Properties) {
        if ($field.Value -is [string] -and $script:McpTextField -contains $field.Name) { continue }
        $rest[$field.Name] = Get-SgpMcpRest -Value $field.Value -Depth ($Depth + 1)
    }
    return [pscustomobject]$rest
}

function Get-SgpMcpSqlSource {
    param([string]$Tool, [string]$Content)
    # createIssue, create-issue and create_issue are the same name here.
    $name = ([regex]::Replace($Tool, '([a-z])([A-Z])', '$1_$2') -replace '[-. ]', '_').ToLowerInvariant()
    $action = ($name -split '__')[-1]
    if ($name -match $script:McpDatabase -or $action -notmatch $script:McpStore) { return $Content }
    if (-not $Content.TrimStart().StartsWith('{')) { return $Content }
    try { $inputData = ConvertFrom-Json -InputObject $Content -ErrorAction Stop }
    catch { return $Content }
    if ([regex]::IsMatch($Content, '"(?:sql|query|queries|statements?)"\s*:', [Text.RegularExpressions.RegexOptions]::IgnoreCase, $script:RegexTimeout)) { return $Content }
    return (ConvertTo-Json -InputObject (Get-SgpMcpRest -Value $inputData) -Depth 12 -Compress)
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
        $text = Get-SgpMcpSqlSource -Tool ([string]$Action.tool) -Content $text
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
        @('(?<=\A\s*|[;&|\r\n][ \t]*)(?<c>cat[ \t]+>[>]?[\t ]*["'']?[\w./~:\\-]+["'']?)[ \t]+<<[ \t]*''(\w+)''[ \t]*\r?\n(?s:.*?)^\1\r?$', '${c}', $multiline),
        @(($flag + '"\$\(cat[ \t]+<<-?[ \t]*''(\w+)''[ \t]*\r?\n(?s:.*?)^[ \t]*\1\r?\n[ \t]*\)"'), 'MESSAGE', $multiline),
        @(($flag + '(?:"[^"$\x60]*"|''[^'']*'')'), 'MESSAGE', $options),
        @('[\\\x60]\r?\n', ' ', $options)
    )
    foreach ($step in $steps) { $Text = [regex]::Replace($Text, $step[0], $step[1], $step[2], $script:RegexTimeout) }
    return (Get-SgpHomeText $Text)
}

function Get-SgpHomeText {
    param([string]$Text)
    if ($null -eq $script:HomePattern) { return $Text }
    return [regex]::Replace($Text, $script:HomePattern, '~', [Text.RegularExpressions.RegexOptions]::IgnoreCase, $script:RegexTimeout)
}

# Guard's tamper pattern contains command starts and redirections. A quoted
# data argument may contain either as text (for example a search expression).
# Keep the argument and its path text, but hide literal shell metacharacters.
# Interpreter command strings and executable substitutions are still scanned.
function Get-SgpGuardCommandText {
    param([string]$Text)
    $quoted = '(?:"(?:[^"\\\x60]|\\.|\x60.)*"|''(?:[^'']|'''')*'')'
    $options = [Text.RegularExpressions.RegexOptions]::CultureInvariant
    return [regex]::Replace($Text, $quoted, [Text.RegularExpressions.MatchEvaluator]{
        param($token)
        $before = $Text.Substring(0, $token.Index)
        $value = $token.Value
        # A shell's command argument is itself shell source. Process its inner
        # data arguments too, while keeping the executable command separators.
        if ($before -match '(?:^|[;&|\r\n])\s*(?:[\w./\\-]+[/\\])?(?:(?:ba|z|da)?sh|cmd(?:\.exe)?|pwsh(?:\.exe)?|powershell(?:\.exe)?)\b[^\r\n]*?(?:-\w*c|-c(?:ommand)?|/c)\s+$') {
            return $value.Substring(0, 1) + (Get-SgpGuardCommandText $value.Substring(1, $value.Length - 2)) + $value.Substring($value.Length - 1)
        }
        # Other interpreter bodies are executable code. Keep their existing
        # conservative write detection.
        if ($before -match '(?:^|[;&|\r\n])\s*(?:[\w./\\-]+[/\\])?(?:python3?|node|ruby|perl|php|bun|deno|ssh|docker|podman|kubectl)\b[^\r\n]*$') { return $value }
        if ($value.StartsWith('"') -and $value -match '\$\(|\x60') { return $value }
        return [regex]::Replace($value, '[;&|(){}<>\r\n]', ' ')
    }, $options, $script:RegexTimeout)
}

# The branch that the command would change: one switched to earlier in the same
# command, or the one checked out in the working directory. $null when unknown.
function Get-SgpGitBranch {
    param([string]$Before, $Action)
    $options = [Text.RegularExpressions.RegexOptions]::IgnoreCase
    $switches = [regex]::Matches($Before, '\bgit\b[^;&|\r\n]*?\s(?:checkout|switch)\s+(?:-\w+\s+|--[\w-]+\s+)*["'']?(?<b>[^\s"'';&|.-][^\s"'';&|.]*)(?=[\s"'';&|]|$)', $options, $script:RegexTimeout)
    if ($switches.Count -gt 0) { return $switches[$switches.Count - 1].Groups['b'].Value }
    $known = Get-SgpProperty $Action 'git_branch'
    if ($known -is [string]) { return $known }
    $directory = [string](Get-SgpProperty $Action 'cwd')
    $moves = [regex]::Matches($Before, '(?:\b(?:cd|pushd|Set-Location)|\bgit\s+-C)\s+(?:"(?<d>[^"]*)"|''(?<d>[^'']*)''|(?<d>[^\s;&|]+))', $options, $script:RegexTimeout)
    foreach ($move in $moves) {
        $to = $move.Groups['d'].Value
        if ($to -match '[$\x60%*]') { return $null }
        if ($to -match '^~(?=$|[/\\])') { $to = $script:HomeDirectory + $to.Substring(1) }
        if (-not [IO.Path]::IsPathRooted($to) -and $directory -eq '') { return $null }
        $directory = [IO.Path]::Combine($directory, $to)
    }
    if ($directory -eq '') { return $null }
    try {
        $directory = [IO.Path]::GetFullPath($directory)
        while (-not [string]::IsNullOrEmpty($directory)) {
            $git = Join-Path $directory '.git'
            if ([IO.File]::Exists($git)) {
                # A worktree: ".git" is a file that names the real directory.
                $target = [IO.File]::ReadAllText($git).Trim() -replace '^gitdir:\s*', ''
                $git = [IO.Path]::GetFullPath([IO.Path]::Combine($directory, $target))
            }
            $head = Join-Path $git 'HEAD'
            if ([IO.File]::Exists($head)) {
                return ([IO.File]::ReadAllText($head).Trim() -replace '^ref:\s*refs/heads/', '')
            }
            $directory = [IO.Path]::GetDirectoryName($directory)
        }
    }
    catch { return $null }
    return $null
}

function Test-SgpSharedBranch {
    param([string]$Text, $Match, $Action)
    $branch = Get-SgpGitBranch -Before $Text.Substring(0, $Match.Index + $Match.Length) -Action $Action
    return ($null -eq $branch -or $branch -match $script:SharedBranch)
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
    if ($Action.kind -ceq 'file_write' -and $null -ne $Rule.file_regex) {
        foreach ($path in @(Get-SgpProperty $Action 'file_paths')) {
            $view = @([string]$Action.tool, (Get-SgpHomeText ([string]$path)), [string](Get-SgpProperty $Action 'replaced_text'), $content) -join "`n"
            if ($Rule.file_regex.IsMatch($view)) { return $true }
        }
        return $false
    }
    if ($Action.kind -ceq 'mcp' -and ($null -ne $Rule.mcp_regex -or $Rule.mcp_command)) {
        if ($null -ne $Rule.mcp_regex -and $Rule.mcp_regex.IsMatch([string]$Action.tool + "`n" + (Get-SgpHomeText $content))) { return $true }
        if (-not $Rule.mcp_command) { return $false }
        $texts = @(Get-SgpMcpCommand $content)
    }
    foreach ($text in $texts) {
        if (-not (Test-SgpKeyword -Keywords $Rule.keywords -Text $text)) { continue }
        if ($Rule.match -ceq 'command_regex') {
            $text = Get-SgpCommandText $text
            if ($Rule.id -ceq 'SG-STOP-GUARD-TAMPER') { $text = Get-SgpGuardCommandText $text }
        }
        if ($Rule.regex.IsMatch($text)) { return $true }
        if ($null -ne $Rule.branch_regex) {
            foreach ($found in $Rule.branch_regex.Matches($text)) {
                if (Test-SgpSharedBranch -Text $text -Match $found -Action $Action) { return $true }
            }
        }
    }
    return $false
}

# The action without text that its command only writes to a file, or $null when
# there is none. PowerShell source is not read by this shell view.
function Get-SgpExecutedAction {
    param($Action)
    if ($Action.kind -cne 'shell' -or [string]$Action.tool -ceq 'PowerShell') { return $null }
    if ($null -eq $script:ShellViewCommand) {
        $modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'SumiGuard.ShellWrite/SumiGuard.ShellWrite.psd1'
        $module = Import-Module $modulePath -PassThru
        $script:ShellViewCommand = $module.ExportedFunctions['Get-SumiGuardShellView']
    }
    $view = & $script:ShellViewCommand -Text ([string]$Action.content)
    if ($null -eq $view -or $view.text -ceq [string]$Action.content) { return $null }
    $executed = $Action | Select-Object -Property *
    $executed.content = $view.text
    return $executed
}

function Test-SgpRule {
    param($Rule, $Action, $Cache)
    if ($Rule.match -in 'regex','command_regex') { return (Test-SgpPattern -Rule $Rule -Action $Action) }
    if ($Rule.match -ceq 'sql_regex') {
        if (-not $Cache.ContainsKey('sql')) { $Cache.sql = Get-SgpSqlText $Action }
        return $Rule.regex.IsMatch($Cache.sql)
    }
    if ($Rule.match -ceq 'secret_scan') { return (Test-SgpSecret -Text ([string]$Action.content)) }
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
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Rules,
        [Diagnostics.Stopwatch]$Watch,
        [int]$BudgetMilliseconds = 1500
    )

    $cache = @{}
    $executedCache = @{}
    $executed = $null
    $viewed = $false
    foreach ($rule in $Rules) {
        if ($null -ne $Watch -and $Watch.ElapsedMilliseconds -ge $BudgetMilliseconds) { throw 'INSPECTION_TIMEOUT' }
        if ($rule.kinds -cnotcontains $Action.kind) { continue }
        $hit = Test-SgpRule -Rule $rule -Action $Action -Cache $cache
        # Only a match is looked at again, so this can never add a stop and
        # costs nothing for a command that no rule matches.
        if ($hit -and $rule.skip_written) {
            if (-not $viewed) { $executed = Get-SgpExecutedAction -Action $Action; $viewed = $true }
            if ($null -ne $executed) { $hit = Test-SgpRule -Rule $rule -Action $executed -Cache $executedCache }
        }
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
