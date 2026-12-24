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
# No operation content is written here, only its hash and a summary made of
# fixed words (see Get-SgapSummary). Arguments, paths and values never reach it.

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

function ConvertTo-SgapUtc {
    # PowerShell 7 reads an ISO time in JSON as a UTC DateTime, 5.1 as text.
    # Text made from that DateTime has no zone, so it must not be parsed again.
    param($Value)
    if ($Value -is [DateTime]) { return $Value.ToUniversalTime() }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    return [DateTime]::Parse([string]$Value, $culture, [Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
}

# Every word that a summary may contain. A word that is not here is dropped, so
# a password or a path in the command cannot be written to a request.
$script:SummaryPrograms = @('git', 'gh', 'glab', 'npm', 'pnpm', 'yarn', 'npx', 'docker', 'podman', 'kubectl', 'helm',
    'terraform', 'aws', 'gcloud', 'az', 'vercel', 'supabase', 'firebase', 'fly', 'wrangler', 'psql', 'mysql', 'mariadb',
    'sqlite3', 'sqlcmd', 'redis-cli', 'mongosh', 'rm', 'del', 'rmdir', 'Remove-Item', 'mv', 'cp', 'cat', 'curl', 'wget',
    'ssh', 'scp', 'rsync', 'bash', 'sh', 'pwsh', 'powershell', 'cmd', 'python', 'python3', 'node', 'make', 'eval', 'iex',
    'Invoke-Expression', 'Invoke-WebRequest', 'Invoke-RestMethod', 'reg', 'netsh', 'schtasks', 'crontab', 'systemctl',
    'chmod', 'chown', 'icacls', 'Set-ExecutionPolicy', 'Set-MpPreference', 'dd', 'mkfs', 'format', 'shutdown', 'source')
$script:SummaryWords = @('status', 'diff', 'log', 'push', 'reset', 'clean', 'checkout', 'restore', 'branch', 'rebase', 'filter-branch', 'stash', 'tag',
    'reflog', 'gc', 'commit', 'merge', 'pull', 'fetch', 'clone', 'publish', 'unpublish', 'deploy', 'run', 'exec', 'install',
    'destroy', 'apply', 'delete', 'remove', 'drop', 'truncate', 'update', 'alter', 'table', 'database', 'schema', 'from',
    'repo', 'release', 'pr', 'project', 'projects', 's3', 'ec2', 'rds', 'compose', 'down', 'system', 'volume', 'prune',
    'namespace', 'uninstall', 'migration', 'db', 'add', 'drop-database', 'flushall', 'flushdb')
$script:SummaryOptions = @('--force', '--force-with-lease', '--hard', '--delete', '--mirror', '--recursive', '--all', '--prune',
    '--yes', '--auto-approve', '-auto-approve', '-destroy', '--prod', '--no-verify', '--volumes', '-f', '-r', '-rf', '-fr',
    '-fd', '-fdx', '-d', '-c', '-Recurse', '-Force', '-Command', '-EncodedCommand', '-File')

function Get-SgapSummary {
    param($Action)
    if ($Action.kind -cne 'shell') { return '' }
    $text = [string]$Action.content
    if ($text.Length -gt 20000) { $text = $text.Substring(0, 20000) }
    $parts = New-Object 'Collections.Generic.List[string]'
    foreach ($token in ($text -split '[\s"''`;&|(){}<>=,]+')) {
        $name = ($token -split '[/\\]')[-1] -replace '\.(?:exe|cmd)$', ''
        $program = $script:SummaryPrograms | Where-Object { $_ -eq $name } | Select-Object -First 1
        if ($program) { $parts.Add($program); continue }
        if ($parts.Count -eq 0) { continue }
        # Take the word from the list, not from the command.
        $word = @($script:SummaryWords + $script:SummaryOptions) | Where-Object { $_ -ceq $token -or ($_.Length -gt 3 -and $_ -eq $token) } | Select-Object -First 1
        if ($word -and @($parts[$parts.Count - 1] -split ' ') -notcontains $word) { $parts[$parts.Count - 1] += ' ' + $word }
    }
    $unique = @($parts | Select-Object -Unique)
    $summary = @($unique | Select-Object -First 4) -join ' / '
    if ($unique.Count -gt 4) { $summary += ' / ...' }
    return $summary
}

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
        # An expired request cannot be approved. Close it and make a new one.
        if ((ConvertTo-SgapUtc $existing.expires_utc) -lt (Get-SgapNow)) { Move-SgapToClosed $StateDirectory $file; continue }
        if (Test-SgapAnswered $StateDirectory $existing.request_id) { Move-SgapToClosed $StateDirectory $file; continue }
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
        summary = (Get-SgapSummary $Action)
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
        if ((ConvertTo-SgapUtc $item.expires_utc) -lt $now -or (Test-SgapAnswered $StateDirectory $item.request_id)) {
            Move-SgapToClosed $StateDirectory $file
            continue
        }
        $list.Add($item)
    }
    # One object per request. Callers wrap the call in @().
    return ($list.ToArray() | Sort-Object { ConvertTo-SgapUtc $_.created_utc })
}

