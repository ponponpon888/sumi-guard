<#
    SUMI Guard STOP hook (plan v2: "stop" stage). One script for Claude Code
    and Codex PreToolUse.

      hook event -> action -> stop rules -> one-time approval -> event -> response

    - No rule matches: nothing on standard output, exit 0. The host's own
      permission flow runs unchanged. Guard never returns allow.
    - A rule matches and the rule is approvable and a person approved this
      exact content (same hash): the grant is used up, a decision event
      (verdict allow, approval_id) is written, and nothing is printed, so the
      host runs it once. If the event cannot be written, it is denied.
    - A rule matches otherwise: a pending approval request is created (when
      approvable), a decision event (verdict deny) is written, and the deny
      JSON is printed. A failed event write does not change the deny.
    - ConfigDirectory\STOP_OFF exists: the hook does nothing at all.

    Failure policy (skeleton, see docs/51):
    - The event cannot be read or parsed: fail open (nothing printed), and a
      line goes to standard error. A broken hook must not stop all work; this
      is the 2026-12-16 lesson on the daily Codex.
    - Rule evaluation fails due to a bad rule file: fail closed, deny.
    - Inspection budget or regex timeout: fail open, record unverified.

    Standard output carries nothing or exactly one deny JSON line. Exit 0.
    Events contain hashes, never script text. Bounded temporary inspection
    observations of script writes are kept separately under ConfigDirectory.
    UNMEASURED: whether Codex honors the deny (S2) and Claude Code with this
    script. See docs/51 for the Docker check.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateSet('claude-code', 'codex', 'generic')][string]$Agent,

    # Operator-owned. Holds stop-rules.json (optional), STOP_OFF (optional)
    # and approvals/. Never derived from the event.
    [string]$ConfigDirectory,

    # Where decision events go. Default ~/.sumi/guard/events.
    [string]$EventsDirectory,

    # Rule file override. Default: ConfigDirectory\stop-rules.json when it
    # exists, otherwise config/stop-rules.default.json in this repository.
    [string]$RulesPath,

    # Hook input JSON. Standard input is read when this is not supplied.
    [AllowEmptyString()][AllowNull()][string]$RawHookInputJson,
    [ValidateRange(1,10000)][int]$InspectionBudgetMilliseconds = 1500
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:Root = Split-Path -Parent $PSScriptRoot
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)
$script:Utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
$script:MaxInputBytes = 1048576

function Read-StopHookInput {
    $stream = [Console]::OpenStandardInput()
    $buffer = New-Object System.IO.MemoryStream
    [byte[]]$chunk = New-Object byte[] 8192
    while ($true) {
        $read = $stream.Read($chunk, 0, $chunk.Length)
        if ($read -le 0) { break }
        $buffer.Write($chunk, 0, $read)
        if ($buffer.Length -gt $script:MaxInputBytes) { return $null }
    }
    [byte[]]$bytes = $buffer.ToArray()
    $offset = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $offset = 3 }
    try { return $script:Utf8Strict.GetString($bytes, $offset, $bytes.Length - $offset) }
    catch { return $null }
}

function Write-StopHookOutput {
    param([string]$Text)
    [byte[]]$bytes = $script:Utf8.GetBytes($Text + "`n")
    $out = [Console]::OpenStandardOutput()
    $out.Write($bytes, 0, $bytes.Length)
    $out.Flush()
}

function Write-StopHookNote {
    param([string]$Code)
    [Console]::Error.WriteLine('sumi-guard stop hook: ' + $Code)
}

function Get-StopMessage {
    param([string]$Key, [object[]]$Arguments)
    $path = Join-Path $script:Root 'config/stop-messages.ja.json'
    $messages = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($path, $script:Utf8Strict))
    $template = [string]$messages.$Key
    if ([string]::IsNullOrEmpty($template)) { return ('SUMI Guard: denied (' + $Key + ')') }
    return [string]::Format([Globalization.CultureInfo]::InvariantCulture, $template, $Arguments)
}

function ConvertTo-DenyJson {
    param([string]$Reason)
    # Missing version metadata must never suppress a deny.
    try {
        $version = [IO.File]::ReadAllText((Join-Path $script:Root 'VERSION')).Trim()
        $Reason = $Reason -replace '^SUMI Guard', ('SUMI Guard ' + $version)
    }
    catch { Write-StopHookNote 'version metadata unavailable' }
    $response = [ordered]@{
        hookSpecificOutput = [ordered]@{
            hookEventName = 'PreToolUse'
            permissionDecision = 'deny'
            permissionDecisionReason = $Reason
        }
    }
    return (ConvertTo-Json -InputObject $response -Depth 4 -Compress)
}

if ([string]::IsNullOrEmpty($ConfigDirectory)) {
    $homePath = [Environment]::GetFolderPath('UserProfile')
    if ([string]::IsNullOrEmpty($homePath)) { $homePath = $env:HOME }
    $ConfigDirectory = Join-Path (Join-Path $homePath '.sumi') 'guard'
}

if ([IO.File]::Exists((Join-Path $ConfigDirectory 'STOP_OFF'))) { exit 0 }

