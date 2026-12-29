Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# This module never runs a script, expands variables or contacts a remote host.
$script:MaxBytes = 65536
$script:MaxLines = 512
$script:MaxEntries = 32
$script:MaxStateBytes = 262144
$script:LifetimeMinutes = 30
# Lines and commands that are always checked, however slow the computer is.
$script:AssuredWork = 64
$script:MaxSessions = 64
$script:Utf8 = New-Object Text.UTF8Encoding($false, $true)
$script:ShellViewCommand = $null
$script:TokenPattern = '(?:"(?:[^"\\`]|\\.|`.)*"|''(?:[^'']|'''')*''|&&|\|\||>>|[;&|<>]|[^\s"'';&|<>]+)'
$script:Tokenizer = New-Object Text.RegularExpressions.Regex($script:TokenPattern, [Text.RegularExpressions.RegexOptions]::CultureInvariant, [TimeSpan]::FromMilliseconds(100))
$script:SecretName = '(?i)(?:^|[/\\])(?:\.env(?!\.(?:example|sample|template)(?:$|\.))(?:\.[\w.-]+)?|id_(?:rsa|dsa|ecdsa|ed25519)(?!\.pub)|[\w.-]+\.(?:pem|key|pfx|p12)|\.npmrc|\.netrc|\.pgpass|\.git-credentials|credentials\.json|service-account[\w.-]*\.json)$'

function Get-SgiProperty($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $null
}

function Get-SgiKey([string]$Value) {
    return (Get-SumiGuardContentHash -Kind 'inspection' -Tool '' -Content $Value).Substring(7)
}

# A new process spends most of its first check on one-time start-up work, and a
# busy computer multiplies that. The budget therefore only cuts off long input.
# Short input may run up to the hard limit, which always applies.
# So may input that already has an approvable stop: it is denied either way, and
# the approval is bound to every file read. Cutting it off at a different file
# each time would give the same operation another hash, so no approval would fit.
function Get-SgiTimeLimit($Context) {
    if ($null -ne $Context.Decision -and $Context.Decision.approvable) { return $Context.HardLimit }
    if ($Context.Work -le $script:AssuredWork) { return $Context.HardLimit }
    return $Context.Budget
}

function Test-SgiBudget($Context) {
    if ($Context.Watch.ElapsedMilliseconds -ge (Get-SgiTimeLimit -Context $Context)) { throw 'INSPECTION_TIMEOUT' }
}

function Add-SgiUnverified($Context, [string]$Code) {
    if (-not $Context.Unverified.Contains($Code)) { $Context.Unverified.Add($Code) }
}

function Get-SgiLiteral([string]$Token) {
    if ($Token.Length -ge 2 -and $Token[0] -eq "'" -and $Token[-1] -eq "'") { return $Token.Substring(1, $Token.Length - 2).Replace("''", "'") }
    if ($Token.Length -ge 2 -and $Token[0] -eq '"' -and $Token[-1] -eq '"') {
        if ($Token -match '[$`]' ) { return $null }
        return $Token.Substring(1, $Token.Length - 2)
    }
    if ($Token -match '[$`%*?{}()\[\]]') { return $null }
    return $Token
}

function Get-SgiPath([string]$Token, [string]$Cwd) {
    # Resolve the standard home variables as paths, never arbitrary variables.
    $homeToken = $Token.Trim('"',"'")
    if ($homeToken -match '^(?:\$HOME|\$env:HOME|\$env:USERPROFILE|%USERPROFILE%)[/\\](.*)$') { $Token = Join-Path $HOME $Matches[1] }
    $value = Get-SgiLiteral -Token $Token
    if ([string]::IsNullOrWhiteSpace($value)) { return $null }
    try {
        if ($value.StartsWith('~' + [IO.Path]::DirectorySeparatorChar) -or $value.StartsWith('~/')) {
            $value = Join-Path $HOME $value.Substring(2)
        }
        if ([Environment]::OSVersion.Platform -eq 'Unix') { $value = $value.Replace('\','/') }
        if ($value -match '^(?:\\\\|//|[a-z]+://)') { return $null }
        if (-not [IO.Path]::IsPathRooted($value)) { $value = Join-Path $Cwd $value }
        return [IO.Path]::GetFullPath($value)
    }
    catch { return $null }
}

function Get-SgiPathKey([string]$Path) {
    if ([Environment]::OSVersion.Platform -eq 'Win32NT') { $Path = $Path.ToLowerInvariant() }
    return (Get-SgiKey -Value $Path)
}

function Read-SgiLocalText([string]$Path, $Context) {
    Test-SgiBudget -Context $Context
    if ([string]::IsNullOrEmpty($Path)) { Add-SgiUnverified -Context $Context -Code 'PATH_UNKNOWN'; return $null }
    try {
        if ($Path -match '^/(?:proc|sys|dev)(?:/|$)') { throw 'SPECIAL_PATH' }
        if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
            if ((New-Object IO.DriveInfo([IO.Path]::GetPathRoot($Path))).DriveType -eq 'Network') { throw 'NETWORK_PATH' }
        }
        $file = New-Object IO.FileInfo($Path)
        if (-not $file.Exists) { throw 'MISSING_FILE' }
        $item = $file
        while ($null -ne $item) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'LINK_PATH' }
            if ($item -is [IO.FileInfo]) { $item = $item.Directory } else { $item = $item.Parent }
        }
        if ($file.Length -gt $script:MaxBytes) { Add-SgiUnverified -Context $Context -Code 'FILE_TOO_LARGE'; return $null }
        if ($file.Length -eq 0) { return '' }
        $stream = [IO.File]::Open($Path, 'Open', 'Read', 'Read')
        try {
            $bytes = New-Object byte[] ($script:MaxBytes + 1)
            $length = 0
            while ($length -lt $bytes.Length) {
                Test-SgiBudget -Context $Context
                $read = $stream.Read($bytes, $length, $bytes.Length - $length)
                if ($read -eq 0) { break }
                $length += $read
            }
            if ($length -gt $script:MaxBytes) { Add-SgiUnverified -Context $Context -Code 'FILE_TOO_LARGE'; return $null }
        }
        finally { $stream.Dispose() }
        if ($length -ge 2 -and $bytes[0] -eq 255 -and $bytes[1] -eq 254) { return [Text.Encoding]::Unicode.GetString($bytes, 2, $length - 2) }
        if ($length -ge 2 -and $bytes[0] -eq 254 -and $bytes[1] -eq 255) { return [Text.Encoding]::BigEndianUnicode.GetString($bytes, 2, $length - 2) }
        $offset = 0
        if ($length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) { $offset = 3 }
        return $script:Utf8.GetString($bytes, $offset, $length - $offset)
    }
    catch {
        if ($_.Exception.Message -eq 'INSPECTION_TIMEOUT') { throw }
        Add-SgiUnverified -Context $Context -Code 'FILE_UNREADABLE'
        return $null
    }
}

function Get-SgiToken([string]$Text) {
    return @($script:Tokenizer.Matches($Text) | ForEach-Object { $_.Value })
}

function Get-SgiSegment([string]$Text) {
    # A separator inside a quoted argument is data. Pipelines stay together.
    $start = 0
    foreach ($match in $script:Tokenizer.Matches($Text)) {
        if ($match.Value -in ';','&&','||') {
            $Text.Substring($start, $match.Index - $start).Trim()
            $start = $match.Index + $match.Length
        }
    }
    $Text.Substring($start).Trim()
}

function Get-SgiEmptySession {
    return @{ files = @{}; taint = @{}; variables = @{} }
}

function Open-SgiSession($Context, $Action, [string]$StateDirectory) {
    if ([string]::IsNullOrWhiteSpace($Action.session_id) -or [string]::IsNullOrEmpty($StateDirectory)) { return }
    $folder = Join-Path $StateDirectory 'inspection'
    try {
        $null = [IO.Directory]::CreateDirectory($folder)
        $Context.Lock = [IO.File]::Open((Join-Path $folder 'session.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
        $Context.StatePath = Join-Path $folder ((Get-SgiKey -Value ($Action.agent + "`n" + $Action.session_id)) + '.json')
        $cutoff = [DateTime]::UtcNow.AddMinutes(-$script:LifetimeMinutes)
        $files = @(Get-ChildItem -LiteralPath $folder -File -Filter '*.json' | Where-Object Name -Match '^[a-f0-9]{64}\.json$' | Sort-Object LastWriteTimeUtc -Descending)
        $kept = 0
        foreach ($file in $files) {
            Test-SgiBudget -Context $Context
            if ($file.LastWriteTimeUtc -lt $cutoff -or $kept -ge ($script:MaxSessions - 1)) { [IO.File]::Delete($file.FullName); continue }
            $kept++
        }
        if ([IO.File]::Exists($Context.StatePath)) {
            if ((New-Object IO.FileInfo($Context.StatePath)).Length -gt $script:MaxStateBytes) { throw 'STATE_TOO_LARGE' }
            $saved = ConvertFrom-Json ([IO.File]::ReadAllText($Context.StatePath, $script:Utf8))
            foreach ($kind in 'files','taint','variables') {
                $part = Get-SgiProperty -Object $saved -Name $kind
                if ($null -eq $part) { continue }
                foreach ($property in $part.PSObject.Properties) {
                    $expiry = [DateTime]::Parse($property.Value.expires).ToUniversalTime()
                    if ($expiry -gt [DateTime]::UtcNow) { $Context.Session[$kind][$property.Name] = $property.Value }
                }
            }
        }
    }
    catch {
        if ($_.Exception.Message -eq 'INSPECTION_TIMEOUT') { throw }
        Add-SgiUnverified -Context $Context -Code 'SESSION_UNAVAILABLE'
        if ($null -ne $Context.Lock) { $Context.Lock.Dispose() }
        $Context.Lock = $null
        $Context.StatePath = ''
        $Context.Session = Get-SgiEmptySession
    }
}

function Add-SgiObservation($Context, [string]$Kind, [string]$Key, [string]$Text = '') {
    if ([string]::IsNullOrEmpty($Key)) { return }
    $Context.Session[$Kind][$Key] = @{ expires = [DateTime]::UtcNow.AddMinutes($script:LifetimeMinutes).ToString('o'); text = $Text }
    $Context.Changed = $true
    while ($Context.Session[$Kind].Count -gt $script:MaxEntries) {
        $old = $Context.Session[$Kind].GetEnumerator() | Sort-Object { $_.Value.expires } | Select-Object -First 1
        $Context.Session[$Kind].Remove($old.Key)
    }
}

function Close-SgiSession($Context) {
    if ($null -eq $Context.Lock) { return }
    $temporary = ''
    try {
        if (-not $Context.Changed) { return }
        Test-SgiBudget -Context $Context
        $json = ConvertTo-Json -InputObject $Context.Session -Depth 6 -Compress
        while ($script:Utf8.GetByteCount($json) -gt $script:MaxStateBytes -and $Context.Session.files.Count) {
            $old = $Context.Session.files.GetEnumerator() | Sort-Object { $_.Value.expires } | Select-Object -First 1
            $Context.Session.files.Remove($old.Key)
            $json = ConvertTo-Json -InputObject $Context.Session -Depth 6 -Compress
        }
        if ($script:Utf8.GetByteCount($json) -gt $script:MaxStateBytes) { throw 'STATE_LIMIT' }
        $temporary = $Context.StatePath + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
        [IO.File]::WriteAllText($temporary, $json, $script:Utf8)
        if ([IO.File]::Exists($Context.StatePath)) { [IO.File]::Replace($temporary, $Context.StatePath, "$temporary.old") }
        else { [IO.File]::Move($temporary, $Context.StatePath) }
    }
    catch { Add-SgiUnverified -Context $Context -Code 'SESSION_SAVE_FAILED' }
    finally {
        if ($temporary) { [IO.File]::Delete($temporary); [IO.File]::Delete("$temporary.old") }
        $Context.Lock.Dispose()
    }
}

function Test-SgiScriptPath([string]$Path) {
    return ($Path -match '(?i)(?:\.(?:sh|bash|ps1|py|js|mjs|cjs|sql)$|(?:^|[/\\])(?:package\.json|makefile|gnumakefile)$)')
}

function Add-SgiWrittenScript($Context, $Action, [string]$Cwd) {
    if ($null -eq $Context.Lock) { return }
    if ($Action.tool -ceq 'apply_patch') {
        # Add File has the complete planned file. Update File stores the added
        # lines as a fallback only; disk contents take precedence on execution.
        $parts = [regex]::Matches($Action.content, '(?ms)^\*\*\* (?:Add|Update) File: ([^\r\n]+)\r?\n(.*?)(?=^\*\*\* (?:Add|Update|Delete|Move to|End Patch)|\z)')
        foreach ($part in $parts) {
            $path = Get-SgiPath -Token $part.Groups[1].Value.Trim() -Cwd $Cwd
            if ($path -and (Test-SgiScriptPath -Path $path)) {
                $body = (@($part.Groups[2].Value -split '\r?\n' | Where-Object { $_.StartsWith('+') } | ForEach-Object { $_.Substring(1) }) -join "`n")
                if ($script:Utf8.GetByteCount($body) -le $script:MaxBytes) { Add-SgiObservation -Context $Context -Kind 'files' -Key (Get-SgiPathKey -Path $path) -Text $body }
            }
        }
        return
    }
    foreach ($raw in $Action.file_paths) {
        $path = Get-SgiPath -Token $raw -Cwd $Cwd
        if (-not $path -or -not (Test-SgiScriptPath -Path $path)) { continue }
        $body = [string]$Action.content
        if ($Action.tool -in 'Edit','MultiEdit') {
            $existing = Read-SgiLocalText -Path $path -Context $Context
            if ($null -ne $existing) {
                $edits = @(Get-SgiProperty -Object (Get-SgiProperty -Object $Action -Name 'write_input') -Name 'edits')
                if ($Action.tool -ceq 'Edit') { $edits = @((Get-SgiProperty -Object $Action -Name 'write_input')) }
                foreach ($edit in $edits) {
                    $old = [string](Get-SgiProperty -Object $edit -Name 'old_string')
                    $new = [string](Get-SgiProperty -Object $edit -Name 'new_string')
                    if ($old -and $existing.Contains($old)) { $existing = $existing.Replace($old, $new) }
                }
                $body = $existing
            }
        }
        if ($script:Utf8.GetByteCount($body) -le $script:MaxBytes) { Add-SgiObservation -Context $Context -Kind 'files' -Key (Get-SgiPathKey -Path $path) -Text $body }
    }
}

function Add-SgiDecision($Context, $Decision, [string]$Location = '') {
    if ($Decision.verdict -ne 'deny') { return }
    if ($null -eq $Context.Decision -or ($Context.Decision.approvable -and -not $Decision.approvable)) {
        $Context.Decision = [pscustomobject]@{ verdict = 'deny'; rule_id = $Decision.rule_id; reason_ja = $Decision.reason_ja; approvable = $Decision.approvable; location = $Location }
    }
    elseif ($Context.Decision.rule_id -ceq $Decision.rule_id -and -not $Context.Decision.location -and $Location) { $Context.Decision.location = $Location }
}

function Add-SgiRuleDecision($Context, [string]$Id, [string]$Location = '') {
    if ($Id -ceq 'SG-STOP-DYNAMIC-EXEC' -and $Context.Profile) { Add-SgiUnverified -Context $Context -Code 'PROFILE_DYNAMIC'; return }
    $rule = $Context.Rules | Where-Object id -CEQ $Id | Select-Object -First 1
    if ($null -ne $rule) { Add-SgiDecision -Context $Context -Decision ([pscustomobject]@{ verdict = 'deny'; rule_id = $rule.id; reason_ja = $rule.reason_ja; approvable = $rule.approvable }) -Location $Location }
}

function Test-SgiTaint($Context, [string]$Text, [string]$Cwd, [string]$Location) {
    $tokens = @(Get-SgiToken -Text $Text)
    if (-not $tokens.Count) { return }
    $paths = @()
    foreach ($token in $tokens) {
        $value = $token.Trim('"',"'").TrimStart('@')
        if ($value -match '^--[^=]+=(.*)$') { $value = $Matches[1].TrimStart('@') }
        $path = Get-SgiPath -Token $value -Cwd $Cwd
        if ($path) { $paths += $path }
    }
    $isSender = $Text -match '(?i)(?:^|\|\s*|[;(]\s*)(?:curl|wget|nc|ncat|iwr|irm|Invoke-WebRequest|Invoke-RestMethod)(?:\.exe)?\b'
    if ($isSender) {
        for ($i = 0; $i -lt $tokens.Count; $i++) {
            $raw = $tokens[$i].Trim('"',"'")
            $upload = $null
            if ($raw.StartsWith('@')) { $upload = $raw.Substring(1) }
            elseif ($raw -match '^--(?:data(?:-binary|-raw)?|upload-file|post-file|body-file)=(.+)$') { $upload = $Matches[1].TrimStart('@') }
            elseif ($i -gt 0 -and $tokens[$i - 1] -in '-T','--upload-file','--post-file','--body-file','-InFile') { $upload = $raw }
            elseif ($Text -match '^(?:cat|Get-Content|gc|type)\b[^|]*\|' -and $i -lt [array]::IndexOf($tokens,'|')) { $upload = $raw }
            if ($upload) {
                $path = Get-SgiPath -Token $upload -Cwd $Cwd
                if ($path -and $Context.Session.taint.ContainsKey((Get-SgiPathKey -Path $path))) { Add-SgiRuleDecision -Context $Context -Id 'SG-STOP-SECRET-SEND' -Location $Location; break }
            }
        }
        foreach ($variable in [regex]::Matches($Text, '\$\{?(\w+)')) {
            if ($Context.Session.variables.ContainsKey((Get-SgiKey -Value $variable.Groups[1].Value))) { Add-SgiRuleDecision -Context $Context -Id 'SG-STOP-SECRET-SEND' -Location $Location; break }
        }
    }
    $reads = $Text -match '(?i)(?:^|[=(;|]\s*|\$\()\s*(?:cat|Get-Content|gc|type|head|tail|cp|copy|Copy-Item|mv|Move-Item)\b'
    $tainted = $false
    if ($reads) {
        foreach ($path in $paths) {
            if ($path -match $script:SecretName) { Add-SgiObservation -Context $Context -Kind 'taint' -Key (Get-SgiPathKey -Path $path); $tainted = $true }
            elseif ($Context.Session.taint.ContainsKey((Get-SgiPathKey -Path $path))) { $tainted = $true }
        }
    }
    foreach ($variable in [regex]::Matches($Text, '\$\{?(\w+)')) {
        if ($Context.Session.variables.ContainsKey((Get-SgiKey -Value $variable.Groups[1].Value))) { $tainted = $true }
    }
    if (-not $tainted) { return }
    if ($Text -match '^\$?(\w+)\s*=') { Add-SgiObservation -Context $Context -Kind 'variables' -Key (Get-SgiKey -Value $Matches[1]) }
    for ($i = 0; $i -lt ($tokens.Count - 1); $i++) {
        if ($tokens[$i] -in '>','>>','-Destination','-OutFile','-FilePath' -or $tokens[$i] -match '^(?:Set-Content|Add-Content|Out-File|tee)$' -or ($tokens[$i] -in '-Path','-LiteralPath' -and $Text -match '^(?:Set-Content|Add-Content|Out-File)\b')) {
            if ($tokens[$i + 1].StartsWith('-')) { continue }
            $dest = Get-SgiPath -Token $tokens[$i + 1] -Cwd $Cwd
            if ($dest) { Add-SgiObservation -Context $Context -Kind 'taint' -Key (Get-SgiPathKey -Path $dest) }
        }
    }
    if ($Text -match '^(?:cp|copy|Copy-Item|mv|Move-Item)\b' -and $paths.Count -ge 2) { Add-SgiObservation -Context $Context -Kind 'taint' -Key (Get-SgiPathKey -Path $paths[-1]) }
}

function Invoke-SgiRule([string]$Text, [string]$Cwd, $Context, [string]$Location) {
    Test-SgiBudget -Context $Context
    $action = [pscustomobject]@{ kind = 'shell'; tool = $Context.Action.tool; content = $Text; cwd = $Cwd }
    $branch = Get-SgiProperty -Object $Context.Action -Name 'git_branch'
    if ($branch) { $action | Add-Member NoteProperty git_branch $branch }
    Add-SgiDecision -Context $Context -Decision (Invoke-SumiGuardStopPolicy -Action $action -Rules $Context.Rules -Watch $Context.Watch -BudgetMilliseconds (Get-SgiTimeLimit -Context $Context)) -Location $Location
    Test-SgiTaint -Context $Context -Text $Text -Cwd $Cwd -Location $Location
}

# Content that this same command writes before the file is run. The disk still
# has the old file, or none. A file of the same name elsewhere is added to what
# is on disk, because "cd" may have changed the directory in between.
function Get-SgiPlannedText([string]$Path, $Context) {
    $leaf = [IO.Path]::GetFileName($Path)
    $planned = @($Context.Planned | Where-Object { $_.leaf -eq $leaf })
    if (-not $planned.Count) { return $null }
    $text = ''
    if ([IO.File]::Exists($Path)) { $text = [string](Read-SgiLocalText -Path $Path -Context $Context) }
    foreach ($item in $planned) {
        if ($item.path -eq $Path -and -not $item.append) { $text = $item.body; continue }
        if ($text -and -not $text.EndsWith("`n")) { $text += "`n" }
        $text += $item.body
    }
    return $text
}

# Remember what a shell command writes, like a file-writing tool. Content that
# may run in this same command is inspected now.
function Get-SgiShellView([string]$Text, $Context, [int]$Depth) {
    if ([string]$Context.Action.tool -ceq 'PowerShell') { return $null }
    # A script is already inspected line by line; a direct command is not.
    $writes = ($Text -match '<<|>|\btee\b|\bopen\(|write_(?:text|bytes)|(?:write|append)File' -and $Text -match '\b(?:cat|tee|echo|printf|python[\d.]*|node)\b')
    if (-not $writes -and ($Depth -gt 0 -or -not $Text.Contains("`n"))) { return $null }
    if ($null -eq $script:ShellViewCommand) {
        $module = Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'SumiGuard.ShellWrite/SumiGuard.ShellWrite.psd1') -PassThru
        $script:ShellViewCommand = $module.ExportedFunctions['Get-SumiGuardShellView']
    }
    return (& $script:ShellViewCommand -Text $Text)
}

function Add-SgiShellWrite($View, [string]$Cwd, $Context, [int]$Depth) {
    $checks = New-Object 'Collections.Generic.List[object]'
    foreach ($write in $View.writes) {
        if ($script:Utf8.GetByteCount($write.body) -gt $script:MaxBytes) { Add-SgiUnverified -Context $Context -Code 'PAYLOAD_TOO_LARGE'; continue }
        $path = Get-SgiPath -Token $write.path -Cwd $Cwd
        if (-not $path) {
            # The directory is a variable: the name is enough to find it again.
            $leaf = ($write.path -replace '["'']', '').Split([char[]]'/\')[-1] -replace '[^\w.-]', '_'
            if (-not $leaf) { $leaf = '_' }
            $path = [IO.Path]::GetFullPath((Join-Path $Cwd $leaf))
        }
        $Context.Planned.Add(@{ path = $path; leaf = [IO.Path]::GetFileName($path); body = $write.body; append = $write.append })
        if ($write.inspect) { $checks.Add(@{ path = $path; body = $write.body }) }
        if ($null -ne $Context.Lock -and (Test-SgiScriptPath -Path $path)) {
            $key = Get-SgiPathKey -Path $path
            $known = Get-SgiPlannedText -Path $path -Context $Context
            if ($write.append -and -not [IO.File]::Exists($path) -and $Context.Session.files.ContainsKey($key)) { $known = [string]$Context.Session.files[$key].text + "`n" + $write.body }
            if ($script:Utf8.GetByteCount($known) -le $script:MaxBytes) { Add-SgiObservation -Context $Context -Kind 'files' -Key $key -Text $known }
        }
    }
    foreach ($item in $checks) {
        $path = $item.path
        $next = @{ Cwd = $Cwd; Context = $Context; Depth = ($Depth + 1) }
        if ($path -match '\.sql$') { Invoke-SgiSqlFile -Path $path @next; continue }
        if ($path -match '[/\\]package\.json$') {
            try { $scripts = Get-SgiProperty -Object (ConvertFrom-Json $item.body) -Name 'scripts' } catch { $scripts = $null }
            if ($null -ne $scripts) { foreach ($entry in $scripts.PSObject.Properties) { if ($entry.Value -is [string]) { Invoke-SgiCommand -Text $entry.Value -Location $path @next } } }
            continue
        }
        $language = 'shell'
        if ($path -match '\.py$') { $language = 'python' } elseif ($path -match '\.(?:js|mjs|cjs)$') { $language = 'node' }
        Invoke-SgiScript -Path $path -Language $language @next
    }
}

function Get-SgiScriptText([string]$Path, $Context) {
    if ($Path -and $Context.Planned.Count) {
        $text = Get-SgiPlannedText -Path $Path -Context $Context
        if ($null -ne $text) {
            $Context.Hashes.Add((Get-SgiKey -Value ($Path + "`n" + $text)))
            return $text
        }
    }
    $text = Read-SgiLocalText -Path $Path -Context $Context
    if ($null -eq $text -and $Path -and -not [IO.File]::Exists($Path)) {
        $key = Get-SgiPathKey -Path $Path
        if ($Context.Session.files.ContainsKey($key)) { $text = [string]$Context.Session.files[$key].text; Add-SgiUnverified -Context $Context -Code 'PLANNED_WRITE' }
    }
    if ($null -ne $text) { $Context.Hashes.Add((Get-SgiKey -Value ($Path + "`n" + $text))) }
    return $text
}

# --- Python: fixed values only. Nothing is evaluated by an interpreter. ---
$script:PythonLexer = New-Object Text.RegularExpressions.Regex((@(
            '(?<skip>[ \t\f]+|\\\r?\n|#[^\r\n]*)'
            '(?<nl>\r?\n)'
            '(?<str>(?<prefix>[rRbBuUfF]{0,2})(?:"""(?<t1>(?s:(?:[^\\]|\\.)*?))"""|''''''(?<t2>(?s:(?:[^\\]|\\.)*?))''''''|"(?<s1>(?:[^"\\\r\n]|\\(?:\r?\n|.))*)"|''(?<s2>(?:[^''\\\r\n]|\\(?:\r?\n|.))*)''))'
            '(?<name>[^\W\d]\w*)'
            '(?<op>[+\-*/%&|^<>=!@:]=|\*\*|//|->|.)'
        ) -join '|'), [Text.RegularExpressions.RegexOptions]::CultureInvariant, [TimeSpan]::FromMilliseconds(100))
$script:PythonUnknown = 'UNKNOWN_VALUE'
$script:PythonCalls = @{
    subprocess = @('run', 'call', 'Popen', 'check_call', 'check_output', 'getoutput', 'getstatusoutput')
    os = @('system', 'popen')
}

function Get-SgiPythonValue([string]$Kind = 'unknown', [string]$Text = $script:PythonUnknown, [object[]]$Items = @(), [bool]$Known = $false) {
    return @{ kind = $Kind; text = $Text; items = $Items; known = $Known }
}

function Get-SgiPythonToken([string]$Text, $Context) {
    $line = 1
    $depth = 0
    $tokens = New-Object 'Collections.Generic.List[object]'
    foreach ($match in $script:PythonLexer.Matches($Text)) {
        $value = $match.Value
        if ($match.Groups['name'].Success) { $tokens.Add(@{ type = 'name'; value = $value; line = $line; depth = $depth }) }
        elseif ($match.Groups['str'].Success) {
            $body = $match.Groups['t1'].Value + $match.Groups['t2'].Value + $match.Groups['s1'].Value + $match.Groups['s2'].Value
            $tokens.Add(@{ type = 'str'; value = $body; prefix = $match.Groups['prefix'].Value.ToLowerInvariant(); line = $line; depth = $depth })
        }
        elseif ($match.Groups['nl'].Success) {
            Test-SgiBudget -Context $Context
            if ($depth -eq 0) { $tokens.Add(@{ type = 'end'; value = "`n"; line = $line; depth = 0 }) }
        }
        elseif ($match.Groups['op'].Success) {
            if ($value -in ')', ']', '}' -and $depth -gt 0) { $depth-- }
            $type = if ($value -eq ';' -and $depth -eq 0) { 'end' } else { 'op' }
            $tokens.Add(@{ type = $type; value = $value; line = $line; depth = $depth })
            if ($value -in '(', '[', '{') { $depth++ }
        }
        if ($value.Contains("`n")) { $line += $value.Split("`n").Count - 1 }
    }
    $tokens.Add(@{ type = 'end'; value = ''; line = $line; depth = 0 })
    return , $tokens
}

function Get-SgiPythonString($Token, $Variables) {
    $text = $Token.value
    $known = $true
    if (-not $Token.prefix.Contains('r')) {
        $text = [regex]::Replace($text, '\\(?:x([0-9a-fA-F]{2})|u([0-9a-fA-F]{4})|(\r?\n)|(.))', [Text.RegularExpressions.MatchEvaluator]{
                param($found)
                $code = $found.Groups[1].Value + $found.Groups[2].Value
                if ($code) { return [string][char][Convert]::ToInt32($code, 16) }
                if ($found.Groups[3].Success) { return '' }
                switch -CaseSensitive ($found.Groups[4].Value) {
                    'n' { return "`n" }
                    't' { return "`t" }
                    'r' { return "`r" }
                    { $_ -in '\', '"', "'" } { return $_ }
                }
                return $found.Value
            })
    }
    if ($Token.prefix.Contains('f')) {
        $builder = New-Object Text.StringBuilder
        $last = 0
        foreach ($part in [regex]::Matches($text, '\{\{|\}\}|\{([^{}]*)\}')) {
            $null = $builder.Append($text.Substring($last, $part.Index - $last))
            $last = $part.Index + $part.Length
            if ($part.Value -in '{{', '}}') { $null = $builder.Append($part.Value[0]); continue }
            $name = $part.Groups[1].Value.Trim()
            if ($Variables.ContainsKey($name) -and $Variables[$name].kind -eq 'str') {
                $null = $builder.Append($Variables[$name].text)
                $known = $known -and $Variables[$name].known
            }
            else { $null = $builder.Append($script:PythonUnknown); $known = $false }
        }
        $text = $builder.Append($text.Substring($last)).ToString()
    }
    return (Get-SgiPythonValue -Kind 'str' -Text $text -Known $known)
}

# Move past the rest of one argument: to a comma or closing bracket at $Depth.
function Skip-SgiPythonArgument($Tokens, $Cursor, [int]$Depth) {
    while ($Cursor.i -lt $Tokens.Count) {
        $token = $Tokens[$Cursor.i]
        if ($token.type -eq 'end' -or ($token.depth -lt $Depth) -or ($token.depth -eq $Depth -and $token.value -eq ',' -and $token.type -eq 'op')) { return }
        $Cursor.i++
    }
}

# literal | name | [..] | (..) | sep.join(list) | text.split(), joined by +.
# Any other syntax keeps the fixed part that was read and marks it not known.
function Get-SgiPythonExpression($Tokens, $Cursor, $Variables, $Context, [int]$Nesting = 0) {
    Test-SgiBudget -Context $Context
    $result = $null
    $depth = $Tokens[$Cursor.i].depth
    if ($Nesting -gt 8) { Skip-SgiPythonArgument -Tokens $Tokens -Cursor $Cursor -Depth $depth; return (Get-SgiPythonValue) }
    while ($true) {
        $token = $Tokens[$Cursor.i]
        $term = Get-SgiPythonValue
        if ($token.type -eq 'str') {
            $term = Get-SgiPythonValue -Kind 'str' -Text '' -Known $true
            while ($Tokens[$Cursor.i].type -eq 'str') {
                $piece = Get-SgiPythonString -Token $Tokens[$Cursor.i] -Variables $Variables
                $term.text += $piece.text
                $term.known = $term.known -and $piece.known
                $Cursor.i++
            }
        }
        elseif ($token.type -eq 'op' -and $token.value -in '[', '(') {
            $Cursor.i++
            $items = New-Object 'Collections.Generic.List[object]'
            $comma = $false
            while ($Tokens[$Cursor.i].type -ne 'end' -and $Tokens[$Cursor.i].depth -gt $depth) {
                $items.Add((Get-SgiPythonExpression -Tokens $Tokens -Cursor $Cursor -Variables $Variables -Context $Context -Nesting ($Nesting + 1)))
                if ($Tokens[$Cursor.i].value -eq ',' -and $Tokens[$Cursor.i].type -eq 'op') { $comma = $true; $Cursor.i++ }
            }
            if ($Tokens[$Cursor.i].type -eq 'op') { $Cursor.i++ }
            if ($token.value -eq '(' -and -not $comma -and $items.Count -eq 1) { $term = $items[0] }
            else { $term = Get-SgiPythonValue -Kind 'list' -Text '' -Items $items.ToArray() -Known (@($items | Where-Object { -not $_.known }).Count -eq 0) }
        }
        elseif ($token.type -eq 'name') {
            $Cursor.i++
            if ($token.value -eq 'sys' -and $Tokens[$Cursor.i].value -eq '.' -and $Tokens[$Cursor.i + 1].value -eq 'executable') {
                $Cursor.i += 2
                $term = Get-SgiPythonValue -Kind 'str' -Text 'python' -Known $true
            }
            elseif ($Variables.ContainsKey($token.value)) { $term = $Variables[$token.value] }
        }
        # Two fixed methods. Other methods, indexing and calls are not followed.
        while ($Tokens[$Cursor.i].type -eq 'op' -and $Tokens[$Cursor.i].value -eq '.' -and $Tokens[$Cursor.i + 1].value -in 'join', 'split' -and $Cursor.i + 2 -lt $Tokens.Count -and $Tokens[$Cursor.i + 2].value -eq '(') {
            $method = $Tokens[$Cursor.i + 1].value
            $Cursor.i += 3
            $argument = $null
            if ($Tokens[$Cursor.i].value -ne ')' -or $Tokens[$Cursor.i].type -ne 'op') { $argument = Get-SgiPythonExpression -Tokens $Tokens -Cursor $Cursor -Variables $Variables -Context $Context -Nesting ($Nesting + 1) }
            while ($Tokens[$Cursor.i].type -ne 'end' -and $Tokens[$Cursor.i].depth -gt $depth) { $Cursor.i++ }
            if ($Tokens[$Cursor.i].type -eq 'op') { $Cursor.i++ }
            if ($method -eq 'join' -and $term.kind -eq 'str' -and $null -ne $argument -and $argument.kind -eq 'list') {
                $term = Get-SgiPythonValue -Kind 'str' -Text (@($argument.items | ForEach-Object { $_.text }) -join $term.text) -Known ($term.known -and $argument.known)
            }
            elseif ($method -eq 'split' -and $term.kind -eq 'str' -and $null -eq $argument) {
                $known = $term.known
                $term = Get-SgiPythonValue -Kind 'list' -Text '' -Known $known -Items @($term.text -split '\s+' | Where-Object { $_ } | ForEach-Object { Get-SgiPythonValue -Kind 'str' -Text $_ -Known $known })
            }
            else { $term = Get-SgiPythonValue }
        }
        if ($null -eq $result) { $result = $term }
        elseif ($result.kind -eq 'list' -and $term.kind -eq 'list') { $result = Get-SgiPythonValue -Kind 'list' -Text '' -Items (@($result.items) + @($term.items)) -Known ($result.known -and $term.known) }
        elseif ($result.kind -eq 'list') { $result = Get-SgiPythonValue -Kind 'list' -Text '' -Items (@($result.items) + @(Get-SgiPythonValue)) }
        elseif ($term.kind -eq 'list') { $result = Get-SgiPythonValue -Kind 'list' -Text '' -Items (@(Get-SgiPythonValue) + @($term.items)) }
        else { $result = Get-SgiPythonValue -Kind 'str' -Text ($result.text + $term.text) -Known ($result.known -and $term.known) }
        $next = $Tokens[$Cursor.i]
        if ($next.type -eq 'op' -and $next.value -eq '+' -and $next.depth -eq $depth) { $Cursor.i++; continue }
        if ($next.type -eq 'end' -or $next.depth -lt $depth -or ($next.type -eq 'op' -and $next.value -eq ',' -and $next.depth -eq $depth)) { return $result }
        # Not fully read, for example "text % value" or "a if b else c".
        Skip-SgiPythonArgument -Tokens $Tokens -Cursor $Cursor -Depth $depth
        $partial = $result.Clone()
        $partial.known = $false
        return $partial
    }
}

function ConvertTo-SgiPythonCommand($Value) {
    if ($Value.kind -eq 'str') { return $Value.text }
    $parts = foreach ($item in $Value.items) {
        # An argument stays one argument when the list is written as a command.
        if ($item.text -match '^[\w@%+=:,./\\~-]+$') { $item.text } else { "'" + $item.text.Replace("'", "''") + "'" }
    }
    return ($parts -join ' ')
}

function Invoke-SgiPython([string]$Text, [string]$Cwd, $Context, [int]$Depth, [string]$Path = '', [string]$Location = '') {
    # Most files start no process. Skip them without splitting into tokens.
    if ($Text -notmatch 'subprocess|system|popen') { return }
    $tokens = Get-SgiPythonToken -Text $Text -Context $Context
    $variables = New-Object 'Collections.Generic.Dictionary[string,object]'
    $modules = @{ subprocess = 'subprocess'; os = 'os' }
    $functions = New-Object 'Collections.Generic.HashSet[string]'
    $null = $functions.Add('system')
    $start = $true
    for ($i = 0; $i -lt $tokens.Count; $i++) {
        $token = $tokens[$i]
        if ($token.type -eq 'end') { $start = $true; continue }
        $first = $start
        $start = ($token.type -eq 'op' -and $token.value -eq ':' -and $token.depth -eq 0)
        if ($token.type -ne 'name') { continue }
        Test-SgiBudget -Context $Context
        if ($first) {
            $stop = $i
            while ($tokens[$stop].type -ne 'end') { $stop++ }
            $names = @(for ($n = $i + 1; $n -lt $stop; $n++) { if ($tokens[$n].type -eq 'name') { $tokens[$n].value } })
            if ($token.value -eq 'import' -or $token.value -eq 'from') {
                for ($n = 0; $n -lt $names.Count; $n++) {
                    $alias = if ($n + 2 -lt $names.Count -and $names[$n + 1] -ceq 'as') { $names[$n + 2] } else { $names[$n] }
                    if ($token.value -eq 'import' -and $names[$n] -cin 'subprocess', 'os') { $modules[$alias] = $names[$n] }
                    elseif ($token.value -eq 'from' -and $n -ge 2 -and $names[0] -cin 'subprocess', 'os' -and $script:PythonCalls[$names[0]] -ccontains $names[$n]) { $null = $functions.Add($alias) }
                }
                $i = $stop - 1
                continue
            }
            if ($token.value -in 'def', 'for', 'with', 'async') {
                # Parameters and loop targets hide an earlier fixed value.
                foreach ($name in $names) { if ($name -ceq 'in') { break }; if ($token.value -ne 'with' -or $names -ccontains 'as') { $null = $variables.Remove($name) } }
            }
            $equals = -1
            for ($n = $i + 1; $n -lt $stop; $n++) { if ($tokens[$n].depth -eq 0 -and $tokens[$n].value -in '=', '+=' -and $tokens[$n].type -eq 'op') { $equals = $n; break } }
            if ($equals -gt 0) {
                $simple = ($equals -eq $i + 1 -or ($tokens[$i + 1].value -eq ':' -and $tokens[$i + 1].type -eq 'op'))
                $cursor = @{ i = $equals + 1 }
                if ($simple -and $tokens[$cursor.i].type -ne 'end') {
                    $value = Get-SgiPythonExpression -Tokens $tokens -Cursor $cursor -Variables $variables -Context $Context
                    if ($tokens[$cursor.i].type -ne 'end') { $value = Get-SgiPythonValue }
                    if ($tokens[$equals].value -eq '+=') {
                        $old = if ($variables.ContainsKey($token.value)) { $variables[$token.value] } else { Get-SgiPythonValue }
                        if ($old.kind -eq 'list') { $value = Get-SgiPythonValue -Kind 'list' -Text '' -Items (@($old.items) + $(if ($value.kind -eq 'list') { @($value.items) } else { @(Get-SgiPythonValue) })) -Known ($old.known -and $value.known -and $value.kind -eq 'list') }
                        else { $value = Get-SgiPythonValue -Kind 'str' -Text ($old.text + $value.text) -Known ($old.known -and $value.known -and $value.kind -eq 'str') }
                    }
                    $variables[$token.value] = $value
                }
                else { for ($n = $i; $n -lt $equals; $n++) { if ($tokens[$n].type -eq 'name') { $null = $variables.Remove($tokens[$n].value) } } }
                # The value itself may start a process: keep scanning from it.
                if ($simple) { $i = $equals; continue }
            }
            elseif ($tokens[$i + 1].value -eq '.' -and $variables.ContainsKey($token.value) -and $i + 3 -lt $stop -and $tokens[$i + 3].value -eq '(') {
                $old = $variables[$token.value]
                $cursor = @{ i = $i + 4 }
                $change = $tokens[$i + 2].value
                if ($old.kind -eq 'list' -and $change -in 'append', 'extend' -and $tokens[$cursor.i].value -ne ')') {
                    $value = Get-SgiPythonExpression -Tokens $tokens -Cursor $cursor -Variables $variables -Context $Context
                    if ($change -eq 'append') { $added = @($value) } elseif ($value.kind -eq 'list') { $added = @($value.items) } else { $added = @(Get-SgiPythonValue) }
                    $variables[$token.value] = Get-SgiPythonValue -Kind 'list' -Text '' -Items (@($old.items) + $added) -Known ($old.known -and $value.known)
                }
                elseif ($old.kind -eq 'list') { $changed = $old.Clone(); $changed.known = $false; $variables[$token.value] = $changed }
            }
        }
        $call = -1
        $member = ($i -gt 0 -and $tokens[$i - 1].value -eq '.' -and $tokens[$i - 1].type -eq 'op')
        if (-not $member -and $modules.ContainsKey($token.value) -and $tokens[$i + 1].value -eq '.' -and $i + 3 -lt $tokens.Count -and $tokens[$i + 3].value -eq '(' -and $script:PythonCalls[$modules[$token.value]] -ccontains $tokens[$i + 2].value) { $call = $i + 4 }
        elseif (-not $member -and $functions.Contains($token.value) -and $tokens[$i + 1].value -eq '(') { $call = $i + 2 }
        elseif (-not $member -and $token.value -ceq '__import__' -and $i + 6 -lt $tokens.Count -and $tokens[$i + 2].type -eq 'str' -and $modules.ContainsKey($tokens[$i + 2].value) -and $tokens[$i + 4].value -eq '.' -and $tokens[$i + 6].value -eq '(' -and $script:PythonCalls[$modules[$tokens[$i + 2].value]] -ccontains $tokens[$i + 5].value) { $call = $i + 7 }
        if ($call -lt 0 -or ($i -gt 0 -and $tokens[$i - 1].value -ceq 'def')) { continue }
        if ($tokens[$call].type -eq 'op' -and $tokens[$call].value -eq ')') { continue }
        $cursor = @{ i = $call }
        if ($tokens[$call].value -ceq 'args' -and $tokens[$call + 1].value -eq '=') { $cursor.i += 2 }
        $value = Get-SgiPythonExpression -Tokens $tokens -Cursor $cursor -Variables $variables -Context $Context
        $where = if ($Path) { $Path + ':' + $token.line } else { $Location }
        $command = ConvertTo-SgiPythonCommand -Value $value
        if ($command -and $command -cne $script:PythonUnknown) { Invoke-SgiCommand -Text $command -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Location $where }
        if (-not $value.known) {
            Add-SgiUnverified -Context $Context -Code 'PYTHON_DYNAMIC'
            # Inline code is written for this one run, so a person can decide.
            if (-not $Path) { Add-SgiRuleDecision -Context $Context -Id 'SG-STOP-DYNAMIC-EXEC' -Location $where }
        }
        $i = $call - 1
    }
}

# The program text that a shell passes to "python -c".
function Get-SgiInlineCode([string]$Token) {
    if ($Token.Length -lt 2 -or $Token[0] -ne $Token[-1] -or $Token[0] -notin '"', "'") { return $Token }
    $body = $Token.Substring(1, $Token.Length - 2)
    if ($Token[0] -eq "'") { return $body.Replace("''", "'") }
    return [regex]::Replace($body, '\\(["\\$`])|`(["$`])', '$1$2')
}

# The files that psql would run: -f FILE, -fFILE, -qf FILE, --file[=]FILE, < FILE.
function Get-SgiPsqlFile([object[]]$Tokens) {
    for ($i = 1; $i -lt $Tokens.Count; $i++) {
        $token = $Tokens[$i]
        if ($token -in '|', '>', '>>') { return }
        $next = if ($i + 1 -lt $Tokens.Count) { $Tokens[$i + 1] } else { $null }
        if ($token -ceq '<' -or $token -ceq '--file' -or $token -cmatch '^-[aAbeEnqsStxXzw01]*f$' -or $token -ceq '--file=') { $next; $i++ }
        elseif ($token -cmatch '^(?:--file=|-[aAbeEnqsStxXzw01]*f)(.+)$') { $Matches[1] }
        elseif ($token -cmatch '^-[cdhopUvFLPRT]$|^--(?:command|dbname|host|port|username|set|variable|output|log-file)$') { $i++ }
    }
}

function Invoke-SgiSqlFile([string]$Path, [string]$Cwd, $Context, [int]$Depth) {
    if (-not $Path) { Add-SgiUnverified -Context $Context -Code 'PATH_UNKNOWN'; return }
    if ($Depth -gt 4) { Add-SgiUnverified -Context $Context -Code 'DEPTH_LIMIT'; return }
    $key = Get-SgiPathKey -Path $Path
    if ($Context.Active.Contains($key)) { Add-SgiUnverified -Context $Context -Code 'SCRIPT_CYCLE'; return }
    $text = Get-SgiScriptText -Path $Path -Context $Context
    if ([string]::IsNullOrEmpty($text)) { return }
    $Context.Active.Add($key)
    try {
        # Blank comments and strings but keep every offset, for the line number.
        $plain = [regex]::Replace($text, '--[^\r\n]*|/\*(?s:.*?)\*/|''(?>[^'']|'''')*''', [Text.RegularExpressions.MatchEvaluator]{ param($found) [regex]::Replace($found.Value, '[^\r\n]', ' ') }, [Text.RegularExpressions.RegexOptions]::CultureInvariant, [TimeSpan]::FromMilliseconds(250))
        $action = [pscustomobject]@{ kind = 'sql'; tool = $Context.Action.tool; content = $plain; cwd = $Cwd }
        $decision = Invoke-SumiGuardStopPolicy -Action $action -Rules $Context.Rules -Watch $Context.Watch -BudgetMilliseconds (Get-SgiTimeLimit -Context $Context)
        if ($decision.verdict -eq 'deny') {
            $line = 1
            $rule = $Context.Rules | Where-Object id -CEQ $decision.rule_id | Select-Object -First 1
            if ($null -ne $rule.regex) { $line = $plain.Substring(0, $rule.regex.Match($plain).Index).Split("`n").Count }
            Add-SgiDecision -Context $Context -Decision $decision -Location ($Path + ':' + $line)
        }
        # psql's own commands: \! runs a shell command, \i and \ir read a file.
        foreach ($meta in [regex]::Matches($plain, '(?m)^[ \t]*\\(?<name>!|ir?\b|include(?:_relative)?\b)[ \t]*')) {
            Test-SgiBudget -Context $Context
            $from = $meta.Index + $meta.Length
            $rest = ($text.Substring($from) -split '\r?\n', 2)[0].Trim()
            if (-not $rest) { continue }
            if ($meta.Groups['name'].Value -eq '!') { Invoke-SgiCommand -Text $rest -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Location ($Path + ':' + $text.Substring(0, $from).Split("`n").Count) }
            else {
                $base = if ($meta.Groups['name'].Value -in 'ir', 'include_relative') { [IO.Path]::GetDirectoryName($Path) } else { $Cwd }
                Invoke-SgiSqlFile -Path (Get-SgiPath -Token $rest -Cwd $base) -Cwd $Cwd -Context $Context -Depth ($Depth + 1)
            }
        }
    }
    finally { $null = $Context.Active.Remove($key) }
}

