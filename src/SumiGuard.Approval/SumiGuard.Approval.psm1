Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# S3: stop, and let the same operation through once after a person approves.
#
# Same type as the DDL approval in ai-workforce's guard-sql: an approval is
# bound to the content hash, single use and time limited. One changed
# character gives another hash, so it does not pass.
#
# Layout under <StateDirectory>/approvals:
#   requests/<id>.json   waiting for a person
#   grants/<id>.json     approved, not yet used
#   used/<id>.json       consumed by exactly one hook call
#   closed/<id>.json     rejected or expired
#
# No operation content is written here, only its hash.

$script:Utf8 = New-Object System.Text.UTF8Encoding($false)

function Get-SgapDirectory {
    param([string]$StateDirectory, [string]$Name)
    $path = Join-Path (Join-Path $StateDirectory 'approvals') $Name
    $null = [IO.Directory]::CreateDirectory($path)
    return $path
}

function Read-SgapFile {
    param([string]$Path)
    return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path, $script:Utf8)))
}

function Write-SgapFile {
    param([string]$Path, $Object)
    $temporary = $Path + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
    [IO.File]::WriteAllText($temporary, (ConvertTo-Json -InputObject $Object -Depth 6), $script:Utf8)
    [IO.File]::Move($temporary, $Path)
}

function Get-SgapNow { return [DateTime]::UtcNow }

function ConvertTo-SgapUtcText { param([DateTime]$Value) return $Value.ToUniversalTime().ToString('o') }

function Test-SgapRequestId {
    param([string]$RequestId)
    return ($RequestId -cmatch '^[a-f0-9]{12}$')
}

function New-SumiGuardApprovalRequest {
    <#
    .SYNOPSIS
    Records that an action was stopped and can be approved. A pending request
    for the same content hash is reused, so a retrying AI does not pile up
    requests.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$StateDirectory,
        [Parameter(Mandatory = $true)]$Action,
        [Parameter(Mandatory = $true)]$Decision,
        [int]$RequestLifetimeHours = 24
    )
    $requests = Get-SgapDirectory $StateDirectory 'requests'
    foreach ($file in [IO.Directory]::GetFiles($requests, '*.json')) {
        $existing = Read-SgapFile $file
        if ($existing.content_hash -ceq $Action.content_hash) { return $existing }
    }
    $now = Get-SgapNow
    $id = [Guid]::NewGuid().ToString('N').Substring(0, 12)
    $request = [pscustomobject][ordered]@{
        schema_version = 1
        request_id = $id
        content_hash = $Action.content_hash
        rule_id = $Decision.rule_id
        reason_ja = $Decision.reason_ja
        agent = $Action.agent
        tool = $Action.tool
        kind = $Action.kind
        created_utc = (ConvertTo-SgapUtcText $now)
        expires_utc = (ConvertTo-SgapUtcText $now.AddHours($RequestLifetimeHours))
    }
    if ($PSCmdlet.ShouldProcess($id, 'Create approval request')) {
        Write-SgapFile (Join-Path $requests ($id + '.json')) $request
    }
    return $request
}

function Get-SumiGuardApprovalRequest {
    <#
    .SYNOPSIS
    Pending requests, oldest first. Expired ones are moved to closed/.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][string]$StateDirectory)
    $requests = Get-SgapDirectory $StateDirectory 'requests'
    $now = Get-SgapNow
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($file in [IO.Directory]::GetFiles($requests, '*.json')) {
        $item = Read-SgapFile $file
        if ([DateTime]::Parse($item.expires_utc).ToUniversalTime() -lt $now) {
            Move-SgapToClosed $StateDirectory $file
            continue
        }
        $list.Add($item)
    }
    return , ($list.ToArray() | Sort-Object created_utc)
}

function Move-SgapToClosed {
    param([string]$StateDirectory, [string]$File)
    $closed = Get-SgapDirectory $StateDirectory 'closed'
    $target = Join-Path $closed ([IO.Path]::GetFileName($File))
    try { [IO.File]::Move($File, $target) } catch [IO.IOException] { $null = $_ }
}

function Grant-SumiGuardApproval {
    <#
    .SYNOPSIS
    A person approves one pending request. The grant is usable once, within
    TtlMinutes.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$StateDirectory,
        [Parameter(Mandatory = $true)][string]$RequestId,
        [ValidateRange(1, 120)][int]$TtlMinutes = 10
    )
    if (-not (Test-SgapRequestId $RequestId)) { throw 'APPROVAL_REQUEST_ID_INVALID' }
    $requestFile = Join-Path (Get-SgapDirectory $StateDirectory 'requests') ($RequestId + '.json')
    if (-not [IO.File]::Exists($requestFile)) { throw 'APPROVAL_REQUEST_NOT_FOUND' }
    $request = Read-SgapFile $requestFile
    $now = Get-SgapNow
    $grant = [pscustomobject][ordered]@{
        schema_version = 1
        request_id = $request.request_id
        content_hash = $request.content_hash
        rule_id = $request.rule_id
        granted_utc = (ConvertTo-SgapUtcText $now)
        expires_utc = (ConvertTo-SgapUtcText $now.AddMinutes($TtlMinutes))
        uses_left = 1
    }
    if ($PSCmdlet.ShouldProcess($RequestId, 'Grant one-time approval')) {
        Write-SgapFile (Join-Path (Get-SgapDirectory $StateDirectory 'grants') ($RequestId + '.json')) $grant
        Move-SgapToClosed $StateDirectory $requestFile
    }
    return $grant
}

function Deny-SumiGuardApproval {
    <#
    .SYNOPSIS
    A person rejects one pending request. Nothing becomes usable.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$StateDirectory,
        [Parameter(Mandatory = $true)][string]$RequestId
    )
    if (-not (Test-SgapRequestId $RequestId)) { throw 'APPROVAL_REQUEST_ID_INVALID' }
    $requestFile = Join-Path (Get-SgapDirectory $StateDirectory 'requests') ($RequestId + '.json')
    if (-not [IO.File]::Exists($requestFile)) { throw 'APPROVAL_REQUEST_NOT_FOUND' }
    $request = Read-SgapFile $requestFile
    if ($PSCmdlet.ShouldProcess($RequestId, 'Reject approval request')) {
        Move-SgapToClosed $StateDirectory $requestFile
    }
    return $request
}

function Use-SumiGuardApproval {
    <#
    .SYNOPSIS
    Consumes a grant for this exact content hash. Returns the grant, or $null
    when there is none. The move to used/ is the single-use lock: when two
    hook calls race, only one move succeeds.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$StateDirectory,
        [Parameter(Mandatory = $true)][string]$ContentHash
    )
    $grants = Get-SgapDirectory $StateDirectory 'grants'
    $used = Get-SgapDirectory $StateDirectory 'used'
    $now = Get-SgapNow
    foreach ($file in [IO.Directory]::GetFiles($grants, '*.json')) {
        $grant = Read-SgapFile $file
        if ([DateTime]::Parse($grant.expires_utc).ToUniversalTime() -lt $now) {
            Move-SgapToClosed $StateDirectory $file
            continue
        }
        if ($grant.content_hash -cne $ContentHash) { continue }
        try { [IO.File]::Move($file, (Join-Path $used ([IO.Path]::GetFileName($file)))) }
        catch [IO.IOException] { continue }
        return $grant
    }
    return $null
}

Export-ModuleMember -Function New-SumiGuardApprovalRequest, Get-SumiGuardApprovalRequest, Grant-SumiGuardApproval, Deny-SumiGuardApproval, Use-SumiGuardApproval