# --- Stage 1: read and parse. Failure here is fail open. ---
$action = $null
try {
    if (-not $PSBoundParameters.ContainsKey('RawHookInputJson')) { $RawHookInputJson = Read-StopHookInput }
    foreach ($name in @('SumiGuard.Action', 'SumiGuard.StopPolicy', 'SumiGuard.Approval', 'SumiGuard.EventExport', 'SumiGuard.Inspection')) {
        Import-Module (Join-Path $script:Root ('src/' + $name + '/' + $name + '.psd1')) -Force
    }
    $parsed = ConvertFrom-SumiGuardHookEvent -Json $RawHookInputJson -Agent $Agent
    if (-not $parsed.ok) { Write-StopHookNote ('input ignored: ' + $parsed.error_code); exit 0 }
    $action = $parsed.action
}
catch {
    Write-StopHookNote 'input stage failed; not enforced (fail open)'
    exit 0
}

# --- Stage 2: rules. Failure from here on is fail closed. ---
try {
    if ([string]::IsNullOrEmpty($RulesPath)) {
        $RulesPath = Join-Path $ConfigDirectory 'stop-rules.json'
        if (-not [IO.File]::Exists($RulesPath)) { $RulesPath = Join-Path $script:Root 'config/stop-rules.default.json' }
    }
    $rules = Get-SumiGuardStopRuleSet -Path $RulesPath
    $inspection = Invoke-SumiGuardInspection -Action $action -Rules $rules -StateDirectory $ConfigDirectory -BudgetMilliseconds $InspectionBudgetMilliseconds
    $decision = $inspection.decision
    $action.content_hash = $inspection.content_hash
}
catch {
    Write-StopHookNote 'rule stage failed; denied (fail closed)'
    try { $reason = Get-StopMessage 'deny_internal' @('RULE_STAGE_FAILED') }
    catch { $reason = 'SUMI Guard: denied (RULE_STAGE_FAILED)' }
    Write-StopHookOutput (ConvertTo-DenyJson $reason)
    exit 0
}

if ($inspection.unverified.Count -and $decision.verdict -ceq 'none') {
    # Keep the existing event format. This records no Guard denial for an
    # incomplete inspection; it is not an approval or an execution receipt.
    try {
        $null = Write-SumiGuardEvent -Type decision -AgentName $action.agent -SessionId $action.session_id -EventsDirectory $EventsDirectory -Fields @{
            tool = $action.tool; kind = $action.kind; input_hash = $action.content_hash
            verdict = 'allow'
            rule_id = $decision.rule_id; reason = 'inspection_unverified'; inspection_status = 'unverified'; inspection_message = (Get-StopMessage 'inspection_unverified' @())
            inspection_codes = @($inspection.unverified); inspection_elapsed_ms = $inspection.elapsed_ms
        }
    }
    catch { Write-StopHookNote 'unverified inspection event write failed' }
}
if ($decision.verdict -ceq 'none') { exit 0 }

# --- Stage 3: a rule matched. Approved once, or deny. ---
$stateDirectory = $ConfigDirectory
try {
    if ($decision.approvable) {
        $grant = Use-SumiGuardApproval -StateDirectory $stateDirectory -ContentHash $action.content_hash
        if ($null -ne $grant) {
            try {
                $null = Write-SumiGuardEvent -Type decision -AgentName $action.agent -SessionId $action.session_id -EventsDirectory $EventsDirectory -Fields @{
                    tool = $action.tool; kind = $action.kind; input_hash = $action.content_hash
                    verdict = 'allow'; rule_id = $decision.rule_id; reason = 'approved_once'
                    approval_id = $grant.request_id
                    inspection_codes = @($inspection.unverified); inspection_elapsed_ms = $inspection.elapsed_ms
                }
            }
            catch {
                Write-StopHookOutput (ConvertTo-DenyJson (Get-StopMessage 'deny_event_write_failed' @()))
                exit 0
            }
            # Approved: print nothing. The host's normal flow runs it once.
            exit 0
        }
        $request = New-SumiGuardApprovalRequest -StateDirectory $stateDirectory -Action $action -Decision $decision
        $launcher = 'bin/sumi-guard'
        if ([Environment]::OSVersion.Platform -eq 'Win32NT') { $launcher += '.cmd' }
        $fullPath = Join-Path $script:Root $launcher
        $quoted = "'" + [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($fullPath) + "'"
        $reason = Get-StopMessage 'deny_approvable' @($decision.rule_id, $decision.reason_ja, $request.request_id, $quoted)
    }
    else {
        $reason = Get-StopMessage 'deny_final' @($decision.rule_id, $decision.reason_ja)
    }
    if ($decision.location) {
        $location = [regex]::Replace($decision.location, '[\x00-\x1f\x7f]', ' ')
        $reason += "`n" + (Get-StopMessage 'inspection_location' @($location))
    }
    if ($decision.approvable -and $inspection.timed_out) { $reason += "`n" + (Get-StopMessage 'inspection_time_limit' @()) }
}
catch {
    Write-StopHookNote 'approval stage failed; denied (fail closed)'
    try { $reason = Get-StopMessage 'deny_approval_failed' @($decision.rule_id) }
    catch { $reason = 'SUMI Guard: denied (' + $decision.rule_id + ', APPROVAL_STAGE_FAILED)' }
}

try {
    $null = Write-SumiGuardEvent -Type decision -AgentName $action.agent -SessionId $action.session_id -EventsDirectory $EventsDirectory -Fields @{
        tool = $action.tool; kind = $action.kind; input_hash = $action.content_hash
        verdict = 'deny'; rule_id = $decision.rule_id; reason = $decision.reason_ja
        inspection_codes = @($inspection.unverified); inspection_elapsed_ms = $inspection.elapsed_ms
    }
}
catch { Write-StopHookNote 'event write failed (deny unchanged)' }

Write-StopHookOutput (ConvertTo-DenyJson $reason)
exit 0
