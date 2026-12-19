[CmdletBinding()]
param([switch]$DeleteEvents)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'tools/SumiGuard.Installation.ps1')
if (-not [IO.File]::Exists($installation.Manifest)) { return 'SUMI Guard is not installed.' }
$state = Read-SumiJson $installation.Manifest
foreach ($entry in $state.registrations) {
    $path = $installation.Targets[$entry.agent]
    if (-not [IO.File]::Exists($path)) { continue }
    $obj = Get-SumiConfiguration $path
    if (-not (Test-SumiCommand $obj $entry.command)) { continue }
    if ((Get-FileHash -LiteralPath $path).Hash -eq $entry.hash) {
        if ($entry.backup) {
            [IO.File]::Copy((Join-Path $installation.Backups $entry.backup), $path, $true)
        }
        else { [IO.File]::Delete($path) }
        continue
    }
    # Preserve edits made after setup, including hooks added to our group.
    $null = Backup-SumiConfiguration $path $entry.agent
    $obj.hooks.PreToolUse = @(foreach ($group in $obj.hooks.PreToolUse) {
        if ($group.hooks.command -cnotcontains $entry.command) { $group; continue }
        $group.hooks = @($group.hooks | Where-Object { $_.command -cne $entry.command })
        if ($group.hooks.Count) { $group }
    })
    Write-SumiJson $path $obj
}
if ($installation.WindowsHost -and $state.pathAdded) {
    Set-SumiUserPath (((Get-SumiUserPath) -split ';' | Where-Object { $_ -ne $installation.Bin }) -join ';')
}
$separator = [IO.Path]::PathSeparator
$env:PATH = (($env:PATH -split [regex]::Escape([string]$separator) | Where-Object { $_ -ne $installation.Bin }) -join $separator)
if ($DeleteEvents -and [IO.Directory]::Exists($installation.Events)) { [IO.Directory]::Delete($installation.Events, $true) }
$inspectionDirectory = Join-Path $guard 'inspection'
if ([IO.Directory]::Exists($inspectionDirectory)) { [IO.Directory]::Delete($inspectionDirectory, $true) }
if ([IO.Directory]::Exists($app)) { [IO.Directory]::Delete($app, $true) }
[IO.File]::Delete($installation.Manifest)
"SUMI Guard removed. Backups: $($installation.Backups)"
