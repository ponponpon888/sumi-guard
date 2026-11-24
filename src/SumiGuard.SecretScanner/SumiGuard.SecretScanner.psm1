Set-StrictMode -Version 2.0

# SUMI Guard Secret Scanner (docs/47-secret-scanner.md), Phase 1.
#
# Scans what a commit would record: the blobs in the Git index, not the files
# in the working tree. Reports PASS (nothing found), BLOCK (a secret was found)
# or ERROR (the scan could not be completed). ERROR is never PASS: anything
# this module could not read is reported, not assumed clean.
#
# A matched value never leaves this module. Findings carry the path, line
# number, rule ID and kind only. Exception messages are withheld because they
# can quote input.
#
# This file is ASCII on purpose: Windows PowerShell 5.1 reads a BOM-less file
# as the ANSI code page, so the Japanese text lives in
# SumiGuard.SecretScanner.messages.json and is decoded explicitly as UTF-8.

$script:SchemaVersion = 1
$script:Utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
$script:Utf8Lenient = New-Object System.Text.UTF8Encoding($false, $false)
$script:Latin1 = [System.Text.Encoding]::GetEncoding(28591)
$script:MessagesPath = Join-Path $PSScriptRoot 'SumiGuard.SecretScanner.messages.json'
$script:Messages = $null
$script:DefaultMaxFileBytes = 10485760
$script:RegexTimeout = [TimeSpan]::FromSeconds(5)
$script:BinaryProbeBytes = 8000

# Well-known empty tree object IDs, used as the base of an initial commit.
$script:EmptyTree = @{
    sha1 = '4b825dc642cb6eb9a060e54bf8d69288fbee4904'
    sha256 = '6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321'
}

# Words that mark a value as a stand-in, compared in lower case. "test" is not
# here: a Stripe sk_test_ key is still a secret key.
$script:PlaceholderMarkers = @(
    'example', 'placeholder', 'dummy', 'your', 'xxxx', 'changeme', 'change_me',
    'replace', 'redacted', 'sample', 'insert', '<', '>', '{{', '}}', '...', '***'
)

# .env files with one of these suffix parts are templates meant to be
# committed. Their name is allowed; their content is still scanned.
$script:PublicEnvSuffixes = @('example', 'sample', 'template', 'dist')

# File names that are secrets by themselves, whatever they contain. Keystores
# are binary and often encrypted, so a content scan cannot tell.
$script:SecretFileLeafPattern = '^(?:id_rsa|id_dsa|id_ecdsa|id_ed25519|\.git-credentials|\.netrc|_netrc)$|\.(?:key|p12|pfx|jks|keystore)$|^service-account[\w.-]*\.json$'

# Variable names in env-like files whose value is a secret, and names that
# are public by design.
$script:EnvSecretNamePattern = '(?i)(?:SECRET|TOKEN|PASSWORD|PASSWD|PRIVATE_KEY|API_KEY|APIKEY|SERVICE_ROLE|ACCESS_KEY|CREDENTIAL|AUTH_KEY|DATABASE_URL|DB_URL|CONNECTION_STRING)'
$script:EnvPublicNamePattern = '(?i)(?:PUBLIC|PUBLISHABLE|ANON)'

