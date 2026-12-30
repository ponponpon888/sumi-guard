[CmdletBinding()]
param()

# Tests for SumiGuard.SecretScanner and tools/Invoke-SumiGuardSecretScanner.ps1.
#
# Every repository is a disposable folder under %TEMP%. No real secret is used:
# each secret-shaped value is assembled at run time from split prefixes and a
# fixed-seed random body, so this file holds no string that matches a rule.
# Git runs with GIT_CONFIG_GLOBAL pointed at an empty file and
# GIT_CONFIG_NOSYSTEM=1 for this process only, so the operator's Git
# configuration is neither read nor changed.
#
# This file is ASCII on purpose (Windows PowerShell 5.1 and BOM-less files);
# Japanese file names are built from code points.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$manifest = Join-Path (Join-Path (Join-Path $projectRoot 'src') 'SumiGuard.SecretScanner') 'SumiGuard.SecretScanner.psd1'
$toolPath = Join-Path (Join-Path $projectRoot 'tools') 'Invoke-SumiGuardSecretScanner.ps1'
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempRoot ('sumi-guard-secret-scanner-tests-' + [Guid]::NewGuid().ToString('N'))))
$utf8 = New-Object System.Text.UTF8Encoding($false)
$hostExecutable = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$random = New-Object System.Random(20261124)
$alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWZabcdefghijkmnopqrstuvwz0123456789'
$secrets = New-Object System.Collections.Generic.List[string]
$observedOutputs = New-Object System.Collections.Generic.List[string]
$results = New-Object System.Collections.Generic.List[object]
$failures = New-Object System.Collections.Generic.List[string]
$gitExecutable = $null
$savedEnvironment = @{}
$repoCounter = 0

# ---------------------------------------------------------------------------
# Synthetic values.

function Get-RandomText {
    param([Parameter(Mandatory = $true)][int]$Length, [string]$Characters = $alphabet)

    $builder = New-Object System.Text.StringBuilder
    for ($index = 0; $index -lt $Length; $index++) {
        $null = $builder.Append($Characters[$random.Next(0, $Characters.Length)])
    }
    return $builder.ToString()
}

function Get-SyntheticSecret {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string[]]$Parts, [Parameter(Mandatory = $true)][int]$Length)

    $body = Get-RandomText -Length $Length
    $value = (-join $Parts) + $body
    $secrets.Add($value)
    $secrets.Add($body)
    return $value
}