function Get-SumiGuardApprovalGrant {
    <#
    .SYNOPSIS
    Approvals that are neither used nor expired. Read only.
    #>
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][string]$StateDirectory)
    $now = Get-SgapNow
    foreach ($file in [IO.Directory]::GetFiles((Get-SgapDirectory $StateDirectory 'grants'), '*.json')) {
        $item = Read-SgapFile $file
        if ((ConvertTo-SgapUtc $item.expires_utc) -ge $now) { $item }
    }
}

function Test-SgapAnswered {
    # True when a person already approved this request. Its request file can
    # remain when another program held it open during the move.
    param([string]$StateDirectory, [string]$RequestId)
    foreach ($name in 'grants', 'used') {
        if ([IO.File]::Exists((Join-Path (Get-SgapDirectory $StateDirectory $name) ($RequestId + '.json')))) { return $true }
    }
    return $false
}

function Get-SgapPendingFile {
    # The file of a request that can be answered now, or an error that says why not.
    param([string]$StateDirectory, [string]$RequestId)
    if (-not (Test-SgapRequestId $RequestId)) { throw 'APPROVAL_REQUEST_ID_INVALID' }
    $name = $RequestId + '.json'
    if ([IO.File]::Exists((Join-Path (Get-SgapDirectory $StateDirectory 'used') $name))) { throw 'APPROVAL_ALREADY_USED' }
    $grantFile = Join-Path (Get-SgapDirectory $StateDirectory 'grants') $name
    if ([IO.File]::Exists($grantFile)) {
        if ((ConvertTo-SgapUtc (Read-SgapFile $grantFile).expires_utc) -lt (Get-SgapNow)) { throw 'APPROVAL_GRANT_EXPIRED' }
        throw 'APPROVAL_ALREADY_GRANTED'
    }
    $requestFile = Join-Path (Get-SgapDirectory $StateDirectory 'requests') $name
    if (-not [IO.File]::Exists($requestFile)) {
        if ([IO.File]::Exists((Join-Path (Get-SgapDirectory $StateDirectory 'closed') $name))) { throw 'APPROVAL_REQUEST_CLOSED' }
        throw 'APPROVAL_REQUEST_NOT_FOUND'
    }
    if ((ConvertTo-SgapUtc (Read-SgapFile $requestFile).expires_utc) -lt (Get-SgapNow)) {
        Move-SgapToClosed $StateDirectory $requestFile
        throw 'APPROVAL_REQUEST_CLOSED'
    }
    return $requestFile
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
    $requestFile = Get-SgapPendingFile $StateDirectory $RequestId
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
    $requestFile = Get-SgapPendingFile $StateDirectory $RequestId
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
        if ((ConvertTo-SgapUtc $grant.expires_utc) -lt $now) {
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

Export-ModuleMember -Function New-SumiGuardApprovalRequest, Get-SumiGuardApprovalRequest, Get-SumiGuardApprovalGrant, Grant-SumiGuardApproval, Deny-SumiGuardApproval, Use-SumiGuardApproval
