Set-StrictMode -Version 2.0

# S1 never runs a command, follows a link, expands shell text or writes a file.
# Only fixed codes, ordinals and counts cross the public output boundary.
function Get-SgdiProperty {
    param($Object, [string]$Name)
    if ($Object -is [System.Management.Automation.PSCustomObject]) {
        foreach ($property in $Object.PSObject.Properties) {
            if ($property.Name -ceq $Name) { return ,$property.Value }
        }
    }
    return $null
}

function Test-SgdiProperty {
    param($Object, [string]$Name)
    if ($Object -is [System.Management.Automation.PSCustomObject]) {
        foreach ($property in $Object.PSObject.Properties) {
            if ($property.Name -ceq $Name) { return $true }
        }
    }
    return $false
}

function ConvertTo-SgdiCheck {
    param([string]$State, [string]$Reason, $Count = $null)
    return [pscustomobject][ordered]@{ state = $State; reason = $Reason; count = $Count }
}

function Test-SgdiLocalFile {
    param([string]$Path)
    try {
        if ($Path -notmatch '^[A-Za-z]:[\\/]') { return 'PATH_UNSUPPORTED' }
        $full = [IO.Path]::GetFullPath($Path)
        $cursor = $full
        $leafState = 'FILE_PRESENT'
        while (-not [string]::IsNullOrEmpty($cursor)) {
            try { $attributes = [IO.File]::GetAttributes($cursor) }
            catch [IO.FileNotFoundException] { if ($cursor -eq $full) { $leafState = 'FILE_MISSING' }; $attributes = $null }
            catch [IO.DirectoryNotFoundException] { if ($cursor -eq $full) { $leafState = 'FILE_MISSING' }; $attributes = $null }
            if ($null -ne $attributes) {
                if (($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return 'LINK_NOT_FOLLOWED' }
                if ($cursor -eq $full -and ($attributes -band [IO.FileAttributes]::Directory) -ne 0) { return 'NOT_A_FILE' }
            }
            $parent = [IO.Path]::GetDirectoryName($cursor)
            if ($parent -eq $cursor) { break }
            $cursor = $parent
        }
        return $leafState
    }
    catch { return 'READ_FAILED' }
}

function Read-SgdiFile {
    param([string]$Path)
    $state = Test-SgdiLocalFile $Path
    if ($state -cne 'FILE_PRESENT') { return [pscustomobject]@{ code = $state; text = $null } }
    $stream = $null
    try {
        $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        if ($stream.Length -gt 1048576) { return [pscustomobject]@{ code = 'FILE_TOO_LARGE'; text = $null } }
        $buffer = New-Object byte[] 1048577
        $length = 0
        while ($length -lt $buffer.Length) {
            $count = $stream.Read($buffer, $length, $buffer.Length - $length)
            if ($count -eq 0) { break }
            $length += $count
        }
        if ($length -gt 1048576) { return [pscustomobject]@{ code = 'FILE_TOO_LARGE'; text = $null } }
        $offset = 0
        if ($length -ge 3 -and $buffer[0] -eq 239 -and $buffer[1] -eq 187 -and $buffer[2] -eq 191) { $offset = 3 }
        try { $text = (New-Object Text.UTF8Encoding($false, $true)).GetString($buffer, $offset, $length - $offset) }
        catch { return [pscustomobject]@{ code = 'INVALID_UTF8'; text = $null } }
        return [pscustomobject]@{ code = 'READABLE'; text = $text }
    }
    catch { return [pscustomobject]@{ code = 'READ_FAILED'; text = $null } }
    finally { if ($null -ne $stream) { $stream.Dispose() } }
}

function Get-SgdiReadCheck {
    param([string]$Code)
    if ($Code -ceq 'READABLE') { return (ConvertTo-SgdiCheck 'CONFIGURED' $Code) }
    if ($Code -ceq 'FILE_MISSING') { return (ConvertTo-SgdiCheck 'MISSING' $Code) }
    return (ConvertTo-SgdiCheck 'UNKNOWN' $Code)
}

function Get-SgdiReference {
    param($Entry)
    $command = Get-SgdiProperty $Entry 'command'
    $unknown = ConvertTo-SgdiCheck 'UNKNOWN' 'COMMAND_FORM_UNSUPPORTED'
    if ($command -isnot [string] -or (Test-SgdiProperty $Entry 'args')) { return $unknown }
    # Accept only one literal command. Relative paths, expansions, shell
    # operators, wrappers and inline code remain unknown. Never evaluate them.
    if ($command -match '[\r\n$%`|&;<>()]' -or $command.Length -gt 8192) { return $unknown }
    $pattern = '\G\s*(?:"([^"\r\n]+)"|''([^''\r\n]+)''|([^\s"'']+))'
    $tokens = New-Object 'System.Collections.Generic.List[string]'
    $position = 0
    foreach ($match in [regex]::Matches($command, $pattern)) {
        if ($match.Index -ne $position) { return $unknown }
        # Adjacent quoted/unquoted fragments form one shell word, not two
        # arguments. Our literal grammar must not infer a different file.
        if ($position -gt 0 -and -not [char]::IsWhiteSpace($command[$position])) { return $unknown }
        $position = $match.Index + $match.Length
        foreach ($index in 1, 2, 3) { if ($match.Groups[$index].Success) { $tokens.Add($match.Groups[$index].Value) } }
    }
    if ($command.Substring($position).Trim().Length -ne 0 -or $tokens.Count -eq 0) { return $unknown }
    $executable = [IO.Path]::GetFileName($tokens[0]).ToLowerInvariant()
    $target = $null
    if ($executable -in @('powershell', 'powershell.exe', 'pwsh', 'pwsh.exe')) {
        for ($index = 1; $index -lt $tokens.Count; $index++) {
            if ($tokens[$index] -ieq '-File' -and $index + 1 -lt $tokens.Count) { $target = $tokens[$index + 1]; break }
            if ($tokens[$index] -notin @('-NoLogo', '-NoProfile', '-NonInteractive')) { return $unknown }
        }
    }
    elseif ($executable -in @('node', 'node.exe', 'python', 'python.exe', 'python3', 'python3.exe', 'bash', 'sh')) {
        if ($tokens.Count -ge 2 -and -not $tokens[1].StartsWith('-')) { $target = $tokens[1] }
    }
    elseif ($tokens[0] -match '\.(ps1|cmd|bat|sh|py|js|mjs|cjs|exe)$') { $target = $tokens[0] }
    if ([string]::IsNullOrEmpty($target)) { return $unknown }
    $fileState = Test-SgdiLocalFile $target
    $state = 'UNKNOWN'
    if ($fileState -ceq 'FILE_PRESENT') { $state = 'CONFIGURED' }
    elseif ($fileState -ceq 'FILE_MISSING') { $state = 'MISSING' }
    $kind = 'EXTERNAL_UNVERIFIED'
    $leaf = [IO.Path]::GetFileName($target)
    if ($leaf -ieq 'Invoke-SumiGuardMonitorHook.ps1') { $kind = 'MONITOR_NAME_ONLY' }
    elseif ($leaf -ieq 'Invoke-SumiGuardEnforcementHook.ps1') { $kind = 'ENFORCEMENT_NAME_ONLY' }
    return [pscustomobject]@{ state = $state; reason = $fileState; count = $null; kind = $kind }
}

function Get-SgdiHook {
    param($Settings)
    $items = New-Object 'System.Collections.Generic.List[object]'
    $empty = ConvertTo-SgdiCheck -State 'MISSING' -Reason 'NO_PRE_TOOL_HOOK_IN_SOURCE' -Count 0
    if (-not (Test-SgdiProperty $Settings 'hooks')) { return [pscustomobject]@{ check = $empty; items = @() } }
    $hooks = Get-SgdiProperty $Settings 'hooks'
    if ($hooks -isnot [System.Management.Automation.PSCustomObject]) { return [pscustomobject]@{ check = (ConvertTo-SgdiCheck 'UNKNOWN' 'HOOKS_SHAPE_UNSUPPORTED'); items = @() } }
    if (-not (Test-SgdiProperty $hooks 'PreToolUse')) { return [pscustomobject]@{ check = $empty; items = @() } }
    $groups = Get-SgdiProperty $hooks 'PreToolUse'
    $bad = $groups -isnot [array]
    if (-not $bad) {
        foreach ($group in $groups) {
            $entries = Get-SgdiProperty $group 'hooks'
            $matcher = Get-SgdiProperty $group 'matcher'
            if ($entries -isnot [array] -or ((Test-SgdiProperty $group 'matcher') -and $matcher -isnot [string])) { $bad = $true; continue }
            foreach ($entry in $entries) {
                $type = Get-SgdiProperty $entry 'type'
                $command = Get-SgdiProperty $entry 'command'
                if ($type -cne 'command' -or $command -isnot [string] -or [string]::IsNullOrWhiteSpace($command)) { $bad = $true; continue }
                $reference = Get-SgdiReference $entry
                $kind = 'EXTERNAL_UNVERIFIED'
                if (Test-SgdiProperty $reference 'kind') { $kind = $reference.kind }
                $items.Add([pscustomobject][ordered]@{
                    ordinal = $items.Count + 1
                    registration = (ConvertTo-SgdiCheck 'CONFIGURED' 'PRE_TOOL_COMMAND_REGISTERED')
                    reference = $reference; kind = $kind
                    stop_behavior = (ConvertTo-SgdiCheck 'UNKNOWN' 'HOOK_NOT_EXECUTED')
                })
            }
        }
    }
    $check = $empty
    if ($bad) { $check = ConvertTo-SgdiCheck -State 'UNKNOWN' -Reason 'HOOKS_SHAPE_UNSUPPORTED' -Count $items.Count }
    elseif ($items.Count -gt 0) { $check = ConvertTo-SgdiCheck -State 'CONFIGURED' -Reason 'PRE_TOOL_COMMAND_REGISTERED' -Count $items.Count }
    return [pscustomobject]@{ check = $check; items = $items.ToArray() }
}

function Get-SgdiDeny {
    param($Settings)
    $missing = ConvertTo-SgdiCheck -State 'MISSING' -Reason 'NO_DENY_IN_SOURCE' -Count 0
    if (-not (Test-SgdiProperty $Settings 'permissions')) { return $missing }
    $permissions = Get-SgdiProperty $Settings 'permissions'
    if ($permissions -isnot [System.Management.Automation.PSCustomObject]) { return (ConvertTo-SgdiCheck 'UNKNOWN' 'DENY_SHAPE_UNSUPPORTED') }
    if (-not (Test-SgdiProperty $permissions 'deny')) { return $missing }
    $deny = Get-SgdiProperty $permissions 'deny'
    if ($deny -isnot [array]) { return (ConvertTo-SgdiCheck 'UNKNOWN' 'DENY_SHAPE_UNSUPPORTED') }
    foreach ($rule in $deny) { if ($rule -isnot [string] -or [string]::IsNullOrWhiteSpace($rule)) { return (ConvertTo-SgdiCheck 'UNKNOWN' 'DENY_SHAPE_UNSUPPORTED') } }
    if ($deny.Count -eq 0) { return $missing }
    return (ConvertTo-SgdiCheck -State 'CONFIGURED' -Reason 'DENY_ENTRIES_PRESENT_NOT_EVALUATED' -Count $deny.Count)
}

function Get-SgdiMcp {
    param($Settings)
    if (-not (Test-SgdiProperty $Settings 'mcpServers')) { return (ConvertTo-SgdiCheck -State 'MISSING' -Reason 'NO_MCP_IN_SOURCE' -Count 0) }
    $servers = Get-SgdiProperty $Settings 'mcpServers'
    if ($servers -isnot [System.Management.Automation.PSCustomObject]) { return (ConvertTo-SgdiCheck 'UNKNOWN' 'MCP_SHAPE_UNSUPPORTED') }
    $count = 0
    foreach ($server in $servers.PSObject.Properties) {
        if ($server.Value -isnot [System.Management.Automation.PSCustomObject]) { return (ConvertTo-SgdiCheck 'UNKNOWN' 'MCP_SHAPE_UNSUPPORTED') }
        $count++
    }
    if ($count -eq 0) { return (ConvertTo-SgdiCheck -State 'MISSING' -Reason 'NO_MCP_IN_SOURCE' -Count 0) }
    return (ConvertTo-SgdiCheck -State 'CONFIGURED' -Reason 'MCP_ENTRIES_PRESENT_NOT_CONNECTED' -Count $count)
}

function Get-SgdiJsonSource {
    param([string]$Path, [string]$Source, [string]$Role, [string]$ProjectPath)
    $read = Read-SgdiFile $Path
    $unknown = ConvertTo-SgdiCheck 'UNKNOWN' 'SOURCE_NOT_PARSED'
    $result = [ordered]@{
        source = $Source; readability = (Get-SgdiReadCheck $read.code); format = $unknown
        registration = $unknown; references = @(); deny = $unknown; mcp = $unknown
        activation = (ConvertTo-SgdiCheck 'UNKNOWN' 'EFFECTIVE_SETTINGS_NOT_RESOLVED')
    }
    if ($read.code -cne 'READABLE') { return [pscustomobject]$result }
    # ConvertFrom-Json in 5.1 unrolls a single-element root array. Check the
    # actual root token first, so an array cannot masquerade as an object.
    if (-not $read.text.TrimStart().StartsWith('{')) {
        $result.format = ConvertTo-SgdiCheck 'UNKNOWN' 'JSON_NOT_OBJECT'; return [pscustomobject]$result
    }
    try { $settings = ConvertFrom-Json -InputObject $read.text -ErrorAction Stop }
    catch { $result.format = ConvertTo-SgdiCheck 'UNKNOWN' 'INVALID_JSON'; return [pscustomobject]$result }
    if ($settings -isnot [System.Management.Automation.PSCustomObject]) {
        $result.format = ConvertTo-SgdiCheck 'UNKNOWN' 'JSON_NOT_OBJECT'; return [pscustomobject]$result
    }
    $result.format = ConvertTo-SgdiCheck 'CONFIGURED' 'JSON_OBJECT_READ'
    if ($Role -in @('ClaudeSettings', 'CodexHooks')) {
        $hookResult = Get-SgdiHook $settings
        $result.registration = $hookResult.check
        $result.references = $hookResult.items
        if ($Role -ceq 'ClaudeSettings') {
            $result.deny = Get-SgdiDeny $settings
            if (Test-SgdiProperty $settings 'disableAllHooks') {
                $disabled = Get-SgdiProperty $settings 'disableAllHooks'
                if ($disabled -isnot [bool]) { $result.activation = ConvertTo-SgdiCheck 'UNKNOWN' 'DISABLE_FLAG_INVALID' }
                elseif ($disabled) { $result.activation = ConvertTo-SgdiCheck 'MISSING' 'HOOKS_DISABLED_IN_SOURCE' }
            }
        }
        else {
            $result.activation = ConvertTo-SgdiCheck 'UNKNOWN' 'CODEX_VERSION_TRUST_ENABLEMENT_UNVERIFIED'
            $result.deny = ConvertTo-SgdiCheck 'UNKNOWN' 'CODEX_DENY_RULES_NOT_PARSED'
        }
        $result.mcp = ConvertTo-SgdiCheck 'UNKNOWN' 'SEE_MCP_SOURCES'
    }
    else {
        $result.registration = ConvertTo-SgdiCheck 'UNKNOWN' 'NOT_A_HOOK_SOURCE'
        $result.deny = ConvertTo-SgdiCheck 'UNKNOWN' 'NOT_A_PERMISSION_SOURCE'
        $result.mcp = Get-SgdiMcp $settings
        if ($Role -ceq 'ClaudeMcpUser') {
            $local = ConvertTo-SgdiCheck -State 'MISSING' -Reason 'NO_MCP_IN_SOURCE' -Count 0
            if (Test-SgdiProperty $settings 'projects') {
                $projects = Get-SgdiProperty $settings 'projects'
                if ($projects -isnot [System.Management.Automation.PSCustomObject]) { $local = ConvertTo-SgdiCheck 'UNKNOWN' 'MCP_SHAPE_UNSUPPORTED' }
                else {
                    $projectEntries = @($projects.PSObject.Properties | Where-Object { $_.Name.Replace('\', '/').TrimEnd('/') -ieq $ProjectPath.Replace('\', '/').TrimEnd('/') })
                    if ($projectEntries.Count -eq 1) {
                        if ($projectEntries[0].Value -isnot [System.Management.Automation.PSCustomObject]) { $local = ConvertTo-SgdiCheck 'UNKNOWN' 'MCP_SHAPE_UNSUPPORTED' }
                        else { $local = Get-SgdiMcp $projectEntries[0].Value }
                    }
                    elseif ($projectEntries.Count -gt 1) { $local = ConvertTo-SgdiCheck 'UNKNOWN' 'PROJECT_ENTRY_AMBIGUOUS' }
                }
            }
            $result['project_mcp'] = $local
        }
    }
    return [pscustomobject]$result
}

function ConvertFrom-SgdiTomlSubset {
    param([string]$Text)
    # Deliberately restrictive, whole-document grammar. Not a general TOML
    # parser. Any unsupported line discards ALL inferred declarations.
    # No multiline strings, inline tables, dotted assignments or table arrays.
    $unknown = [pscustomobject]@{ supported = $false; count = $null }
    $tables = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $keys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $servers = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    $section = ''
    $segment = '(?:[A-Za-z0-9_-]+|"[A-Za-z0-9_. -]+"|''[A-Za-z0-9_. -]+'')'
    $basic = '"(?:[^"\\\x00-\x1f]|\\["\\bfnrt]|\\u[0-9a-fA-F]{4})*"'
    $literal = '''[^''\r\n\x00-\x1f]*'''
    $scalar = '(?:' + $basic + '|' + $literal + '|true|false|[+-]?(?:0|[1-9][0-9]*))'
    $valuePattern = '(?:' + $scalar + '|\[\s*(?:' + $scalar + '(?:\s*,\s*' + $scalar + ')*\s*,?)?\s*\])'
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line.Length -gt 8192) { return $unknown }
        if ($line -match '^\s*(?:#.*)?$') { continue }
        if ($line -cmatch ('^\s*\[(?<table>' + $segment + '(?:\s*\.\s*' + $segment + ')*)\]\s*(?:#.*)?$')) {
            $parts = @([regex]::Matches($Matches.table, $segment) | ForEach-Object { $_.Value.Trim('"', "'") })
            $section = $parts -join [char]31
            if (-not $tables.Add($section) -or $keys.Contains($section)) { return $unknown }
            # A value cannot subsequently become a parent table.
            for ($i = 1; $i -lt $parts.Count; $i++) { if ($keys.Contains(($parts[0..($i - 1)] -join [char]31))) { return $unknown } }
            if ($parts.Count -ge 2 -and $parts[0] -ceq 'mcp_servers') { $null = $servers.Add($parts[1]) }
            continue
        }
        if ($line -cmatch ('^\s*(?<key>[A-Za-z0-9_-]+)\s*=\s*' + $valuePattern + '\s*(?:#.*)?$')) {
            $key = if ($section.Length -eq 0) { $Matches.key } else { $section + [char]31 + $Matches.key }
            # A scalar where the MCP server map or a server table belongs is
            # not an empty registration. Never claim absence for that shape.
            if ($key -ceq 'mcp_servers' -or $section -ceq 'mcp_servers') { return $unknown }
            if (-not $keys.Add($key) -or $tables.Contains($key)) { return $unknown }
            foreach ($table in $tables) { if ($table.StartsWith($key + [char]31, [StringComparison]::Ordinal)) { return $unknown } }
            continue
        }
        return $unknown
    }
    return [pscustomobject]@{ supported = $true; count = $servers.Count }
}

function Get-SgdiTomlSource {
    param([string]$Path, [string]$Source)
    $read = Read-SgdiFile $Path
    $format = ConvertTo-SgdiCheck 'UNKNOWN' 'SOURCE_NOT_PARSED'
    $mcp = $format
    if ($read.code -ceq 'READABLE') {
        $parsed = ConvertFrom-SgdiTomlSubset $read.text
        $format = ConvertTo-SgdiCheck 'UNKNOWN' 'TOML_UNSUPPORTED_OR_INVALID'
        $mcp = $format
        if ($parsed.supported) {
            $format = ConvertTo-SgdiCheck 'CONFIGURED' 'TOML_SUBSET_READ'
            $mcp = ConvertTo-SgdiCheck -State 'MISSING' -Reason 'NO_MCP_IN_SOURCE' -Count 0
            if ($parsed.count -gt 0) { $mcp = ConvertTo-SgdiCheck -State 'CONFIGURED' -Reason 'MCP_ENTRIES_PRESENT_NOT_CONNECTED' -Count $parsed.count }
        }
    }
    return [pscustomobject][ordered]@{
        source = $Source; readability = (Get-SgdiReadCheck $read.code); format = $format
        registration = (ConvertTo-SgdiCheck 'UNKNOWN' 'INLINE_HOOKS_NOT_INTERPRETED'); references = @()
        deny = (ConvertTo-SgdiCheck 'UNKNOWN' 'CODEX_DENY_RULES_NOT_PARSED'); mcp = $mcp
        activation = (ConvertTo-SgdiCheck 'UNKNOWN' 'CODEX_VERSION_TRUST_ENABLEMENT_UNVERIFIED')
    }
}

function Get-SumiGuardDefenseInventory {
    <#
    .SYNOPSIS
    Reads selected local settings; never executes hooks or proves enforcement.
    .NOTES
    CONFIGURED is evidence in a source, not active protection. See docs/49.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$UserProfilePath,
        [Parameter(Mandatory = $true)][string]$ProjectPath,
        [string]$CodexHome = '',
        [string]$ClaudeConfigDirectory = ''
    )
    try {
        $project = [IO.Path]::GetFullPath($ProjectPath)
        if ([string]::IsNullOrEmpty($CodexHome)) { $CodexHome = Join-Path $UserProfilePath '.codex' }
        if ([string]::IsNullOrEmpty($ClaudeConfigDirectory)) { $ClaudeConfigDirectory = Join-Path $UserProfilePath '.claude' }
        $claude = @(
            Get-SgdiJsonSource -Path (Join-Path $ClaudeConfigDirectory 'settings.json') -Source 'USER_SETTINGS' -Role 'ClaudeSettings' -ProjectPath $project
            Get-SgdiJsonSource -Path (Join-Path $project '.claude/settings.json') -Source 'PROJECT_SETTINGS' -Role 'ClaudeSettings' -ProjectPath $project
            Get-SgdiJsonSource -Path (Join-Path $project '.claude/settings.local.json') -Source 'PROJECT_LOCAL_SETTINGS' -Role 'ClaudeSettings' -ProjectPath $project
            Get-SgdiJsonSource -Path (Join-Path $UserProfilePath '.claude.json') -Source 'USER_AND_LOCAL_MCP' -Role 'ClaudeMcpUser' -ProjectPath $project
            Get-SgdiJsonSource -Path (Join-Path $project '.mcp.json') -Source 'PROJECT_MCP' -Role 'ClaudeMcpProject' -ProjectPath $project
        )
        $codex = @(
            Get-SgdiJsonSource -Path (Join-Path $CodexHome 'hooks.json') -Source 'USER_HOOKS' -Role 'CodexHooks' -ProjectPath $project
            Get-SgdiJsonSource -Path (Join-Path $project '.codex/hooks.json') -Source 'PROJECT_HOOKS' -Role 'CodexHooks' -ProjectPath $project
            Get-SgdiTomlSource (Join-Path $CodexHome 'config.toml') 'USER_CONFIG'
            Get-SgdiTomlSource (Join-Path $project '.codex/config.toml') 'PROJECT_CONFIG'
        )
        return [pscustomobject][ordered]@{
            schema_version = 1; tool = 'sumi-guard-defense-inventory'; completed = $true
            secret_values_included = $false; settings_modified = $false; hooks_executed = $false
            agents = @(
                [pscustomobject]@{ ai = 'CLAUDE_CODE'; sources = $claude; stopping = (ConvertTo-SgdiCheck 'UNKNOWN' 'STOPPING_NOT_MEASURED'); coverage = (ConvertTo-SgdiCheck 'UNKNOWN' 'OTHER_SOURCES_NOT_INSPECTED') }
                [pscustomobject]@{ ai = 'CODEX'; sources = $codex; stopping = (ConvertTo-SgdiCheck 'UNKNOWN' 'STOPPING_NOT_MEASURED'); coverage = (ConvertTo-SgdiCheck 'UNKNOWN' 'OTHER_SOURCES_NOT_INSPECTED') }
            )
        }
    }
    catch {
        return [pscustomobject][ordered]@{
            schema_version = 1; tool = 'sumi-guard-defense-inventory'; completed = $false
            secret_values_included = $false; settings_modified = $false; hooks_executed = $false
            reason = 'INVENTORY_FAILED'; agents = @()
        }
    }
}

function Format-SumiGuardDefenseInventory {
    <#
    .SYNOPSIS
    Formats a fixed-code inventory as Japanese text without raw settings.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Result)
    $messages = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'SumiGuard.DefenseInventory.messages.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    $lines = New-Object 'System.Collections.Generic.List[string]'
    $lines.Add($messages.title)
    $lines.Add($messages.boundary)
    if (-not $Result.completed) { $lines.Add('INVENTORY_FAILED'); return $lines.ToArray() }
    foreach ($agent in $Result.agents) {
        $lines.Add(('[' + $agent.ai + ']'))
        foreach ($source in $agent.sources) {
            $lines.Add(('  [' + $source.source + ']'))
            foreach ($field in @('readability', 'format', 'registration', 'deny', 'mcp', 'project_mcp', 'activation')) {
                if (-not (Test-SgdiProperty $source $field)) { continue }
                $check = Get-SgdiProperty $source $field
                $suffix = if ($null -eq $check.count) { '' } else { ' (' + $check.count + ')' }
                $lines.Add(('    ' + (Get-SgdiProperty $messages.fields $field) + ': ' + (Get-SgdiProperty $messages.states $check.state) + $suffix + ' - ' + (Get-SgdiProperty $messages.reasons $check.reason) + ' [' + $check.reason + ']'))
            }
            foreach ($hook in $source.references) {
                $reference = $hook.reference
                $lines.Add(('    #' + $hook.ordinal + ' ' + $messages.fields.reference + ': ' + (Get-SgdiProperty $messages.states $reference.state) + ' - ' + (Get-SgdiProperty $messages.reasons $reference.reason) + ' [' + $reference.reason + '] [' + $hook.kind + ']'))
            }
        }
        $lines.Add(('  ' + $messages.stopping))
        $lines.Add(('  ' + $messages.coverage))
    }
    return $lines.ToArray()
}

Export-ModuleMember -Function @('Get-SumiGuardDefenseInventory', 'Format-SumiGuardDefenseInventory')
