$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SumiGuard.Installation.ps1')
$source = Split-Path -Parent $PSScriptRoot
$state = [pscustomobject]@{ registrations = @(); pathAdded = $false }
if ([IO.File]::Exists($manifest)) { $state = Read-SumiJson $manifest }
elseif (Test-Path -LiteralPath $app) { throw "Unmanaged directory: $app" }

# Validate both targets before changing either one.
$settings = [ordered]@{}
foreach ($agent in $targets.Keys) {
    $path = $targets[$agent]
    if ([IO.Directory]::Exists((Split-Path -Parent $path))) {
        $settings[$agent] = Get-SumiSettings $path
    }
}
foreach ($dir in $app,$events,$backups,$bin,"$app/src","$app/hooks","$app/config","$app/tools") {
    $null = [IO.Directory]::CreateDirectory($dir)
}
Write-SumiJson $manifest $state
foreach ($name in 'Action','Approval','EventExport','SecretScanner','StopPolicy') {
    Copy-Item -LiteralPath "$source/src/SumiGuard.$name" -Destination "$app/src" -Recurse -Force
}
foreach ($file in 'VERSION','LICENSE','sumi.ps1','uninstall.ps1','bin/sumi.cmd','hooks/Invoke-SumiGuardStopHook.ps1',
    'config/stop-messages.ja.json','config/stop-rules.default.json','config/install.ja.json',
    'tools/Invoke-SumiGuardStopHookSetup.ps1','tools/Invoke-SumiGuardDoctor.ps1','tools/Get-SumiGuardUpdate.ps1',
    'tools/SumiGuardApprove.ps1','tools/SumiGuard.Installation.ps1','tools/Test-SumiGuardAction.ps1') {
    Copy-Item -LiteralPath (Join-Path $source $file) -Destination (Join-Path $app $file) -Force
}

$shell = 'pwsh'
if ($windowsHost) { $shell = 'windows' }
foreach ($agent in $settings.Keys) {
    $path = $targets[$agent]
    $obj = $settings[$agent]
    $group = & "$PSScriptRoot/Invoke-SumiGuardStopHookSetup.ps1" -Agent $agent -Shell $shell -RepositoryRoot $app -PassThru
    $command = $group.hooks[0].command
    if (Test-SumiCommand $obj $command) { continue }
    $backup = ''
    if ([IO.File]::Exists($path)) { $backup = Backup-SumiSettings $path $agent }
    $entry = [pscustomobject]@{ agent = $agent; command = $command; backup = $backup; hash = '' }
    $state.registrations = @($state.registrations | Where-Object { $_.agent -ne $agent }) + @($entry)
    Write-SumiJson $manifest $state
    $obj.hooks.PreToolUse += $group
    Write-SumiJson $path $obj
    $entry.hash = (Get-FileHash -LiteralPath $path).Hash
    Write-SumiJson $manifest $state
}
if ($windowsHost) {
    $old = Get-SumiUserPath
    if (($old -split ';') -notcontains $bin) {
        if ($old) { Set-SumiUserPath ($old + ';' + $bin) }
        else { Set-SumiUserPath $bin }
        $state.pathAdded = $true
        Write-SumiJson $manifest $state
    }
    if (($env:Path -split ';') -notcontains $bin) { $env:Path += ";$bin" }
}
$msg = Read-SumiJson "$app/config/install.ja.json"
$names = $settings.Keys -join ', '
if (-not $names) { $names = $msg.none }
$msg.location -f $app, ([IO.File]::ReadAllText("$app/VERSION").Trim())
$msg.agents -f $names
$msg.test
$msg.stopped
$msg.remove