# Content rules. Each pattern is matched against the whole decoded blob.
# check: PLACEHOLDER = drop stand-in values; SUPABASE_JWT = decode the JWT
# payload and keep only service_role; PEM = require a key body after the
# header. Public keys (pk_live_, sb_publishable_, the anon JWT) are not matched.
$script:ContentRules = @(
    [pscustomobject]@{
        id = 'SG-SEC-001'; kind = 'OPENAI_API_KEY'; remediation = 'KEY'; check = 'PLACEHOLDER'
        patterns = @(
            '(?<![A-Za-z0-9_-])sk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_-]{16,}T3BlbkFJ[A-Za-z0-9_-]{16,}',
            '(?<![A-Za-z0-9_-])sk-(?:proj|svcacct|admin)-[A-Za-z0-9_-]{40,}'
        )
    },
    [pscustomobject]@{
        id = 'SG-SEC-002'; kind = 'ANTHROPIC_API_KEY'; remediation = 'KEY'; check = 'PLACEHOLDER'
        patterns = @('(?<![A-Za-z0-9_-])sk-ant-(?:api|admin|oat|ort)[0-9]{2}-[A-Za-z0-9_-]{32,}')
    },
    [pscustomobject]@{
        id = 'SG-SEC-003'; kind = 'HUGGINGFACE_TOKEN'; remediation = 'KEY'; check = 'PLACEHOLDER'
        patterns = @(
            '(?<![A-Za-z0-9_])hf_[A-Za-z0-9]{30,}(?![A-Za-z0-9])',
            '(?<![A-Za-z0-9_])api_org_[A-Za-z0-9]{30,}(?![A-Za-z0-9])'
        )
    },
    [pscustomobject]@{
        id = 'SG-SEC-004'; kind = 'SUPABASE_SERVICE_ROLE_KEY'; remediation = 'KEY'; check = 'SUPABASE_JWT'
        patterns = @('(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}')
    },
    [pscustomobject]@{
        id = 'SG-SEC-005'; kind = 'SUPABASE_SECRET_KEY'; remediation = 'KEY'; check = 'PLACEHOLDER'
        patterns = @('(?<![A-Za-z0-9_])sb_secret_[A-Za-z0-9_-]{20,}')
    },
    [pscustomobject]@{
        id = 'SG-SEC-006'; kind = 'STRIPE_SECRET_KEY'; remediation = 'KEY'; check = 'PLACEHOLDER'
        patterns = @(
            '(?<![A-Za-z0-9_])(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}',
            '(?<![A-Za-z0-9_])whsec_[A-Za-z0-9+/=]{24,}'
        )
    },
    [pscustomobject]@{
        id = 'SG-SEC-007'; kind = 'GITLAB_TOKEN'; remediation = 'KEY'; check = 'PLACEHOLDER'
        patterns = @(
            '(?<![A-Za-z0-9_-])(?:glpat|gldt|glrt|glptt|glft|glsoat|glcbt|gloas|glimt|glagent)-[A-Za-z0-9_.-]{20,}',
            '(?<![A-Za-z0-9_])GR1348941[A-Za-z0-9_-]{20,}'
        )
    },
    [pscustomobject]@{
        id = 'SG-SEC-008'; kind = 'GITHUB_TOKEN'; remediation = 'KEY'; check = 'PLACEHOLDER'
        patterns = @(
            '(?<![A-Za-z0-9_])(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36,}',
            '(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{50,}'
        )
    },
    [pscustomobject]@{
        id = 'SG-SEC-009'; kind = 'PRIVATE_KEY'; remediation = 'PRIVATE_KEY'; check = 'PEM'
        patterns = @('-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY(?: BLOCK)?-----')
    }
)

$script:PathRules = @(
    [pscustomobject]@{ id = 'SG-SEC-010'; kind = 'ENV_FILE'; remediation = 'ENV_FILE' },
    [pscustomobject]@{ id = 'SG-SEC-012'; kind = 'SECRET_FILE'; remediation = 'SECRET_FILE' }
)

$script:EnvValueRule = [pscustomobject]@{ id = 'SG-SEC-011'; kind = 'ENV_SECRET_VALUE'; remediation = 'ENV_VALUE' }

$script:CompiledRegex = @{}

# ---------------------------------------------------------------------------
# Helpers.

function Get-SgscRegex {
    param([Parameter(Mandatory = $true)][string]$Pattern)

    if (-not $script:CompiledRegex.ContainsKey($Pattern)) {
        $options = [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
        $script:CompiledRegex[$Pattern] = New-Object System.Text.RegularExpressions.Regex($Pattern, $options, $script:RegexTimeout)
    }
    return $script:CompiledRegex[$Pattern]
}

function Get-SgscMessage {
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

# Paths come from Git and may hold control characters; a newline in a file
# name must not be able to forge a line of the report.
function ConvertTo-SgscDisplayPath {
    param([AllowEmptyString()][string]$Path)

    if ([string]::IsNullOrEmpty($Path)) { return '' }
    $builder = New-Object System.Text.StringBuilder
    foreach ($character in $Path.ToCharArray()) {
        if ([char]::IsControl($character)) { $null = $builder.Append('?') } else { $null = $builder.Append($character) }
    }
    return $builder.ToString()
}

function Get-SgscLeaf {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Path)

    $normalized = $Path.Replace('\', '/')
    $index = $normalized.LastIndexOf('/')
    if ($index -ge 0) { return $normalized.Substring($index + 1) }
    return $normalized
}

function Test-SgscEnvLeaf {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Leaf)

    $lower = $Leaf.ToLowerInvariant()
    return ($lower -ceq '.env' -or $lower.StartsWith('.env.') -or $lower.EndsWith('.env'))
}

function Test-SgscPublicEnvLeaf {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Leaf)

    foreach ($part in $Leaf.ToLowerInvariant().Split('.')) {
        if ($script:PublicEnvSuffixes -contains $part) { return $true }
    }
    return $false
}