# Files a shell normally loads at start. They define aliases and run fixed
# setup through eval, so loading one is not by itself an unknown execution.
function Test-SgiProfilePath([string]$Path) {
    return ($Path -match '(?:^|[/\\])(?:\.(?:bashrc|bash_profile|bash_login|bash_aliases|profile|zshrc|zprofile|zshenv)|bin[/\\]activate|Scripts[/\\][Aa]ctivate(?:\.ps1)?|nvm\.sh)$')
}

# The rest of a statement that goes on after line $Offset (counted from 1): the
# line ends in "|", "(", "," or an operator, or the next one starts with "|".
$script:PowerShellOpen = '(?:[|(,+`]|\s-(?:and|or|xor|not|band|bor|[ci]?(?:eq|ne|gt|ge|lt|le|(?:not)?(?:like|match|contains|in)|replace|split)|join|is|isnot|as|f))$'
function Get-SgiPowerShellNext([string[]]$Lines, [int]$Offset) {
    $open = $Lines[$Offset - 1].Trim() -match $script:PowerShellOpen
    $rest = @()
    for ($i = $Offset; $i -lt $Lines.Count; $i++) {
        $line = $Lines[$i].Trim()
        if (-not $line -or $line.StartsWith('#')) { continue }
        if (-not $open -and -not $line.StartsWith('|')) { break }
        $rest += $line
        $open = $line -match $script:PowerShellOpen
        # Longer than any normal pipeline: treated as not known.
        if ($rest.Count -gt 20) { return 'iex' }
    }
    return ($rest -join ' ')
}