function ConvertTo-Base64Url {
    param([Parameter(Mandatory = $true)][string]$Text)

    return [Convert]::ToBase64String($utf8.GetBytes($Text)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-SyntheticJwt {
    param([Parameter(Mandatory = $true)][string]$Role, [string]$Issuer = 'supabase', [switch]$Secret)

    $header = ConvertTo-Base64Url -Text '{"alg":"HS256","typ":"JWT"}'
    $payload = ConvertTo-Base64Url -Text ('{"iss":"' + $Issuer + '","ref":"' + (Get-RandomText -Length 20).ToLowerInvariant() + '","role":"' + $Role + '","iat":1700000000,"exp":2000000000}')
    $signature = Get-RandomText -Length 43
    $token = $header + '.' + $payload + '.' + $signature
    if ($Secret) { $secrets.Add($token); $secrets.Add($signature) }
    return $token
}

function Get-SyntheticPrivateKeyText {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('-----BEGIN ' + 'RSA PRIVATE' + ' KEY-----')
    for ($index = 0; $index -lt 4; $index++) {
        $line = Get-RandomText -Length 64 -Characters 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
        $secrets.Add($line)
        $lines.Add($line)
    }
    $lines.Add('-----END ' + 'RSA PRIVATE' + ' KEY-----')
    return ($lines -join "`n")
}

# ---------------------------------------------------------------------------
# Harness.

function Assert-Test {
    param([Parameter(Mandatory = $true)][bool]$Condition, [Parameter(Mandatory = $true)][string]$Message)

    if (-not $Condition) { throw [InvalidOperationException]::new($Message) }
}

# PowerShell 7 passes $null to SetEnvironmentVariable as an empty string, which
# leaves GIT_DIR="" behind and breaks git. A missing value is removed instead.
function Write-TestEnvironment {
    param([Parameter(Mandatory = $true)][string]$Name, [AllowNull()][string]$Value)

    if ([string]::IsNullOrEmpty($Value)) {
        Remove-Item -LiteralPath ('Env:' + $Name) -ErrorAction SilentlyContinue
    }
    else {
        Set-Item -LiteralPath ('Env:' + $Name) -Value $Value
    }
}

function Invoke-TestCase {
    param([Parameter(Mandatory = $true)][string]$Name, [Parameter(Mandatory = $true)][scriptblock]$Body)

    try {
        $evidence = & $Body
        $results.Add([pscustomobject][ordered]@{ name = $Name; passed = $true; evidence = $evidence })
    }
    catch {
        # Assertion messages are this script's own fixed text. Any other
        # exception reports its type only: its message can carry a path.
        $ownAssertion = $_.Exception.GetType() -eq [InvalidOperationException]
        $message = if ($ownAssertion) { $_.Exception.Message } else { '<withheld> ' + $_.Exception.GetType().FullName }
        $results.Add([pscustomobject][ordered]@{ name = $Name; passed = $false; evidence = $message; line = $_.InvocationInfo.ScriptLineNumber })
        $failures.Add($Name + ': ' + $message)
    }
}

function Watch-Result {
    param([Parameter(Mandatory = $true)]$Result)

    $observedOutputs.Add(($Result | ConvertTo-Json -Depth 8 -Compress))
    $observedOutputs.Add(((Format-SumiGuardSecretScanReport -Result $Result) -join "`n"))
    return $Result
}

function Invoke-Scan {
    param([Parameter(Mandatory = $true)][string]$Repository, [long]$MaxFileBytes = 10485760, [string]$GitPath = 'git')

    return Watch-Result -Result (Invoke-SumiGuardSecretScan -RepositoryPath $Repository -MaxFileBytes $MaxFileBytes -GitPath $GitPath)
}

function Invoke-TestGit {
    param(
        [Parameter(Mandatory = $true)][string]$Repository,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [switch]$AllowFailure
    )

    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $gitExecutable -C $Repository @Arguments 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    if ($code -ne 0 -and -not $AllowFailure) {
        throw [InvalidOperationException]::new('git ' + $Arguments[0] + ' failed in test setup with exit ' + $code)
    }
    return [pscustomobject]@{ exit_code = $code; text = ((@($output) | ForEach-Object { [string]$_ }) -join "`n") }
}

function Initialize-TestRepository {
    param([switch]$WithInitialCommit)

    $script:repoCounter++
    $path = Join-Path $testRoot ('repo-' + $script:repoCounter)
    $null = New-Item -ItemType Directory -Path $path
    $null = Invoke-TestGit -Repository $path -Arguments @('-c', 'init.defaultBranch=master', 'init', '-q')
    $null = Invoke-TestGit -Repository $path -Arguments @('config', 'user.name', 'SUMI Guard Test')
    $null = Invoke-TestGit -Repository $path -Arguments @('config', 'user.email', 'test@example.invalid')
    $null = Invoke-TestGit -Repository $path -Arguments @('config', 'core.autocrlf', 'false')
    if ($WithInitialCommit) {
        Write-TestFile -Repository $path -RelativePath 'README.md' -Text "# test`n"
        $null = Invoke-TestGit -Repository $path -Arguments @('add', '--', 'README.md')
        $null = Invoke-TestGit -Repository $path -Arguments @('commit', '-q', '-m', 'initial')
    }
    return $path
}

function Write-TestFile {
    param(
        [Parameter(Mandatory = $true)][string]$Repository,
        [Parameter(Mandatory = $true)][string]$RelativePath,
        [string]$Text = $null,
        [byte[]]$Bytes = $null
    )

    $full = Join-Path $Repository $RelativePath
    $directory = Split-Path -Parent $full
    if (-not (Test-Path -LiteralPath $directory)) { $null = New-Item -ItemType Directory -Path $directory }
    if ($null -eq $Bytes) { $Bytes = $utf8.GetBytes($Text) }
    [IO.File]::WriteAllBytes($full, $Bytes)
}

function Add-TestFile {
    param([Parameter(Mandatory = $true)][string]$Repository, [Parameter(Mandatory = $true)][string]$RelativePath, [Parameter(Mandatory = $true)][string]$Text)

    Write-TestFile -Repository $Repository -RelativePath $RelativePath -Text $Text
    $null = Invoke-TestGit -Repository $Repository -Arguments @('add', '--', $RelativePath)
}

function Get-RuleIdList {
    param([Parameter(Mandatory = $true)]$Result)

    return @($Result.findings | ForEach-Object { $_.rule_id } | Sort-Object)
}

function Invoke-Tool {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)

    $all = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $toolPath) + $Arguments
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $hostExecutable @all 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    $text = (@($output) | ForEach-Object { [string]$_ }) -join "`n"
    $observedOutputs.Add($text)
    return [pscustomobject]@{ exit_code = $code; text = $text }
}

# ---------------------------------------------------------------------------

