# Run from the installed CLI. Do not invoke hooks or change settings.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SumiGuard.Installation.ps1')
$msg = (Read-SumiJson "$PSScriptRoot/../config/install.ja.json").doctor
$msg.title
if (Test-SumiCommandConflict) { $msg.conflict }
$shell = 'pwsh'
$engine = 'pwsh'
if ($installation.WindowsHost) { $shell = 'windows'; $engine = 'powershell.exe' }
if (Get-Command $engine -CommandType Application -ErrorAction SilentlyContinue) {
    $msg.shell -f $engine
}
else { $msg.shellBad -f $engine }

try {
    $state = Read-SumiJson $installation.Manifest
    if ($state.registrations -isnot [array] -or -not [IO.File]::Exists("$app/hooks/Invoke-SumiGuardStopHook.ps1")) {
        $msg.installBad
    }
}
catch { $msg.installBad }
if ([IO.File]::Exists("$guard/STOP_OFF")) { $msg.off }

foreach ($agent in $installation.Targets.Keys) {
    $path = $installation.Targets[$agent]
    if (-not [IO.Directory]::Exists((Split-Path -Parent $path))) {
        $msg.missing -f $agent
        continue
    }
    try {
        $settings = Get-SumiConfiguration $path
        $expected = & "$PSScriptRoot/Invoke-SumiGuardStopHookSetup.ps1" -Agent $agent -Shell $shell -RepositoryRoot $app -PassThru
        $found = $false
        foreach ($group in $settings.hooks.PreToolUse) {
            if ($group.matcher -cne $expected.matcher) { continue }
            foreach ($item in $group.hooks) {
                if ($item.type -ceq 'command' -and $item.command -ceq $expected.hooks[0].command) { $found = $true }
            }
        }
        if ($found) { $msg.hook -f $agent }
        else { $msg.unregistered -f $agent }
    }
    catch { $msg.invalid -f $agent }
}

$rulesPath = Join-Path $guard 'stop-rules.json'
$label = $msg.custom
if (-not [IO.File]::Exists($rulesPath)) {
    $rulesPath = Join-Path $app 'config/stop-rules.default.json'
    $label = $msg.default
}
try {
    Import-Module "$app/src/SumiGuard.StopPolicy/SumiGuard.StopPolicy.psd1" -Scope Local
    $rules = Get-SumiGuardStopRuleSet -Path $rulesPath
    if ($rules.Count -eq 0) { throw 'NO_ENABLED_RULES' }
    $msg.rules -f $label, $rules.Count
}
catch { $msg.badRules -f $label, $rulesPath }

# Only delete a probe that this process created. Never append to the event chain.
try {
    $probe = Join-Path $installation.Events ('.doctor-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $stream = [IO.File]::Open($probe, 'CreateNew', 'Write', 'None')
    try {
        $stream.WriteByte(1)
        $stream.Flush($true)
    }
    finally {
        $stream.Dispose()
        [IO.File]::Delete($probe)
    }
    $today = [DateTime]::UtcNow.AddHours(9).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
    $daily = Join-Path $installation.Events ($today + '.jsonl')
    if (Test-Path -LiteralPath $daily) {
        $handle = [IO.File]::Open($daily, 'Open', 'ReadWrite', 'Read')
        $handle.Dispose()
    }
    $msg.events
}
catch { $msg.eventsBad }
$msg.end
