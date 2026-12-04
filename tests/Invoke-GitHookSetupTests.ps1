[CmdletBinding()]
param()

# Tests for SumiGuard.GitHookSetup, tools/Invoke-SumiGuardGitHookSetup.ps1 and
# the pre-commit hook it writes, with real "git commit" runs.
#
# Everything happens under one disposable folder in %TEMP%: the repositories,
# a copy of the Secret Scanner (so it can be moved or deleted), stand-in
# scanners and a stand-in Git user configuration. No real secret is used;
# secret-shaped values are assembled at run time. Git runs with
# GIT_CONFIG_GLOBAL pointed at a file inside the test folder and
# GIT_CONFIG_NOSYSTEM=1, for this process only. PSExecutionPolicyPreference
# is removed for this process only, so the hook's PowerShell runs under the
# machine's own execution policy, as it would from a terminal.
#
# The hook starts the PowerShell that runs this script (5.1 or 7), so running
# the script under both covers both. This file is ASCII on purpose.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$setupManifest = Join-Path (Join-Path (Join-Path $projectRoot 'src') 'SumiGuard.GitHookSetup') 'SumiGuard.GitHookSetup.psd1'
$toolPath = Join-Path (Join-Path $projectRoot 'tools') 'Invoke-SumiGuardGitHookSetup.ps1'
$scannerModuleDirectory = Join-Path (Join-Path $projectRoot 'src') 'SumiGuard.SecretScanner'
$scannerToolPath = Join-Path (Join-Path $projectRoot 'tools') 'Invoke-SumiGuardSecretScanner.ps1'
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempRoot ('sumi-guard-git-hook-tests-' + [Guid]::NewGuid().ToString('N'))))
$utf8 = New-Object System.Text.UTF8Encoding($false)
$hostExecutable = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$random = New-Object System.Random(20261124)
$alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWZabcdefghijkmnopqrstuvwz0123456789'
$secrets = New-Object System.Collections.Generic.List[string]
$observedOutputs = New-Object System.Collections.Generic.List[string]
$results = New-Object System.Collections.Generic.List[object]
$failures = New-Object System.Collections.Generic.List[string]
$gitExecutable = $null
$globalConfig = $null
$savedEnvironment = @{}
$script:counter = 0

# ---------------------------------------------------------------------------
# Synthetic values and harness.

function Get-RandomText {
    param([Parameter(Mandatory = $true)][int]$Length)

    $builder = New-Object System.Text.StringBuilder
    for ($index = 0; $index -lt $Length; $index++) { $null = $builder.Append($alphabet[$random.Next(0, $alphabet.Length)]) }
    return $builder.ToString()
}

function Get-SyntheticSecret {
    param([Parameter(Mandatory = $true)][string[]]$Parts, [Parameter(Mandatory = $true)][int]$Length)

    $body = Get-RandomText -Length $Length
    $value = (-join $Parts) + $body
    $secrets.Add($value)
    $secrets.Add($body)
    return $value
}

function Write-TestEnvironment {
    param([Parameter(Mandatory = $true)][string]$Name, [AllowNull()][string]$Value)

    if ([string]::IsNullOrEmpty($Value)) { Remove-Item -LiteralPath ('Env:' + $Name) -ErrorAction SilentlyContinue }
    else { Set-Item -LiteralPath ('Env:' + $Name) -Value $Value }
}

function Assert-Test {
    param([Parameter(Mandatory = $true)][bool]$Condition, [Parameter(Mandatory = $true)][string]$Message)

    if (-not $Condition) { throw [InvalidOperationException]::new($Message) }
}

function Invoke-TestCase {
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][scriptblock]$Body)

    try {
        $evidence = & $Body
        $results.Add([pscustomobject][ordered]@{ name = $Name; passed = $true; evidence = $evidence })
    }
    catch {
        $ownAssertion = $_.Exception.GetType() -eq [InvalidOperationException]
        $message = if ($ownAssertion) { $_.Exception.Message } else { '<withheld> ' + $_.Exception.GetType().FullName }
        $results.Add([pscustomobject][ordered]@{ name = $Name; passed = $false; evidence = $message; line = $_.InvocationInfo.ScriptLineNumber })
        $failures.Add($Name + ': ' + $message)
    }
}

function Invoke-TestGit {
    param([Parameter(Mandatory = $true)][string]$Repository, [Parameter(Mandatory = $true)][string[]]$Arguments, [switch]$AllowFailure)

    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $gitExecutable -C $Repository @Arguments 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    $text = (@($output) | ForEach-Object { [string]$_ }) -join "`n"
    if ($code -ne 0 -and -not $AllowFailure) {
        throw [InvalidOperationException]::new('git ' + $Arguments[0] + ' failed in test setup with exit ' + $code)
    }
    return [pscustomobject]@{ exit_code = $code; text = $text }
}

function Get-Head {
    param([Parameter(Mandatory = $true)][string]$Repository)

    $result = Invoke-TestGit -Repository $Repository -Arguments @('rev-parse', '--verify', '--quiet', 'HEAD') -AllowFailure
    if ($result.exit_code -ne 0) { return '' }
    return $result.text.Trim()
}

# Runs one real commit. The hook's output (stdout and stderr) is captured
# and kept for the leak check.
function Invoke-Commit {
    param([Parameter(Mandatory = $true)][string]$Repository, [Parameter(Mandatory = $true)][string[]]$Arguments)

    $before = Get-Head -Repository $Repository
    $result = Invoke-TestGit -Repository $Repository -Arguments (@('commit') + $Arguments) -AllowFailure
    $observedOutputs.Add($result.text)
    $after = Get-Head -Repository $Repository
    return [pscustomobject]@{ exit_code = $result.exit_code; text = $result.text; head_before = $before; head_after = $after; committed = ($before -cne $after) }
}

function Write-TestFile {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)

    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) { $null = New-Item -ItemType Directory -Path $directory }
    [IO.File]::WriteAllBytes($Path, $utf8.GetBytes($Text))
}

function Add-TestFile {
    param([Parameter(Mandatory = $true)][string]$Repository, [Parameter(Mandatory = $true)][string]$RelativePath, [Parameter(Mandatory = $true)][string]$Text)

    Write-TestFile -Path (Join-Path $Repository $RelativePath) -Text $Text
    $null = Invoke-TestGit -Repository $Repository -Arguments @('add', '--', $RelativePath)
}

