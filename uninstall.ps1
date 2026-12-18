[CmdletBinding()]
param([switch]$DeleteEvents)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'tools/SumiGuard.Installation.ps1')
if (-not [IO.File]::Exists($manifest)) { return 'SUMI Guard is not installed.' }
$state = Read-SumiJson $manifest
foreach ($entry in $state.registrations) {
    $path = $targets[$entry.agent]
    if (-not [IO.File]::Exists($path)) { continue }
    $obj = Get-SumiSettings $path
    if (-not (Test-SumiCommand $obj $entry.command)) { continue }
    if ((Get-FileHash -LiteralPath $path).Hash -eq $entry.hash) {
        if ($entry.backup) {
            [IO.File]::Copy((Join-Path $backups $entry.backup), $path, $true)
        }
        else { [IO.File]::Delete($path) }
        continue
    }
    # Preserve edits made after setup, including hooks added to our group.
    $null = Backup-SumiSettings $path $entry.agent
    $obj.hooks.PreToolUse = @(foreach ($group in $obj.hooks.PreToolUse) {
        if ($group.hooks.command -cnotcontains $entry.command) { $group; continue }
        $group.hooks = @($group.hooks | Where-Object { $_.command -cne $entry.command })
        if ($group.hooks.Count) { $group }
    })
    Write-SumiJson $path $obj
}
if ($windowsHost -and $state.pathAdded) {
    Set-SumiUserPath (((Get-SumiUserPath) -split ';' | Where-Object { $_ -ne $bin }) -join ';')
    $env:Path = (($env:Path -split ';' | Where-Object { $_ -ne $bin }) -join ';')
}
if ($DeleteEvents -and [IO.Directory]::Exists($events)) { [IO.Directory]::Delete($events, $true) }
if ([IO.Directory]::Exists($app)) { [IO.Directory]::Delete($app, $true) }
[IO.File]::Delete($manifest)
"SUMI Guard removed. Backups: $backups"
