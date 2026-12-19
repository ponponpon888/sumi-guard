<#
    S3 approval entry point on the operator's PC.

      SumiGuardApprove.ps1 List
      SumiGuardApprove.ps1 Approve <id> [-TtlMinutes 10]
      SumiGuardApprove.ps1 Reject  <id>

    Approve: the stopped operation with exactly the same content may run once,
    within TtlMinutes. The AI has to try the same operation again.
    Each answer is written as a "human" event for SUMI Orchestrator.
    Phone approval is out of scope until Orchestrator has a screen (plan v2).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)][ValidateSet('List', 'Approve', 'Reject')][string]$Command,
    [Parameter(Position = 1)][string]$RequestId,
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

if ([string]::IsNullOrEmpty($ConfigDirectory)) {
    $homePath = [Environment]::GetFolderPath('UserProfile')
    if ([string]::IsNullOrEmpty($homePath)) { $homePath = $env:HOME }
    $ConfigDirectory = Join-Path (Join-Path $homePath '.sumi') 'guard'
}

switch ($Command) {
    'List' {
        $items = @(Get-SumiGuardApprovalRequest -StateDirectory $ConfigDirectory)
        if ($OutputFormat -ceq 'Json') { return (ConvertTo-Json -InputObject $items -Depth 4) }
        if ($items.Count -eq 0) { return 'No pending requests.' }
        foreach ($item in $items) {
            '{0}  {1}  {2}/{3}  {4}  {5}' -f $item.request_id, $item.created_utc, $item.agent, $item.tool, $item.rule_id, $item.content_hash.Substring(0, 19)
        }
    }
    'Approve' {
        if ([string]::IsNullOrEmpty($RequestId)) { throw 'RequestId is required.' }
        $grant = Grant-SumiGuardApproval -StateDirectory $ConfigDirectory -RequestId $RequestId -TtlMinutes $TtlMinutes
        $null = Write-SumiGuardEvent -Type human -AgentName 'operator' -SessionId $null -EventsDirectory $EventsDirectory -Fields @{
            decision_id = $grant.request_id; answer = 'approve'; via = 'pc'; rule_id = $grant.rule_id; input_hash = $grant.content_hash
        }
        if ($OutputFormat -ceq 'Json') { return (ConvertTo-Json -InputObject $grant -Depth 4) }
        'Approved {0} once until {1} (UTC). Ask the AI to run exactly the same operation again.' -f $grant.request_id, $grant.expires_utc
    }
    'Reject' {
        if ([string]::IsNullOrEmpty($RequestId)) { throw 'RequestId is required.' }
        $request = Deny-SumiGuardApproval -StateDirectory $ConfigDirectory -RequestId $RequestId
        $null = Write-SumiGuardEvent -Type human -AgentName 'operator' -SessionId $null -EventsDirectory $EventsDirectory -Fields @{
            decision_id = $request.request_id; answer = 'reject'; via = 'pc'; rule_id = $request.rule_id; input_hash = $request.content_hash
        }
        if ($OutputFormat -ceq 'Json') { return (ConvertTo-Json -InputObject $request -Depth 4) }
        'Rejected {0}.' -f $request.request_id
    }
}