function Test-SgscPlaceholder {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Value)

    $lower = $Value.ToLowerInvariant()
    foreach ($marker in $script:PlaceholderMarkers) {
        if ($lower.Contains($marker)) { return $true }
    }
    # A value with almost no variety (sk_live_000000..., abcabcabc...) is a
    # stand-in, not a generated key.
    $distinct = @($Value.ToCharArray() | Sort-Object -Unique -CaseSensitive).Count
    return ($distinct -lt 8)
}

function ConvertFrom-SgscBase64Url {
    param([Parameter(Mandatory = $true)][string]$Text)

    $value = $Text.Replace('-', '+').Replace('_', '/')
    switch ($value.Length % 4) {
        2 { $value = $value + '==' }
        3 { $value = $value + '=' }
        1 { return $null }
    }
    try {
        return [Convert]::FromBase64String($value)
    }
    catch {
        return $null
    }
}

# SERVICE_ROLE, PUBLIC (anon / authenticated / Supabase's published local demo
# key) or OTHER (a JWT that is not a Supabase key, or that cannot be decoded).
function Get-SgscSupabaseJwtRole {
    param([Parameter(Mandatory = $true)][string]$Token)

    $parts = $Token.Split('.')
    if ($parts.Length -lt 3) { return 'OTHER' }
    $bytes = ConvertFrom-SgscBase64Url -Text $parts[1]
    if ($null -eq $bytes) { return 'OTHER' }
    $json = $script:Utf8Lenient.GetString($bytes)
    $role = $null
    $issuer = $null
    try {
        $payload = $json | ConvertFrom-Json -ErrorAction Stop
        if ($null -ne $payload -and $payload -is [System.Management.Automation.PSCustomObject]) {
            foreach ($property in $payload.PSObject.Properties) {
                if ($property.Name -ceq 'role') { $role = [string]$property.Value }
                if ($property.Name -ceq 'iss') { $issuer = [string]$property.Value }
            }
        }
    }
    catch {
        # Not JSON: fall back to a plain look for the claim, so a payload this
        # parser rejects is not treated as harmless.
        $match = (Get-SgscRegex -Pattern '"role"\s*:\s*"([^"]*)"').Match($json)
        if ($match.Success) { $role = $match.Groups[1].Value }
    }
    if ($role -ceq 'service_role') {
        if ($issuer -ceq 'supabase-demo') { return 'PUBLIC' }
        return 'SERVICE_ROLE'
    }
    if ($role -ceq 'anon' -or $role -ceq 'authenticated') { return 'PUBLIC' }
    return 'OTHER'
}

# A PEM header alone is documentation. A key needs a body: within the next few
# lines, after optional RFC 1421 headers, a line of base64 of key length.
function Test-SgscPemBody {
    param([Parameter(Mandatory = $true)][string]$Text, [Parameter(Mandatory = $true)][int]$EndOfHeader)

    $following = $Text.Substring($EndOfHeader, [Math]::Min(4096, $Text.Length - $EndOfHeader))
    $lines = $following -split "`r?`n"
    $seen = 0
    foreach ($line in $lines) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0) { continue }
        if ($trimmed -match '^(?:Proc-Type|DEK-Info|Comment):') { continue }
        $seen++
        if ($trimmed -cmatch '^[A-Za-z0-9+/=]{40,}$') { return $true }
        if ($seen -ge 3) { return $false }
    }
    return $false
}

function ConvertTo-SgscFinding {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Path,
        [Parameter(Mandatory = $true)][int]$Line,
        [Parameter(Mandatory = $true)]$Rule,
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$ScannedAs
    )

    return [pscustomobject][ordered]@{
        path = $Path
        line = $Line
        rule_id = [string]$Rule.id
        kind = [string]$Rule.kind
        remediation = [string]$Rule.remediation
        source = $Source
        scanned_as = $ScannedAs
    }
}

# ---------------------------------------------------------------------------
# Pure scanning functions. They take text and a path that is only reported,
# never opened.

function Get-SumiGuardSecretScannerRule {
    <#
    .SYNOPSIS
    Lists the rule IDs and kinds. Patterns are not part of the result.
    #>
    [CmdletBinding()]
    param()

    $rules = New-Object System.Collections.Generic.List[object]
    foreach ($rule in $script:ContentRules) { $rules.Add([pscustomobject][ordered]@{ rule_id = $rule.id; kind = $rule.kind; source = 'CONTENT' }) }
    foreach ($rule in $script:PathRules) { $rules.Add([pscustomobject][ordered]@{ rule_id = $rule.id; kind = $rule.kind; source = 'PATH' }) }
    $rules.Add([pscustomobject][ordered]@{ rule_id = $script:EnvValueRule.id; kind = $script:EnvValueRule.kind; source = 'CONTENT' })
    return $rules.ToArray()
}