function Initialize-TestRepository {
    param([string]$Parent = $testRoot, [switch]$WithInitialCommit)

    $script:counter++
    $path = Join-Path $Parent ('repo-' + $script:counter)
    $null = New-Item -ItemType Directory -Path $path
    $null = Invoke-TestGit -Repository $path -Arguments @('-c', 'init.defaultBranch=master', 'init', '-q')
    $null = Invoke-TestGit -Repository $path -Arguments @('config', 'user.name', 'SUMI Guard Test')
    $null = Invoke-TestGit -Repository $path -Arguments @('config', 'user.email', 'test@example.invalid')
    $null = Invoke-TestGit -Repository $path -Arguments @('config', 'core.autocrlf', 'false')
    if ($WithInitialCommit) {
        Add-TestFile -Repository $path -RelativePath 'README.md' -Text "# test`n"
        $null = Invoke-TestGit -Repository $path -Arguments @('commit', '-q', '--no-verify', '-m', 'initial')
    }
    return $path
}

# A copy of the Secret Scanner with the layout the tool expects
# (tools\ next to src\SumiGuard.SecretScanner\). Returns the tool path.
function Initialize-ScannerKit {
    param([Parameter(Mandatory = $true)][string]$Root)

    $moduleTarget = Join-Path (Join-Path $Root 'src') 'SumiGuard.SecretScanner'
    $toolsTarget = Join-Path $Root 'tools'
    $null = New-Item -ItemType Directory -Path $moduleTarget -Force
    $null = New-Item -ItemType Directory -Path $toolsTarget -Force
    foreach ($file in (Get-ChildItem -LiteralPath $scannerModuleDirectory -File)) {
        Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $moduleTarget $file.Name)
    }
    $scanner = Join-Path $toolsTarget 'Invoke-SumiGuardSecretScanner.ps1'
    Copy-Item -LiteralPath $scannerToolPath -Destination $scanner
    return $scanner
}

function Watch-Result {
    param([Parameter(Mandatory = $true)]$Result)

    $observedOutputs.Add(($Result | ConvertTo-Json -Depth 5 -Compress))
    $observedOutputs.Add(((Format-SumiGuardGitHookReport -Result $Result) -join "`n"))
    return $Result
}

function Install-TestHook {
    param([Parameter(Mandatory = $true)][string]$Repository, [string]$Scanner = $script:kitScanner, [string]$PowerShell = $hostExecutable, [switch]$AcceptSharedHooks)

    return Watch-Result -Result (Install-SumiGuardGitHook -RepositoryPath $Repository -ScannerPath $Scanner -PowerShellPath $PowerShell -AcceptSharedHooks:$AcceptSharedHooks)
}

function Get-TestStatus {
    param([Parameter(Mandatory = $true)][string]$Repository)

    return Watch-Result -Result (Get-SumiGuardGitHookStatus -RepositoryPath $Repository)
}

function Uninstall-TestHook {
    param([Parameter(Mandatory = $true)][string]$Repository, [switch]$AcceptSharedHooks)

    return Watch-Result -Result (Uninstall-SumiGuardGitHook -RepositoryPath $Repository -AcceptSharedHooks:$AcceptSharedHooks)
}

function Get-HookPath {
    param([Parameter(Mandatory = $true)][string]$Repository)

    return Join-Path (Join-Path (Join-Path $Repository '.git') 'hooks') 'pre-commit'
}

function Get-FileSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)

    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Invoke-Tool {
    param([Parameter(Mandatory = $true)][string[]]$Arguments, [string]$WorkingDirectory = $testRoot)

    $all = @('-NoProfile', '-NonInteractive', '-File', $toolPath) + $Arguments
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    Push-Location -LiteralPath $WorkingDirectory
    try {
        $output = & $hostExecutable @all 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        Pop-Location
        $ErrorActionPreference = $previous
    }
    $text = (@($output) | ForEach-Object { [string]$_ }) -join "`n"
    $observedOutputs.Add($text)
    return [pscustomobject]@{ exit_code = $code; text = $text }
}

function Get-TemporaryLeftover {
    param([Parameter(Mandatory = $true)][string]$Directory)

    if (-not (Test-Path -LiteralPath $Directory)) { return 0 }
    return @(Get-ChildItem -LiteralPath $Directory -Force -File | Where-Object { $_.Name -like '.pre-commit.sumi-guard-*' }).Count
}

# ---------------------------------------------------------------------------

