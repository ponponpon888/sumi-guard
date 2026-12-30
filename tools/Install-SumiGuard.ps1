$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SumiGuard.Installation.ps1')
$source = Split-Path -Parent $PSScriptRoot
$state = [pscustomobject]@{ registrations = @(); pathAdded = $false }
$updating = [IO.File]::Exists($installation.Manifest)
if ($updating) { $state = Read-SumiJson $installation.Manifest }
elseif (Test-Path -LiteralPath $app) { throw "Unmanaged directory: $app" }

# Validate both targets before changing either one.
$settings = [ordered]@{}
foreach ($agent in $installation.Targets.Keys) {
    $path = $installation.Targets[$agent]
    if ([IO.Directory]::Exists((Split-Path -Parent $path))) {
        $settings[$agent] = Get-SumiConfiguration $path
    }
}
foreach ($dir in $app,$installation.Events,$installation.Backups,$installation.Bin,"$app/src","$app/hooks","$app/config","$app/tools") {
    $null = [IO.Directory]::CreateDirectory($dir)
}
Write-SumiJson $installation.Manifest $state
foreach ($name in 'Action','Approval','EventExport','SecretScanner','StopPolicy','Inspection','ShellWrite') {
    Copy-Item -LiteralPath "$source/src/SumiGuard.$name" -Destination "$app/src" -Recurse -Force
}
foreach ($file in 'VERSION','LICENSE','sumi.ps1','uninstall.ps1','bin/sumi-guard.cmd','bin/sumi-guard','hooks/Invoke-SumiGuardStopHook.ps1',
    'config/stop-messages.ja.json','config/stop-rules.default.json','config/install.ja.json',
    'tools/Invoke-SumiGuardStopHookSetup.ps1','tools/Invoke-SumiGuardDoctor.ps1','tools/Get-SumiGuardUpdate.ps1',
    'tools/SumiGuardApprove.ps1','tools/SumiGuard.Installation.ps1','tools/Test-SumiGuardAction.ps1') {
    Copy-Item -LiteralPath (Join-Path $source $file) -Destination (Join-Path $app $file) -Force
}

if ($updating) { Move-SumiLegacyEvent }
$conflict = Test-SumiCommandConflict
if ($installation.WindowsHost) {
    $primary = Join-Path $installation.Bin 'sumi-guard.cmd'
    $aliasPath = Join-Path $installation.Bin 'sumi.cmd'
}
else {
    $primary = Join-Path $installation.Bin 'sumi-guard'
    $aliasPath = Join-Path $installation.Bin 'sumi'
    # v0.5.0-preview installed its Windows launcher in Linux too.
    [IO.File]::Delete((Join-Path $installation.Bin 'sumi.cmd'))
    & chmod +x $primary
    if ($LASTEXITCODE) { throw 'Could not make launcher executable.' }
}
if ($conflict) {
    # This directory is managed by Guard; the conflicting PATH entry is not.
    [IO.File]::Delete($aliasPath)
    [IO.File]::Delete((Join-Path $installation.Bin 'sumi.cmd'))
}
else {
    [IO.File]::Copy($primary, $aliasPath, $true)
    if (-not $installation.WindowsHost) {
        & chmod +x $aliasPath
        if ($LASTEXITCODE) { throw 'Could not make alias executable.' }
    }
}

$shell = 'pwsh'
if ($installation.WindowsHost) { $shell = 'windows' }
foreach ($agent in $settings.Keys) {
    $path = $installation.Targets[$agent]
    $obj = $settings[$agent]
    $group = & "$PSScriptRoot/Invoke-SumiGuardStopHookSetup.ps1" -Agent $agent -Shell $shell -RepositoryRoot $app -PassThru
    $command = $group.hooks[0].command
    if (Test-SumiCommand $obj $command) { continue }
    $backup = ''
    if ([IO.File]::Exists($path)) { $backup = Backup-SumiConfiguration $path $agent }
    $entry = [pscustomobject]@{ agent = $agent; command = $command; backup = $backup; hash = '' }
    $state.registrations = @($state.registrations | Where-Object { $_.agent -ne $agent }) + @($entry)
    Write-SumiJson $installation.Manifest $state
    $obj.hooks.PreToolUse += $group
    Write-SumiJson $path $obj
    $entry.hash = (Get-FileHash -LiteralPath $path).Hash
    Write-SumiJson $installation.Manifest $state
}
if ($installation.WindowsHost) {
    $old = Get-SumiUserPath
    if (($old -split ';') -notcontains $installation.Bin) {
        if ($old) { Set-SumiUserPath ($old + ';' + $installation.Bin) }
        else { Set-SumiUserPath $installation.Bin }
        $state.pathAdded = $true
        Write-SumiJson $installation.Manifest $state
    }
}
$separator = [IO.Path]::PathSeparator
if (($env:PATH -split [regex]::Escape([string]$separator)) -notcontains $installation.Bin) { $env:PATH += "$separator$($installation.Bin)" }
$msg = Read-SumiJson "$app/config/install.ja.json"
$names = $settings.Keys -join ', '
if (-not $names) { $names = $msg.none }
$msg.location -f $app, ([IO.File]::ReadAllText("$app/VERSION").Trim())
$msg.agents -f $names
if ($conflict) { $msg.conflict }
$msg.test
$msg.stopped
$msg.remove