function Find-SumiGuardSecretInPath {
    <#
    .SYNOPSIS
    Findings for a file name that is a secret by itself (.env, id_rsa, *.p12 ...).
    .NOTES
    .env.example and the other template names are not reported here; their
    content is still scanned.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Path)

    $findings = New-Object System.Collections.Generic.List[object]
    $leaf = Get-SgscLeaf -Path $Path
    if ([string]::IsNullOrEmpty($leaf)) { return $findings.ToArray() }
    if ((Test-SgscEnvLeaf -Leaf $leaf) -and -not (Test-SgscPublicEnvLeaf -Leaf $leaf)) {
        $findings.Add((ConvertTo-SgscFinding -Path $Path -Line 0 -Rule $script:PathRules[0] -Source 'PATH' -ScannedAs 'NAME'))
    }
    $regex = Get-SgscRegex -Pattern ('(?i)' + $script:SecretFileLeafPattern)
    if ($regex.IsMatch($leaf)) {
        $findings.Add((ConvertTo-SgscFinding -Path $Path -Line 0 -Rule $script:PathRules[1] -Source 'PATH' -ScannedAs 'NAME'))
    }
    return $findings.ToArray()
}

function Find-SumiGuardSecretInText {
    <#
    .SYNOPSIS
    Findings in one decoded text. Returns path, line, rule and kind only; the
    matched value is never part of the result.
    .NOTES
    A regex timeout throws; the caller reports it as an error, never as clean.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Path,
        [ValidateSet('TEXT', 'BYTES')][string]$ScannedAs = 'TEXT'
    )

    $hits = New-Object System.Collections.Generic.List[object]
    foreach ($rule in $script:ContentRules) {
        foreach ($pattern in $rule.patterns) {
            $regex = Get-SgscRegex -Pattern $pattern
            foreach ($match in $regex.Matches($Text)) {
                $keep = $true
                switch ($rule.check) {
                    'PLACEHOLDER' { $keep = -not (Test-SgscPlaceholder -Value $match.Value) }
                    'SUPABASE_JWT' { $keep = (Get-SgscSupabaseJwtRole -Token $match.Value) -ceq 'SERVICE_ROLE' }
                    'PEM' { $keep = Test-SgscPemBody -Text $Text -EndOfHeader ($match.Index + $match.Length) }
                }
                if ($keep) { $hits.Add([pscustomobject]@{ index = $match.Index; rule = $rule }) }
            }
        }
    }

    $leaf = Get-SgscLeaf -Path $Path
    if (Test-SgscEnvLeaf -Leaf $leaf) {
        $assignment = Get-SgscRegex -Pattern '(?m)^[ \t]*(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_.]*)[ \t]*=[ \t]*(.*?)\r?$'
        foreach ($match in $assignment.Matches($Text)) {
            $name = $match.Groups[1].Value
            if ($name -notmatch $script:EnvSecretNamePattern) { continue }
            if ($name -match $script:EnvPublicNamePattern) { continue }
            $value = $match.Groups[2].Value.Trim()
            if ($value.Length -ge 2 -and (($value[0] -eq [char]'"' -and $value[$value.Length - 1] -eq [char]'"') -or
                    ($value[0] -eq [char]"'" -and $value[$value.Length - 1] -eq [char]"'"))) {
                $value = $value.Substring(1, $value.Length - 2)
            }
            else {
                $comment = $value.IndexOf(' #')
                if ($comment -ge 0) { $value = $value.Substring(0, $comment).Trim() }
            }
            if ($value.Length -lt 8) { continue }
            if ($value.StartsWith('$') -or $value.StartsWith('%')) { continue }
            if (Test-SgscPlaceholder -Value $value) { continue }
            $hits.Add([pscustomobject]@{ index = $match.Groups[2].Index; rule = $script:EnvValueRule })
        }
    }

    $findings = New-Object System.Collections.Generic.List[object]
    if ($hits.Count -eq 0) { return $findings.ToArray() }

    # Line numbers from match offsets: one forward walk over the newlines.
    $sorted = @($hits | Sort-Object -Property index)
    $line = 1
    $position = 0
    $seen = @{}
    foreach ($hit in $sorted) {
        while ($true) {
            $next = $Text.IndexOf([char]10, $position)
            if ($next -lt 0 -or $next -ge $hit.index) { break }
            $line++
            $position = $next + 1
        }
        $key = [string]$line + '|' + $hit.rule.id
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $findings.Add((ConvertTo-SgscFinding -Path $Path -Line $line -Rule $hit.rule -Source 'CONTENT' -ScannedAs $ScannedAs))
    }
    return $findings.ToArray()
}

