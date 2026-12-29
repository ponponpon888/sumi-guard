<#
    S3 approval entry point on the operator's PC.

      SumiGuardApprove.ps1 List
      SumiGuardApprove.ps1 Approve               choose, then confirm
      SumiGuardApprove.ps1 Approve -Last         newest request, then confirm
      SumiGuardApprove.ps1 Approve <id> [-TtlMinutes 10]
      SumiGuardApprove.ps1 Reject  <id>

    Approve: the stopped operation with exactly the same content may run once,
    within TtlMinutes. The AI has to try the same operation again.
    Without an id the answer is read from a console only. Piped input is
    refused, so "echo y | sumi-guard approve" cannot approve anything.
    Each answer is written as a "human" event for SUMI Orchestrator.
    Phone approval is out of scope until Orchestrator has a screen (plan v2).
    Exit code: 0 approved, rejected or listed; 1 failed or nothing approved.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('List', 'Approve', 'Reject')][string]$Command,
    [Parameter(Position = 1)][string]$RequestId,
    [switch]$Last,
    [ValidateRange(1, 120)][int]$TtlMinutes = 10,
    [string]$ConfigDirectory,
    [string]$EventsDirectory,
    [ValidateSet('Text', 'Json')][string]$OutputFormat = 'Text'
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'src/SumiGuard.Approval/SumiGuard.Approval.psd1') -Force
Import-Module (Join-Path $root 'src/SumiGuard.EventExport/SumiGuard.EventExport.psd1') -Force
$messages = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $root 'config/stop-messages.ja.json'), (New-Object Text.UTF8Encoding($false, $true))))

if ([string]::IsNullOrEmpty($ConfigDirectory)) {
    $homePath = [Environment]::GetFolderPath('UserProfile')
    if ([string]::IsNullOrEmpty($homePath)) { $homePath = $env:HOME }
    $ConfigDirectory = Join-Path (Join-Path $homePath '.sumi') 'guard'
}

function Get-ApproveText {
    param([string]$Key, [object[]]$Arguments = @())
    return [string]::Format([Globalization.CultureInfo]::InvariantCulture, [string]$messages.$Key, $Arguments)
}

function Get-ApproveErrorText {
    param([string]$Code)
    $known = $messages.PSObject.Properties['error_' + $Code]
    if ($null -ne $known) { return [string]$known.Value }
    return (Get-ApproveText 'error_OTHER' @($Code))
}

function ConvertTo-ApproveLocalTime {
    # PowerShell 7 already reads the JSON time as a DateTime, 5.1 as text.
    param($Value)
    if ($Value -is [DateTime]) { return $Value.ToLocalTime() }
    return [DateTime]::Parse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime()
}

function Get-ApproveItemText {
    param([int]$Number, $Request)
    $created = ConvertTo-ApproveLocalTime $Request.created_utc
    $minutes = [Math]::Max(0, [int][Math]::Floor(([DateTime]::Now - $created).TotalMinutes))
    # Requests made by v0.8.0-preview and older have no summary.
    $summary = $messages.approve_no_summary
    if ($Request.PSObject.Properties['summary'] -and $Request.summary) { $summary = Get-ApproveText 'approve_summary' @($Request.summary) }
    # The tool name comes from the AI's side. Keep control characters off the screen.
    $tool = [regex]::Replace([string]$Request.tool, '[\x00-\x1f\x7f-\x9f]', ' ')
    return (Get-ApproveText 'approve_item' @($Number, $Request.rule_id, $Request.request_id, $Request.reason_ja, $summary, $Request.agent, $tool, $created.ToString('MM/dd HH:mm'), $minutes))
}

function Read-ApproveAnswer {
    param([string]$Prompt)
    if ([Console]::IsInputRedirected) { throw 'APPROVAL_NEEDS_CONSOLE' }
    return ([string](Read-Host $Prompt)).Trim()
}