try {
    $null = New-Item -ItemType Directory -Path $testRoot
    foreach ($name in @('GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM', 'GIT_INDEX_FILE', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_OBJECT_DIRECTORY')) {
        $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    $emptyConfig = Join-Path $testRoot 'empty-gitconfig'
    [IO.File]::WriteAllBytes($emptyConfig, (New-Object byte[] 0))
    Write-TestEnvironment -Name 'GIT_CONFIG_GLOBAL' -Value $emptyConfig
    Write-TestEnvironment -Name 'GIT_CONFIG_NOSYSTEM' -Value '1'
    foreach ($name in @('GIT_INDEX_FILE', 'GIT_DIR', 'GIT_WORK_TREE', 'GIT_OBJECT_DIRECTORY')) {
        Write-TestEnvironment -Name $name -Value $null
    }

    $gitCommand = @(Get-Command -Name git -CommandType Application -ErrorAction Stop | Select-Object -First 1)
    $gitExecutable = [string]$gitCommand[0].Source
    Import-Module -Name $manifest -Force -ErrorAction Stop

    # Synthetic secrets, one per rule.
    $openAiProject = Get-SyntheticSecret -Parts @('sk', '-proj-') -Length 64
    $openAiLegacy = Get-SyntheticSecret -Parts @('sk', '-') -Length 20
    $openAiLegacy = $openAiLegacy + 'T3Blbk' + 'FJ' + (Get-RandomText -Length 20)
    $secrets.Add($openAiLegacy)
    $anthropic = (Get-SyntheticSecret -Parts @('sk', '-ant-', 'api03-') -Length 93) + 'AA'
    $secrets.Add($anthropic)
    $huggingFace = Get-SyntheticSecret -Parts @('h', 'f_') -Length 34
    $serviceRoleJwt = Get-SyntheticJwt -Role 'service_role' -Secret
    $supabaseSecret = Get-SyntheticSecret -Parts @('sb', '_secret_') -Length 32
    $stripeLive = Get-SyntheticSecret -Parts @('sk', '_live_') -Length 32
    $stripeTest = Get-SyntheticSecret -Parts @('sk', '_test_') -Length 32
    $stripeRestricted = Get-SyntheticSecret -Parts @('rk', '_live_') -Length 32
    $stripeWebhook = Get-SyntheticSecret -Parts @('wh', 'sec_') -Length 32
    $gitLab = Get-SyntheticSecret -Parts @('gl', 'pat-') -Length 20
    $gitHubClassic = Get-SyntheticSecret -Parts @('gh', 'p_') -Length 36
    $gitHubFine = Get-SyntheticSecret -Parts @('github', '_pat_') -Length 82
    $privateKey = Get-SyntheticPrivateKeyText
    $plainSecretValue = Get-SyntheticSecret -Parts @('') -Length 40

    # Public by design.
    $anonJwt = Get-SyntheticJwt -Role 'anon'
    $demoServiceJwt = Get-SyntheticJwt -Role 'service_role' -Issuer 'supabase-demo'
    $stripePublishable = 'pk' + '_live_' + (Get-RandomText -Length 32)
    $stripePublishableTest = 'pk' + '_test_' + (Get-RandomText -Length 32)
    $supabasePublishable = 'sb' + '_publishable_' + (Get-RandomText -Length 32)

    Invoke-TestCase -Name 'messages_decode_as_utf8' -Body {
        $path = Join-Path (Split-Path -Parent $manifest) 'SumiGuard.SecretScanner.messages.json'
        [byte[]]$bytes = [IO.File]::ReadAllBytes($path)
        Assert-Test (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB)) 'messages.json carries a BOM'
        $strict = New-Object System.Text.UTF8Encoding($false, $true)
        $null = $strict.GetString($bytes) | ConvertFrom-Json
        $fake = [pscustomobject]@{ status = 'BLOCK'; finding_count = 1; errors = @(); counts = $null
            findings = @([pscustomobject]@{ path = 'a.txt'; line = 1; rule_id = 'SG-SEC-002'; kind = 'ANTHROPIC_API_KEY'; remediation = 'KEY'; scanned_as = 'TEXT' }) }
        $lines = Format-SumiGuardSecretScanReport -Result $fake
        # U+79D8 U+5BC6 is the start of the Japanese word for "secret".
        $secretWord = [string]::new([char[]]@([char]0x79D8, [char]0x5BC6))
        Assert-Test ((@($lines) -join "`n").Contains($secretWord)) 'Japanese text was not decoded'
        Assert-Test (-not ((@($lines) -join "`n").Contains('[kind_'))) 'A message key is missing'
        [ordered]@{ lines = @($lines).Count }
    }

    Invoke-TestCase -Name 'each_rule_detects_its_synthetic_value' -Body {
        $cases = @(
            @{ value = $openAiProject; rule = 'SG-SEC-001' },
            @{ value = $openAiLegacy; rule = 'SG-SEC-001' },
            @{ value = $anthropic; rule = 'SG-SEC-002' },
            @{ value = $huggingFace; rule = 'SG-SEC-003' },
            @{ value = $serviceRoleJwt; rule = 'SG-SEC-004' },
            @{ value = $supabaseSecret; rule = 'SG-SEC-005' },
            @{ value = $stripeLive; rule = 'SG-SEC-006' },
            @{ value = $stripeTest; rule = 'SG-SEC-006' },
            @{ value = $stripeRestricted; rule = 'SG-SEC-006' },
            @{ value = $stripeWebhook; rule = 'SG-SEC-006' },
            @{ value = $gitLab; rule = 'SG-SEC-007' },
            @{ value = $gitHubClassic; rule = 'SG-SEC-008' },
            @{ value = $gitHubFine; rule = 'SG-SEC-008' },
            @{ value = $privateKey; rule = 'SG-SEC-009' }
        )
        $index = 0
        foreach ($case in $cases) {
            $index++
            $text = "const config = {`n  key: '" + $case.value + "',`n};`n"
            $found = @(Find-SumiGuardSecretInText -Text $text -Path 'src/config.js')
            $observedOutputs.Add(($found | ConvertTo-Json -Depth 4 -Compress))
            Assert-Test ($found.Count -eq 1) ('Case ' + $index + ' (' + $case.rule + ') gave ' + $found.Count + ' findings')
            Assert-Test ($found[0].rule_id -ceq $case.rule) ('Case ' + $index + ' gave ' + $found[0].rule_id)
            Assert-Test ($found[0].line -eq 2) ('Case ' + $index + ' reported line ' + $found[0].line)
        }
        [ordered]@{ cases = $cases.Count }
    }

    Invoke-TestCase -Name 'public_keys_and_placeholders_are_not_detected' -Body {
        $lines = @(
            ('stripe.publishable = "' + $stripePublishable + '"'),
            ('stripe.publishableTest = "' + $stripePublishableTest + '"'),
            ('supabase.publishable = "' + $supabasePublishable + '"'),
            ('supabase.anon = "' + $anonJwt + '"'),
            ('supabase.localDemoServiceRole = "' + $demoServiceJwt + '"'),
            ('-----BEGIN ' + 'PUBLIC KEY-----'),
            ('-----BEGIN ' + 'RSA PRIVATE' + ' KEY-----'),
            '...',
            ('-----END ' + 'RSA PRIVATE' + ' KEY-----'),
            ('OPENAI = "' + 'sk' + '-proj-' + 'your-project-key-goes-here-0123456789abcdefghij' + '"'),
            ('STRIPE = "' + 'sk' + '_live_' + ('x' * 32) + '"'),
            ('GITHUB = "' + 'gh' + 'p_' + ('0' * 36) + '"'),
            ('HF = "' + 'h' + 'f_' + 'EXAMPLEexampleEXAMPLEexample123456' + '"'),
            'Anthropic keys start with the sk-ant- prefix; GitLab tokens start with glpat-.'
        )
        $text = ($lines -join "`n") + "`n"
        $found = @(Find-SumiGuardSecretInText -Text $text -Path 'docs/keys.md')
        Assert-Test ($found.Count -eq 0) ('Public keys or placeholders gave ' + $found.Count + ' findings: ' + ((@($found) | ForEach-Object { $_.rule_id + '@' + $_.line }) -join ','))
        [ordered]@{ lines_checked = $lines.Count }
    }

    Invoke-TestCase -Name 'safe_staged_file_passes' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo -RelativePath 'src/app.ps1' -Text "Write-Output 'hello'`n`$key = `$env:OPENAI_API_KEY`n"
        $result = Invoke-Scan -Repository $repo
        Assert-Test ($result.status -ceq 'PASS' -and $result.exit_code -eq 0) ('Safe file gave ' + $result.status)
        Assert-Test ($result.base -ceq 'HEAD') ('Base was ' + $result.base)
        Assert-Test ($result.counts.files_scanned -eq 1) ('Scanned ' + $result.counts.files_scanned)
        [ordered]@{ status = $result.status }
    }

    Invoke-TestCase -Name 'staged_secret_blocks_with_file_and_line' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo -RelativePath 'src/client.ts' -Text ("import x from 'y';`n`nconst key = '" + $anthropic + "';`n")
        $result = Invoke-Scan -Repository $repo
        Assert-Test ($result.status -ceq 'BLOCK' -and $result.exit_code -eq 1) ('Secret gave ' + $result.status)
        Assert-Test ($result.finding_count -eq 1) ('Findings: ' + $result.finding_count)
        $finding = $result.findings[0]
        Assert-Test ($finding.path -ceq 'src/client.ts' -and $finding.line -eq 3 -and $finding.rule_id -ceq 'SG-SEC-002') (
            'Finding was ' + $finding.path + ':' + $finding.line + ' ' + $finding.rule_id)
        [ordered]@{ status = $result.status; line = $finding.line }
    }

    Invoke-TestCase -Name 'env_example_with_real_values_blocks' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $text = "NEXT_PUBLIC_SUPABASE_URL=https://abc.supabase.co`nSUPABASE_SERVICE_ROLE_KEY=" + $serviceRoleJwt + "`nPAYMENT_SECRET=" + $plainSecretValue + "`n"
        Add-TestFile -Repository $repo -RelativePath '.env.example' -Text $text
        $result = Invoke-Scan -Repository $repo
        $rules = Get-RuleIdList -Result $result
        Assert-Test ($result.status -ceq 'BLOCK') ('.env.example with secrets gave ' + $result.status)
        Assert-Test ($rules -contains 'SG-SEC-004') 'service_role key in .env.example not found'
        Assert-Test ($rules -contains 'SG-SEC-011') 'Secret value in .env.example not found'
        Assert-Test (-not ($rules -contains 'SG-SEC-010')) '.env.example was blocked by its name'
        [ordered]@{ rules = $rules }
    }

    Invoke-TestCase -Name 'env_example_with_placeholders_passes' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $text = "# Copy to .env.local and fill in.`nOPENAI_API_KEY=your-openai-key`nSUPABASE_SERVICE_ROLE_KEY=`nSTRIPE_SECRET_KEY=<stripe-secret-key>`nDATABASE_URL=`${DATABASE_URL}`nNEXT_PUBLIC_SUPABASE_ANON_KEY=" + $anonJwt + "`nNEXT_PUBLIC_STRIPE_KEY=" + $stripePublishable + "`n"
        Add-TestFile -Repository $repo -RelativePath '.env.example' -Text $text
        $result = Invoke-Scan -Repository $repo
        Assert-Test ($result.status -ceq 'PASS') ('Placeholder .env.example gave ' + $result.status + ' ' + ((Get-RuleIdList -Result $result) -join ','))
        [ordered]@{ status = $result.status }
    }

    Invoke-TestCase -Name 'env_and_key_files_block_by_name' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo -RelativePath '.env' -Text "DEBUG=1`n"
        Add-TestFile -Repository $repo -RelativePath 'config/.env.production' -Text "LOG_LEVEL=info`n"
        Add-TestFile -Repository $repo -RelativePath 'keys/id_ed25519' -Text "not a key`n"
        Add-TestFile -Repository $repo -RelativePath 'keys/client.p12' -Text "binary`n"
        Add-TestFile -Repository $repo -RelativePath 'keys/id_ed25519.pub' -Text "ssh-ed25519 AAAA test`n"
        $result = Invoke-Scan -Repository $repo
        $byPath = @{}
        foreach ($finding in $result.findings) { $byPath[$finding.path] = $finding.rule_id }
        Assert-Test ($result.status -ceq 'BLOCK') ('Secret files gave ' + $result.status)
        Assert-Test ($byPath['.env'] -ceq 'SG-SEC-010' -and $byPath['config/.env.production'] -ceq 'SG-SEC-010') '.env files not blocked by name'
        Assert-Test ($byPath['keys/id_ed25519'] -ceq 'SG-SEC-012' -and $byPath['keys/client.p12'] -ceq 'SG-SEC-012') 'Key files not blocked by name'
        Assert-Test (-not $byPath.ContainsKey('keys/id_ed25519.pub')) 'A public key file was blocked'
        [ordered]@{ findings = $result.finding_count }
    }

    Invoke-TestCase -Name 'index_is_scanned_not_working_tree' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo -RelativePath 'a.txt' -Text ("token=" + $gitHubClassic + "`n")
        Write-TestFile -Repository $repo -RelativePath 'a.txt' -Text "clean now`n"
        $staged = Invoke-Scan -Repository $repo
        Assert-Test ($staged.status -ceq 'BLOCK') ('Secret only in the index gave ' + $staged.status)

        $repo2 = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo2 -RelativePath 'b.txt' -Text "clean`n"
        Write-TestFile -Repository $repo2 -RelativePath 'b.txt' -Text ("token=" + $gitHubClassic + "`n")
        Write-TestFile -Repository $repo2 -RelativePath 'untracked.txt' -Text ("token=" + $gitLab + "`n")
        $working = Invoke-Scan -Repository $repo2
        Assert-Test ($working.status -ceq 'PASS') ('Secret only in the working tree gave ' + $working.status)
        [ordered]@{ index_secret = $staged.status; working_tree_secret = $working.status }
    }

    Invoke-TestCase -Name 'partially_staged_file_uses_staged_version' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo -RelativePath 'p.txt' -Text "line 1`nline 2`n"
        $null = Invoke-TestGit -Repository $repo -Arguments @('commit', '-q', '-m', 'p')
        # What "git add -p" leaves behind: the index holds one hunk, the working
        # tree holds both. Built with plumbing so no interactive step is needed.
        $stagedVersion = Join-Path $testRoot ('staged-' + $script:repoCounter + '.txt')
        [IO.File]::WriteAllBytes($stagedVersion, $utf8.GetBytes("line 1`nkey=" + $huggingFace + "`nline 2`n"))
        $hash = (Invoke-TestGit -Repository $repo -Arguments @('hash-object', '-w', '--', $stagedVersion)).text.Trim()
        $null = Invoke-TestGit -Repository $repo -Arguments @('update-index', '--cacheinfo', ('100644,' + $hash + ',p.txt'))
        Write-TestFile -Repository $repo -RelativePath 'p.txt' -Text ("line 1`nkey=" + $huggingFace + "`nline 2`nline 3`n")
        $result = Invoke-Scan -Repository $repo
        Assert-Test ($result.status -ceq 'BLOCK' -and $result.findings[0].line -eq 2) ('Partially staged secret gave ' + $result.status)

        # And the reverse: the secret is in the unstaged hunk only.
        $repo2 = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo2 -RelativePath 'q.txt' -Text "line 1`nline 2`n"
        $null = Invoke-TestGit -Repository $repo2 -Arguments @('commit', '-q', '-m', 'q')
        $cleanVersion = Join-Path $testRoot ('clean-' + $script:repoCounter + '.txt')
        [IO.File]::WriteAllBytes($cleanVersion, $utf8.GetBytes("line 0`nline 1`nline 2`n"))
        $hash2 = (Invoke-TestGit -Repository $repo2 -Arguments @('hash-object', '-w', '--', $cleanVersion)).text.Trim()
        $null = Invoke-TestGit -Repository $repo2 -Arguments @('update-index', '--cacheinfo', ('100644,' + $hash2 + ',q.txt'))
        Write-TestFile -Repository $repo2 -RelativePath 'q.txt' -Text ("line 0`nline 1`nline 2`nkey=" + $huggingFace + "`n")
        $result2 = Invoke-Scan -Repository $repo2
        Assert-Test ($result2.status -ceq 'PASS') ('Unstaged secret hunk gave ' + $result2.status)
        [ordered]@{ staged_hunk = $result.status; unstaged_hunk = $result2.status }
    }

    Invoke-TestCase -Name 'renamed_and_deleted_files' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo -RelativePath 'old.txt' -Text ("k=" + $stripeLive + "`n")
        Add-TestFile -Repository $repo -RelativePath 'gone.txt' -Text ("k=" + $stripeRestricted + "`n")
        Add-TestFile -Repository $repo -RelativePath 'safe-old.txt' -Text "nothing here`n"
        $null = Invoke-TestGit -Repository $repo -Arguments @('commit', '-q', '-m', 'seed')
        $null = Invoke-TestGit -Repository $repo -Arguments @('mv', 'old.txt', 'new name.txt')
        $null = Invoke-TestGit -Repository $repo -Arguments @('mv', 'safe-old.txt', 'safe-new.txt')
        $null = Invoke-TestGit -Repository $repo -Arguments @('rm', '-q', 'gone.txt')
        $result = Invoke-Scan -Repository $repo
        Assert-Test ($result.status -ceq 'BLOCK') ('Rename with secret gave ' + $result.status)
        Assert-Test ($result.finding_count -eq 1 -and $result.findings[0].path -ceq 'new name.txt') 'Renamed file not reported under its new name'
        Assert-Test ($result.counts.deleted_not_scanned -eq 1) ('Deleted count ' + $result.counts.deleted_not_scanned)

        $repo2 = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo2 -RelativePath 'del.txt' -Text ("k=" + $stripeLive + "`n")
        $null = Invoke-TestGit -Repository $repo2 -Arguments @('commit', '-q', '-m', 'seed')
        $null = Invoke-TestGit -Repository $repo2 -Arguments @('rm', '-q', 'del.txt')
        $deleted = Invoke-Scan -Repository $repo2
        Assert-Test ($deleted.status -ceq 'PASS') ('Deleting a secret file gave ' + $deleted.status)
        [ordered]@{ rename = $result.status; delete_only = $deleted.status }
    }

    Invoke-TestCase -Name 'japanese_and_space_file_names' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        # "settings folder/config file.txt" in Japanese, with spaces.
        $folder = [string]::new([char[]]@([char]0x8A2D, [char]0x5B9A, [char]0x0020, [char]0x30D5, [char]0x30A9, [char]0x30EB, [char]0x30C0))
        $file = [string]::new([char[]]@([char]0x9375, [char]0x0020, [char]0x30E1, [char]0x30E2)) + '.txt'
        $relative = $folder + '/' + $file
        Add-TestFile -Repository $repo -RelativePath $relative -Text ("first`nsecond`nk=" + $gitLab + "`n")
        $result = Invoke-Scan -Repository $repo
        Assert-Test ($result.status -ceq 'BLOCK') ('Japanese file name gave ' + $result.status)
        Assert-Test ($result.findings[0].path -ceq $relative -and $result.findings[0].line -eq 3) 'Japanese path or line was not reported exactly'
        $report = (Format-SumiGuardSecretScanReport -Result $result) -join "`n"
        Assert-Test ($report.Contains($relative + ':3')) 'Report does not name the Japanese path'
        [ordered]@{ status = $result.status }
    }

    Invoke-TestCase -Name 'initial_commit' -Body {
        $repo = Initialize-TestRepository
        Add-TestFile -Repository $repo -RelativePath 'main.py' -Text ("TOKEN = '" + $openAiProject + "'`n")
        $result = Invoke-Scan -Repository $repo
        Assert-Test ($result.status -ceq 'BLOCK' -and $result.base -ceq 'EMPTY_TREE') ('Initial commit with secret gave ' + $result.status + ' base ' + $result.base)

        $repo2 = Initialize-TestRepository
        Add-TestFile -Repository $repo2 -RelativePath 'main.py' -Text "print('hi')`n"
        $clean = Invoke-Scan -Repository $repo2
        Assert-Test ($clean.status -ceq 'PASS' -and $clean.base -ceq 'EMPTY_TREE') ('Clean initial commit gave ' + $clean.status)

        $repo3 = Initialize-TestRepository
        $empty = Invoke-Scan -Repository $repo3
        Assert-Test ($empty.status -ceq 'PASS' -and $empty.counts.entries -eq 0) ('Empty initial index gave ' + $empty.status)
        [ordered]@{ secret = $result.status; clean = $clean.status; empty = $empty.status }
    }

    Invoke-TestCase -Name 'multiple_secrets_in_multiple_files' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $text = "a=" + $openAiProject + "`nb=1`nc=" + $supabaseSecret + "`nd=" + $gitHubFine + "`n"
        Add-TestFile -Repository $repo -RelativePath 'one.txt' -Text $text
        Add-TestFile -Repository $repo -RelativePath 'two/key.pem' -Text ($privateKey + "`n")
        $result = Invoke-Scan -Repository $repo
        Assert-Test ($result.status -ceq 'BLOCK' -and $result.finding_count -eq 4) ('Multiple secrets gave ' + $result.status + ' with ' + $result.finding_count)
        $where = @($result.findings | ForEach-Object { $_.path + ':' + $_.line + ':' + $_.rule_id })
        foreach ($expected in @('one.txt:1:SG-SEC-001', 'one.txt:3:SG-SEC-005', 'one.txt:4:SG-SEC-008', 'two/key.pem:1:SG-SEC-009')) {
            Assert-Test ($where -contains $expected) ('Missing finding ' + $expected)
        }
        [ordered]@{ findings = $where }
    }

    Invoke-TestCase -Name 'utf8_bom_utf16_and_binary' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        $bom = [byte[]]@(0xEF, 0xBB, 0xBF) + $utf8.GetBytes("first`nk=" + $stripeTest + "`n")
        Write-TestFile -Repository $repo -RelativePath 'bom.txt' -Bytes $bom
        $utf16 = [byte[]]@(0xFF, 0xFE) + [Text.Encoding]::Unicode.GetBytes("x`ny`nk=" + $stripeWebhook + "`n")
        Write-TestFile -Repository $repo -RelativePath 'utf16.txt' -Bytes $utf16
        $binary = [byte[]]@(0, 1, 2, 3, 0, 255) + $utf8.GetBytes($gitHubClassic) + [byte[]]@(0, 0, 9)
        Write-TestFile -Repository $repo -RelativePath 'blob.bin' -Bytes $binary
        $null = Invoke-TestGit -Repository $repo -Arguments @('add', '--', 'bom.txt', 'utf16.txt', 'blob.bin')
        $result = Invoke-Scan -Repository $repo
        $where = @($result.findings | ForEach-Object { $_.path + ':' + $_.line + ':' + $_.scanned_as })
        Assert-Test ($where -contains 'bom.txt:2:TEXT') 'Secret after a UTF-8 BOM not found on line 2'
        Assert-Test ($where -contains 'utf16.txt:3:TEXT') 'Secret in UTF-16 not found on line 3'
        Assert-Test (@($where | Where-Object { $_ -like 'blob.bin:*:BYTES' }).Count -eq 1) 'Secret inside binary not found'
        Assert-Test ($result.counts.scanned_as_bytes -eq 1) ('Bytes count ' + $result.counts.scanned_as_bytes)

        $repo2 = Initialize-TestRepository -WithInitialCommit
        Write-TestFile -Repository $repo2 -RelativePath 'image.bin' -Bytes ([byte[]]@(137, 80, 78, 71, 0, 0, 0, 13, 1, 2, 3, 4))
        $null = Invoke-TestGit -Repository $repo2 -Arguments @('add', '--', 'image.bin')
        $clean = Invoke-Scan -Repository $repo2
        Assert-Test ($clean.status -ceq 'PASS') ('Harmless binary gave ' + $clean.status)
        [ordered]@{ findings = $where }
    }

    Invoke-TestCase -Name 'file_over_limit_is_error_not_pass' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo -RelativePath 'big.txt' -Text (('a' * 2047) + "`n")
        $result = Invoke-Scan -Repository $repo -MaxFileBytes 1024
        Assert-Test ($result.status -ceq 'ERROR' -and $result.exit_code -eq 2) ('Oversized file gave ' + $result.status)
        Assert-Test ($result.errors[0].code -ceq 'FILE_TOO_LARGE' -and $result.errors[0].path -ceq 'big.txt') 'FILE_TOO_LARGE not reported for big.txt'
        $atLimit = Invoke-Scan -Repository $repo -MaxFileBytes 2048
        Assert-Test ($atLimit.status -ceq 'PASS') ('File at the limit gave ' + $atLimit.status)
        [ordered]@{ over = $result.status; at_limit = $atLimit.status }
    }

    Invoke-TestCase -Name 'git_failures_are_error_never_pass' -Body {
        $codes = [ordered]@{}

        $notRepo = Join-Path $testRoot 'not-a-repo'
        $null = New-Item -ItemType Directory -Path $notRepo
        $r = Invoke-Scan -Repository $notRepo
        Assert-Test ($r.status -ceq 'ERROR' -and $r.errors[0].code -ceq 'NOT_A_GIT_WORK_TREE') ('Non-repository gave ' + $r.status)
        $codes['not_a_repo'] = $r.errors[0].code

        $r = Invoke-Scan -Repository (Join-Path $testRoot 'missing-folder')
        Assert-Test ($r.status -ceq 'ERROR' -and $r.errors[0].code -ceq 'REPOSITORY_NOT_FOUND') ('Missing folder gave ' + $r.status)
        $codes['missing_folder'] = $r.errors[0].code

        $repo = Initialize-TestRepository -WithInitialCommit
        $r = Invoke-Scan -Repository $repo -GitPath (Join-Path $testRoot 'no-such-git.exe')
        Assert-Test ($r.status -ceq 'ERROR' -and $r.errors[0].code -ceq 'GIT_NOT_FOUND') ('Missing git gave ' + $r.status)
        $codes['missing_git'] = $r.errors[0].code

        $fakeGit = Join-Path $testRoot 'failing-git.cmd'
        [IO.File]::WriteAllBytes($fakeGit, $utf8.GetBytes("@echo off`r`nexit /b 128`r`n"))
        $r = Invoke-Scan -Repository $repo -GitPath $fakeGit
        Assert-Test ($r.status -ceq 'ERROR') ('Failing git gave ' + $r.status)
        $codes['failing_git'] = $r.errors[0].code

        $corrupt = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $corrupt -RelativePath 'x.txt' -Text "x`n"
        [IO.File]::WriteAllBytes((Join-Path (Join-Path $corrupt '.git') 'index'), $utf8.GetBytes('not an index file at all'))
        $r = Invoke-Scan -Repository $corrupt
        Assert-Test ($r.status -ceq 'ERROR') ('Corrupt index gave ' + $r.status)
        $codes['corrupt_index'] = $r.errors[0].code

        $badHead = Initialize-TestRepository -WithInitialCommit
        [IO.File]::WriteAllBytes((Join-Path (Join-Path $badHead '.git') 'HEAD'), $utf8.GetBytes(('f' * 40) + "`n"))
        $r = Invoke-Scan -Repository $badHead
        Assert-Test ($r.status -ceq 'ERROR') ('Broken HEAD gave ' + $r.status)
        $codes['broken_head'] = $r.errors[0].code

        $ghost = Initialize-TestRepository -WithInitialCommit
        $null = Invoke-TestGit -Repository $ghost -Arguments @('update-index', '--add', '--info-only', '--cacheinfo', ('100644,' + ('1' * 40) + ',ghost.txt'))
        $r = Invoke-Scan -Repository $ghost
        Assert-Test ($r.status -ceq 'ERROR' -and $r.errors[0].code -ceq 'BLOB_UNREADABLE' -and $r.errors[0].path -ceq 'ghost.txt') ('Missing blob gave ' + $r.status)
        $codes['missing_blob'] = $r.errors[0].code

        $conflict = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $conflict -RelativePath 'c.txt' -Text "base`n"
        $null = Invoke-TestGit -Repository $conflict -Arguments @('commit', '-q', '-m', 'base')
        $null = Invoke-TestGit -Repository $conflict -Arguments @('checkout', '-q', '-b', 'other')
        Add-TestFile -Repository $conflict -RelativePath 'c.txt' -Text "other`n"
        $null = Invoke-TestGit -Repository $conflict -Arguments @('commit', '-q', '-m', 'other')
        $null = Invoke-TestGit -Repository $conflict -Arguments @('checkout', '-q', 'master')
        Add-TestFile -Repository $conflict -RelativePath 'c.txt' -Text "mine`n"
        $null = Invoke-TestGit -Repository $conflict -Arguments @('commit', '-q', '-m', 'mine')
        $null = Invoke-TestGit -Repository $conflict -Arguments @('merge', '-q', 'other') -AllowFailure
        $r = Invoke-Scan -Repository $conflict
        Assert-Test ($r.status -ceq 'ERROR' -and (@($r.errors | ForEach-Object { $_.code }) -contains 'UNMERGED_ENTRY')) ('Unmerged index gave ' + $r.status)
        $codes['unmerged'] = 'UNMERGED_ENTRY'
        $codes
    }

    Invoke-TestCase -Name 'error_wins_over_block' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo -RelativePath 'secret.txt' -Text ("k=" + $gitLab + "`n")
        Add-TestFile -Repository $repo -RelativePath 'big.txt' -Text ('b' * 4096)
        $result = Invoke-Scan -Repository $repo -MaxFileBytes 1024
        Assert-Test ($result.status -ceq 'ERROR' -and $result.exit_code -eq 2) ('Secret plus oversized file gave ' + $result.status)
        Assert-Test ($result.finding_count -eq 1) 'The finding was dropped when an error was also present'
        [ordered]@{ status = $result.status; findings = $result.finding_count }
    }

    Invoke-TestCase -Name 'git_index_file_from_commit_is_honoured' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        Write-TestFile -Repository $repo -RelativePath 'only-in-alt.txt' -Text ("k=" + $openAiLegacy + "`n")
        $altIndex = Join-Path (Join-Path $repo '.git') 'alt-index'
        Copy-Item -LiteralPath (Join-Path (Join-Path $repo '.git') 'index') -Destination $altIndex
        Write-TestEnvironment -Name 'GIT_INDEX_FILE' -Value $altIndex
        try {
            $null = Invoke-TestGit -Repository $repo -Arguments @('add', '--', 'only-in-alt.txt')
            $withAlt = Invoke-Scan -Repository $repo
        }
        finally {
            Write-TestEnvironment -Name 'GIT_INDEX_FILE' -Value $null
        }
        $withoutAlt = Invoke-Scan -Repository $repo
        Assert-Test ($withAlt.status -ceq 'BLOCK') ('Scan with GIT_INDEX_FILE gave ' + $withAlt.status)
        Assert-Test ($withoutAlt.status -ceq 'PASS') ('Scan of the normal index gave ' + $withoutAlt.status)
        [ordered]@{ alt_index = $withAlt.status; normal_index = $withoutAlt.status }
    }

    Invoke-TestCase -Name 'scan_does_not_change_the_repository' -Body {
        $repo = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $repo -RelativePath 'k.txt' -Text ("k=" + $huggingFace + "`n")
        $indexPath = Join-Path (Join-Path $repo '.git') 'index'
        # git status may refresh the index itself, so it runs before the hash.
        $status = (Invoke-TestGit -Repository $repo -Arguments @('status', '--porcelain=v1')).text
        $before = (Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash
        $null = Invoke-Scan -Repository $repo
        $after = (Get-FileHash -LiteralPath $indexPath -Algorithm SHA256).Hash
        $statusAfter = (Invoke-TestGit -Repository $repo -Arguments @('status', '--porcelain=v1')).text
        Assert-Test ($before -ceq $after) 'The index changed during the scan'
        Assert-Test ($status -ceq $statusAfter) 'git status changed during the scan'
        [ordered]@{ index_unchanged = $true }
    }

    Invoke-TestCase -Name 'cli_exit_codes_and_json' -Body {
        $pass = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $pass -RelativePath 'ok.txt' -Text "ok`n"
        $block = Initialize-TestRepository -WithInitialCommit
        Add-TestFile -Repository $block -RelativePath 'bad.txt' -Text ("k=" + $anthropic + "`n")
        $notRepo = Join-Path $testRoot 'cli-not-a-repo'
        $null = New-Item -ItemType Directory -Path $notRepo

        $p = Invoke-Tool -Arguments @('-RepositoryPath', $pass)
        $b = Invoke-Tool -Arguments @('-RepositoryPath', $block)
        $e = Invoke-Tool -Arguments @('-RepositoryPath', $notRepo)
        $j = Invoke-Tool -Arguments @('-RepositoryPath', $block, '-OutputFormat', 'Json')
        Assert-Test ($p.exit_code -eq 0) ('CLI PASS exit ' + $p.exit_code)
        Assert-Test ($b.exit_code -eq 1) ('CLI BLOCK exit ' + $b.exit_code)
        Assert-Test ($e.exit_code -eq 2) ('CLI ERROR exit ' + $e.exit_code)
        Assert-Test ($j.exit_code -eq 1) ('CLI JSON BLOCK exit ' + $j.exit_code)
        $parsed = $j.text | ConvertFrom-Json
        Assert-Test ($parsed.status -ceq 'BLOCK' -and $parsed.findings[0].rule_id -ceq 'SG-SEC-002' -and $parsed.findings[0].path -ceq 'bad.txt') 'CLI JSON did not name the finding'
        Assert-Test ($b.text.Contains('bad.txt:1') -and $b.text.Contains('SG-SEC-002')) 'CLI text did not name file, line and rule'
        [ordered]@{ pass = $p.exit_code; block = $b.exit_code; error = $e.exit_code }
    }

    Invoke-TestCase -Name 'no_secret_value_in_any_output' -Body {
        $leaks = 0
        foreach ($text in $observedOutputs) {
            foreach ($secret in $secrets) {
                if ($secret.Length -ge 16 -and $text.Contains($secret)) { $leaks++ }
            }
        }
        Assert-Test ($observedOutputs.Count -gt 20) ('Only ' + $observedOutputs.Count + ' outputs were observed')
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
    foreach ($name in @($savedEnvironment.Keys)) {
        Write-TestEnvironment -Name $name -Value $savedEnvironment[$name]
    }
    if (Test-Path -LiteralPath $testRoot) {
        $resolvedForDelete = [IO.Path]::GetFullPath($testRoot)
        if ($resolvedForDelete.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and
            (Split-Path -Leaf $resolvedForDelete) -like 'sumi-guard-secret-scanner-tests-*') {
            Remove-Item -LiteralPath $resolvedForDelete -Recurse -Force
        }
    }
}

$passedCount = @($results | Where-Object { $_.passed }).Count
$summary = [pscustomobject][ordered]@{
    success = ($failures.Count -eq 0 -and $results.Count -gt 0)
    powershell_version = $PSVersionTable.PSVersion.ToString()
    test_count = $results.Count
    passed_count = $passedCount
    failed_cases = $failures.ToArray()
    results = $results.ToArray()
    real_secrets_used = $false
    test_root_cleaned = -not (Test-Path -LiteralPath $testRoot)
}
$summary | ConvertTo-Json -Depth 8
if (-not $summary.success) { exit 1 }