function ConvertFrom-SgscBlob {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$Bytes)

    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        return [pscustomobject]@{ text = $script:Utf8Lenient.GetString($Bytes, 3, $Bytes.Length - 3); scanned_as = 'TEXT' }
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        return [pscustomobject]@{ text = [Text.Encoding]::Unicode.GetString($Bytes, 2, $Bytes.Length - 2); scanned_as = 'TEXT' }
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        return [pscustomobject]@{ text = [Text.Encoding]::BigEndianUnicode.GetString($Bytes, 2, $Bytes.Length - 2); scanned_as = 'TEXT' }
    }
    $probe = [Math]::Min($Bytes.Length, $script:BinaryProbeBytes)
    $binary = $false
    for ($index = 0; $index -lt $probe; $index++) {
        if ($Bytes[$index] -eq 0) { $binary = $true; break }
    }
    if (-not $binary) {
        try {
            return [pscustomobject]@{ text = $script:Utf8Strict.GetString($Bytes); scanned_as = 'TEXT' }
        }
        catch {
            $binary = $true
        }
    }
    # Binary or not UTF-8: every pattern is ASCII, and Latin-1 maps each byte to
    # one character, so ASCII secrets inside the bytes are still found.
    return [pscustomobject]@{ text = $script:Latin1.GetString($Bytes); scanned_as = 'BYTES' }
}

# ---------------------------------------------------------------------------
# Git.

function Resolve-SgscGitPath {
    param([AllowEmptyString()][string]$GitPath)

    if ([string]::IsNullOrWhiteSpace($GitPath)) { $GitPath = 'git' }
    if ($GitPath.IndexOfAny([char[]]@('\', '/')) -ge 0) {
        if (Test-Path -LiteralPath $GitPath -PathType Leaf) { return [IO.Path]::GetFullPath($GitPath) }
        return $null
    }
    $command = @(Get-Command -Name $GitPath -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ($command.Count -eq 0) { return $null }
    return [string]$command[0].Source
}

# Runs git with fixed ASCII arguments. Standard output is read as bytes, so
# file names and blob contents are not decoded through the console code page.
# Standard input is not redirected: writing to it through .NET can add an
# encoding preamble, and none of the commands used here read it. Standard
# error is collected and dropped: it can quote paths and input.
function Invoke-SgscGit {
    param(
        [Parameter(Mandatory = $true)][string]$GitExecutable,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][int]$TimeoutSeconds,
        [long]$MaxOutputBytes = -1
    )

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $GitExecutable
    $startInfo.Arguments = ((@('-c', 'core.quotepath=false', '-c', 'color.ui=never') + $Arguments) -join ' ')
    $startInfo.WorkingDirectory = $WorkingDirectory
    $startInfo.UseShellExecute = $false
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.CreateNoWindow = $true
    $startInfo.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $startInfo.EnvironmentVariables['GIT_OPTIONAL_LOCKS'] = '0'
    $startInfo.EnvironmentVariables['GIT_PAGER'] = 'cat'

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        $null = $process.Start()
    }
    catch {
        $process.Dispose()
        return [pscustomobject]@{ status = 'START_FAILED'; exit_code = $null; stdout = $null }
    }
    try {
        $errorTask = $process.StandardError.ReadToEndAsync()
        $buffer = New-Object System.IO.MemoryStream
        $chunk = New-Object byte[] 65536
        $stream = $process.StandardOutput.BaseStream
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        $overflow = $false
        $timedOut = $false
        while ($true) {
            $readTask = $stream.ReadAsync($chunk, 0, $chunk.Length)
            $remaining = [int][Math]::Max(1, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
            if (-not $readTask.Wait($remaining)) { $timedOut = $true; break }
            $count = $readTask.Result
            if ($count -le 0) { break }
            $buffer.Write($chunk, 0, $count)
            if ($MaxOutputBytes -ge 0 -and $buffer.Length -gt $MaxOutputBytes) { $overflow = $true; break }
        }
        if ($timedOut -or $overflow) {
            try { $process.Kill() } catch { $null = $null }
            $null = $process.WaitForExit(5000)
            $status = if ($timedOut) { 'TIMEOUT' } else { 'OUTPUT_LIMIT' }
            return [pscustomobject]@{ status = $status; exit_code = $null; stdout = $null }
        }
        $remainingExit = [int][Math]::Max(1, ($deadline - [DateTime]::UtcNow).TotalMilliseconds)
        if (-not $process.WaitForExit($remainingExit)) {
            try { $process.Kill() } catch { $null = $null }
            $null = $process.WaitForExit(5000)
            return [pscustomobject]@{ status = 'TIMEOUT'; exit_code = $null; stdout = $null }
        }
        $process.WaitForExit()
        $null = $errorTask.Wait(5000)
        return [pscustomobject]@{ status = 'EXITED'; exit_code = $process.ExitCode; stdout = $buffer.ToArray() }
    }
    finally {
        $process.Dispose()
    }
}

function Get-SgscGitText {
    param([AllowNull()][byte[]]$Bytes)

    if ($null -eq $Bytes) { return '' }
    return $script:Utf8Lenient.GetString($Bytes).Trim()
}

# Splits "git diff-index -z --raw" output into entries. Returns $null when the
# output does not have the documented shape.
function ConvertFrom-SgscRawDiff {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]]$Bytes)

    $entries = New-Object System.Collections.Generic.List[object]
    if ($Bytes.Length -eq 0) { return , $entries.ToArray() }
    $fields = New-Object System.Collections.Generic.List[string]
    $start = 0
    for ($index = 0; $index -lt $Bytes.Length; $index++) {
        if ($Bytes[$index] -eq 0) {
            $fields.Add($script:Utf8Lenient.GetString($Bytes, $start, $index - $start))
            $start = $index + 1
        }
    }
    if ($start -lt $Bytes.Length) { return $null }

    $header = Get-SgscRegex -Pattern '^:([0-7]{6}) ([0-7]{6}) ([0-9a-f]{40,64}) ([0-9a-f]{40,64}) ([ACDMRTUX])([0-9]{0,3})$'
    $position = 0
    while ($position -lt $fields.Count) {
        $match = $header.Match($fields[$position])
        if (-not $match.Success) { return $null }
        $status = $match.Groups[5].Value
        $pathCount = 1
        if ($status -ceq 'R' -or $status -ceq 'C') { $pathCount = 2 }
        if ($position + $pathCount -ge $fields.Count) { return $null }
        $oldPath = $fields[$position + 1]
        $newPath = $fields[$position + $pathCount]
        $entries.Add([pscustomobject]@{
            status = $status
            new_mode = $match.Groups[2].Value
            new_sha = $match.Groups[4].Value
            old_path = $oldPath
            path = $newPath
        })
        $position = $position + 1 + $pathCount
    }
    return , $entries.ToArray()
}

