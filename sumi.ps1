[CmdletBinding()]
param(
    [Parameter(Position=0)][ValidateSet('status','doctor','approve','test','update','uninstall')][string]$Command = 'status',
    [Parameter(Position=1)][string]$Id,
    [switch]$Last,
    [switch]$DeleteEvents
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'tools/SumiGuard.Installation.ps1')
if ($Command -eq 'doctor') {
    & "$PSScriptRoot/tools/Invoke-SumiGuardDoctor.ps1"
    return
}
if (-not [IO.File]::Exists($installation.Manifest)) { throw 'SUMI Guard is not installed.' }
switch ($Command) {
    'update' { & "$app/tools/Get-SumiGuardUpdate.ps1" }
    'status' {
        "SUMI Guard $([IO.File]::ReadAllText("$app/VERSION").Trim()): $app"
        $state = Read-SumiJson $installation.Manifest
        foreach ($agent in $installation.Targets.Keys) {
            $path = $installation.Targets[$agent]
            $registered = $false
            foreach ($entry in $state.registrations) {
                if ($agent -eq $entry.agent -and [IO.File]::Exists($path)) {
                    $registered = Test-SumiCommand (Get-SumiConfiguration $path) $entry.command
                }
            }
            "$agent registered=$registered"
        }
        "STOP_OFF=$([IO.File]::Exists((Join-Path $guard 'STOP_OFF')))"
        & "$app/tools/SumiGuardApprove.ps1" List -ConfigDirectory $guard
    }
    'approve' {
        # "last", "-Last" and "--last" mean the same, whichever way the shell passes them.
        if ($Id -in 'last','-last','--last') { $Last = $true; $Id = '' }
        & "$app/tools/SumiGuardApprove.ps1" Approve $Id -Last:$Last -ConfigDirectory $guard -EventsDirectory $installation.Events
        exit $LASTEXITCODE
    }
    'test' {
        if ([IO.File]::Exists((Join-Path $guard 'STOP_OFF'))) { throw 'STOP_OFF is set.' }
        $rules = Join-Path $guard 'stop-rules.json'
        if (-not [IO.File]::Exists($rules)) { $rules = "$app/config/stop-rules.default.json" }
        $probe = '{"agent":"sumi-test","kind":"robot_motion","tool":"move","content":"altitude_m=50"}'
        $result = & "$app/tools/Test-SumiGuardAction.ps1" -ActionJson $probe -RulesPath $rules | ConvertFrom-Json
        if ($result.verdict -ne 'deny') { throw 'STOP probe did not return deny.' }
        "PASS: deny ($($result.rule_id))"
    }
    'uninstall' { & "$app/uninstall.ps1" -DeleteEvents:$DeleteEvents }
}