function Invoke-SgiScript([string]$Path, [string]$Cwd, $Context, [int]$Depth, [string]$Language, [switch]$Sourced, [switch]$PowerShell) {
    if (-not $Path) { Add-SgiUnverified -Context $Context -Code 'PATH_UNKNOWN'; return }
    $key = Get-SgiPathKey -Path $Path
    if ($Context.Active.Contains($key)) { Add-SgiUnverified -Context $Context -Code 'SCRIPT_CYCLE'; return }
    if ($Depth -gt 4) { Add-SgiUnverified -Context $Context -Code 'DEPTH_LIMIT'; return }
    $text = Get-SgiScriptText -Path $Path -Context $Context
    if ($null -eq $text) { return }
    $Context.Active.Add($key)
    $outer = $Context.Profile
    $outerDepth = $Context.PowerShellDepth
    # The depth of this file's own lines. What they start is deeper.
    $Context.PowerShellDepth = if ($PowerShell) { $Depth + 1 } else { -1 }
    $Context.Profile = ($Sourced -and ($outer -or (Test-SgiProfilePath -Path $Path)))
    $outerNext = $Context.PowerShellNext
    try {
        $lines = $text -split '\r?\n'
        if ($Language -eq 'python') {
            $Context.Lines += $lines.Count
            if ($Context.Lines -gt $script:MaxLines) {
                Add-SgiUnverified -Context $Context -Code 'LINE_LIMIT'
                $text = @($lines | Select-Object -First ([Math]::Max(0, $lines.Count - ($Context.Lines - $script:MaxLines)))) -join "`n"
            }
            Invoke-SgiPython -Text $text -Cwd $Cwd -Context $Context -Depth $Depth -Path $Path
            return
        }
        $offset = 0
        foreach ($line in $lines) {
            $offset++
            $Context.Work++
            Test-SgiBudget -Context $Context
            if (++$Context.Lines -gt $script:MaxLines) { Add-SgiUnverified -Context $Context -Code 'LINE_LIMIT'; return }
            $source = $line.Trim()
            if (-not $source -or $source.StartsWith('#') -or $source.StartsWith('//')) { continue }
            $location = $Path + ':' + $offset
            if ($PowerShell) { $Context.PowerShellNext = Get-SgiPowerShellNext -Lines $lines -Offset $offset }
            # An alias in a profile is only defined here, not run.
            if ($Context.Profile -and $source -match '^alias\s+[\w.-]+=(?:''[^'']*''|"[^"$`]*")$') { continue }
            if ($Language -eq 'node') {
                # Recognize common literal subprocess/child-process calls. Do
                # not treat print/log strings as executable shell commands.
                $call = [regex]::Match($source, '(?:^|[=;]\s*|\breturn\s+)(?:await\s+)?(?:(?:os\.)?system|subprocess\.(?:run|call|Popen|check_call|check_output)|(?:(?:[\w.]+|require\(["''](?:node:)?child_process["'']\))\.)?(?:execSync|execFileSync|execFile|exec|spawnSync|spawn))\s*\(\s*(?<arg>\[[^\]]*\]|"(?:[^"\\]|\\.)*"|''(?:[^''\\]|\\.)*'')(?:\s*,\s*(?<args>\[[^\]]*\]))?')
                if ($call.Success) {
                    $arg = $call.Groups['arg'].Value
                    if ($arg.StartsWith('[')) { $arg = (@([regex]::Matches($arg, '"[^"\r\n]*"|''[^''\r\n]*''') | ForEach-Object { Get-SgiLiteral -Token $_.Value }) -join ' ') }
                    else { $arg = Get-SgiLiteral -Token $arg }
                    if ($arg -and $call.Groups['args'].Success) { $arg += ' ' + (@([regex]::Matches($call.Groups['args'].Value, '"[^"\r\n]*"|''[^''\r\n]*''') | ForEach-Object { Get-SgiLiteral -Token $_.Value }) -join ' ') }
                    if ($arg) { Invoke-SgiCommand -Text $arg -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Location $location }
                }
            }
            else { Invoke-SgiCommand -Text $source -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Location $location }
        }
    }
    finally { $null = $Context.Active.Remove($key); $Context.Profile = $outer; $Context.PowerShellDepth = $outerDepth; $Context.PowerShellNext = $outerNext }
}

