# Linux smoke tests only. The child process must resolve HOME to the sandbox.
param([string]$Sandbox)
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne 'Unix') { throw 'Use Linux pwsh.' }
if (-not $Sandbox) {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('sumi install ' + [guid]::NewGuid())
    $null = [IO.Directory]::CreateDirectory($dir)
    $previous = $env:HOME
    try {
        $env:HOME = $dir
        & pwsh -NoProfile -File $PSCommandPath -Sandbox $dir
        if ($LASTEXITCODE) { throw 'Child failed.' }
    }
    finally {
        $env:HOME = $previous
        [IO.Directory]::Delete($dir, $true)
    }
    return
}
if ($HOME -cne $Sandbox -or $HOME -notmatch '/sumi install [0-9a-f-]{36}$') { throw 'Unsafe HOME.' }

$root = Split-Path -Parent $PSScriptRoot
$cli = "$HOME/.sumi/guard/app/sumi.ps1"
$claude = "$HOME/.claude/settings.json"
$codex = "$HOME/.codex/hooks.json"
$null = [IO.Directory]::CreateDirectory("$HOME/.claude")
$original = '{"other":42,"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"existing"}]}]}}'
[IO.File]::WriteAllText($claude, $original)
& "$root/tools/Install-SumiGuard.ps1"
if (Test-Path -LiteralPath $codex) { throw 'Unexpected Codex setup.' }
$null = [IO.Directory]::CreateDirectory("$HOME/.codex")
& "$root/tools/Install-SumiGuard.ps1"
& "$root/tools/Install-SumiGuard.ps1"
$obj = Get-Content -Raw -LiteralPath $claude | ConvertFrom-Json
if ($obj.hooks.PreToolUse.Count -ne 2 -or $obj.hooks.PreToolUse[0].hooks[0].command -ne 'existing') { throw 'Merge failed.' }
if (@(Get-ChildItem "$HOME/.sumi/guard/backups").Count -ne 1) { throw 'Backup count.' }
if (@(& $cli status | Select-String 'registered=True').Count -ne 2) { throw 'Status.' }
if ((& $cli test) -notlike 'PASS*') { throw 'Probe.' }
'PASS merge, repeat install and CLI'

$report = @(& $cli doctor)
$report
if (@($report | Where-Object { $_.StartsWith('[OK]') }).Count -ne 5) { throw 'Doctor healthy.' }
if (@(Get-ChildItem -Force "$HOME/.sumi/events").Count) { throw 'Doctor left files.' }
'PASS doctor healthy'

$originalCodex = [IO.File]::ReadAllText($codex)
$messages = Get-Content -Raw "$root/config/install.ja.json" | ConvertFrom-Json
$badRules = "$HOME/.sumi/guard/stop-rules.json"
[IO.File]::WriteAllText($codex, '{')
[IO.File]::WriteAllText($badRules, '{')
[IO.Directory]::Delete("$HOME/.sumi/events")
$report = @(& $cli doctor)
$report
foreach ($expected in @(
    ($messages.doctor.invalid -f 'codex')
    ($messages.doctor.badRules -f $messages.doctor.custom, $badRules)
    $messages.doctor.eventsBad
)) {
    if ($report -cnotcontains $expected) { throw 'Doctor missing finding.' }
}
[IO.File]::WriteAllText($codex, $originalCodex)
[IO.File]::Delete($badRules)
$null = [IO.Directory]::CreateDirectory("$HOME/.sumi/events")
'PASS doctor independent failures'

$eventFile = "$HOME/.sumi/events/example.jsonl"
[IO.File]::WriteAllText($eventFile, '{}')
$obj = Get-Content -Raw -LiteralPath $codex | ConvertFrom-Json
$obj | Add-Member NoteProperty later 42
$obj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $codex
& $cli uninstall
if ([IO.File]::ReadAllText($claude) -cne $original) { throw 'Restore failed.' }
$obj = Get-Content -Raw -LiteralPath $codex | ConvertFrom-Json
if ($obj.later -ne 42 -or $obj.hooks.PreToolUse.Count -ne 0) { throw 'Later edits lost.' }
if (-not [IO.File]::Exists($eventFile)) { throw 'Event lost.' }
'PASS restore and preserve later edits'

& "$root/tools/Install-SumiGuard.ps1"
& $cli uninstall -DeleteEvents
if ([IO.Directory]::Exists("$HOME/.sumi/events")) { throw 'Events retained.' }
'PASS explicit event removal'
