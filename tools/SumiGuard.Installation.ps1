# Shared by setup, status and removal. Resolve only the current user's home.
$base = Join-Path $HOME '.sumi'
$guard = Join-Path $base 'guard'
$app = Join-Path $guard 'app'
$installation = [pscustomobject]@{
    Bin = Join-Path $app 'bin'
    Events = Join-Path $guard 'events'
    Backups = Join-Path $guard 'backups'
    Manifest = Join-Path $guard 'installation.json'
    Targets = [ordered]@{
        'claude-code' = Join-Path $HOME '.claude/settings.json'
        'codex' = Join-Path $HOME '.codex/hooks.json'
    }
    WindowsHost = [Environment]::OSVersion.Platform -eq 'Win32NT'
}
$utf8 = New-Object Text.UTF8Encoding($false, $true)

function Test-SumiCommandConflict {
    # Get-Command enumerates all PATH matches without running any of them.
    $ownBin = [IO.Path]::GetFullPath($installation.Bin)
    $comparison = [StringComparison]::Ordinal
    if ($installation.WindowsHost) { $comparison = [StringComparison]::OrdinalIgnoreCase }
    foreach ($command in @(Get-Command sumi -All -CommandType Application,ExternalScript -ErrorAction SilentlyContinue)) {
        $commandBin = [IO.Path]::GetFullPath([IO.Path]::GetDirectoryName($command.Path))
        if (-not $commandBin.Equals($ownBin, $comparison)) { return $true }
    }
    return $false
}

function Move-SumiLegacyEvent {
    # The old daily directory was shared. Move only complete, exclusively
    # Guard-owned daily files with intact chains, without touching other files.
    $legacy = Join-Path $base 'events'
    if (-not [IO.Directory]::Exists($legacy)) { return }
    if (([IO.File]::GetAttributes($legacy) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return }
    Import-Module "$app/src/SumiGuard.EventExport/SumiGuard.EventExport.psd1" -Scope Local
    foreach ($file in Get-ChildItem -LiteralPath $legacy -File) {
        if ($file.Name -cnotmatch '^\d{4}-\d{2}-\d{2}\.jsonl$' -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        $owned = $false
        try {
            $lines = @([IO.File]::ReadAllLines($file.FullName, $utf8) | Where-Object { $_.Length })
            $owned = $lines.Count -gt 0
            foreach ($line in $lines) {
                $record = ConvertFrom-Json -InputObject $line -ErrorAction Stop
                if ($record.source -cne 'sumi-guard' -or $record.v -ne 1 -or $record.type -cnotin 'decision','human') { $owned = $false; break }
            }
            if ($owned) { $owned = (Test-SumiGuardEventChain -Path $file.FullName).intact }
        }
        catch { $owned = $false }
        if (-not $owned) { continue }
        $target = Join-Path $installation.Events $file.Name
        if ([IO.File]::Exists($target)) {
            # Keep both chains when the new writer already has a daily file.
            $archive = Join-Path $installation.Events 'legacy'
            $null = [IO.Directory]::CreateDirectory($archive)
            $target = Join-Path $archive ($file.BaseName + '-' + [guid]::NewGuid().ToString('N') + '.jsonl')
        }
        [IO.File]::Move($file.FullName, $target)
    }
}

function Read-SumiJson($Path) {
    $raw = [IO.File]::ReadAllText($Path, $utf8)
    if (-not $raw.TrimStart().StartsWith('{')) { throw "Expected JSON object: $Path" }
    ConvertFrom-Json -InputObject $raw -ErrorAction Stop
}

function Write-SumiJson($Path, $Value) {
    $json = ConvertTo-Json -InputObject $Value -Depth 100 -WarningAction Stop
    $tmp = "$Path.$([guid]::NewGuid()).tmp"
    try {
        [IO.File]::WriteAllText($tmp, $json, $utf8)
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, "$tmp.old") }
        else { [IO.File]::Move($tmp, $Path) }
    }
    finally {
        [IO.File]::Delete($tmp)
        [IO.File]::Delete("$tmp.old")
    }
}

function Get-SumiConfiguration($Path) {
    $obj = [pscustomobject]@{}
    if ([IO.File]::Exists($Path)) { $obj = Read-SumiJson $Path }
    if (-not $obj.PSObject.Properties['hooks']) {
        $obj | Add-Member NoteProperty hooks ([pscustomobject]@{})
    }
    if ($obj.hooks -isnot [pscustomobject]) { throw "Invalid hooks: $Path" }
    if (-not $obj.hooks.PSObject.Properties['PreToolUse']) {
        $obj.hooks | Add-Member NoteProperty PreToolUse @()
    }
    if ($obj.hooks.PreToolUse -isnot [array]) { throw "Invalid PreToolUse: $Path" }
    return $obj
}

function Test-SumiCommand($Settings, $Command) {
    foreach ($group in $Settings.hooks.PreToolUse) {
        if ($group.hooks.command -ccontains $Command) { return $true }
    }
    return $false
}

function Get-SumiUserPath {
    # Read unexpanded so existing %VARIABLES% are preserved.
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment')
    if ($null -eq $key) { return '' }
    try { return $key.GetValue('Path', '', 'DoNotExpandEnvironmentNames') }
    finally { $key.Close() }
}

function Set-SumiUserPath {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value)
    if (-not $PSCmdlet.ShouldProcess('HKCU\Environment\Path', 'Update user PATH')) { return }

    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
        if ($key.GetValueNames() -contains 'Path') { $kind = $key.GetValueKind('Path') }
        $key.SetValue('Path', [string]$Value, $kind)
    }
    finally { $key.Close() }
}

function Backup-SumiConfiguration($Path, $Agent) {
    $name = $Agent + '-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fffffff') + '.json'
    [IO.File]::Copy($Path, (Join-Path $installation.Backups $name))
    return $name
}