function Invoke-SgiPackage([string]$Target, [string]$Cwd, $Context, [int]$Depth) {
    $path = Join-Path $Cwd 'package.json'
    $text = Get-SgiScriptText -Path $path -Context $Context
    if ($null -eq $text) { return }
    try { $data = ConvertFrom-Json $text }
    catch { Add-SgiUnverified -Context $Context -Code 'PACKAGE_INVALID'; return }
    $scripts = Get-SgiProperty -Object $data -Name 'scripts'
    if ($null -eq (Get-SgiProperty -Object $scripts -Name $Target)) { Add-SgiUnverified -Context $Context -Code 'PACKAGE_SCRIPT_MISSING'; return }
    foreach ($name in @("pre$Target", $Target, "post$Target")) {
        $command = Get-SgiProperty -Object $scripts -Name $name
        if ($command -isnot [string]) { continue }
        $lines = $text -split '\r?\n'
        $line = 1
        for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match ('"' + [regex]::Escape($name) + '"\s*:')) { $line = $i + 1; break } }
        Invoke-SgiCommand -Text $command -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Location ($path + ':' + $line)
    }
}

function Invoke-SgiMakeTarget([string]$Target, $Targets, $Visited, [string]$Path, [string]$Cwd, $Context, [int]$Depth) {
    Test-SgiBudget -Context $Context
    if ($Depth -gt 4) { Add-SgiUnverified -Context $Context -Code 'DEPTH_LIMIT'; return }
    if ($Visited.Contains($Target) -or -not $Targets.Contains($Target)) { return }
    $Visited.Add($Target)
    foreach ($dependency in $Targets[$Target].dependencies) { Invoke-SgiMakeTarget -Target $dependency -Targets $Targets -Visited $Visited -Path $Path -Cwd $Cwd -Context $Context -Depth ($Depth + 1) }
    foreach ($recipe in $Targets[$Target].recipes) { Invoke-SgiCommand -Text $recipe.text -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Location ($Path + ':' + $recipe.line) }
}

