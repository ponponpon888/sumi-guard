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

# Approve through the installed command, with a terminal as a person has it.
# Uses synthetic robot input. Nothing is run.
$guardState = "$HOME/.sumi/guard"
$texts = Get-Content -Raw "$root/config/stop-messages.ja.json" | ConvertFrom-Json
function Invoke-SyntheticStop([int]$Altitude) {
    $probe = '{"agent":"synthetic","kind":"robot_motion","tool":"move","content":"altitude_m=' + $Altitude + '"}'
    return (& pwsh -NoProfile -File "$guardState/app/hooks/Invoke-SumiGuardStopHook.ps1" -Agent generic -RawHookInputJson $probe | Out-String)
}
function Invoke-AtTerminal([string[]]$Arguments, [string]$Answer) {
    $text = & python3 -I "$root/tests/fixtures/at-terminal.py" $Answer $cli @Arguments | Out-String
    return [pscustomobject]@{ code = $LASTEXITCODE; text = $text }
}
if ((Invoke-SyntheticStop 50) -notmatch '"deny"') { throw 'Synthetic stop.' }
$status = & $cli status | Out-String
if (-not $status.Contains(($texts.approve_pending -f 1)) -or -not $status.Contains('SG-STOP-EXAMPLE-ROBOT-ALTITUDE')) { throw "Status pending: $status" }
$no = Invoke-AtTerminal 'approve' ''
if ($no.code -ne 1 -or -not $no.text.Contains($texts.approve_cancelled)) { throw "Declined: $($no.text)" }
if ((Invoke-SyntheticStop 50) -notmatch '"deny"') { throw 'Declined approval passed.' }
$yes = Invoke-AtTerminal 'approve' 'y'
if ($yes.code -ne 0 -or $yes.text -notmatch [regex]::Escape($texts.approve_done).Replace('\{0}', '[a-f0-9]{12}').Replace('\{1}', '10')) { throw "Approved: $($yes.text)" }
if (-not (& $cli status | Out-String).Contains(($texts.approve_grants -f 1))) { throw 'Status grant.' }
if ((Invoke-SyntheticStop 50).Trim()) { throw 'Approved operation did not pass once.' }
if ((Invoke-SyntheticStop 50) -notmatch '"deny"') { throw 'Passed twice.' }
'PASS approve without an ID, once only'

# Now 50 is pending. Add 60 and 70, then pick by number (newest is 1).
foreach ($altitude in 60, 70) {
    Start-Sleep -Milliseconds 20
    if ((Invoke-SyntheticStop $altitude) -notmatch '"deny"') { throw 'Synthetic stop.' }
}
$wrong = Invoke-AtTerminal 'approve' '4'
if ($wrong.code -ne 1 -or -not $wrong.text.Contains($texts.error_APPROVAL_CHOICE_INVALID)) { throw "Wrong number: $($wrong.text)" }
$pick = Invoke-AtTerminal 'approve' '2'
if ($pick.code -ne 0 -or (Invoke-SyntheticStop 60).Trim()) { throw "Choice: $($pick.text)" }
foreach ($form in '--last', '-Last', 'last') {
    $latest = Invoke-AtTerminal 'approve', $form 'y'
    if ($latest.code -ne 0 -or (Invoke-SyntheticStop 70).Trim()) { throw "Last ($form): $($latest.text)" }
    if ((Invoke-SyntheticStop 70) -notmatch '"deny"') { throw 'Passed twice.' }
}
$bad = & $cli approve fdd6d9fa9 | Out-String
if ($LASTEXITCODE -ne 1 -or -not $bad.Contains($texts.error_APPROVAL_REQUEST_ID_INVALID)) { throw "Cut ID: $bad" }
$byId = [IO.Path]::GetFileNameWithoutExtension(@([IO.Directory]::GetFiles("$guardState/approvals/requests"))[0])
$answer = & $cli approve $byId | Out-String
if ($LASTEXITCODE -or -not $answer.Contains($byId)) { throw "By ID: $answer" }
[IO.Directory]::Delete("$guardState/approvals", $true)
foreach ($file in [IO.Directory]::GetFiles("$guardState/events")) { [IO.File]::Delete($file) }
'PASS approve by number, --last and ID'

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
