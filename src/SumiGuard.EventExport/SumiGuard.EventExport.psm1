Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# S5: write "stopped" and "a person approved/rejected" events in the shared
# format (shared-ideas notes/sumi-series/2026-11-24-guard-event-format.md,
# v0.1), for SUMI Orchestrator to read. Guard only writes. Keeping, listing
# and daily reports are Orchestrator's.
#
# One event = one JSON line, append only, ~/.sumi/events/YYYY-MM-DD.jsonl
# (date in JST). Each line carries prev_hash, the sha256 of the previous line
# in the same file, so a removed or edited line breaks the chain.
#
# Never written: keys, passwords, command text, paths. Content is a hash only.
# A failed write throws. The hook then does not let the operation through.

$script:Utf8 = New-Object System.Text.UTF8Encoding($false)
$script:Jst = [TimeSpan]::FromHours(9)
$script:AllowedTypes = @('decision', 'human')
$script:AllowedVerdicts = @('allow', 'deny')
$script:AllowedAnswers = @('approve', 'reject')

function Get-SumiGuardDefaultEventsDirectory {
    <#
    .SYNOPSIS
    ~/.sumi/events, the v0.1 location. To be settled with Orchestrator.
    #>
    [CmdletBinding()]
    param()
    $homePath = [Environment]::GetFolderPath('UserProfile')
    if ([string]::IsNullOrEmpty($homePath)) { $homePath = $env:HOME }
    return (Join-Path (Join-Path $homePath '.sumi') 'events')
}

function Get-SgeSha256 {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { $digest = $sha.ComputeHash($script:Utf8.GetBytes($Text)) } finally { $sha.Dispose() }
    return ('sha256:' + (-join ($digest | ForEach-Object { $_.ToString('x2') })))
}

function Get-SgeLastLine {
    param([IO.FileStream]$Stream)
    if ($Stream.Length -eq 0) { return $null }
    $take = [Math]::Min([long]65536, $Stream.Length)
    $null = $Stream.Seek(-$take, [IO.SeekOrigin]::End)
    [byte[]]$buffer = New-Object byte[] $take
    $read = 0
    while ($read -lt $take) {
        $n = $Stream.Read($buffer, $read, [int]($take - $read))
        if ($n -le 0) { break }
        $read += $n
    }
    $text = $script:Utf8.GetString($buffer, 0, $read).TrimEnd("`r", "`n")
    $index = $text.LastIndexOf("`n")
    if ($index -ge 0) { return $text.Substring($index + 1) }
    return $text
}

function Write-SumiGuardEvent {
    <#
    .SYNOPSIS
    Appends one decision or human event. Returns the written event.
    .PARAMETER Fields
    Type-specific fields. decision: tool, input_hash, verdict, rule_id, reason
    (and approval_id when an approval let it through). human: decision_id,
    answer, via.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('decision', 'human')][string]$Type,
        [Parameter(Mandatory = $true)][string]$AgentName,
        [AllowNull()][AllowEmptyString()][string]$SessionId,
        [Parameter(Mandatory = $true)][hashtable]$Fields,
        [string]$EventsDirectory,
        [int]$LockRetries = 40
    )

    if ($Type -ceq 'decision' -and $script:AllowedVerdicts -cnotcontains [string]$Fields['verdict']) { throw 'EVENT_VERDICT_INVALID' }
    if ($Type -ceq 'human' -and $script:AllowedAnswers -cnotcontains [string]$Fields['answer']) { throw 'EVENT_ANSWER_INVALID' }
    if ([string]::IsNullOrEmpty($EventsDirectory)) { $EventsDirectory = Get-SumiGuardDefaultEventsDirectory }
    $null = [IO.Directory]::CreateDirectory($EventsDirectory)

    $now = [DateTimeOffset]::UtcNow.ToOffset($script:Jst)
    $path = Join-Path $EventsDirectory ($now.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture) + '.jsonl')

    $stream = $null
    for ($attempt = 0; $null -eq $stream; $attempt++) {
        try { $stream = New-Object IO.FileStream($path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::Read) }
        catch [IO.IOException] {
            if ($attempt -ge $LockRetries) { throw 'EVENT_FILE_LOCK_TIMEOUT' }
            Start-Sleep -Milliseconds 25
        }
    }
    try {
        $last = Get-SgeLastLine $stream
        $prev = $null
        if (-not [string]::IsNullOrEmpty($last)) { $prev = Get-SgeSha256 $last }

        $record = [ordered]@{
            v = 1
            id = [Guid]::NewGuid().ToString()
            ts = $now.ToString("yyyy-MM-dd'T'HH:mm:ss.fffzzz", [Globalization.CultureInfo]::InvariantCulture)
            type = $Type
            source = 'sumi-guard'
            agent = [ordered]@{ name = $AgentName; session = $SessionId }
            prev_hash = $prev
        }
        foreach ($key in @($Fields.Keys | Sort-Object)) { $record[$key] = $Fields[$key] }

        $line = (ConvertTo-Json -InputObject $record -Depth 5 -Compress) + "`n"
        [byte[]]$bytes = $script:Utf8.GetBytes($line)
        $null = $stream.Seek(0, [IO.SeekOrigin]::End)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
    }
    finally { $stream.Dispose() }
    return [pscustomobject]$record
}

function Test-SumiGuardEventChain {
    <#
    .SYNOPSIS
    Checks the prev_hash chain of one events file. Read only.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Path)
    $lines = @([IO.File]::ReadAllLines($Path, $script:Utf8) | Where-Object { $_.Length -gt 0 })
    $previous = $null
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $item = ConvertFrom-Json -InputObject $lines[$i]
        $expected = $null
        if ($null -ne $previous) { $expected = Get-SgeSha256 $previous }
        if ([string]$item.prev_hash -cne [string]$expected) {
            return [pscustomobject]@{ intact = $false; lines = $lines.Count; broken_at_line = ($i + 1) }
        }
        $previous = $lines[$i]
    }
    return [pscustomobject]@{ intact = $true; lines = $lines.Count; broken_at_line = 0 }
}

Export-ModuleMember -Function Write-SumiGuardEvent, Test-SumiGuardEventChain, Get-SumiGuardDefaultEventsDirectory
