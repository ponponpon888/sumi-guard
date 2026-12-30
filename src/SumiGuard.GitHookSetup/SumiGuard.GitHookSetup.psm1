Set-StrictMode -Version 2.0

# SUMI Guard Git pre-commit hook management (docs/48-git-pre-commit-guard.md),
# Issue #1 Phase 2.
#
# Installs, reports and removes one Git pre-commit hook that runs the SUMI
# Guard Secret Scanner (docs/47) on the index the commit will record. The hook
# lets a commit through only when the scanner exits 0 (PASS).
#
# Ownership is decided by content, not by a marker: the two paths embedded in
# the hook are read back, the hook text is generated again from them, and only
# a byte-for-byte match counts as SUMI Guard's own unmodified hook. Anything
# else is left alone: a foreign hook is CONFLICT, an edited one is MODIFIED.
#
# Never changes Git configuration (global, system or core.hooksPath). Never
# installs anywhere the operator did not name with -RepositoryPath.
#
# This file is ASCII on purpose: Windows PowerShell 5.1 reads a BOM-less file
# as the ANSI code page, so the Japanese text lives in
# SumiGuard.GitHookSetup.messages.json and is decoded explicitly as UTF-8.

$script:Utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:MessagesPath = Join-Path $PSScriptRoot 'SumiGuard.GitHookSetup.messages.json'
$script:Messages = $null
$script:HookName = 'pre-commit'
$script:MarkerLine = '# sumi-guard-managed-hook: pre-commit'
$script:FormatLine = '# sumi-guard-hook-format: 1'
$script:MaximumHookBytes = 65536
$script:GitTimeoutSeconds = 30
$script:DefaultScannerPath = [IO.Path]::GetFullPath((Join-Path (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'tools') 'Invoke-SumiGuardSecretScanner.ps1'))
$script:DefaultPowerShellPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

# ---------------------------------------------------------------------------
# Helpers.

function Get-SghsMessage {
    param([Parameter(Mandatory = $true)][string]$Key, [object[]]$Arguments = @())

    if ($null -eq $script:Messages) {
        [byte[]]$bytes = [IO.File]::ReadAllBytes($script:MessagesPath)
        $script:Messages = $script:Utf8Strict.GetString($bytes) | ConvertFrom-Json
    }
    $property = @($script:Messages.PSObject.Properties | Where-Object { $_.Name -ceq $Key })
    if ($property.Count -eq 0) { return ('[' + $Key + ']') }
    $template = [string]$property[0].Value
    if ($Arguments.Count -eq 0) { return $template }
    return [string]::Format([Globalization.CultureInfo]::InvariantCulture, $template, $Arguments)
}