try {
    $null = New-Item -ItemType Directory -Path $testRoot
    foreach ($name in @('GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'GIT_INDEX_FILE', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_OBJECT_DIRECTORY', 'PSExecutionPolicyPreference')) {
        $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    $globalConfig = Join-Path $testRoot 'global-gitconfig'
    [IO.File]::WriteAllBytes($globalConfig, (New-Object byte[] 0))
    Write-TestEnvironment -Name 'GIT_CONFIG_GLOBAL' -Value $globalConfig
    Write-TestEnvironment -Name 'GIT_CONFIG_NOSYSTEM' -Value '1'
    foreach ($name in @('GIT_INDEX_FILE', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_OBJECT_DIRECTORY', 'PSExecutionPolicyPreference')) {
        Write-TestEnvironment -Name $name -Value $null
    }

    $gitExecutable = [string](@(Get-Command -Name git -CommandType Application -ErrorAction Stop | Select-Object -First 1)[0].Source)
    Import-Module -Name $setupManifest -Force -ErrorAction Stop
    $script:kitScanner = Initialize-ScannerKit -Root (Join-Path $testRoot 'kit')

    $secretA = Get-SyntheticSecret -Parts @('gh', 'p_') -Length 36
    $secretB = Get-SyntheticSecret -Parts @('sk', '-ant-', 'api03-') -Length 93
    $secretC = Get-SyntheticSecret -Parts @('gl', 'pat-') -Length 20
    $secretD = Get-SyntheticSecret -Parts @('h', 'f_') -Length 34

    Invoke-TestCase -Name '01_install_writes_the_exact_hook' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $result = Install-TestHook -Repository $repo
        Assert-Test ($result.outcome -ceq 'INSTALLED' -and $result.exit_code -eq 0 -and $result.state -ceq 'INSTALLED') ('Install gave ' + $result.outcome)
        [byte[]]$bytes = [IO.File]::ReadAllBytes((Get-HookPath -Repository $repo))
        $text = $utf8.GetString($bytes)
        Assert-Test ($text.StartsWith("#!/bin/sh`n")) 'Hook does not start with #!/bin/sh and LF'
        Assert-Test (-not ($bytes[0] -eq 0xEF)) 'Hook carries a BOM'
        Assert-Test (@($bytes | Where-Object { $_ -eq 13 }).Count -eq 0) 'Hook has CR characters'
        Assert-Test ($text.Contains('-NoProfile -NonInteractive') -and -not $text.Contains('ExecutionPolicy')) 'Hook flags are not as specified'
        $expected = Get-SumiGuardPreCommitHookText -ScannerPath $script:kitScanner -PowerShellPath $hostExecutable
        Assert-Test ([string]::Equals($expected, $text, [StringComparison]::Ordinal)) 'Hook text is not the generated text'
        Assert-Test ((Get-TemporaryLeftover -Directory (Split-Path -Parent (Get-HookPath -Repository $repo))) -eq 0) 'A temporary file was left behind'
        [ordered]@{ outcome = $result.outcome; bytes = $bytes.Length }
    }

    Invoke-TestCase -Name '02_install_again_is_idempotent' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo
        $hook = Get-HookPath -Repository $repo
        $hash = Get-FileSha256 -Path $hook
        $written = (Get-Item -LiteralPath $hook).LastWriteTimeUtc
        $again = Install-TestHook -Repository $repo
        Assert-Test ($again.outcome -ceq 'ALREADY_INSTALLED' -and $again.exit_code -eq 0) ('Second install gave ' + $again.outcome)
        Assert-Test ((Get-FileSha256 -Path $hook) -ceq $hash -and (Get-Item -LiteralPath $hook).LastWriteTimeUtc -eq $written) 'Second install rewrote the hook'
        [ordered]@{ outcome = $again.outcome }
    }

    Invoke-TestCase -Name '03_status_states' -Body {
        $states = [ordered]@{}
        $repo = Initialize-TestRepository -WithInitialCommit
        $states['fresh'] = (Get-TestStatus -Repository $repo).state
        $null = Install-TestHook -Repository $repo
        $states['installed'] = (Get-TestStatus -Repository $repo).state

        $modified = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $modified
        [IO.File]::AppendAllText((Get-HookPath -Repository $modified), "# local edit`n", $utf8)
        $states['modified'] = (Get-TestStatus -Repository $modified).state

        $foreign = Initialize-TestRepository -WithInitialCommit
        Write-TestFile -Path (Get-HookPath -Repository $foreign) -Text "#!/bin/sh`necho other hook`nexit 0`n"
        $states['foreign'] = (Get-TestStatus -Repository $foreign).state

        $marked = Initialize-TestRepository -WithInitialCommit
        Write-TestFile -Path (Get-HookPath -Repository $marked) -Text "#!/bin/sh`n# sumi-guard-managed-hook: pre-commit`nexit 0`n"
        $states['marker_only'] = (Get-TestStatus -Repository $marked).state

        $kit = Join-Path $testRoot 'kit-broken'
        $scanner = Initialize-ScannerKit -Root $kit
        $broken = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $broken -Scanner $scanner
        Remove-Item -LiteralPath $scanner -Force
        $brokenStatus = Get-TestStatus -Repository $broken
        $states['scanner_removed'] = $brokenStatus.state

        Assert-Test ($states['fresh'] -ceq 'NOT_INSTALLED') ('Fresh repository: ' + $states['fresh'])
        Assert-Test ($states['installed'] -ceq 'INSTALLED') ('Installed: ' + $states['installed'])
        Assert-Test ($states['modified'] -ceq 'MODIFIED') ('Edited hook: ' + $states['modified'])
        Assert-Test ($states['foreign'] -ceq 'CONFLICT') ('Foreign hook: ' + $states['foreign'])
        Assert-Test ($states['marker_only'] -ceq 'MODIFIED') ('Marker without our content: ' + $states['marker_only'])
        Assert-Test ($states['scanner_removed'] -ceq 'BROKEN' -and @($brokenStatus.reasons) -contains 'SCANNER_MISSING') ('Scanner removed: ' + $states['scanner_removed'])
        $states
    }

    Invoke-TestCase -Name '04_05_06_safe_commit_passes_secret_commit_is_stopped' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo
        Add-TestFile -Repository $repo -RelativePath 'src/app.txt' -Text "hello`n"
        $safe = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'safe')
        Assert-Test ($safe.exit_code -eq 0 -and $safe.committed) ('Safe commit: exit ' + $safe.exit_code)

        Add-TestFile -Repository $repo -RelativePath 'src/key.txt' -Text ("first`ntoken=" + $secretA + "`n")
        $blocked = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'secret')
        Assert-Test ($blocked.exit_code -ne 0) 'Secret commit exited 0'
        Assert-Test (-not $blocked.committed -and $blocked.head_after -ceq $blocked.head_before) 'HEAD moved on a blocked commit'
        Assert-Test ($blocked.text.Contains('src/key.txt:2') -and $blocked.text.Contains('SG-SEC-008')) 'Hook output did not name file, line and rule'
        Assert-Test ($blocked.text.Contains('BLOCK')) 'Hook output did not say BLOCK'
        $staged = Invoke-TestGit -Repository $repo -Arguments @('diff', '--cached', '--name-only')
        Assert-Test ($staged.text.Contains('src/key.txt')) 'The staged file was lost after the blocked commit'
        [ordered]@{ safe_exit = $safe.exit_code; blocked_exit = $blocked.exit_code; head_unchanged = $true }
    }

    Invoke-TestCase -Name '07_scanner_error_and_unexpected_codes_stop_the_commit' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo
        $big = Join-Path $repo 'big.txt'
        [IO.File]::WriteAllBytes($big, (New-Object byte[] 10485761))
        $null = Invoke-TestGit -Repository $repo -Arguments @('add', '--', 'big.txt')
        $errorCommit = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'big')
        Assert-Test ($errorCommit.exit_code -ne 0 -and -not $errorCommit.committed) 'A scanner ERROR let the commit through'
        Assert-Test ($errorCommit.text.Contains('ERROR')) 'Hook output did not say ERROR'

        # Stand-in scanners: the hook needs exit 0 and the PASS line together.
        $codes = [ordered]@{}
        $stubs = [ordered]@{
            'exit0_with_pass_line' = "Write-Output 'SUMI Guard Secret Scanner: PASS'`nexit 0`n"
            'exit0_silent' = "exit 0`n"
            'exit1_with_pass_line' = "Write-Output 'SUMI Guard Secret Scanner: PASS'`nexit 1`n"
            'exit3' = "exit 3`n"
            'exit7' = "exit 7`n"
            'exit255' = "exit 255`n"
        }
        foreach ($name in @($stubs.Keys)) {
            $stub = Join-Path $testRoot ('stub-scanner-' + $name + '.ps1')
            Write-TestFile -Path $stub -Text $stubs[$name]
            $stubRepo = Initialize-TestRepository -WithInitialCommit
            $null = Install-TestHook -Repository $stubRepo -Scanner $stub
            Add-TestFile -Repository $stubRepo -RelativePath 'x.txt' -Text "x`n"
            $commit = Invoke-Commit -Repository $stubRepo -Arguments @('-q', '-m', 'x')
            $codes[$name] = $commit.committed
        }
        Assert-Test ($codes['exit0_with_pass_line'] -eq $true) 'Exit 0 with the PASS line did not let the commit through'
        foreach ($name in @('exit0_silent', 'exit1_with_pass_line', 'exit3', 'exit7', 'exit255')) {
            Assert-Test ($codes[$name] -eq $false) ('Stand-in scanner ' + $name + ' let the commit through')
        }
        [ordered]@{ error_exit = $errorCommit.exit_code; committed_by_exit_code = $codes }
    }

    Invoke-TestCase -Name '08_missing_scanner_or_powershell_stops_the_commit' -Body {
        $kit = Join-Path $testRoot 'kit-removed'
        $scanner = Initialize-ScannerKit -Root $kit
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo -Scanner $scanner
        Remove-Item -LiteralPath $scanner -Force
        Add-TestFile -Repository $repo -RelativePath 'a.txt' -Text "clean`n"
        $noScanner = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'a')
        Assert-Test ($noScanner.exit_code -ne 0 -and -not $noScanner.committed) 'A missing scanner let a clean commit through'
        Assert-Test ($noScanner.text.Contains('Secret Scanner was not found')) 'No message for the missing scanner'

        $fakeDirectory = Join-Path $testRoot 'fake-powershell'
        $fakePowerShell = Join-Path $fakeDirectory 'powershell.exe'
        Write-TestFile -Path $fakePowerShell -Text ''
        $repo2 = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo2 -PowerShell $fakePowerShell
        Add-TestFile -Repository $repo2 -RelativePath 'b.txt' -Text "clean`n"
        $notRunnable = Invoke-Commit -Repository $repo2 -Arguments @('-q', '-m', 'b')
        Assert-Test ($notRunnable.exit_code -ne 0 -and -not $notRunnable.committed) 'A PowerShell that cannot start let the commit through'

        # An execution policy that refuses the scanner: process scope, this
        # commit only. PowerShell exits 1 without the scanner having run.
        $policyRepo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $policyRepo
        Add-TestFile -Repository $policyRepo -RelativePath 'p.txt' -Text "clean`n"
        Write-TestEnvironment -Name 'PSExecutionPolicyPreference' -Value 'Restricted'
        try {
            $restricted = Invoke-Commit -Repository $policyRepo -Arguments @('-q', '-m', 'p')
        }
        finally {
            Write-TestEnvironment -Name 'PSExecutionPolicyPreference' -Value $null
        }
        Assert-Test ($restricted.exit_code -ne 0 -and -not $restricted.committed) 'A scanner refused by the execution policy let the commit through'
        Assert-Test ($restricted.text.Contains('did not finish as expected')) 'Execution policy refusal was reported as something else'

        Remove-Item -LiteralPath $fakePowerShell -Force
        $status = Get-TestStatus -Repository $repo2
        Assert-Test ($status.state -ceq 'BROKEN' -and @($status.reasons) -contains 'POWERSHELL_MISSING') ('Missing PowerShell status: ' + $status.state)
        $missing = Invoke-Commit -Repository $repo2 -Arguments @('-q', '-m', 'b')
        Assert-Test ($missing.exit_code -ne 0 -and -not $missing.committed) 'A missing PowerShell let the commit through'
        [ordered]@{ missing_scanner = $noScanner.exit_code; unstartable_powershell = $notRunnable.exit_code; execution_policy_restricted = $restricted.exit_code; missing_powershell = $missing.exit_code }
    }

    Invoke-TestCase -Name '09_commit_all_scans_the_index_git_builds' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo
        Add-TestFile -Repository $repo -RelativePath 'app.txt' -Text "v1`n"
        $null = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'v1')
        Write-TestFile -Path (Join-Path $repo 'app.txt') -Text ("v2`nkey=" + $secretB + "`n")
        $blocked = Invoke-Commit -Repository $repo -Arguments @('-a', '-q', '-m', 'v2')
        Assert-Test ($blocked.exit_code -ne 0 -and -not $blocked.committed) 'git commit -a with an unstaged secret was not stopped'
        Assert-Test (Test-Path -LiteralPath (Join-Path (Join-Path $repo '.git') 'index')) 'The real index is gone'
        $staged = Invoke-TestGit -Repository $repo -Arguments @('diff', '--cached', '--name-only')
        Assert-Test (-not $staged.text.Contains('app.txt')) 'git commit -a left its change staged after the stop'
        [ordered]@{ exit = $blocked.exit_code }
    }

    Invoke-TestCase -Name '10_commit_with_paths_scans_only_what_is_committed' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo
        Add-TestFile -Repository $repo -RelativePath 'a.txt' -Text "a1`n"
        Add-TestFile -Repository $repo -RelativePath 'c.txt' -Text "c1`n"
        $null = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'seed')

        Write-TestFile -Path (Join-Path $repo 'a.txt') -Text ("a2`nkey=" + $secretC + "`n")
        $blocked = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'a', '--', 'a.txt')
        Assert-Test ($blocked.exit_code -ne 0 -and -not $blocked.committed) 'git commit <path> with a secret was not stopped'

        # The normal index holds a staged secret in b.txt; committing only
        # c.txt must not include it and must not be stopped by it.
        Write-TestFile -Path (Join-Path $repo 'a.txt') -Text "a1`n"
        Add-TestFile -Repository $repo -RelativePath 'b.txt' -Text ("key=" + $secretC + "`n")
        Write-TestFile -Path (Join-Path $repo 'c.txt') -Text "c2`n"
        $onlyC = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'c', '--', 'c.txt')
        Assert-Test ($onlyC.exit_code -eq 0 -and $onlyC.committed) ('git commit c.txt was stopped by a file it does not commit (exit ' + $onlyC.exit_code + ')')
        $names = (Invoke-TestGit -Repository $repo -Arguments @('show', '--name-only', '--format=', 'HEAD')).text.Trim()
        Assert-Test ($names -ceq 'c.txt') ('The commit contained: ' + $names)
        $staged = (Invoke-TestGit -Repository $repo -Arguments @('diff', '--cached', '--name-only')).text
        Assert-Test ($staged.Contains('b.txt')) 'The staged b.txt was lost'

        $all = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'b')
        Assert-Test ($all.exit_code -ne 0 -and -not $all.committed) 'Committing the staged secret was not stopped'
        [ordered]@{ path_secret = $blocked.exit_code; other_path = $onlyC.exit_code; staged_secret = $all.exit_code }
    }

    Invoke-TestCase -Name '11_amend_is_scanned' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo
        Add-TestFile -Repository $repo -RelativePath 'x.txt' -Text "x`n"
        $null = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'x')
        Add-TestFile -Repository $repo -RelativePath 'y.txt' -Text ("key=" + $secretD + "`n")
        $amend = Invoke-Commit -Repository $repo -Arguments @('--amend', '--no-edit', '-q')
        Assert-Test ($amend.exit_code -ne 0 -and -not $amend.committed) 'git commit --amend with a staged secret was not stopped'
        Remove-Item -LiteralPath (Join-Path $repo 'y.txt') -Force
        $null = Invoke-TestGit -Repository $repo -Arguments @('rm', '-q', '--cached', '--', 'y.txt')
        Add-TestFile -Repository $repo -RelativePath 'z.txt' -Text "z`n"
        $clean = Invoke-Commit -Repository $repo -Arguments @('--amend', '--no-edit', '-q')
        Assert-Test ($clean.exit_code -eq 0 -and $clean.committed) 'A clean amend was stopped'
        [ordered]@{ secret_amend = $amend.exit_code; clean_amend = $clean.exit_code }
    }

    Invoke-TestCase -Name '12_partially_staged_file' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo
        Add-TestFile -Repository $repo -RelativePath 'p.txt' -Text "line 1`nline 2`n"
        $null = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'p')

        $stagedVersion = Join-Path $testRoot ('staged-' + $script:counter + '.txt')
        Write-TestFile -Path $stagedVersion -Text ("line 1`nkey=" + $secretA + "`nline 2`n")
        $hash = (Invoke-TestGit -Repository $repo -Arguments @('hash-object', '-w', '--', $stagedVersion)).text.Trim()
        $null = Invoke-TestGit -Repository $repo -Arguments @('update-index', '--cacheinfo', ('100644,' + $hash + ',p.txt'))
        Write-TestFile -Path (Join-Path $repo 'p.txt') -Text "line 1`nline 2`nline 3`n"
        $blocked = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'staged secret')
        Assert-Test ($blocked.exit_code -ne 0 -and -not $blocked.committed) 'A secret only in the staged hunk was not stopped'

        $cleanVersion = Join-Path $testRoot ('clean-' + $script:counter + '.txt')
        Write-TestFile -Path $cleanVersion -Text "line 0`nline 1`nline 2`n"
        $hash2 = (Invoke-TestGit -Repository $repo -Arguments @('hash-object', '-w', '--', $cleanVersion)).text.Trim()
        $null = Invoke-TestGit -Repository $repo -Arguments @('update-index', '--cacheinfo', ('100644,' + $hash2 + ',p.txt'))
        Write-TestFile -Path (Join-Path $repo 'p.txt') -Text ("line 0`nline 1`nline 2`nkey=" + $secretA + "`n")
        $passed = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'clean hunk')
        Assert-Test ($passed.exit_code -eq 0 -and $passed.committed) 'A secret only in the unstaged hunk stopped the commit'
        [ordered]@{ staged_hunk = $blocked.exit_code; unstaged_hunk = $passed.exit_code }
    }

    Invoke-TestCase -Name '13_initial_commit' -Body {
        $repo = Initialize-TestRepository
        $null = Install-TestHook -Repository $repo
        Add-TestFile -Repository $repo -RelativePath 'main.py' -Text ("TOKEN = '" + $secretB + "'`n")
        $blocked = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'first')
        Assert-Test ($blocked.exit_code -ne 0 -and (Get-Head -Repository $repo) -ceq '') 'The first commit with a secret was created'
        Write-TestFile -Path (Join-Path $repo 'main.py') -Text "print('hi')`n"
        $null = Invoke-TestGit -Repository $repo -Arguments @('add', '--', 'main.py')
        $clean = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'first')
        Assert-Test ($clean.exit_code -eq 0 -and (Get-Head -Repository $repo) -cne '') 'A clean first commit was stopped'
        [ordered]@{ secret = $blocked.exit_code; clean = $clean.exit_code }
    }

    Invoke-TestCase -Name '14_15_existing_hook_is_never_overwritten' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $hook = Get-HookPath -Repository $repo
        Write-TestFile -Path $hook -Text "#!/bin/sh`n# someone else's hook`nexit 0`n"
        $hash = Get-FileSha256 -Path $hook
        $install = Install-TestHook -Repository $repo
        Assert-Test ($install.outcome -ceq 'REFUSED' -and $install.exit_code -eq 1 -and @($install.reasons) -contains 'EXISTING_HOOK_NOT_OURS') ('Install over a foreign hook gave ' + $install.outcome)
        $uninstall = Uninstall-TestHook -Repository $repo
        Assert-Test ($uninstall.outcome -ceq 'REFUSED') ('Uninstall of a foreign hook gave ' + $uninstall.outcome)
        Assert-Test ((Get-FileSha256 -Path $hook) -ceq $hash) 'The foreign hook was changed'
        Assert-Test ((Get-TemporaryLeftover -Directory (Split-Path -Parent $hook)) -eq 0) 'A temporary file was left behind'
        [ordered]@{ install = $install.outcome; uninstall = $uninstall.outcome; content_kept = $true }
    }

    Invoke-TestCase -Name '16_uninstall_removes_only_our_hook' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo
        $removed = Uninstall-TestHook -Repository $repo
        Assert-Test ($removed.outcome -ceq 'REMOVED' -and $removed.state -ceq 'NOT_INSTALLED') ('Uninstall gave ' + $removed.outcome)
        Assert-Test (-not (Test-Path -LiteralPath (Get-HookPath -Repository $repo))) 'The hook file is still there'
        $again = Uninstall-TestHook -Repository $repo
        Assert-Test ($again.outcome -ceq 'NOTHING_TO_REMOVE' -and $again.exit_code -eq 0) ('Second uninstall gave ' + $again.outcome)
        Add-TestFile -Repository $repo -RelativePath 'k.txt' -Text "plain`n"
        $commit = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'after uninstall')
        Assert-Test ($commit.exit_code -eq 0 -and $commit.committed) 'Commit after uninstall failed'

        $kit = Join-Path $testRoot 'kit-uninstall-broken'
        $scanner = Initialize-ScannerKit -Root $kit
        $broken = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $broken -Scanner $scanner
        Remove-Item -LiteralPath $scanner -Force
        $brokenRemoved = Uninstall-TestHook -Repository $broken
        Assert-Test ($brokenRemoved.outcome -ceq 'REMOVED') ('Uninstall of a BROKEN own hook gave ' + $brokenRemoved.outcome)
        [ordered]@{ first = $removed.outcome; second = $again.outcome; broken = $brokenRemoved.outcome }
    }

    Invoke-TestCase -Name '17_modified_hook_is_not_removed_or_replaced' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo
        $hook = Get-HookPath -Repository $repo
        $text = $utf8.GetString([IO.File]::ReadAllBytes($hook))
        Write-TestFile -Path $hook -Text ($text.Replace('exit 1', 'exit 0'))
        $hash = Get-FileSha256 -Path $hook
        $uninstall = Uninstall-TestHook -Repository $repo
        $install = Install-TestHook -Repository $repo
        Assert-Test ($uninstall.outcome -ceq 'REFUSED' -and $uninstall.state -ceq 'MODIFIED') ('Uninstall of an edited hook gave ' + $uninstall.outcome)
        Assert-Test ($install.outcome -ceq 'REFUSED' -and $install.state -ceq 'MODIFIED') ('Install over an edited hook gave ' + $install.outcome)
        Assert-Test ((Get-FileSha256 -Path $hook) -ceq $hash) 'The edited hook was changed'
        [ordered]@{ uninstall = $uninstall.outcome; install = $install.outcome }
    }

    Invoke-TestCase -Name '18_core_hooks_path' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $custom = Join-Path (Join-Path $repo '.git') 'custom-hooks'
        $null = New-Item -ItemType Directory -Path $custom
        $null = Invoke-TestGit -Repository $repo -Arguments @('config', 'core.hooksPath', $custom.Replace('\', '/'))
        $result = Install-TestHook -Repository $repo
        Assert-Test ($result.outcome -ceq 'INSTALLED') ('Install with core.hooksPath inside .git gave ' + $result.outcome)
        Assert-Test (Test-Path -LiteralPath (Join-Path $custom 'pre-commit')) 'The hook was not written to core.hooksPath'
        Assert-Test (-not (Test-Path -LiteralPath (Get-HookPath -Repository $repo))) 'The hook was written to .git/hooks instead'
        Add-TestFile -Repository $repo -RelativePath 's.txt' -Text ("key=" + $secretA + "`n")
        $blocked = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 's')
        Assert-Test ($blocked.exit_code -ne 0 -and -not $blocked.committed) 'Hook in core.hooksPath did not stop the commit'

        $relative = Initialize-TestRepository -WithInitialCommit
        $null = New-Item -ItemType Directory -Path (Join-Path $relative 'githooks')
        $null = Invoke-TestGit -Repository $relative -Arguments @('config', 'core.hooksPath', 'githooks')
        $refused = Install-TestHook -Repository $relative
        Assert-Test ($refused.outcome -ceq 'REFUSED' -and @($refused.reasons) -contains 'HOOKS_DIRECTORY_IN_WORKING_TREE') ('Relative hooksPath in the work tree gave ' + $refused.outcome)
        $accepted = Install-TestHook -Repository $relative -AcceptSharedHooks
        Assert-Test ($accepted.outcome -ceq 'INSTALLED' -and (Test-Path -LiteralPath (Join-Path (Join-Path $relative 'githooks') 'pre-commit'))) 'Relative hooksPath install with approval failed'
        Add-TestFile -Repository $relative -RelativePath 's.txt' -Text ("key=" + $secretA + "`n")
        $blocked2 = Invoke-Commit -Repository $relative -Arguments @('-q', '-m', 's')
        Assert-Test ($blocked2.exit_code -ne 0 -and -not $blocked2.committed) 'Hook in a relative core.hooksPath did not stop the commit'

        $missingDirectory = Initialize-TestRepository -WithInitialCommit
        $null = Invoke-TestGit -Repository $missingDirectory -Arguments @('config', 'core.hooksPath', (Join-Path (Join-Path $missingDirectory '.git') 'not-there').Replace('\', '/'))
        $missing = Install-TestHook -Repository $missingDirectory
        Assert-Test ($missing.outcome -ceq 'REFUSED' -and @($missing.reasons) -contains 'HOOKS_DIRECTORY_MISSING') ('Missing hooksPath directory gave ' + $missing.outcome)
        [ordered]@{ inside_git_dir = $result.outcome; relative = $refused.outcome; relative_approved = $accepted.outcome; missing = $missing.outcome }
    }

    Invoke-TestCase -Name '19_shared_hooks_are_refused' -Body {
        $outcomes = [ordered]@{}
        $main = Initialize-TestRepository -WithInitialCommit
        $linked = Join-Path $testRoot ('linked-' + $script:counter)
        $null = Invoke-TestGit -Repository $main -Arguments @('worktree', 'add', '-q', '-b', 'side', $linked)
        $fromMain = Install-TestHook -Repository $main
        $fromLinked = Install-TestHook -Repository $linked
        Assert-Test ($fromMain.outcome -ceq 'REFUSED' -and @($fromMain.reasons) -contains 'SHARED_WITH_OTHER_WORKTREES') ('Install with two worktrees gave ' + $fromMain.outcome)
        Assert-Test ($fromLinked.outcome -ceq 'REFUSED') ('Install from a linked worktree gave ' + $fromLinked.outcome)
        Assert-Test (-not (Test-Path -LiteralPath (Get-HookPath -Repository $main))) 'A refused install wrote a hook'
        $approved = Install-TestHook -Repository $linked -AcceptSharedHooks
        Assert-Test ($approved.outcome -ceq 'INSTALLED' -and (Test-Path -LiteralPath (Get-HookPath -Repository $main))) 'Approved install from a linked worktree did not use the shared hooks directory'
        Add-TestFile -Repository $main -RelativePath 's.txt' -Text ("key=" + $secretC + "`n")
        $sharedBlock = Invoke-Commit -Repository $main -Arguments @('-q', '-m', 's')
        Assert-Test ($sharedBlock.exit_code -ne 0 -and -not $sharedBlock.committed) 'The shared hook did not stop a commit in the main worktree'
        $outcomes['worktrees'] = $fromMain.outcome
        $outcomes['worktrees_approved'] = $approved.outcome

        $outside = Join-Path $testRoot 'shared-hooks-outside'
        $null = New-Item -ItemType Directory -Path $outside
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Invoke-TestGit -Repository $repo -Arguments @('config', 'core.hooksPath', $outside.Replace('\', '/'))
        $outsideRefused = Install-TestHook -Repository $repo
        Assert-Test ($outsideRefused.outcome -ceq 'REFUSED' -and @($outsideRefused.reasons) -contains 'HOOKS_DIRECTORY_OUTSIDE_REPOSITORY') ('hooksPath outside the repository gave ' + $outsideRefused.outcome)
        Assert-Test (@(Get-ChildItem -LiteralPath $outside -Force).Count -eq 0) 'A refused install wrote into the shared directory'
        $outcomes['outside_repository'] = $outsideRefused.outcome

        $globalHooks = Join-Path $testRoot 'global-hooks'
        $null = New-Item -ItemType Directory -Path $globalHooks
        $repo2 = Initialize-TestRepository -WithInitialCommit
        $null = Invoke-TestGit -Repository $repo2 -Arguments @('config', '--file', $globalConfig, 'core.hooksPath', $globalHooks.Replace('\', '/'))
        try {
            $globalRefused = Install-TestHook -Repository $repo2 -AcceptSharedHooks
        }
        finally {
            [IO.File]::WriteAllBytes($globalConfig, (New-Object byte[] 0))
        }
        Assert-Test ($globalRefused.outcome -ceq 'REFUSED' -and @($globalRefused.reasons) -contains 'HOOKS_PATH_FROM_GLOBAL_CONFIG') ('Global hooksPath with approval gave ' + $globalRefused.outcome)
        Assert-Test (@(Get-ChildItem -LiteralPath $globalHooks -Force).Count -eq 0) 'A refused install wrote into the global hooks directory'
        $outcomes['global_config'] = $globalRefused.outcome

        $junctionRepo = Initialize-TestRepository -WithInitialCommit
        $junctionTarget = Join-Path $testRoot ('junction-target-' + $script:counter)
        $null = New-Item -ItemType Directory -Path $junctionTarget
        $hooksDirectory = Join-Path (Join-Path $junctionRepo '.git') 'hooks'
        Remove-Item -LiteralPath $hooksDirectory -Recurse -Force
        $null = New-Item -ItemType Junction -Path $hooksDirectory -Target $junctionTarget
        $junctionRefused = Install-TestHook -Repository $junctionRepo -AcceptSharedHooks
        Assert-Test ($junctionRefused.outcome -ceq 'REFUSED' -and @($junctionRefused.reasons) -contains 'HOOKS_DIRECTORY_IS_LINK') ('Junction hooks directory gave ' + $junctionRefused.outcome)
        Assert-Test (@(Get-ChildItem -LiteralPath $junctionTarget -Force).Count -eq 0) 'A refused install wrote through the junction'
        $outcomes['junction'] = $junctionRefused.outcome
        $outcomes
    }

    Invoke-TestCase -Name '20_japanese_and_space_paths' -Body {
        # "Japanese repo folder" and "scanner place" with spaces, from code points.
        $repoParentName = [string]::new([char[]]@([char]0x65E5, [char]0x672C, [char]0x8A9E, [char]0x0020, [char]0x30EA, [char]0x30DD))
        $kitName = [string]::new([char[]]@([char]0x30B9, [char]0x30AD, [char]0x30E3, [char]0x30CA, [char]0x0020, [char]0x7F6E, [char]0x304D, [char]0x5834))
        $parent = Join-Path $testRoot $repoParentName
        $null = New-Item -ItemType Directory -Path $parent
        $scanner = Initialize-ScannerKit -Root (Join-Path $testRoot $kitName)
        $repo = Initialize-TestRepository -Parent $parent -WithInitialCommit
        $install = Install-TestHook -Repository $repo -Scanner $scanner
        Assert-Test ($install.outcome -ceq 'INSTALLED') ('Install under a Japanese path gave ' + $install.outcome)
        $fileName = [string]::new([char[]]@([char]0x8A2D, [char]0x5B9A, [char]0x0020, [char]0x9375)) + '.txt'
        Add-TestFile -Repository $repo -RelativePath $fileName -Text ("key=" + $secretD + "`n")
        $blocked = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'jp')
        Assert-Test ($blocked.exit_code -ne 0 -and -not $blocked.committed) 'Secret commit under a Japanese path was not stopped'
        Assert-Test ($blocked.text.Contains('SG-SEC-003')) 'Hook under a Japanese path did not report the rule'
        Write-TestFile -Path (Join-Path $repo $fileName) -Text "plain`n"
        $null = Invoke-TestGit -Repository $repo -Arguments @('add', '--', $fileName)
        $clean = Invoke-Commit -Repository $repo -Arguments @('-q', '-m', 'jp clean')
        Assert-Test ($clean.exit_code -eq 0 -and $clean.committed) 'Clean commit under a Japanese path was stopped'
        $status = Get-TestStatus -Repository $repo
        Assert-Test ($status.state -ceq 'INSTALLED') ('Status under a Japanese path: ' + $status.state)
        [ordered]@{ install = $install.outcome; secret = $blocked.exit_code; clean = $clean.exit_code }
    }

    Invoke-TestCase -Name 'cli_requires_repository_path_and_reports_exit_codes' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $noPath = Invoke-Tool -Arguments @('-Action', 'Install') -WorkingDirectory $repo
        Assert-Test ($noPath.exit_code -ne 0) 'The tool ran without -RepositoryPath'
        Assert-Test (-not (Test-Path -LiteralPath (Get-HookPath -Repository $repo))) 'The tool installed into the current folder without -RepositoryPath'

        $status0 = Invoke-Tool -Arguments @('-Action', 'Status', '-RepositoryPath', $repo, '-OutputFormat', 'Json')
        $install = Invoke-Tool -Arguments @('-Action', 'Install', '-RepositoryPath', $repo, '-ScannerPath', $script:kitScanner, '-PowerShellPath', $hostExecutable)
        $status1 = Invoke-Tool -Arguments @('-Action', 'Status', '-RepositoryPath', $repo, '-OutputFormat', 'Json')
        $uninstall = Invoke-Tool -Arguments @('-Action', 'Uninstall', '-RepositoryPath', $repo)
        $notRepo = Invoke-Tool -Arguments @('-Action', 'Status', '-RepositoryPath', (Join-Path $testRoot 'no-such-folder'))
        Assert-Test ($status0.exit_code -eq 1 -and ($status0.text | ConvertFrom-Json).state -ceq 'NOT_INSTALLED') ('Status before install: exit ' + $status0.exit_code)
        Assert-Test ($install.exit_code -eq 0) ('Install: exit ' + $install.exit_code)
        Assert-Test ($status1.exit_code -eq 0 -and ($status1.text | ConvertFrom-Json).state -ceq 'INSTALLED') ('Status after install: exit ' + $status1.exit_code)
        Assert-Test ($uninstall.exit_code -eq 0) ('Uninstall: exit ' + $uninstall.exit_code)
        Assert-Test ($notRepo.exit_code -eq 2) ('Status of a missing folder: exit ' + $notRepo.exit_code)
        [ordered]@{ no_path = $noPath.exit_code; status_before = $status0.exit_code; install = $install.exit_code; status_after = $status1.exit_code; uninstall = $uninstall.exit_code; missing_folder = $notRepo.exit_code }
    }

    Invoke-TestCase -Name '22_no_verify_bypasses_the_hook' -Body {
        # A known limit, recorded as one: Git skips every pre-commit hook here.
        $repo = Initialize-TestRepository -WithInitialCommit
        $null = Install-TestHook -Repository $repo
        Add-TestFile -Repository $repo -RelativePath 'bypass.txt' -Text ("key=" + $secretB + "`n")
        $bypass = Invoke-Commit -Repository $repo -Arguments @('--no-verify', '-q', '-m', 'bypass')
        Assert-Test ($bypass.exit_code -eq 0 -and $bypass.committed) 'git commit --no-verify did not bypass the hook (the documented limit changed)'
        [ordered]@{ bypassed = $true }
    }

    Invoke-TestCase -Name '21_no_secret_value_in_any_output' -Body {
        $leaks = 0
        foreach ($text in $observedOutputs) {
            foreach ($secret in $secrets) {
                if ($secret.Length -ge 16 -and $text.Contains($secret)) { $leaks++ }
            }
        }
        Assert-Test ($observedOutputs.Count -gt 40) ('Only ' + $observedOutputs.Count + ' outputs were observed')
        Assert-Test ($leaks -eq 0) ('A secret value appeared in ' + $leaks + ' output checks')
        [ordered]@{ outputs_checked = $observedOutputs.Count; secret_values = $secrets.Count; leaks = $leaks }
    }
}
catch {
    $ownAssertion = $_.Exception.GetType() -eq [InvalidOperationException]
    $message = if ($ownAssertion) { $_.Exception.Message } else { '<withheld> ' + $_.Exception.GetType().FullName }
    $failures.Add('setup: ' + $message + ' (line ' + $_.InvocationInfo.ScriptLineNumber + ')')
}
finally {
    foreach ($name in @($savedEnvironment.Keys)) { Write-TestEnvironment -Name $name -Value $savedEnvironment[$name] }
    if (Test-Path -LiteralPath $testRoot) {
        $resolvedForDelete = [IO.Path]::GetFullPath($testRoot)
        if ($resolvedForDelete.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and
            (Split-Path -Leaf $resolvedForDelete) -like 'sumi-guard-git-hook-tests-*') {
            # Junctions are removed as links first, so the delete never walks into a target.
            Get-ChildItem -LiteralPath $resolvedForDelete -Recurse -Force -Directory -ErrorAction SilentlyContinue |
                Where-Object { ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 } |
                ForEach-Object { [IO.Directory]::Delete($_.FullName) }
            Remove-Item -LiteralPath $resolvedForDelete -Recurse -Force
        }
    }
}

$passedCount = @($results | Where-Object { $_.passed }).Count
$summary = [pscustomobject][ordered]@{
    success = ($failures.Count -eq 0 -and $results.Count -gt 0)
    powershell_version = $PSVersionTable.PSVersion.ToString()
    hook_powershell = (Split-Path -Leaf $hostExecutable)
    test_count = $results.Count
    passed_count = $passedCount
    failed_cases = $failures.ToArray()
    results = $results.ToArray()
    real_secrets_used = $false
    git_config_changed_outside_test_folder = $false
    test_root_cleaned = -not (Test-Path -LiteralPath $testRoot)
}
$summary | ConvertTo-Json -Depth 8
if (-not $summary.success) { exit 1 }
