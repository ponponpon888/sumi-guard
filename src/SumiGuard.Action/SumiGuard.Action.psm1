Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# The common "action" shape (Issue #3): what an AI is about to do, whatever
# the agent or the tool. Hook events from Claude Code and Codex, and a generic
# action JSON, are all turned into one object here.
#
# The returned action carries the operation's content in memory only, so the
# stop policy can match it. Nothing in this module writes it anywhere. Every
# caller that persists or exports an action must use content_hash instead.
#
# Pure: no file, setting, network or process access.

$script:MaxInputChars = 1048576
$script:ShellTools = @('Bash', 'PowerShell', 'shell', 'local_shell', 'exec_command', 'container.exec', 'unified_exec')
$script:FileWriteTools = @('Write', 'Edit', 'MultiEdit', 'NotebookEdit', 'apply_patch')
$script:KnownKinds = @('shell', 'file_write', 'mcp', 'sql', 'http', 'robot_motion', 'other')
$script:KnownAgents = @('claude-code', 'codex', 'generic')

function Get-SgaProperty {
    param($Object, [string]$Name)
    if ($null -eq $Object -or $Object -isnot [pscustomobject]) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-SgaString {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) { return $Value }
    if ($Value -is [array]) {
        $parts = @($Value | ForEach-Object { [string]$_ })
        return ($parts -join ' ')
    }
    return $null
}

function Get-SumiGuardContentHash {
    <#
    .SYNOPSIS
    sha256 over kind, tool and content. Approvals are bound to this value, so
    one changed character in the content gives a different hash.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Kind,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Tool,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Content
    )
    $text = $Kind + "`n" + $Tool + "`n" + $Content
    $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $digest = $sha.ComputeHash($bytes) } finally { $sha.Dispose() }
    return ('sha256:' + (-join ($digest | ForEach-Object { $_.ToString('x2') })))
}

function Get-SgaFailure {
    param([string]$Code)
    return [pscustomobject][ordered]@{ ok = $false; error_code = $Code; action = $null }
}

function Get-SgaSuccess {
    param($Action)
    return [pscustomobject][ordered]@{ ok = $true; error_code = ''; action = $Action }
}

function ConvertTo-SgaAction {
    param([string]$Agent, [string]$SessionId, [string]$Tool, [string]$Kind, [string]$Content,
        [string[]]$FilePaths = @(), [string]$ReplacedText = '', [string]$Cwd = '')
    # A file write is approved for its path and the text it replaces, too.
    $bound = $Content
    if ($FilePaths.Count -gt 0) { $bound = ($FilePaths -join "`n") + "`n" + $ReplacedText + "`n" + $Content }
    return [pscustomobject][ordered]@{
        schema_version = 1
        agent = $Agent
        session_id = $SessionId
        tool = $Tool
        kind = $Kind
        content = $Content
        file_paths = $FilePaths
        replaced_text = $ReplacedText
        cwd = $Cwd
        content_hash = (Get-SumiGuardContentHash -Kind $Kind -Tool $Tool -Content $bound)
    }
}

