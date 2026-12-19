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

function Get-SgpProperty {
    param($Object, [string]$Name)
    if ($null -eq $Object -or $Object -isnot [pscustomobject]) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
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
        if ($match -isnot [string] -or @('regex', 'sql_regex', 'secret_scan') -cnotcontains $match) { throw ('STOP_RULE_MATCH_INVALID:' + $id) }
        $regex = $null
        if ($match -in 'regex','sql_regex') {
            $pattern = Get-SgpProperty $raw 'pattern'
            if ($pattern -isnot [string] -or $pattern.Length -eq 0) { throw ('STOP_RULE_PATTERN_MISSING:' + $id) }
            $options = [Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [Text.RegularExpressions.RegexOptions]::CultureInvariant
            $regex = New-Object Text.RegularExpressions.Regex($pattern, $options, $script:RegexTimeout)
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
        if ($rule.match -ceq 'regex') { $hit = $rule.regex.IsMatch([string]$Action.content) }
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