function Invoke-SgiMake([string]$Target, [string]$Cwd, $Context, [int]$Depth) {
    $path = Join-Path $Cwd 'Makefile'
    foreach ($name in 'GNUmakefile','makefile','Makefile') { if ([IO.File]::Exists((Join-Path $Cwd $name))) { $path = Join-Path $Cwd $name; break } }
    $text = Get-SgiScriptText -Path $path -Context $Context
    if ($null -eq $text) { return }
    $targets = [ordered]@{}
    $selected = $Target
    $current = ''
    $lineNo = 0
    foreach ($line in $text -split '\r?\n') {
        $lineNo++
        Test-SgiBudget -Context $Context
        if (++$Context.Lines -gt $script:MaxLines) { Add-SgiUnverified -Context $Context -Code 'LINE_LIMIT'; return }
        if ($line -match '^([^#\s.:=][^\s:=]*):\s*(?<deps>[^;#]*)(?:;\s*(?<recipe>.*))?$') {
            $current = $Matches[1]
            if (-not $selected) { $selected = $current }
            $targets[$current] = @{ dependencies = @($Matches.deps -split '\s+' | Where-Object { $_ -and $_ -ne '|' }); recipes = New-Object 'Collections.Generic.List[object]' }
            if ($Matches.ContainsKey('recipe') -and $Matches.recipe) { $targets[$current].recipes.Add(@{ text = $Matches.recipe.Trim().TrimStart('@','-','+'); line = $lineNo }) }
        }
        elseif ($current -and $line.StartsWith("`t")) {
            $targets[$current].recipes.Add(@{ text = $line.Trim().TrimStart('@','-','+'); line = $lineNo })
        }
    }
    if ($selected) { Invoke-SgiMakeTarget -Target $selected -Targets $targets -Visited (New-Object 'Collections.Generic.List[string]') -Path $path -Cwd $Cwd -Context $Context -Depth $Depth }
}