# ---------------------------------------------------------------------------
# Scan of the Git index.

function Invoke-SumiGuardSecretScan {
    <#
    .SYNOPSIS
    Scans the staged content (the Git index) of one repository for secrets.
    .OUTPUTS
    status PASS / BLOCK / ERROR, exit_code 0 / 1 / 2, findings (path, line,
    rule_id, kind), errors (fixed codes) and counts. No matched value, no
    exception message, no repository path.
    .NOTES
    Reads the index only through git plumbing. Writes nothing to the
    repository. GIT_INDEX_FILE, when set by "git commit <paths>" or
    "git commit -a", is inherited, so the scan sees the index that commit uses.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$RepositoryPath,
        [string]$GitPath = 'git',
        [ValidateRange(1, 2147483647)][long]$MaxFileBytes = 10485760,
        [ValidateRange(1, 3600)][int]$GitTimeoutSeconds = 60
    )

    $findings = New-Object System.Collections.Generic.List[object]
    $errors = New-Object System.Collections.Generic.List[object]
    $counts = [ordered]@{
        entries = 0
        files_scanned = 0
        deleted_not_scanned = 0
        submodules_not_scanned = 0
        scanned_as_bytes = 0
    }
    $base = $null

    try {
        $repository = $null
        try { $repository = [IO.Path]::GetFullPath($RepositoryPath) } catch { $repository = $null }
        if ($null -eq $repository -or -not (Test-Path -LiteralPath $repository -PathType Container)) {
            $errors.Add([pscustomobject][ordered]@{ code = 'REPOSITORY_NOT_FOUND'; path = $null })
        }
        $git = $null
        if ($errors.Count -eq 0) {
            $git = Resolve-SgscGitPath -GitPath $GitPath
            if ($null -eq $git) { $errors.Add([pscustomobject][ordered]@{ code = 'GIT_NOT_FOUND'; path = $null }) }
        }

        $gitTimeout = $GitTimeoutSeconds
        $run = {
            param([string[]]$Arguments, [long]$Limit = -1)
            return Invoke-SgscGit -GitExecutable $git -WorkingDirectory $repository -Arguments $Arguments -TimeoutSeconds $gitTimeout -MaxOutputBytes $Limit
        }
        $gitError = {
            param($Result, [string]$Stage)
            $code = switch ($Result.status) {
                'START_FAILED' { 'GIT_START_FAILED' }
                'TIMEOUT' { 'GIT_TIMEOUT' }
                default { 'GIT_FAILED' }
            }
            $errors.Add([pscustomobject][ordered]@{ code = $code; path = $null; stage = $Stage })
        }

        if ($errors.Count -eq 0) {
            $inside = & $run @('rev-parse', '--is-inside-work-tree')
            if ($inside.status -cne 'EXITED') { & $gitError $inside 'rev-parse' }
            elseif ($inside.exit_code -ne 0 -or (Get-SgscGitText $inside.stdout) -cne 'true') {
                $errors.Add([pscustomobject][ordered]@{ code = 'NOT_A_GIT_WORK_TREE'; path = $null })
            }
        }

        if ($errors.Count -eq 0) {
            $head = & $run @('rev-parse', '--verify', '--quiet', 'HEAD^{commit}')
            if ($head.status -cne 'EXITED') { & $gitError $head 'rev-parse-head' }
            elseif ($head.exit_code -eq 0) { $base = Get-SgscGitText $head.stdout }
            else {
                # No HEAD commit. Only an unborn branch is an initial commit; a
                # HEAD that names a missing or broken object is an error.
                $symbolic = & $run @('symbolic-ref', '--quiet', 'HEAD')
                $reference = Get-SgscGitText $symbolic.stdout
                if ($symbolic.status -cne 'EXITED' -or $symbolic.exit_code -ne 0 -or -not $reference.StartsWith('refs/heads/')) {
                    $errors.Add([pscustomobject][ordered]@{ code = 'HEAD_UNREADABLE'; path = $null })
                }
                else {
                    $exists = & $run @('show-ref', '--verify', '--quiet', $reference)
                    if ($exists.status -cne 'EXITED' -or $exists.exit_code -ne 1) {
                        $errors.Add([pscustomobject][ordered]@{ code = 'HEAD_UNREADABLE'; path = $null })
                    }
                    else {
                        $format = & $run @('rev-parse', '--show-object-format')
                        $name = Get-SgscGitText $format.stdout
                        if ($format.status -ceq 'EXITED' -and $format.exit_code -eq 0 -and $script:EmptyTree.ContainsKey($name)) {
                            $base = $script:EmptyTree[$name]
                        }
                        elseif ($format.status -ceq 'EXITED' -and $format.exit_code -ne 0) {
                            # Git before 2.25 has no --show-object-format and is SHA-1 only.
                            $base = $script:EmptyTree['sha1']
                        }
                        else {
                            $errors.Add([pscustomobject][ordered]@{ code = 'OBJECT_FORMAT_UNKNOWN'; path = $null })
                        }
                    }
                }
            }
        }

        $entries = @()
        if ($errors.Count -eq 0) {
            $diff = & $run @('diff-index', '--cached', '--raw', '-z', '-M', '--no-abbrev', '--no-ext-diff', '--ignore-submodules=none', $base)
            if ($diff.status -cne 'EXITED' -or $diff.exit_code -ne 0) { & $gitError $diff 'diff-index' }
            else {
                $parsed = ConvertFrom-SgscRawDiff -Bytes $diff.stdout
                if ($null -eq $parsed) { $errors.Add([pscustomobject][ordered]@{ code = 'DIFF_UNPARSED'; path = $null }) }
                else { $entries = @($parsed) }
            }
        }

        foreach ($entry in $entries) {
            $counts.entries++
            if ($entry.status -ceq 'D') { $counts.deleted_not_scanned++; continue }
            if ($entry.status -ceq 'U') {
                $errors.Add([pscustomobject][ordered]@{ code = 'UNMERGED_ENTRY'; path = $entry.path })
                continue
            }
            if ($entry.status -ceq 'X') {
                $errors.Add([pscustomobject][ordered]@{ code = 'UNKNOWN_CHANGE'; path = $entry.path })
                continue
            }
            if ($entry.new_mode -ceq '160000') { $counts.submodules_not_scanned++; continue }
            if ($entry.new_mode -cne '100644' -and $entry.new_mode -cne '100755' -and $entry.new_mode -cne '120000') {
                $errors.Add([pscustomobject][ordered]@{ code = 'UNKNOWN_MODE'; path = $entry.path })
                continue
            }

            foreach ($finding in (Find-SumiGuardSecretInPath -Path $entry.path)) { $findings.Add($finding) }

            $blob = & $run @('cat-file', 'blob', $entry.new_sha) $MaxFileBytes
            if ($blob.status -ceq 'OUTPUT_LIMIT') {
                $errors.Add([pscustomobject][ordered]@{ code = 'FILE_TOO_LARGE'; path = $entry.path })
                continue
            }
            if ($blob.status -cne 'EXITED' -or $blob.exit_code -ne 0) {
                $errors.Add([pscustomobject][ordered]@{ code = 'BLOB_UNREADABLE'; path = $entry.path })
                continue
            }
            $decoded = ConvertFrom-SgscBlob -Bytes $blob.stdout
            try {
                $found = Find-SumiGuardSecretInText -Text $decoded.text -Path $entry.path -ScannedAs $decoded.scanned_as
            }
            catch [System.Text.RegularExpressions.RegexMatchTimeoutException] {
                $errors.Add([pscustomobject][ordered]@{ code = 'SCAN_TIMEOUT'; path = $entry.path })
                continue
            }
            foreach ($finding in $found) { $findings.Add($finding) }
            $counts.files_scanned++
            if ($decoded.scanned_as -ceq 'BYTES') { $counts.scanned_as_bytes++ }
        }
    }
    catch {
        $errors.Add([pscustomobject][ordered]@{ code = 'INTERNAL_ERROR'; path = $null; exception_type = $_.Exception.GetType().FullName })
    }

    $status = 'PASS'
    $exitCode = 0
    if ($errors.Count -gt 0) { $status = 'ERROR'; $exitCode = 2 }
    elseif ($findings.Count -gt 0) { $status = 'BLOCK'; $exitCode = 1 }

    $baseKind = $null
    if ($null -ne $base) {
        $baseKind = 'HEAD'
        if ($script:EmptyTree.Values -contains $base) { $baseKind = 'EMPTY_TREE' }
    }

    return [pscustomobject][ordered]@{
        schema_version = $script:SchemaVersion
        tool = 'sumi-guard-secret-scanner'
        status = $status
        exit_code = $exitCode
        target = 'GIT_INDEX'
        base = $baseKind
        counts = [pscustomobject]$counts
        finding_count = $findings.Count
        findings = $findings.ToArray()
        errors = $errors.ToArray()
        secret_values_included = $false
    }
}