function Write-ApproveEvent {
    param([string]$Answer, $Item, [string]$Directory)
    $null = Write-SumiGuardEvent -Type human -AgentName 'operator' -SessionId $null -EventsDirectory $Directory -Fields @{
        decision_id = $Item.request_id; answer = $Answer; via = 'pc'; rule_id = $Item.rule_id; input_hash = $Item.content_hash
    }
}

try {
    switch ($Command) {
        'List' {
            $items = @(Get-SumiGuardApprovalRequest -StateDirectory $ConfigDirectory)
            if ($OutputFormat -ceq 'Json') { ConvertTo-Json -InputObject $items -Depth 4; exit 0 }
            if ($items.Count -eq 0) { $messages.approve_none }
            else { Get-ApproveText 'approve_pending' @($items.Count) }
            [array]::Reverse($items)
            for ($i = 0; $i -lt $items.Count; $i++) { Get-ApproveItemText ($i + 1) $items[$i] }
            $grants = @(Get-SumiGuardApprovalGrant -StateDirectory $ConfigDirectory)
            if ($grants.Count) { Get-ApproveText 'approve_grants' @($grants.Count) }
            foreach ($grant in $grants) {
                $until = ConvertTo-ApproveLocalTime $grant.expires_utc
                Get-ApproveText 'approve_grant_item' @($grant.request_id, $grant.rule_id, $until.ToString('HH:mm'), [int][Math]::Ceiling(($until - [DateTime]::Now).TotalMinutes))
            }
        }
        'Approve' {
            if ([string]::IsNullOrEmpty($RequestId)) {
                # Newest first: it is nearly always the one just stopped.
                $items = @(Get-SumiGuardApprovalRequest -StateDirectory $ConfigDirectory)
                [array]::Reverse($items)
                if ($items.Count -eq 0) { $messages.approve_none; exit 1 }
                if ([Console]::IsInputRedirected) { throw 'APPROVAL_NEEDS_CONSOLE' }
                if ($Last) { $items = @($items[0]) }
                for ($i = 0; $i -lt $items.Count; $i++) { Get-ApproveItemText ($i + 1) $items[$i] }
                if ($items.Count -eq 1) {
                    if ((Read-ApproveAnswer $messages.approve_ask_one) -notin 'y', 'yes') { $messages.approve_cancelled; exit 1 }
                    $RequestId = $items[0].request_id
                }
                else {
                    $answer = Read-ApproveAnswer $messages.approve_ask_many
                    if ($answer -eq '') { $messages.approve_cancelled; exit 1 }
                    $number = 0
                    if (-not [int]::TryParse($answer, [ref]$number) -or $number -lt 1 -or $number -gt $items.Count) { throw 'APPROVAL_CHOICE_INVALID' }
                    $RequestId = $items[$number - 1].request_id
                }
            }
            $grant = Grant-SumiGuardApproval -StateDirectory $ConfigDirectory -RequestId $RequestId -TtlMinutes $TtlMinutes
            $recorded = $true
            try { Write-ApproveEvent -Answer approve -Item $grant -Directory $EventsDirectory } catch { $recorded = $false }
            if ($OutputFormat -ceq 'Json') { ConvertTo-Json -InputObject $grant -Depth 4 }
            else { Get-ApproveText 'approve_done' @($grant.request_id, $TtlMinutes) }
            if (-not $recorded) { $messages.approve_event_failed; exit 1 }
        }
        'Reject' {
            $request = Deny-SumiGuardApproval -StateDirectory $ConfigDirectory -RequestId $RequestId
            Write-ApproveEvent -Answer reject -Item $request -Directory $EventsDirectory
            if ($OutputFormat -ceq 'Json') { ConvertTo-Json -InputObject $request -Depth 4 }
            else { Get-ApproveText 'reject_done' @($request.request_id) }
        }
    }
}
catch {
    Get-ApproveText 'approve_failed' @((Get-ApproveErrorText $_.Exception.Message))
    exit 1
}
exit 0