# --- A file fed to a program that runs its standard input ---
$script:FeedShell = @('sh', 'bash', 'zsh', 'dash', 'ksh', 'ash', 'pwsh', 'powershell')
$script:FeedSql = @('psql', 'mysql', 'mariadb', 'sqlite3', 'sqlcmd', 'duckdb', 'clickhouse-client')
$script:FeedWrapper = @('sudo', 'env', 'time', 'command', 'nohup', 'exec', 'nice', 'stdbuf', 'if', 'then', 'else', 'elif', 'do', 'while', 'until', '!', '{', '(', '&')
$script:FeedRemote = @('docker', 'podman', 'docker-compose', 'kubectl', 'ssh', 'wsl')
$script:FeedReader = @('cat', 'bat', 'type', 'gc', 'get-content', 'tac')
$script:FeedFilter = @('head', 'tail', 'sed', 'awk', 'gawk', 'grep', 'egrep', 'tr', 'cut', 'sort', 'uniq', 'envsubst')

function Get-SgiCommandName([string]$Token) {
    return (($Token.Trim('"', "'", '(', ')').Replace('\', '/') -replace '^.*/', '') -replace '\.exe$', '').ToLowerInvariant()
}

# Drop variables and prefixes such as "sudo -u app" in front of a program.
function Get-SgiBareCommand([object[]]$Tokens) {
    $i = 0
    while ($i -lt $Tokens.Count) {
        $token = [string]$Tokens[$i]
        if ($token -match '^\w+=') { $i++; if ($token.EndsWith('=') -and $i -lt $Tokens.Count -and $Tokens[$i] -match '^["'']') { $i++ }; continue }
        # "< x.sh bash" is the same as "bash < x.sh".
        if ($token -in '<', '>', '>>' -and $i + 2 -lt $Tokens.Count -and $Tokens[$i + 1] -notmatch '^[<>&(]') { $i += 2; continue }
        $name = $token.ToLowerInvariant()
        if ($name -eq 'timeout') { $i++; while ($i -lt $Tokens.Count -and $Tokens[$i] -match '^(?:-\S*|[\d.]+[smhd]?)$') { $i++ }; continue }
        if ($script:FeedWrapper -cnotcontains $name) { break }
        $i++
        while ($i -lt $Tokens.Count -and $Tokens[$i] -match '^-') { if ($Tokens[$i] -cmatch '^-[ugnC]$') { $i++ }; $i++ }
    }
    return , @($Tokens | Select-Object -Skip $i)
}

# The language that a command reads from standard input and runs, or ''.
function Get-SgiFeedLanguage([object[]]$Tokens, [int]$Nesting = 0) {
    $Tokens = Get-SgiBareCommand -Tokens $Tokens
    if (-not $Tokens.Count -or $Nesting -gt 3) { return '' }
    $name = Get-SgiCommandName -Token $Tokens[0]
    if ($script:FeedRemote -ccontains $name) {
        # "ssh host 'bash -s'" holds the remote command in one argument.
        $rest = @($Tokens | Select-Object -Skip 1 | ForEach-Object {
                $literal = $null
                if ($_ -match '\s') { $literal = Get-SgiLiteral -Token $_ }
                if ($name -eq 'ssh' -and $literal) { Get-SgiToken -Text $literal } else { $_ }
            })
        for ($i = $rest.Count - 1; $i -ge 0; $i--) {
            $inner = Get-SgiCommandName -Token $rest[$i]
            if ($script:FeedShell -ccontains $inner -or $script:FeedSql -ccontains $inner -or $inner -match '^(?:python[\d.]*|node)$') {
                return (Get-SgiFeedLanguage -Tokens @($rest | Select-Object -Skip $i) -Nesting ($Nesting + 1))
            }
        }
        return ''
    }
    $language = ''
    if ($script:FeedShell -ccontains $name -or $name -in 'iex', 'invoke-expression') { $language = 'shell' }
    elseif ($script:FeedSql -ccontains $name) { $language = 'sql' }
    elseif ($name -match '^python[\d.]*$') { $language = 'python' }
    elseif ($name -eq 'node') { $language = 'node' }
    if (-not $language) { return '' }
    $plain = 0
    for ($i = 1; $i -lt $Tokens.Count; $i++) {
        $token = [string]$Tokens[$i]
        $next = ''
        if ($i + 1 -lt $Tokens.Count) { $next = [string]$Tokens[$i + 1] }
        if ($token -in '<', '>', '>>') { $i++; if ($next -eq '&') { $i++ }; continue }
        if ($token -match '^(?:&|\d|\)|\})$') { continue }
        if ($language -eq 'sql') {
            if ($token -cmatch '^(?:-\w*c|--command(?:=.*)?)$' -and $name -in 'psql', 'duckdb') { return '' }
            if ($token -cmatch '^(?:-\w*e|-e.+|--execute(?:=.*)?)$' -and $name -in 'mysql', 'mariadb') { return '' }
            if ($token -cmatch '^(?:-[Qqi]|--query(?:=.*)?)$' -and $name -in 'sqlcmd', 'clickhouse-client') { return '' }
            if ($name -eq 'sqlite3' -and -not $token.StartsWith('-') -and ++$plain -gt 1) { return '' }
            continue
        }
        if ($token -in '-', '/dev/stdin') { return $language }
        if ($language -eq 'shell') {
            if ($token -ceq '-s') { return $language }
            if ($token -match '^(?:-[a-z]*c|-command|-file|-f)$') {
                if ($next -eq '-') { return $language }
                if ($token -in '-file', '-f') { return '' }
                # "sh -c 'psql app'" hands its input on to psql.
                $literal = Get-SgiLiteral -Token $next
                if (-not $literal) { return '' }
                $stage = New-Object 'Collections.Generic.List[string]'
                foreach ($part in @(Get-SgiToken -Text $literal)) { if ($part -in '|', ';', '&&', '||') { break }; $stage.Add($part) }
                return (Get-SgiFeedLanguage -Tokens $stage.ToArray() -Nesting ($Nesting + 1))
            }
            if ($token -match '^(?:-[a-z]*o|-executionpolicy|-ep|-ex)$') { $i++; continue }
        }
        elseif ($token -cmatch '^(?:-c|-m|-e|-p|--eval|--print)$') { return '' }
        if ($token.StartsWith('-')) { continue }
        return ''
    }
    return $language
}

# Files whose text a command writes to standard output.
function Get-SgiFeedSource([object[]]$Tokens, [string]$Cwd, $Context) {
    $Tokens = Get-SgiBareCommand -Tokens $Tokens
    if (-not $Tokens.Count) { return }
    $name = Get-SgiCommandName -Token $Tokens[0]
    $reader = $script:FeedReader -ccontains $name
    for ($i = 1; $i -lt $Tokens.Count; $i++) {
        $token = [string]$Tokens[$i]
        if ($token -in '>', '>>') { $i++; continue }
        if ($token -eq '<') { continue }
        $after = ($Tokens[$i - 1] -eq '<' -and ($i -lt 2 -or $Tokens[$i - 2] -ne '<'))
        if (-not $after -and -not $reader -and $script:FeedFilter -cnotcontains $name) { continue }
        if ($token -match '^-') { if ($token -in '-encoding', '-totalcount', '-tail', '-head', '-readcount', '-delimiter') { $i++ }; continue }
        if ($token -match '^\(' -or $token -in '&', ')', '}') { continue }
        $path = Get-SgiPath -Token $token.TrimEnd(')') -Cwd $Cwd
        # "head -n 5 x.sh": a number or a pattern is not a missing file.
        if (-not $after -and -not $reader) {
            if (-not $path) { continue }
            if (-not [IO.File]::Exists($path) -and -not $Context.Session.files.ContainsKey((Get-SgiPathKey -Path $path)) -and -not @($Context.Planned | Where-Object { $_.path -eq $path }).Count) { continue }
        }
        [string]$path
    }
}

function Invoke-SgiFeed([string]$Segment, [object[]]$Tokens, [string]$Cwd, $Context, [int]$Depth) {
    if ($Segment -notmatch '[|<]' -or $Segment -notmatch '(?i)\b(?:(?:ba|z|da|k|a)?sh|pwsh|powershell|iex|invoke-expression|psql|mysql|mariadb|sqlite3|sqlcmd|duckdb|clickhouse-client|python[\d.]*|node|source)\b|(?:^|\s)\.\s') { return }
    $stages = New-Object 'Collections.Generic.List[object]'
    $stage = New-Object 'Collections.Generic.List[string]'
    foreach ($token in $Tokens) {
        if ($token -ceq '|') { $stages.Add($stage.ToArray()); $stage = New-Object 'Collections.Generic.List[string]' } else { $stage.Add($token) }
    }
    $stages.Add($stage.ToArray())
    $feeds = New-Object 'Collections.Generic.List[object]'
    for ($i = 0; $i -lt $stages.Count; $i++) {
        if (-not $stages[$i].Count) { continue }
        $bare = Get-SgiBareCommand -Tokens $stages[$i]
        if (-not $bare.Count) { continue }
        $name = Get-SgiCommandName -Token $bare[0]
        $language = Get-SgiFeedLanguage -Tokens $stages[$i]
        $sources = @()
        if ($language) {
            for ($n = 0; $n -lt $stages[$i].Count - 1; $n++) {
                # One "<" only: "<<" and "<<<" hold text, "<(" a command.
                if ($stages[$i][$n] -ne '<' -or ($n -gt 0 -and $stages[$i][$n - 1] -eq '<') -or $stages[$i][$n + 1] -match '^[<(]') { continue }
                # psql started directly reads this file through its own path.
                if ($i -eq 0 -and $name -eq 'psql') { continue }
                $sources += [string](Get-SgiPath -Token $stages[$i][$n + 1].TrimEnd(')') -Cwd $Cwd)
            }
            if ($i -gt 0) { $sources += @(Get-SgiFeedSource -Tokens $stages[0] -Cwd $Cwd -Context $Context) }
        }
        # bash <(cat x.sh), source <(cat x.sh), bash <<< "$(cat x.sh)"
        $inner = [regex]::Match(($stages[$i] -join ' '), '< ?\((?<command>[^()]*)\)|< < < "?\$\((?<command>[^()]*)\)')
        if ($inner.Success) {
            $kind = $language
            if ($script:FeedShell -ccontains $name -or $name -in 'source', '.') { $kind = 'shell' }
            elseif ($script:FeedSql -ccontains $name) { $kind = 'sql' }
            if ($kind) {
                $language = $kind
                $command = $inner.Groups['command'].Value.Trim()
                if ($command.StartsWith('<')) { $command = 'cat ' + $command.Substring(1) }
                $sources += @(Get-SgiFeedSource -Tokens @(Get-SgiToken -Text $command) -Cwd $Cwd -Context $Context)
            }
        }
        foreach ($source in @($sources | Select-Object -Unique)) { $feeds.Add(@{ path = $source; language = $language; encoded = ($i -gt 1 -and $Segment -match '\|\s*base64\s+(?:-d|--decode)\s*\|') }) }
    }
    foreach ($feed in $feeds) {
        # "cat x | base64 -d | sh" is checked like "base64 -d x | sh".
        if ($feed.encoded -and $feed.language -eq 'shell' -and $feed.path -and -not $feed.path.Contains("'")) {
            Invoke-SgiCommand -Text ("base64 -d '" + $feed.path + "' | sh") -Cwd $Cwd -Context $Context -Depth ($Depth + 1)
            continue
        }
        $next = @{ Path = $feed.path; Cwd = $Cwd; Context = $Context; Depth = ($Depth + 1) }
        if ($feed.language -eq 'sql') { Invoke-SgiSqlFile @next } else { Invoke-SgiScript -Language $feed.language @next }
    }
}

# In PowerShell a line that starts with a variable only reads it: "$_ -and $x"
# or "$list | Sort-Object". Running it takes "&", "." or a command such as iex.
# True only when nothing in the segment could run something. Any doubt is false.
$script:PowerShellReader = '^(?:(?:Get|Test|Select|Where|Sort|Group|Measure|Format|ConvertTo|ConvertFrom|Write|Join|Split|Compare|Resolve|Out|ForEach)-[A-Za-z]+|(?:Set|Add)-Content|Add-Member|[%?]|where|select|sort|foreach|if)$'
function Test-SgiPowerShellRead([string]$Segment, [string]$Next) {
    if ($Segment.Contains("`n")) { return $false }
    # A backtick at the end only joins the next line.
    $Segment = (($Segment + ' ' + $Next) -replace '`(?=\s)', '').Trim()
    $text = $Segment
    # A quoted string is data, unless "$(...)" runs something or it names a
    # method. An escape can hide where it ends.
    if ($Segment -notmatch '`|\\"') { $text = @(Get-SgiToken -Text $Segment | ForEach-Object { if ($_.StartsWith("'") -or ($_.StartsWith('"') -and -not $_.Contains('$('))) { "''" } else { $_ } }) -join ' ' }
    if ($text -match '(?i)&|\b(?:iex|icm|saps)\b|invoke|scriptblock|\bprocess\]|\bstart\b|(?:^|[({|=;])\s*\.(?:\s|[$"''(])|\.\s*[$"''(]') { return $false }
    # Every command in it, after "(", "{", "|" or "=", must be a known reader.
    # A word after "@{" is the name of a value, not a command.
    foreach ($found in [regex]::Matches($text, '(?:[(|=]|(?<!@)\{)\s*(?<name>[^\s$"''@\[\](){}|=!,;+-][^\s(){}|;,]*)')) {
        $name = $found.Groups['name'].Value
        if ($name -notmatch '^\d[\d.]*$' -and $name -notmatch $script:PowerShellReader) { return $false }
    }
    return $true
}

function Test-SgiPowerShellSink([object[]]$Tokens) {
    for ($i = 0; $i -lt $Tokens.Count - 1; $i++) {
        if ($Tokens[$i] -cne '|') { continue }
        $stage = @($Tokens | Select-Object -Skip ($i + 1))
        if ($stage[0] -ceq '&' -and $stage.Count -gt 1) { $stage = @($stage | Select-Object -Skip 1); if ($stage[0].StartsWith('$')) { return $true } }
        if ((Get-SgiCommandName -Token $stage[0]) -eq 'cmd') { return $true }
        $end = [array]::IndexOf($stage, '|')
        if ($end -gt 0) { $stage = @($stage | Select-Object -First $end) }
        if (Get-SgiFeedLanguage -Tokens $stage) { return $true }
    }
    return $false
}

function Invoke-SgiCommand([string]$Text, [string]$Cwd, $Context, [int]$Depth = 0, [string]$Location = '') {
    Test-SgiBudget -Context $Context
    if ($Depth -gt 4) { Add-SgiUnverified -Context $Context -Code 'DEPTH_LIMIT'; return }
    if ($script:Utf8.GetByteCount($Text) -gt $script:MaxBytes) { Add-SgiUnverified -Context $Context -Code 'PAYLOAD_TOO_LARGE'; return }
    # Keep the original policy's contextual decisions for the complete input.
    # A second direct pass on separated commands could lose a branch switch
    # or turn heredoc data into a command. Nested source gets its own pass.
    if ($Depth -gt 0) { Invoke-SgiRule -Text $Text -Cwd $Cwd -Context $Context -Location $Location }
    $view = Get-SgiShellView -Text $Text -Context $Context -Depth $Depth
    if ($null -ne $view -and $view.writes.Count) { Add-SgiShellWrite -View $view -Cwd $Cwd -Context $Context -Depth $Depth }
    $Text = [regex]::Replace($Text, '(?m)<<[ \t]*''(\w+)''[^\r\n]*\r?\n(?s:.*?)^\1\r?$', '')
    # A new line starts a new command, so "bash x.sh" on line 2 is read as well.
    $lines = @($Text)
    if ($null -ne $view -and $view.lines.Count) { $lines = $view.lines }
    foreach ($segment in @($lines | ForEach-Object { Get-SgiSegment -Text $_ })) {
        if (-not $segment -or $segment.StartsWith('#')) { continue }
        $Context.Work++
        Test-SgiBudget -Context $Context
        $tokens = @(Get-SgiToken -Text $segment)
        if (-not $tokens.Count) { continue }
        $called = ($tokens[0] -ceq '&')
        if ($called) { $tokens = @($tokens | Select-Object -Skip 1) }
        if (-not $tokens.Count) { continue }
        $exe = $tokens[0].Trim('"',"'").Replace('\','/') -replace '^.*/','' -replace '\.exe$',''
        $exe = $exe.ToLowerInvariant()
        if ($Depth -gt 0 -and $exe -match $(if ($called) { '^\$\{?[a-z_][\w:]*\}?\)*$' } else { '^\$\{?[a-z_][\w:]*\}?$' }) -and ($tokens.Count -eq 1 -or $tokens[1] -ne '=') -and
            ($called -or $Depth -ne $Context.PowerShellDepth -or -not (Test-SgiPowerShellRead -Segment $segment -Next $Context.PowerShellNext))) { Add-SgiRuleDecision -Context $Context -Id 'SG-STOP-DYNAMIC-EXEC' -Location $Location; continue }
        # "} | iex" at the end of a block: what the block returns is run.
        if ($Depth -eq $Context.PowerShellDepth -and $tokens[0] -match '^[|})]' -and (Test-SgiPowerShellSink -Tokens $tokens)) { Add-SgiRuleDecision -Context $Context -Id 'SG-STOP-DYNAMIC-EXEC' -Location $Location; continue }
        # Evaluate fixed data fed to a shell, without executing the producer.
        $pipe = [regex]::Match($segment, '^(?:echo|printf(?:\s+[''"]?%s[''"]?)?)\s+(?<data>(?:"(?:[^"\\]|\\.)*"|''[^'']*''|[^"''|;\r\n])+?)\s*\|\s*(?:(?<decode>base64\s+(?:-d|--decode))\s*\|\s*)?(?:bash|sh|zsh|dash|pwsh|powershell)(?:\.exe)?\s*$')
        if ($pipe.Success) {
            $parts = @()
            $known = $true
            foreach ($token in @(Get-SgiToken -Text $pipe.Groups['data'].Value)) {
                $literal = Get-SgiLiteral -Token $token
                if ($null -eq $literal) { $known = $false; break }
                $parts += $literal
            }
            $payload = if ($known) { $parts -join ' ' } else { $null }
            if ($pipe.Groups['decode'].Success -and $null -ne $payload) {
                try { $payload = $script:Utf8.GetString([Convert]::FromBase64String($payload)) } catch { $payload = $null }
            }
            if ($null -eq $payload) { Add-SgiRuleDecision -Context $Context -Id 'SG-STOP-DYNAMIC-EXEC' -Location $Location }
            elseif ($script:Utf8.GetByteCount($payload) -le $script:MaxBytes) { Invoke-SgiCommand -Text $payload -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Location $Location }
            else { Add-SgiUnverified -Context $Context -Code 'PAYLOAD_TOO_LARGE' }
            continue
        }
        if ($segment -match '^base64\s+(?:-d|--decode)(?:\s+(?<file>[^|]+?))?\s*\|\s*(?:sh|bash|zsh|dash)\s*$') {
            $file = $Matches['file']
            if ($file) {
                $encoded = Get-SgiScriptText -Path (Get-SgiPath -Token $file.Trim() -Cwd $Cwd) -Context $Context
                if ($null -ne $encoded) {
                    try { $decoded = $script:Utf8.GetString([Convert]::FromBase64String($encoded)) }
                    catch { $decoded = $null }
                    if ($null -eq $decoded) { Add-SgiRuleDecision -Context $Context -Id 'SG-STOP-DYNAMIC-EXEC' -Location $Location }
                    else { Invoke-SgiCommand -Text $decoded -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Location $Location }
                }
            }
            else { Add-SgiRuleDecision -Context $Context -Id 'SG-STOP-DYNAMIC-EXEC' -Location $Location }
            continue
        }
        $shell = $exe -in 'sh','bash','zsh','dash','pwsh','powershell'
        $eval = $exe -in 'eval','iex','invoke-expression'
        if ($shell -or $eval) {
            $index = -1
            for ($i = 1; $i -lt $tokens.Count; $i++) { if ($tokens[$i] -match '^(?:-c|-lc|-command|-encodedcommand|-enc|-ec|-e|-file|-f)$') { $index = $i; break } }
            if ($eval -or ($index -gt 0 -and $tokens[$index] -notin '-file','-f')) {
                if ($eval) { $index = 0; if ($tokens.Count -gt 1 -and $tokens[1] -eq '-Command') { $index = 1 } }
                $payload = $null
                if ($tokens.Count -gt ($index + 1)) {
                    $payload = Get-SgiLiteral -Token $tokens[$index + 1]
                    if ($eval -and $tokens.Count -gt ($index + 2)) {
                        $parts = @()
                        for ($i = $index + 1; $i -lt $tokens.Count; $i++) { $parts += ,(Get-SgiLiteral -Token $tokens[$i]) }
                        if ($parts -contains $null) { $payload = $null } else { $payload = $parts -join ' ' }
                    }
                }
                if ($shell -and $exe -in 'pwsh','powershell' -and $index -gt 0 -and $tokens[$index] -in '-encodedcommand','-enc','-ec','-e' -and $null -ne $payload) {
                    try { $payload = (New-Object Text.UnicodeEncoding($false,$false,$true)).GetString([Convert]::FromBase64String($payload)) } catch { $payload = $null }
                }
                if ($null -eq $payload) { Add-SgiRuleDecision -Context $Context -Id 'SG-STOP-DYNAMIC-EXEC' -Location $Location }
                elseif ($script:Utf8.GetByteCount($payload) -le $script:MaxBytes) {
                    $outer = $Context.PowerShellDepth
                    $Context.PowerShellDepth = if ($exe -in 'pwsh','powershell') { $Depth + 1 } else { -1 }
                    try { Invoke-SgiCommand -Text $payload -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Location $Location }
                    finally { $Context.PowerShellDepth = $outer }
                }
                else { Add-SgiUnverified -Context $Context -Code 'PAYLOAD_TOO_LARGE' }
                continue
            }
        }
        Test-SgiTaint -Context $Context -Text $segment -Cwd $Cwd -Location $Location
        Invoke-SgiFeed -Segment $segment -Tokens $tokens -Cwd $Cwd -Context $Context -Depth $Depth
        if ($exe -in 'cd','set-location','pushd' -and $tokens.Count -eq 2) {
            $next = Get-SgiPath -Token $tokens[1] -Cwd $Cwd
            if ($next -and [IO.Directory]::Exists($next)) { $Cwd = $next }
            continue
        }
        # psql is often started with its password variable or as another user.
        $psql = [regex]::Match($segment, '^(?:\w+=(?:"[^"]*"|''[^'']*''|[^\s"'']*)\s+|(?:sudo|env|time|command)\s+(?:-u\s+\S+\s+|-\S+\s+)*|&\s*)*(?=(?:"(?:[^"]*[/\\])?|''(?:[^'']*[/\\])?|(?:[^\s"'';&|<>]*[/\\])?)psql(?:\.exe)?["'']?(?:\s|$))')
        if ($psql.Success) {
            foreach ($name in @(Get-SgiPsqlFile -Tokens @(Get-SgiToken -Text $segment.Substring($psql.Length)))) {
                if ($name -and $name -ne '-') { Invoke-SgiSqlFile -Path (Get-SgiPath -Token $name -Cwd $Cwd) -Cwd $Cwd -Context $Context -Depth ($Depth + 1) }
            }
            continue
        }
        if ($exe -in 'source','.') {
            # Process substitution, "source <(...)", has no file to read.
            if ($tokens.Count -lt 2 -or $tokens[1] -in '<','>','|') { Add-SgiUnverified -Context $Context -Code 'PATH_UNKNOWN'; continue }
            Invoke-SgiScript -Path (Get-SgiPath -Token $tokens[1] -Cwd $Cwd) -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Language 'shell' -Sourced
            continue
        }
        $fileToken = $null
        $language = 'shell'
        if ($shell -or $exe -match '^(?:python[\d.]*|node)$') {
            if ($exe -match '^python') { $language = 'python' }
            elseif ($exe -eq 'node') { $language = 'node' }
            if ($shell -and $index -gt 0 -and $tokens[$index] -in '-file','-f' -and $tokens.Count -gt ($index + 1)) { $fileToken = $tokens[$index + 1] }
            else {
                for ($i = 1; $i -lt $tokens.Count; $i++) {
                    if ($language -eq 'python' -and $tokens[$i] -ceq '-c') {
                        if ($i + 1 -lt $tokens.Count) { Invoke-SgiPython -Text (Get-SgiInlineCode -Token $tokens[$i + 1]) -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Location $Location }
                        break
                    }
                    if ($tokens[$i] -in '-c','-e','-m','-p','-Command','-EncodedCommand') { break }
                    if ($tokens[$i].StartsWith('-')) { continue }
                    # "bash < x.sh" was read as a feed above. "bash <(...)" has
                    # no file to read unless the feed found one.
                    if ($tokens[$i] -eq '<' -and $i + 1 -lt $tokens.Count -and $tokens[$i + 1].StartsWith('(')) { Add-SgiUnverified -Context $Context -Code 'PATH_UNKNOWN' }
                    if ($tokens[$i] -notin '|','<','>','>>') { $fileToken = $tokens[$i] }
                    break
                }
            }
        }
        elseif ($tokens[0] -match '^(?:["'']?\.{1,2}[/\\]|["'']?[/\\]|["'']?[a-zA-Z]:[/\\])' -and ($tokens[0].Trim('"',"'") -match '(?:\.(?:sh|bash|ps1|py|js|mjs|cjs)$|[/\\][^./\\]+$)')) {
            $fileToken = $tokens[0]
            if ($fileToken -match '\.py["'']?$') { $language = 'python' }
            if ($fileToken -match '\.(?:js|mjs|cjs)["'']?$') { $language = 'node' }
        }
        if ($fileToken) {
            $path = Get-SgiPath -Token $fileToken -Cwd $Cwd
            # These are the trusted Guard entry points themselves. Their
            # read-only subcommands contain unreachable approval/removal code.
            $root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
            $readonlyApproval = (Join-Path $root 'tools/SumiGuardApprove.ps1')
            $readonlyCli = (Join-Path $root 'sumi.ps1')
            $fileIndex = [array]::IndexOf($tokens, $fileToken)
            $subcommand = if ($fileIndex -lt ($tokens.Count - 1)) { Get-SgiLiteral -Token $tokens[$fileIndex + 1] } else { '' }
            if (($path -eq $readonlyApproval -and $subcommand -eq 'List') -or ($path -eq $readonlyCli -and $subcommand -in 'status','doctor','test','update','')) { continue }
            # "bash x.ps1" is not PowerShell. "./x.ps1" is, only when PowerShell
            # starts it: another shell goes by the first line of the file.
            $native = ($path -match '\.ps1$' -and ($exe -in 'pwsh','powershell' -or (-not $shell -and $language -eq 'shell' -and ($Depth -eq $Context.PowerShellDepth -or ($Depth -eq 0 -and [string]$Context.Action.tool -ceq 'PowerShell')))))
            Invoke-SgiScript -Path $path -Cwd $Cwd -Context $Context -Depth ($Depth + 1) -Language $language -PowerShell:$native
        }
        elseif ($exe -in 'npm','pnpm' -and $tokens.Count -ge 2) {
            $target = $null
            if ($tokens[1] -in 'run','run-script' -and $tokens.Count -ge 3) { $target = Get-SgiLiteral -Token $tokens[2] }
            elseif ($tokens[1] -in 'test','start','build') { $target = $tokens[1] }
            if ($target) { Invoke-SgiPackage -Target $target -Cwd $Cwd -Context $Context -Depth ($Depth + 1) }
        }
        elseif ($exe -eq 'make') {
            $target = ''
            if ($tokens.Count -ge 2 -and -not $tokens[1].StartsWith('-')) { $target = [string](Get-SgiLiteral -Token $tokens[1]) }
            Invoke-SgiMake -Target $target -Cwd $Cwd -Context $Context -Depth ($Depth + 1)
        }
    }
}

function Invoke-SumiGuardInspection {
    <#
    .SYNOPSIS
    Evaluates direct actions and bounded local script and session observations.
    .OUTPUTS
    Decision, bound content hash, unverified reason codes and elapsed time.
    #>
    [CmdletBinding()]
    param($Action, [object[]]$Rules, [string]$StateDirectory, [ValidateRange(1,10000)][int]$BudgetMilliseconds = 1500, [ValidateRange(0,60000)][int]$HardLimitMilliseconds = 0)
    if ($HardLimitMilliseconds -eq 0) { $HardLimitMilliseconds = $BudgetMilliseconds * 4 }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $context = @{ Action = $Action; Rules = $Rules; Watch = $watch; Budget = $BudgetMilliseconds; HardLimit = $HardLimitMilliseconds; Work = 0; Decision = $null; Unverified = New-Object 'Collections.Generic.List[string]'; Hashes = New-Object 'Collections.Generic.List[string]'; Active = New-Object 'Collections.Generic.List[string]'; Lines = 0; Session = Get-SgiEmptySession; Lock = $null; StatePath = ''; Changed = $false; Profile = $false; PowerShellDepth = -1; PowerShellNext = ''; Planned = New-Object 'Collections.Generic.List[object]' }
    $timeout = $false
    $directCompleted = $false
    try {
        # Retain the direct policy, including non-approvable file/secret guards.
        Add-SgiDecision -Context $context -Decision (Invoke-SumiGuardStopPolicy -Action $Action -Rules $Rules -Watch $watch -BudgetMilliseconds $HardLimitMilliseconds)
        $directCompleted = $true
        Test-SgiBudget -Context $context
        if ($Action.kind -in 'shell','file_write') {
            $cwd = [string]$Action.cwd
            if (-not $cwd) { $cwd = (Get-Location).ProviderPath }
            if ($Action.kind -eq 'shell' -or $null -eq $context.Decision) { Open-SgiSession -Context $context -Action $Action -StateDirectory $StateDirectory }
            # Nothing found in a script can change a stop that cannot be approved.
            if ($null -ne $context.Decision -and -not $context.Decision.approvable) { }
            elseif ($Action.kind -eq 'shell') { Invoke-SgiCommand -Text $Action.content -Cwd $cwd -Context $context }
            elseif ($null -eq $context.Decision) { Add-SgiWrittenScript -Context $context -Action $Action -Cwd $cwd }
        }
        Test-SgiBudget -Context $context
    }
    catch {
        if ($_.Exception.Message -eq 'INSPECTION_TIMEOUT' -or $_.Exception -is [Text.RegularExpressions.RegexMatchTimeoutException] -or $_.Exception.InnerException -is [Text.RegularExpressions.RegexMatchTimeoutException]) {
            $timeout = $true
            Add-SgiUnverified -Context $context -Code 'TIME_LIMIT'
        }
        elseif ($directCompleted) { Add-SgiUnverified -Context $context -Code 'INSPECTION_FAILED' }
        else { throw }
    }
    finally { Close-SgiSession -Context $context }
    $decision = $context.Decision
    # A stop found before the time ran out stays. Only the rest is unverified.
    if ($null -eq $decision) { $decision = [pscustomobject]@{ verdict = 'none'; rule_id = 'none'; reason_ja = ''; approvable = $false; location = '' } }
    $approvalHash = $Action.content_hash
    if ($context.Hashes.Count) { $approvalHash = Get-SumiGuardContentHash -Kind $Action.kind -Tool $Action.tool -Content ($Action.content_hash + "`n" + ($context.Hashes -join "`n")) }
    return [pscustomobject]@{ decision = $decision; content_hash = $approvalHash; unverified = $context.Unverified.ToArray(); elapsed_ms = $watch.ElapsedMilliseconds; timed_out = $timeout }
}

Export-ModuleMember -Function Invoke-SumiGuardInspection