function ConvertTo-SghsFullPath {
    param([Parameter(Mandatory = $true)][string]$Path)

    $full = [IO.Path]::GetFullPath($Path.Replace('/', '\'))
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    return $full
}

function Test-SghsPathUnder {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Parent)

    $child = ConvertTo-SghsFullPath -Path $Path
    $root = ConvertTo-SghsFullPath -Path $Parent
    if ($child.Equals($root, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $child.StartsWith($root.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Test-SghsReparsePoint {
    param([Parameter(Mandatory = $true)][string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $item = Get-Item -LiteralPath $Path -Force
    return (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0)
}

# Single-quoted sh string. Inside single quotes only the quote itself needs care.
function ConvertTo-SghsShellLiteral {
    param([Parameter(Mandatory = $true)][string]$Value)

    return ("'" + $Value.Replace("'", "'\''") + "'")
}

function ConvertFrom-SghsShellLiteral {
    param([Parameter(Mandatory = $true)][string]$Literal)

    $match = [regex]::Match($Literal, "^'((?:[^']|'\\'')*)'$")
    if (-not $match.Success) { return $null }
    return $match.Groups[1].Value.Replace("'\''", "'")
}

# Absolute Windows path written with forward slashes, which Git for Windows'
# sh and Windows programs both accept. Control characters are refused: a
# newline in a path could add a line to the hook.
function ConvertTo-SghsHookPath {
    param([Parameter(Mandatory = $true)][string]$Path)

    foreach ($character in $Path.ToCharArray()) {
        if ([char]::IsControl($character)) { return $null }
    }
    if (-not [IO.Path]::IsPathRooted($Path)) { return $null }
    return (ConvertTo-SghsFullPath -Path $Path).Replace('\', '/')
}

function Invoke-SghsGit {
    param(
        [Parameter(Mandatory = $true)][string]$GitExecutable,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory,
        [Parameter(Mandatory = $true)][string[]]$Arguments
    )

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $GitExecutable
    $startInfo.Arguments = ($Arguments -join ' ')
    $startInfo.WorkingDirectory = $WorkingDirectory
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true
    $startInfo.StandardOutputEncoding = $script:Utf8NoBom
    $startInfo.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $startInfo.EnvironmentVariables['GIT_OPTIONAL_LOCKS'] = '0'

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        $null = $process.Start()
    }
    catch {
        $process.Dispose()
        return [pscustomobject]@{ ok = $false; exit_code = $null; lines = @() }
    }
    try {
        $outputTask = $process.StandardOutput.ReadToEndAsync()
        $errorTask = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($script:GitTimeoutSeconds * 1000)) {
            try { $process.Kill() } catch { $null = $null }
            return [pscustomobject]@{ ok = $false; exit_code = $null; lines = @() }
        }
        $process.WaitForExit()
        $null = $errorTask.Wait(5000)
        $text = if ($outputTask.Wait(5000)) { [string]$outputTask.Result } else { '' }
        $lines = @($text -split "`r?`n" | Where-Object { $_.Length -gt 0 })
        return [pscustomobject]@{ ok = $true; exit_code = $process.ExitCode; lines = $lines }
    }
    finally {
        $process.Dispose()
    }
}

function ConvertTo-SghsResult {
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [Parameter(Mandatory = $true)][string]$Outcome,
        [AllowNull()]$Target = $null,
        [AllowNull()]$State = $null,
        [string[]]$Reasons = @()
    )

    $exitCode = 2
    switch ($Outcome) {
        'INSTALLED' { $exitCode = 0 }
        'ALREADY_INSTALLED' { $exitCode = 0 }
        'UPDATED' { $exitCode = 0 }
        'REMOVED' { $exitCode = 0 }
        'NOTHING_TO_REMOVE' { $exitCode = 0 }
        'STATUS' { if ($State -ceq 'INSTALLED') { $exitCode = 0 } else { $exitCode = 1 } }
        'REFUSED' { $exitCode = 1 }
        default { $exitCode = 2 }
    }
    $hooksDirectory = $null
    $sharing = @()
    $worktrees = $null
    if ($null -ne $Target) {
        $hooksDirectory = $Target.hooks_directory
        $sharing = @($Target.sharing)
        $worktrees = $Target.worktree_count
    }
    return [pscustomobject][ordered]@{
        tool = 'sumi-guard-git-hook-setup'
        action = $Action
        outcome = $Outcome
        state = if ([string]::IsNullOrEmpty([string]$State)) { $null } else { [string]$State }
        reasons = @($Reasons | Where-Object { -not [string]::IsNullOrEmpty($_) })
        exit_code = $exitCode
        hook = $script:HookName
        hooks_directory = $hooksDirectory
        sharing = $sharing
        worktree_count = $worktrees
        git_config_changed = $false
    }
}

# ---------------------------------------------------------------------------
# The hook text.

function Get-SumiGuardPreCommitHookText {
    <#
    .SYNOPSIS
    The exact pre-commit hook text for one scanner path and one PowerShell
    path. LF line endings, no BOM when written as UTF-8. Returns $null for a
    path that cannot be embedded safely (relative, or with control characters).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string]$ScannerPath,
        [Parameter(Mandatory = $true)][string]$PowerShellPath
    )

    $scanner = ConvertTo-SghsHookPath -Path $ScannerPath
    $powerShell = ConvertTo-SghsHookPath -Path $PowerShellPath
    if ($null -eq $scanner -or $null -eq $powerShell) { return $null }

    $lines = @(
        '#!/bin/sh',
        $script:MarkerLine,
        $script:FormatLine,
        '# Installed by SUMI Guard (tools/Invoke-SumiGuardGitHookSetup.ps1). Do not edit:',
        '# an edited copy is reported as MODIFIED and is never removed by Uninstall.',
        '# Runs the SUMI Guard Secret Scanner on the index this commit will record',
        '# (GIT_INDEX_FILE is passed through unchanged). The commit goes ahead only',
        '# when the scanner exits 0 AND printed its PASS line: sh runs a file that is',
        '# not a program as a script, so an exit code of 0 alone does not prove the',
        '# scanner ran. BLOCK, ERROR, a missing scanner or PowerShell, or anything',
        '# else stops it.',
        '# "git commit --no-verify" skips every pre-commit hook, this one included.',
        ('sumi_guard_powershell=' + (ConvertTo-SghsShellLiteral -Value $powerShell)),
        ('sumi_guard_scanner=' + (ConvertTo-SghsShellLiteral -Value $scanner)),
        'if [ ! -f "$sumi_guard_scanner" ]; then',
        '  echo "SUMI Guard pre-commit: the Secret Scanner was not found. Commit stopped. See docs/48-git-pre-commit-guard.md." >&2',
        '  exit 1',
        'fi',
        'if [ ! -f "$sumi_guard_powershell" ]; then',
        '  echo "SUMI Guard pre-commit: PowerShell was not found. Commit stopped. See docs/48-git-pre-commit-guard.md." >&2',
        '  exit 1',
        'fi',
        'sumi_guard_output=$("$sumi_guard_powershell" -NoLogo -NoProfile -NonInteractive -File "$sumi_guard_scanner" </dev/null 2>&1)',
        'sumi_guard_status=$?',
        'printf ''%s\n'' "$sumi_guard_output"',
        'case "$sumi_guard_output" in',
        '  *"SUMI Guard Secret Scanner: PASS"*) sumi_guard_result=PASS ;;',
        '  *"SUMI Guard Secret Scanner: BLOCK"*) sumi_guard_result=BLOCK ;;',
        '  *"SUMI Guard Secret Scanner: ERROR"*) sumi_guard_result=ERROR ;;',
        '  *) sumi_guard_result=NONE ;;',
        'esac',
        'case "$sumi_guard_status:$sumi_guard_result" in',
        '  0:PASS) exit 0 ;;',
        '  1:BLOCK) echo "SUMI Guard pre-commit: BLOCK. A secret was found in the staged content. Commit stopped." >&2 ;;',
        '  2:ERROR) echo "SUMI Guard pre-commit: ERROR. The scan could not be completed. Commit stopped." >&2 ;;',
        '  *) echo "SUMI Guard pre-commit: the scanner did not finish as expected (exit $sumi_guard_status). Commit stopped. Check that this PowerShell can run the scanner (execution policy, file access)." >&2 ;;',
        'esac',
        'exit 1'
    )
    return (($lines -join "`n") + "`n")
}

# Reads a hook file and decides whose it is. Never writes.
function Get-SghsHookState {
    param([Parameter(Mandatory = $true)][string]$HookPath)

    $result = [ordered]@{ state = 'NOT_INSTALLED'; detail = $null; scanner_path = $null; powershell_path = $null; text = $null }
    if (-not (Test-Path -LiteralPath $HookPath)) { return [pscustomobject]$result }
    if (Test-SghsReparsePoint -Path $HookPath) { $result.state = 'CONFLICT'; $result.detail = 'HOOK_IS_LINK'; return [pscustomobject]$result }
    if (Test-Path -LiteralPath $HookPath -PathType Container) { $result.state = 'CONFLICT'; $result.detail = 'HOOK_IS_DIRECTORY'; return [pscustomobject]$result }

    try {
        [byte[]]$bytes = [IO.File]::ReadAllBytes($HookPath)
    }
    catch {
        $result.state = 'BROKEN'; $result.detail = 'HOOK_UNREADABLE'; return [pscustomobject]$result
    }
    if ($bytes.Length -gt $script:MaximumHookBytes) { $result.state = 'CONFLICT'; $result.detail = 'FOREIGN_HOOK'; return [pscustomobject]$result }
    try {
        $text = $script:Utf8Strict.GetString($bytes)
    }
    catch {
        $result.state = 'CONFLICT'; $result.detail = 'FOREIGN_HOOK'; return [pscustomobject]$result
    }
    if (-not $text.Contains($script:MarkerLine)) { $result.state = 'CONFLICT'; $result.detail = 'FOREIGN_HOOK'; return [pscustomobject]$result }

    # Marked as ours. It is ours only if regenerating it from its own paths
    # gives exactly the same bytes.
    $powerShell = $null
    $scanner = $null
    foreach ($line in ($text -split "`n")) {
        if ($line.StartsWith('sumi_guard_powershell=')) { $powerShell = ConvertFrom-SghsShellLiteral -Literal $line.Substring('sumi_guard_powershell='.Length) }
        if ($line.StartsWith('sumi_guard_scanner=')) { $scanner = ConvertFrom-SghsShellLiteral -Literal $line.Substring('sumi_guard_scanner='.Length) }
    }
    if ($null -eq $powerShell -or $null -eq $scanner) { $result.state = 'MODIFIED'; $result.detail = 'PATHS_UNREADABLE'; return [pscustomobject]$result }
    $expected = Get-SumiGuardPreCommitHookText -ScannerPath $scanner -PowerShellPath $powerShell
    if ($null -eq $expected -or -not [string]::Equals($expected, $text, [StringComparison]::Ordinal)) {
        $result.state = 'MODIFIED'; $result.detail = 'CONTENT_DIFFERS'; return [pscustomobject]$result
    }

    $result.scanner_path = $scanner.Replace('/', '\')
    $result.powershell_path = $powerShell.Replace('/', '\')
    $result.text = $text
    if (-not (Test-Path -LiteralPath $result.scanner_path -PathType Leaf)) { $result.state = 'BROKEN'; $result.detail = 'SCANNER_MISSING'; return [pscustomobject]$result }
    if (-not (Test-Path -LiteralPath $result.powershell_path -PathType Leaf)) { $result.state = 'BROKEN'; $result.detail = 'POWERSHELL_MISSING'; return [pscustomobject]$result }
    $result.state = 'INSTALLED'
    return [pscustomobject]$result
}

# ---------------------------------------------------------------------------
# Where Git looks for hooks, and who else that directory serves.

function Get-SumiGuardGitHookTarget {
    <#
    .SYNOPSIS
    Resolves the hooks directory Git actually uses for one work tree
    (core.hooksPath included) and the reasons it may be shared.
    .OUTPUTS
    ok, error_code, hooks_directory, hook_path, sharing (reasons), worktree_count.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RepositoryPath,
        [string]$GitPath = 'git'
    )

    $target = [ordered]@{
        ok = $false; error_code = $null; repository = $null; top_level = $null; git_dir = $null; common_dir = $null
        hooks_directory = $null; hook_path = $null; hooks_path_configured = $false; hooks_path_scope = $null
        worktree_count = $null; sharing = @(); refuse_always = $false
    }

    $repository = $null
    try { $repository = ConvertTo-SghsFullPath -Path $RepositoryPath } catch { $repository = $null }
    if ($null -eq $repository -or -not (Test-Path -LiteralPath $repository -PathType Container)) {
        $target.error_code = 'REPOSITORY_NOT_FOUND'; return [pscustomobject]$target
    }
    $target.repository = $repository

    $git = $GitPath
    if ($git.IndexOfAny([char[]]@('\', '/')) -lt 0) {
        $command = @(Get-Command -Name $git -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1)
        if ($command.Count -eq 0) { $target.error_code = 'GIT_NOT_FOUND'; return [pscustomobject]$target }
        $git = [string]$command[0].Source
    }
    elseif (-not (Test-Path -LiteralPath $git -PathType Leaf)) {
        $target.error_code = 'GIT_NOT_FOUND'; return [pscustomobject]$target
    }

    $inside = Invoke-SghsGit -GitExecutable $git -WorkingDirectory $repository -Arguments @('rev-parse', '--is-inside-work-tree')
    if (-not $inside.ok -or $inside.exit_code -ne 0 -or @($inside.lines).Count -lt 1 -or $inside.lines[0] -cne 'true') {
        $target.error_code = 'NOT_A_GIT_WORK_TREE'; return [pscustomobject]$target
    }

    # --path-format=absolute needs Git 2.31 or later.
    $paths = Invoke-SghsGit -GitExecutable $git -WorkingDirectory $repository -Arguments @('rev-parse', '--path-format=absolute', '--show-toplevel', '--git-dir', '--git-common-dir', '--git-path', 'hooks')
    if (-not $paths.ok -or $paths.exit_code -ne 0 -or @($paths.lines).Count -ne 4) {
        $target.error_code = 'GIT_PATHS_UNREADABLE'; return [pscustomobject]$target
    }
    $target.top_level = ConvertTo-SghsFullPath -Path $paths.lines[0]
    $target.git_dir = ConvertTo-SghsFullPath -Path $paths.lines[1]
    $target.common_dir = ConvertTo-SghsFullPath -Path $paths.lines[2]
    $target.hooks_directory = ConvertTo-SghsFullPath -Path $paths.lines[3]
    $target.hook_path = Join-Path $target.hooks_directory $script:HookName

    $scope = Invoke-SghsGit -GitExecutable $git -WorkingDirectory $repository -Arguments @('config', '--show-scope', '--get', 'core.hooksPath')
    if (-not $scope.ok -or ($scope.exit_code -ne 0 -and $scope.exit_code -ne 1)) {
        $target.error_code = 'GIT_CONFIG_UNREADABLE'; return [pscustomobject]$target
    }
    if ($scope.exit_code -eq 0 -and @($scope.lines).Count -ge 1) {
        $target.hooks_path_configured = $true
        $target.hooks_path_scope = ($scope.lines[0] -split "`t", 2)[0]
    }

    $worktrees = Invoke-SghsGit -GitExecutable $git -WorkingDirectory $repository -Arguments @('worktree', 'list', '--porcelain')
    if (-not $worktrees.ok -or $worktrees.exit_code -ne 0) {
        $target.error_code = 'GIT_WORKTREES_UNREADABLE'; return [pscustomobject]$target
    }
    $target.worktree_count = @($worktrees.lines | Where-Object { $_.StartsWith('worktree ') }).Count

    $sharing = New-Object System.Collections.Generic.List[string]
    if ($target.hooks_path_configured -and $target.hooks_path_scope -cne 'local' -and $target.hooks_path_scope -cne 'worktree') {
        # A hooks directory named in the user, system or command-line
        # configuration serves every repository that configuration reaches.
        $sharing.Add('HOOKS_PATH_FROM_' + $target.hooks_path_scope.ToUpperInvariant() + '_CONFIG')
        $target.refuse_always = $true
    }
    $underCommon = Test-SghsPathUnder -Path $target.hooks_directory -Parent $target.common_dir
    $underWorkTree = Test-SghsPathUnder -Path $target.hooks_directory -Parent $target.top_level
    if (-not $underCommon) {
        if ($underWorkTree) { $sharing.Add('HOOKS_DIRECTORY_IN_WORKING_TREE') }
        else { $sharing.Add('HOOKS_DIRECTORY_OUTSIDE_REPOSITORY') }
    }
    if ($underCommon -and $target.worktree_count -gt 1) { $sharing.Add('SHARED_WITH_OTHER_WORKTREES') }
    # Git resolves links before it reports the hooks directory, so the default
    # location is checked as named too: a junction at .git\hooks shows up only
    # there, or as a reported path that differs from it.
    $defaultHooks = Join-Path $target.common_dir 'hooks'
    $linked = $false
    foreach ($candidate in @($target.hooks_directory, $target.common_dir, $defaultHooks)) {
        if (Test-SghsReparsePoint -Path $candidate) { $linked = $true; break }
    }
    if (-not $target.hooks_path_configured -and -not $target.hooks_directory.Equals((ConvertTo-SghsFullPath -Path $defaultHooks), [StringComparison]::OrdinalIgnoreCase)) {
        $linked = $true
    }
    if ($linked) {
        $sharing.Add('HOOKS_DIRECTORY_IS_LINK')
        $target.refuse_always = $true
    }
    $target.sharing = $sharing.ToArray()
    $target.ok = $true
    return [pscustomobject]$target
}

function Test-SghsSharingAllowed {
    param([Parameter(Mandatory = $true)]$Target, [Parameter(Mandatory = $true)][bool]$AcceptSharedHooks)

    if ($Target.refuse_always) { return 'SHARED_HOOKS_NOT_ALLOWED' }
    if (@($Target.sharing).Count -gt 0 -and -not $AcceptSharedHooks) { return 'SHARED_HOOKS_NEED_APPROVAL' }
    return $null
}

# Writes text to a temporary file next to the target, reads it back, then
# moves it into place: either the whole hook is there or nothing changed.
function Write-SghsHookFile {
    param(
        [Parameter(Mandatory = $true)][string]$HookPath,
        [Parameter(Mandatory = $true)][string]$Text,
        # Untyped on purpose: a [string] parameter turns $null into '', and
        # $null here means "there is no hook yet".
        [AllowNull()]$ExpectedCurrentText = $null
    )

    $directory = Split-Path -Parent $HookPath
    $temporary = Join-Path $directory ('.pre-commit.sumi-guard-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    [byte[]]$bytes = $script:Utf8NoBom.GetBytes($Text)
    try {
        $stream = New-Object System.IO.FileStream($temporary, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        }
        finally {
            $stream.Dispose()
        }
        [byte[]]$readBack = [IO.File]::ReadAllBytes($temporary)
        if ($readBack.Length -ne $bytes.Length -or [Convert]::ToBase64String($readBack) -cne [Convert]::ToBase64String($bytes)) {
            return 'WRITE_VERIFY_FAILED'
        }
        if ($null -eq $ExpectedCurrentText) {
            # Move fails if a file appeared meanwhile; nothing is overwritten.
            [IO.File]::Move($temporary, $HookPath)
        }
        else {
            # Replace only what was checked to be our own unmodified hook.
            $current = $script:Utf8Strict.GetString([IO.File]::ReadAllBytes($HookPath))
            if (-not [string]::Equals($current, $ExpectedCurrentText, [StringComparison]::Ordinal)) { return 'HOOK_CHANGED_DURING_WRITE' }
            [IO.File]::Replace($temporary, $HookPath, [NullString]::Value)
        }
        return $null
    }
    catch {
        return 'WRITE_FAILED'
    }
    finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue }
    }
}

# ---------------------------------------------------------------------------
# Actions.

function Get-SumiGuardGitHookStatus {
    <#
    .SYNOPSIS
    NOT_INSTALLED, INSTALLED, CONFLICT, MODIFIED or BROKEN for the pre-commit
    hook Git uses in one work tree. Reads only.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$RepositoryPath, [string]$GitPath = 'git')

    $target = Get-SumiGuardGitHookTarget -RepositoryPath $RepositoryPath -GitPath $GitPath
    if (-not $target.ok) { return ConvertTo-SghsResult -Action 'Status' -Outcome 'ERROR' -Reasons @($target.error_code) }
    $state = Get-SghsHookState -HookPath $target.hook_path
    $reasons = @()
    if ($null -ne $state.detail) { $reasons = @($state.detail) }
    return ConvertTo-SghsResult -Action 'Status' -Outcome 'STATUS' -Target $target -State $state.state -Reasons $reasons
}

function Install-SumiGuardGitHook {
    <#
    .SYNOPSIS
    Installs the SUMI Guard pre-commit hook in the hooks directory Git uses for
    one work tree. Refuses to touch a foreign or edited hook, and a hooks
    directory that other repositories or worktrees may share unless
    -AcceptSharedHooks is given (never for user/system core.hooksPath or a
    linked hooks directory). Running it again with the same paths changes nothing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RepositoryPath,
        [string]$ScannerPath = $script:DefaultScannerPath,
        [string]$PowerShellPath = $script:DefaultPowerShellPath,
        [switch]$AcceptSharedHooks,
        [string]$GitPath = 'git'
    )

    try {
        $target = Get-SumiGuardGitHookTarget -RepositoryPath $RepositoryPath -GitPath $GitPath
        if (-not $target.ok) { return ConvertTo-SghsResult -Action 'Install' -Outcome 'ERROR' -Reasons @($target.error_code) }

        $sharingRefusal = Test-SghsSharingAllowed -Target $target -AcceptSharedHooks ([bool]$AcceptSharedHooks)
        if ($null -ne $sharingRefusal) { return ConvertTo-SghsResult -Action 'Install' -Outcome 'REFUSED' -Target $target -Reasons (@($sharingRefusal) + @($target.sharing)) }

        if (-not (Test-Path -LiteralPath $ScannerPath -PathType Leaf)) { return ConvertTo-SghsResult -Action 'Install' -Outcome 'REFUSED' -Target $target -Reasons @('SCANNER_NOT_FOUND') }
        if (-not (Test-Path -LiteralPath $PowerShellPath -PathType Leaf)) { return ConvertTo-SghsResult -Action 'Install' -Outcome 'REFUSED' -Target $target -Reasons @('POWERSHELL_NOT_FOUND') }
        $text = Get-SumiGuardPreCommitHookText -ScannerPath $ScannerPath -PowerShellPath $PowerShellPath
        if ($null -eq $text) { return ConvertTo-SghsResult -Action 'Install' -Outcome 'REFUSED' -Target $target -Reasons @('PATH_NOT_EMBEDDABLE') }

        $state = Get-SghsHookState -HookPath $target.hook_path
        switch ($state.state) {
            'CONFLICT' { return ConvertTo-SghsResult -Action 'Install' -Outcome 'REFUSED' -Target $target -State $state.state -Reasons @('EXISTING_HOOK_NOT_OURS', $state.detail) }
            'MODIFIED' { return ConvertTo-SghsResult -Action 'Install' -Outcome 'REFUSED' -Target $target -State $state.state -Reasons @('EXISTING_HOOK_MODIFIED', $state.detail) }
        }
        if ($state.state -ceq 'BROKEN' -and $null -eq $state.text) {
            return ConvertTo-SghsResult -Action 'Install' -Outcome 'REFUSED' -Target $target -State $state.state -Reasons @($state.detail)
        }

        if ($state.state -ceq 'NOT_INSTALLED') {
            if (-not (Test-Path -LiteralPath $target.hooks_directory -PathType Container)) {
                # Only Git's own hooks directory is created; a configured one
                # that does not exist is the operator's to create.
                if ($target.hooks_path_configured) { return ConvertTo-SghsResult -Action 'Install' -Outcome 'REFUSED' -Target $target -Reasons @('HOOKS_DIRECTORY_MISSING') }
                $null = New-Item -ItemType Directory -Path $target.hooks_directory
            }
            $failure = Write-SghsHookFile -HookPath $target.hook_path -Text $text
            $outcome = 'INSTALLED'
        }
        elseif ([string]::Equals($state.text, $text, [StringComparison]::Ordinal)) {
            $after = Get-SghsHookState -HookPath $target.hook_path
            return ConvertTo-SghsResult -Action 'Install' -Outcome 'ALREADY_INSTALLED' -Target $target -State $after.state
        }
        else {
            # Our own unmodified hook with other paths (the scanner moved, or
            # another PowerShell was chosen): replace it as a whole.
            $failure = Write-SghsHookFile -HookPath $target.hook_path -Text $text -ExpectedCurrentText $state.text
            $outcome = 'UPDATED'
        }
        if ($null -ne $failure) { return ConvertTo-SghsResult -Action 'Install' -Outcome 'ERROR' -Target $target -Reasons @($failure) }

        $after = Get-SghsHookState -HookPath $target.hook_path
        if ($after.state -cne 'INSTALLED') { return ConvertTo-SghsResult -Action 'Install' -Outcome 'ERROR' -Target $target -State $after.state -Reasons @('NOT_INSTALLED_AFTER_WRITE') }
        return ConvertTo-SghsResult -Action 'Install' -Outcome $outcome -Target $target -State $after.state
    }
    catch {
        return ConvertTo-SghsResult -Action 'Install' -Outcome 'ERROR' -Reasons @('INTERNAL_ERROR', $_.Exception.GetType().FullName)
    }
}

function Uninstall-SumiGuardGitHook {
    <#
    .SYNOPSIS
    Removes the SUMI Guard pre-commit hook only when it is byte-for-byte the
    hook SUMI Guard would write (INSTALLED or BROKEN). A foreign or edited hook
    is left in place.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RepositoryPath,
        [switch]$AcceptSharedHooks,
        [string]$GitPath = 'git'
    )

    try {
        $target = Get-SumiGuardGitHookTarget -RepositoryPath $RepositoryPath -GitPath $GitPath
        if (-not $target.ok) { return ConvertTo-SghsResult -Action 'Uninstall' -Outcome 'ERROR' -Reasons @($target.error_code) }
        $sharingRefusal = Test-SghsSharingAllowed -Target $target -AcceptSharedHooks ([bool]$AcceptSharedHooks)
        if ($null -ne $sharingRefusal) { return ConvertTo-SghsResult -Action 'Uninstall' -Outcome 'REFUSED' -Target $target -Reasons (@($sharingRefusal) + @($target.sharing)) }

        $state = Get-SghsHookState -HookPath $target.hook_path
        if ($state.state -ceq 'NOT_INSTALLED') { return ConvertTo-SghsResult -Action 'Uninstall' -Outcome 'NOTHING_TO_REMOVE' -Target $target -State $state.state }
        if ($null -eq $state.text) {
            $reason = if ($state.state -ceq 'MODIFIED') { 'EXISTING_HOOK_MODIFIED' } else { 'EXISTING_HOOK_NOT_OURS' }
            return ConvertTo-SghsResult -Action 'Uninstall' -Outcome 'REFUSED' -Target $target -State $state.state -Reasons @($reason, $state.detail)
        }

        $current = $script:Utf8Strict.GetString([IO.File]::ReadAllBytes($target.hook_path))
        if (-not [string]::Equals($current, $state.text, [StringComparison]::Ordinal)) {
            return ConvertTo-SghsResult -Action 'Uninstall' -Outcome 'REFUSED' -Target $target -State 'MODIFIED' -Reasons @('HOOK_CHANGED_DURING_REMOVE')
        }
        Remove-Item -LiteralPath $target.hook_path -Force
        $after = Get-SghsHookState -HookPath $target.hook_path
        return ConvertTo-SghsResult -Action 'Uninstall' -Outcome 'REMOVED' -Target $target -State $after.state
    }
    catch {
        return ConvertTo-SghsResult -Action 'Uninstall' -Outcome 'ERROR' -Reasons @('INTERNAL_ERROR', $_.Exception.GetType().FullName)
    }
}

function Format-SumiGuardGitHookReport {
    <#
    .SYNOPSIS
    Japanese report lines for one result.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)]$Result)

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add((Get-SghsMessage -Key 'title' -Arguments @($Result.action, $Result.outcome)))
    $lines.Add((Get-SghsMessage -Key ('outcome_' + $Result.outcome)))
    if ($null -ne $Result.state) {
        $lines.Add((Get-SghsMessage -Key 'line_state' -Arguments @($Result.state, (Get-SghsMessage -Key ('state_' + $Result.state)))))
    }
    foreach ($reason in @($Result.reasons)) {
        if ([string]::IsNullOrEmpty($reason)) { continue }
        $lines.Add((Get-SghsMessage -Key 'list_item' -Arguments @($reason, (Get-SghsMessage -Key ('reason_' + $reason)))))
    }
    if ($null -ne $Result.hooks_directory) { $lines.Add((Get-SghsMessage -Key 'line_hooks_directory' -Arguments @($Result.hooks_directory))) }
    $lines.Add((Get-SghsMessage -Key 'line_limits'))
    return $lines.ToArray()
}

Export-ModuleMember -Function @(
    'Get-SumiGuardPreCommitHookText',
    'Get-SumiGuardGitHookTarget',
    'Get-SumiGuardGitHookStatus',
    'Install-SumiGuardGitHook',
    'Uninstall-SumiGuardGitHook',
    'Format-SumiGuardGitHookReport'
)