# ---------------------------------------------------------------------------
# Report.

function Format-SumiGuardSecretScanReport {
    <#
    .SYNOPSIS
    Japanese report lines for a scan result: file, line, rule, kind and what to
    do. Never a matched value.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory = $true)]$Result)

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add((Get-SgscMessage -Key 'title' -Arguments @((Get-SgscMessage -Key ('status_' + $Result.status)))))
    $lines.Add((Get-SgscMessage -Key ('summary_' + $Result.status) -Arguments @($Result.finding_count, @($Result.errors).Count)))

    if (@($Result.findings).Count -gt 0) {
        $lines.Add((Get-SgscMessage -Key 'section_findings'))
        $remediations = New-Object System.Collections.Generic.List[string]
        foreach ($finding in $Result.findings) {
            $where = ConvertTo-SgscDisplayPath -Path $finding.path
            if ($finding.line -gt 0) { $where = $where + ':' + $finding.line }
            $kind = Get-SgscMessage -Key ('kind_' + $finding.kind)
            if ($finding.scanned_as -ceq 'BYTES') { $kind = $kind + (Get-SgscMessage -Key 'scanned_as_bytes_suffix') }
            $lines.Add((Get-SgscMessage -Key 'finding_item' -Arguments @($where, $finding.rule_id, $kind)))
            if (-not $remediations.Contains($finding.remediation)) { $remediations.Add($finding.remediation) }
        }
        $lines.Add((Get-SgscMessage -Key 'section_remediation'))
        foreach ($remediation in $remediations) {
            $lines.Add((Get-SgscMessage -Key 'list_item' -Arguments @((Get-SgscMessage -Key ('remediation_' + $remediation)))))
        }
        $lines.Add((Get-SgscMessage -Key 'remediation_leaked'))
    }

    if (@($Result.errors).Count -gt 0) {
        $lines.Add((Get-SgscMessage -Key 'section_errors'))
        foreach ($item in $Result.errors) {
            $text = Get-SgscMessage -Key ('error_' + $item.code)
            if ($null -ne $item.path) { $text = $text + ' (' + (ConvertTo-SgscDisplayPath -Path $item.path) + ')' }
            $lines.Add((Get-SgscMessage -Key 'list_item' -Arguments @($text)))
        }
        $lines.Add((Get-SgscMessage -Key 'error_hint'))
    }

    if ($null -ne $Result.counts) {
        $lines.Add((Get-SgscMessage -Key 'line_counts' -Arguments @(
                    $Result.counts.files_scanned, $Result.counts.deleted_not_scanned,
                    $Result.counts.submodules_not_scanned, $Result.counts.scanned_as_bytes)))
    }
    $lines.Add((Get-SgscMessage -Key 'line_scope'))
    $lines.Add((Get-SgscMessage -Key 'line_no_values'))
    return $lines.ToArray()
}

Export-ModuleMember -Function @(
    'Invoke-SumiGuardSecretScan',
    'Find-SumiGuardSecretInText',
    'Find-SumiGuardSecretInPath',
    'Get-SumiGuardSecretScannerRule',
    'Format-SumiGuardSecretScanReport'
)
