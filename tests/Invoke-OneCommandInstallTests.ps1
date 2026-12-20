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
$bin = "$HOME/.sumi/guard/app/bin"
$cli = "$bin/sumi-guard"
$claude = "$HOME/.claude/settings.json"
$codex = "$HOME/.codex/hooks.json"
$null = [IO.Directory]::CreateDirectory("$HOME/.claude")
$original = '{"other":42,"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"existing"}]}]}}'
[IO.File]::WriteAllText($claude, $original)
& "$root/tools/Install-SumiGuard.ps1"
if (Test-Path -LiteralPath $codex) { throw 'Unexpected Codex setup.' }
if ((Get-Command sumi).Path -cne "$bin/sumi" -or (Get-Command sumi-guard).Path -cne $cli) { throw 'Missing primary or optional alias.' }
if ((& sumi test) -notlike 'PASS*') { throw 'Optional alias.' }

# Simulate an older install and an npm-style PATH collision. Existing hooks,
# state and back-ups are retained; the external tool is never invoked.
$externalBin = Join-Path $HOME 'npm'
$null = [IO.Directory]::CreateDirectory($externalBin)
$external = Join-Path $externalBin 'sumi'
[IO.File]::WriteAllText($external, "#!/bin/sh`necho external-tool`nexit 99`n")
& chmod +x $external
$env:PATH = "$externalBin$([IO.Path]::PathSeparator)$env:PATH"
$stateFile = "$HOME/.sumi/state.json"
$lockFile = "$HOME/.sumi/state.json.lock"
[IO.File]::WriteAllText($stateFile, 'other-state')
[IO.File]::WriteAllText($lockFile, 'other-lock')
$legacy = "$HOME/.sumi/events"
$null = [IO.Directory]::CreateDirectory($legacy)
Import-Module "$root/src/SumiGuard.EventExport/SumiGuard.EventExport.psd1"
$null = Write-SumiGuardEvent -Type decision -AgentName synthetic -EventsDirectory $legacy -Fields @{ verdict = 'deny' }
$oldEvent = Get-ChildItem -LiteralPath $legacy -File | Select-Object -First 1
$oldHash = (Get-FileHash -LiteralPath $oldEvent.FullName).Hash
$otherEvent = Join-Path $legacy '2000-01-01.jsonl'
[IO.File]::WriteAllText($otherEvent, '{"source":"other-tool"}')
[IO.File]::Delete($cli)
$null = [IO.Directory]::CreateDirectory("$HOME/.codex")
$messages = Get-Content -Raw "$root/config/install.ja.json" | ConvertFrom-Json
$installReport = @(& "$root/tools/Install-SumiGuard.ps1")
if ($installReport -cnotcontains $messages.conflict) { throw 'Install conflict warning missing.' }
& "$root/tools/Install-SumiGuard.ps1"
if ((Get-Command sumi).Path -cne $external -or (Get-Command sumi-guard).Path -cne $cli -or [IO.File]::Exists("$bin/sumi")) { throw 'PATH conflict.' }
if ((& sumi-guard test) -notlike 'PASS*') { throw 'Primary PATH launcher.' }
$migrated = Join-Path "$HOME/.sumi/guard/events" $oldEvent.Name
if ([IO.File]::Exists($oldEvent.FullName) -or (Get-FileHash -LiteralPath $migrated).Hash -ne $oldHash) { throw 'Legacy event migration.' }
if ([IO.File]::ReadAllText($otherEvent) -cne '{"source":"other-tool"}') { throw 'Other event changed.' }
[IO.File]::Delete($migrated)
'PASS PATH collision, legacy event migration and upgrade'
$obj = Get-Content -Raw -LiteralPath $claude | ConvertFrom-Json
if ($obj.hooks.PreToolUse.Count -ne 2 -or $obj.hooks.PreToolUse[0].hooks[0].command -ne 'existing') { throw 'Merge failed.' }
if (@(Get-ChildItem "$HOME/.sumi/guard/backups").Count -ne 1) { throw 'Backup count.' }
if (@(& $cli status | Select-String 'registered=True').Count -ne 2) { throw 'Status.' }
if ((& $cli test) -notlike 'PASS*') { throw 'Probe.' }
'PASS merge, repeat install and CLI'

# The installed copy must hold every module the hook loads on demand. A missing
# one denies every command of more than one line (fail closed).
$hookState = Join-Path $HOME 'hook-state'
$null = [IO.Directory]::CreateDirectory($hookState)
$hookCases = @(
    @{ denied = $false; command = "echo one`necho two" }
    @{ denied = $false; command = "cat > cases.json <<'E'`n[`"git push --force origin main`"]`nE" }
    @{ denied = $true; command = "cat > run.sh <<'E'`ngit push --force origin main`nE`nbash run.sh" }
)
foreach ($case in $hookCases) {
    $event1 = ConvertTo-Json -Compress -Depth 4 @{ session_id = 'install-test'; cwd = $hookState; hook_event_name = 'PreToolUse'; tool_name = 'Bash'; tool_input = @{ command = $case.command } }
    $answer = & pwsh -NoProfile -File "$HOME/.sumi/guard/app/hooks/Invoke-SumiGuardStopHook.ps1" -Agent claude-code -ConfigDirectory $hookState -EventsDirectory "$hookState/events" -RawHookInputJson $event1 2>&1 | Out-String
    if (($answer -match '"deny"') -ne $case.denied -or $answer -match 'RULE_STAGE_FAILED') { throw "Installed hook: $($case.command) $answer" }
}
[IO.Directory]::Delete($hookState, $true)
'PASS installed hook reads multi-line commands'

$report = @(& $cli doctor)
$report
if ($report -cnotcontains $messages.doctor.conflict) { throw 'Doctor conflict warning missing.' }
if (@($report | Where-Object { $_.StartsWith('[OK]') }).Count -ne 5) { throw 'Doctor healthy.' }
if (@(Get-ChildItem -Force "$HOME/.sumi/guard/events").Count) { throw 'Doctor left files.' }
'PASS doctor healthy'

$originalCodex = [IO.File]::ReadAllText($codex)
$badRules = "$HOME/.sumi/guard/stop-rules.json"
[IO.File]::WriteAllText($codex, '{')
[IO.File]::WriteAllText($badRules, '{')
[IO.Directory]::Delete("$HOME/.sumi/guard/events")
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
$null = [IO.Directory]::CreateDirectory("$HOME/.sumi/guard/events")
'PASS doctor independent failures'

$eventFile = "$HOME/.sumi/guard/events/example.jsonl"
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
if ([IO.Directory]::Exists("$HOME/.sumi/guard/events")) { throw 'Events retained.' }
if ([IO.File]::ReadAllText($stateFile) -cne 'other-state' -or [IO.File]::ReadAllText($lockFile) -cne 'other-lock' -or [IO.File]::ReadAllText($otherEvent) -cne '{"source":"other-tool"}' -or [IO.File]::ReadAllText($external) -cne "#!/bin/sh`necho external-tool`nexit 99`n") { throw 'External tool data changed.' }
'PASS explicit event removal'