function ConvertFrom-SumiGuardHookEvent {
    <#
    .SYNOPSIS
    Turns a PreToolUse hook event (Claude Code or Codex) or a generic action
    JSON into the common action shape.
    .OUTPUTS
    { ok, error_code, action }. error_code is one of INPUT_EMPTY,
    INPUT_TOO_LARGE, INPUT_NOT_JSON, INPUT_NOT_OBJECT, NOT_PRE_TOOL_USE,
    TOOL_NAME_MISSING, GENERIC_KIND_INVALID. The caller decides fail-open or
    fail-closed; this function never decides.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Json,
        [Parameter(Mandatory = $true)][ValidateSet('claude-code', 'codex', 'generic')][string]$Agent
    )

    if ([string]::IsNullOrWhiteSpace($Json)) { return (Get-SgaFailure 'INPUT_EMPTY') }
    if ($Json.Length -gt $script:MaxInputChars) { return (Get-SgaFailure 'INPUT_TOO_LARGE') }
    try { $data = ConvertFrom-Json -InputObject $Json }
    catch { return (Get-SgaFailure 'INPUT_NOT_JSON') }
    if ($null -eq $data -or $data -isnot [pscustomobject]) { return (Get-SgaFailure 'INPUT_NOT_OBJECT') }

    if ($Agent -ceq 'generic') {
        # Issue #3 entry point: { "agent": "...", "kind": "...", "tool": "...", "content": "..." }
        $kind = Get-SgaString (Get-SgaProperty $data 'kind')
        if ([string]::IsNullOrEmpty($kind) -or $script:KnownKinds -cnotcontains $kind) {
            return (Get-SgaFailure 'GENERIC_KIND_INVALID')
        }
        $tool = Get-SgaString (Get-SgaProperty $data 'tool')
        if ($null -eq $tool) { $tool = '' }
        $content = Get-SgaString (Get-SgaProperty $data 'content')
        if ($null -eq $content) { $content = '' }
        $who = Get-SgaString (Get-SgaProperty $data 'agent')
        if ([string]::IsNullOrEmpty($who)) { $who = 'generic' }
        $session = Get-SgaString (Get-SgaProperty $data 'session_id')
        return (Get-SgaSuccess (ConvertTo-SgaAction -Agent $who -SessionId $session -Tool $tool -Kind $kind -Content $content -Cwd (Get-SgaString (Get-SgaProperty $data 'cwd'))))
    }

    $eventName = Get-SgaString (Get-SgaProperty $data 'hook_event_name')
    if (-not [string]::IsNullOrEmpty($eventName) -and $eventName -cne 'PreToolUse') {
        return (Get-SgaFailure 'NOT_PRE_TOOL_USE')
    }
    $toolName = Get-SgaString (Get-SgaProperty $data 'tool_name')
    if ([string]::IsNullOrEmpty($toolName)) { return (Get-SgaFailure 'TOOL_NAME_MISSING') }
    $toolInput = Get-SgaProperty $data 'tool_input'
    $session = Get-SgaString (Get-SgaProperty $data 'session_id')

    $kind = 'other'
    $content = $null
    $paths = @()
    $replaced = ''
    if ($script:ShellTools -ccontains $toolName) {
        $kind = 'shell'
        $content = Get-SgaString (Get-SgaProperty $toolInput 'command')
        if ($null -eq $content) { $content = Get-SgaString (Get-SgaProperty $toolInput 'cmd') }
    }
    elseif ($script:FileWriteTools -ccontains $toolName) {
        $kind = 'file_write'
        foreach ($name in @('content', 'new_string', 'new_source', 'patch', 'input', 'command')) {
            $content = Get-SgaString (Get-SgaProperty $toolInput $name)
            if ($null -ne $content) { break }
        }
        if ($toolName -ceq 'MultiEdit') {
            $edits = Get-SgaProperty $toolInput 'edits'
            if ($null -ne $edits) {
                $content = (@($edits | ForEach-Object { Get-SgaString (Get-SgaProperty $_ 'new_string') }) -join "`n")
                $replaced = (@($edits | ForEach-Object { Get-SgaString (Get-SgaProperty $_ 'old_string') }) -join "`n")
            }
        }
        else { $replaced = Get-SgaString (Get-SgaProperty $toolInput 'old_string') }
        foreach ($name in @('file_path', 'notebook_path', 'path')) {
            $path = Get-SgaString (Get-SgaProperty $toolInput $name)
            if (-not [string]::IsNullOrEmpty($path)) { $paths += $path }
        }
        if ($toolName -ceq 'apply_patch' -and $null -ne $content) {
            $headers = [regex]::Matches($content, '(?m)^\*\*\* (?:(?:Add|Update|Delete) File|Move to): ([^\r\n]+)')
            $paths += @($headers | ForEach-Object { $_.Groups[1].Value.Trim() })
        }
    }
    elseif ($toolName.StartsWith('mcp__')) {
        $kind = 'mcp'
    }

    if ($null -eq $content) {
        # MCP and unknown tools: the whole tool_input, compact, so rules can
        # still see an SQL string passed to an MCP database tool.
        if ($null -eq $toolInput) { $content = '' }
        else { $content = ConvertTo-Json -InputObject $toolInput -Depth 8 -Compress }
    }

    $cwd = Get-SgaString (Get-SgaProperty $data 'cwd')
    if ($kind -ceq 'shell') {
        $workdir = Get-SgaString (Get-SgaProperty $toolInput 'workdir')
        if (-not [string]::IsNullOrEmpty($workdir)) { $cwd = $workdir }
    }
    $action = ConvertTo-SgaAction -Agent $Agent -SessionId $session -Tool $toolName -Kind $kind -Content $content `
        -FilePaths $paths -ReplacedText $replaced -Cwd $cwd
    if ($kind -ceq 'file_write') { $action | Add-Member NoteProperty write_input $toolInput }
    return (Get-SgaSuccess $action)
}

Export-ModuleMember -Function ConvertFrom-SumiGuardHookEvent, Get-SumiGuardContentHash
