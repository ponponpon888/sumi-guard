Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# Text that a POSIX shell command only writes to a file is data, not something
# that runs. This module finds such text. It reads the command as a string: no
# file, process, variable or network access.
#
# It only ever answers "this part is certainly data". Anything it cannot read,
# or that might still run in the same command, stays in the view, so the rules
# see it exactly as before.

$script:MaxChars = 131072
$script:MaxTokens = 8000
$script:Timeout = [TimeSpan]::FromMilliseconds(250)
$script:Culture = [Text.RegularExpressions.RegexOptions]::CultureInvariant
$script:Lexer = New-Object Text.RegularExpressions.Regex(('\G(?:' + (@(
                '(?<space>(?:[ \t\r]|\\\r?\n)+)'
                '(?<nl>\n)'
                '(?<comment>#[^\n]*)'
                '(?<here><<(?!<)(?<dash>-?)[ \t]*(?:''(?<q1>[^''\r\n]+)''|"(?<q2>[^"\r\n]+)"|\\(?<q3>\w+)|(?<plain>[\w.-]+)))'
                '(?<redir>&>>?|(?:\d+|\{\w+\})?(?:<<<|>>|>\||>&|<&|<>|[<>]))'
                '(?<sep>&&|\|\||\|&|;;|[;&|()\x60])'
                '(?<word>(?>\$''(?>[^''\\]|\\.)*''|''[^'']*''|"(?>[^"\\]|\\.)*"|\\.|[^\s''"\\;&|()<>\x60])+)'
            ) -join '|') + ')'), ($script:Culture -bor [Text.RegularExpressions.RegexOptions]::Singleline), $script:Timeout)

# A substitution runs while the text is being written.
$script:Substitution = '(?:^|[^\\])(?:\\\\)*(?:\$\(|\x60)'
$script:DataExtension = '\.(?:json|jsonl|ndjson|md|markdown|txt|csv|tsv|ya?ml|toml|xml|html?|css|log|ini|cfg|conf|rst|svg|patch|diff)$'
$script:RunnerFile = '^(?:package\.json|(?:docker-)?compose[\w.-]*\.ya?ml)$'
# Files that a later shell, git or the system runs without naming them.
$script:AutoRun = '(?:^|[/\\])(?:\.(?:bashrc|bash_profile|bash_login|bash_aliases|bash_logout|profile|zshrc|zprofile|zshenv|zlogin|envrc)|crontab)$|\.git[/\\]hooks[/\\]|\.husky[/\\]|^[/\\]etc[/\\]|[/\\]cron|systemd|LaunchAgents|Startup[/\\]|\$PROFILE'

$script:Prefix = @('if', 'then', 'else', 'elif', 'do', 'while', 'until', 'time', '!', '{', 'nohup', 'sudo', 'env', 'command', 'exec', 'builtin', 'nice', 'stdbuf')
$script:Kind = @{
    shell = @('sh', 'bash', 'zsh', 'dash', 'ksh', 'ash', 'fish', 'pwsh', 'powershell', 'cmd', 'source', '.', 'eval', 'iex', 'invoke-expression', 'trap')
    feed = @('psql', 'mysql', 'mariadb', 'sqlite3', 'sqlcmd', 'duckdb', 'mongo', 'mongosh', 'redis-cli', 'valkey-cli', 'clickhouse-client', 'ssh', 'docker', 'podman', 'kubectl', 'xargs', 'parallel', 'crontab', 'at', 'batch', 'expect', 'osascript', 'wsl', 'supabase')
    interpreter = @('node', 'ruby', 'perl', 'php', 'bun', 'deno', 'tsx', 'ts-node', 'uv', 'awk', 'gawk')
    runner = @('make', 'gmake', 'npm', 'pnpm', 'yarn', 'npx', 'bunx', 'pytest', 'tox', 'nox', 'poetry', 'pipenv', 'bats', 'jest', 'vitest', 'docker-compose', 'just', 'task')
    copy = @('cp', 'mv', 'ln', 'install', 'rsync')
    safe = @('cat', 'tee', 'echo', 'printf', 'ls', 'wc', 'head', 'tail', 'grep', 'egrep', 'fgrep', 'rg', 'sort', 'uniq', 'diff', 'cmp', 'jq', 'mkdir', 'touch', 'rm', 'rmdir', 'chmod', 'cd', 'pwd', 'true', 'false', 'test', '[', '[[', 'stat', 'file', 'sha256sum', 'md5sum', 'set', 'export', 'unset', 'sleep', 'date', 'basename', 'dirname', 'realpath', 'tr', 'cut', 'sed', 'nl', 'column', 'tree', 'du', 'exit', 'return', ':', 'read', 'for', 'case', 'esac', 'fi', 'done', 'in', '}', 'git')
}

function Get-SgwPlain([string]$Word) {
    return [regex]::Replace($Word, '\\(.)|["'']', '$1')
}

# Quotes are dropped but a backslash stays, so Windows paths split as well.
function Get-SgwLeaf([string]$Word) {
    return ($Word -replace '["'']', '').Split([char[]]'/\')[-1]
}

# The value is not fixed in the text. Only the last part of a path matters: a
# variable directory still names a known file.
function Test-SgwDynamic([string]$Word, [switch]$Whole) {
    $open = [regex]::Replace($Word, '''[^'']*''', 'x').Replace('"', '')
    if (-not $Whole) { $open = $open.Split('/')[-1] }
    return ($open -match '[$\x60*?]')
}

function Get-SgwCommand {
    return @{ pipe = 0; stage = 0; words = New-Object 'Collections.Generic.List[object]'; redirects = New-Object 'Collections.Generic.List[object]'; here = New-Object 'Collections.Generic.List[object]'; exe = ''; kind = 'none'; arguments = @() }
}

function Resolve-SgwCommandKind($Command) {
    $words = $Command.words
    for ($i = 0; $i -lt $words.Count; $i++) {
        $word = Get-SgwPlain -Word $words[$i].text
        if ($word -match '^\w+\+?=' -or $script:Prefix -ccontains $word) { continue }
        if ($i -gt 0 -and $word.StartsWith('-') -and (Get-SgwPlain -Word $words[$i - 1].text) -match '^(?:sudo|env|nice|stdbuf|exec|command|-\S*)$') { continue }
        if ($word -ceq 'timeout') { while ($i + 1 -lt $words.Count -and $words[$i + 1].text -match '^(?:-\S*|[\d.]+[smhd]?)$') { $i++ }; continue }
        $name = ((Get-SgwLeaf -Word $words[$i].text) -replace '\.exe$', '').ToLowerInvariant()
        $Command.exe = $name
        $Command.arguments = @(for ($n = $i + 1; $n -lt $words.Count; $n++) { $words[$n] })
        $Command.kind = 'unknown'
        if ($name -match '^python[\d.]*$') { $Command.kind = 'interpreter' }
        foreach ($kind in $script:Kind.Keys) { if ($script:Kind[$kind] -ccontains $name) { $Command.kind = $kind } }
        if ($word -match '[/\\]' -and $word -notmatch '^(?:/usr)?(?:/local)?/bin/') { if ($Command.kind -in 'safe', 'copy') { $Command.kind = 'unknown' } }
        if ($name -eq 'find' -and @($Command.arguments | Where-Object { $_.text -match '^-(?:exec|ok)' }).Count) { $Command.kind = 'feed' }
        elseif ($name -eq 'find') { $Command.kind = 'safe' }
        return
    }
}

# $null when the text cannot be read with certainty. Lines receives the command
# lines without here-document bodies and comments.
function Get-SgwCommandList([string]$Text, $Lines) {
    $line = New-Object Text.StringBuilder
    $commands = New-Object 'Collections.Generic.List[object]'
    $current = Get-SgwCommand
    $commands.Add($current)
    $pending = New-Object 'Collections.Generic.List[object]'
    $redirect = $null
    $position = 0
    $count = 0
    while ($position -lt $Text.Length) {
        if (++$count -gt $script:MaxTokens) { return $null }
        $match = $script:Lexer.Match($Text, $position)
        if (-not $match.Success) { return $null }
        $position += $match.Length
        if (-not $match.Groups['comment'].Success) { $null = $line.Append($match.Value) }
        if ($match.Groups['space'].Success -or $match.Groups['comment'].Success) { continue }
        if ($match.Groups['word'].Success) {
            $word = @{ text = $match.Value; start = $match.Index; length = $match.Length }
            if ($null -ne $redirect) { $redirect.target = $match.Value; $redirect = $null }
            else { $current.words.Add($word) }
            continue
        }
        $redirect = $null
        if ($match.Groups['here'].Success) {
            $name = $match.Groups['q1'].Value + $match.Groups['q2'].Value + $match.Groups['q3'].Value + $match.Groups['plain'].Value
            # A delimiter made of several quoted parts is not handled.
            if ($position -lt $Text.Length -and $Text[$position] -notmatch '[\s;&|()<>]') { return $null }
            $here = @{ name = $name; tabs = ($match.Groups['dash'].Length -gt 0); literal = (-not $match.Groups['plain'].Success); start = 0; length = 0; body = '' }
            $current.here.Add($here)
            $pending.Add($here)
            continue
        }
        if ($match.Groups['redir'].Success) {
            $redirect = @{ op = $match.Value; target = '' }
            $current.redirects.Add($redirect)
            continue
        }
        if ($match.Groups['nl'].Success) {
            foreach ($here in $pending) {
                $indent = ''
                if ($here.tabs) { $indent = '\t*' }
                $end = (New-Object Text.RegularExpressions.Regex(('^' + $indent + [regex]::Escape($here.name) + '\r?(?=\n|\z)'), ($script:Culture -bor [Text.RegularExpressions.RegexOptions]::Multiline), $script:Timeout)).Match($Text, $position)
                if (-not $end.Success) { return $null }
                $here.start = $position
                $here.length = $end.Index - $position
                $here.body = $Text.Substring($position, $here.length)
                $position = [Math]::Min($Text.Length, $end.Index + $end.Length + 1)
            }
            $pending.Clear()
            # A line may end in "|" or "&&" and continue on the next one.
            if ($current.words.Count -eq 0 -and $current.redirects.Count -eq 0) { continue }
            $Lines.Add($line.ToString().Trim())
            $null = $line.Clear()
        }
        $next = Get-SgwCommand
        $next.pipe = $current.pipe
        if ($match.Value -in '|', '|&') { $next.stage = $current.stage + 1 } else { $next.pipe++ }
        $current = $next
        $commands.Add($current)
    }
    if ($pending.Count) { return $null }
    $Lines.Add($line.ToString().Trim())
    foreach ($command in $commands) { Resolve-SgwCommandKind -Command $command }
    return , @($commands | Where-Object { $_.words.Count -or $_.redirects.Count })
}

# Files that receive standard output. $null when a target is not a plain file.
function Get-SgwOutputFile($Command) {
    $files = @()
    foreach ($item in $Command.redirects) {
        if ($item.op -match '^(?:1?>[>|]?|&>>?)$') {
            if ($item.target -match '^[/\\]dev[/\\]null$') { continue }
            if (-not $item.target -or $item.target -match '^[''"]?[/\\](?:dev|proc|sys)[/\\]|[\x60]|\$\(') { return $null }
            $files += @{ path = $item.target; append = $item.op.Contains('>>') }
        }
        elseif ($item.op -match '>' -and -not $item.target) { return $null }
    }
    return , $files
}

# Follow standard output down the pipeline. It must end in files only.
function Get-SgwSink($Command, [object[]]$Commands) {
    $files = Get-SgwOutputFile -Command $Command
    if ($null -eq $files) { return $null }
    if ($Command.exe -eq 'tee') { $files += @(Get-SgwTeeFile -Command $Command) }
    foreach ($later in @($Commands | Where-Object { $_.pipe -eq $Command.pipe -and $_.stage -gt $Command.stage })) {
        if ($later.kind -ne 'safe' -or $later.exe -in 'git', 'read', 'sed') { return $null }
        $more = Get-SgwOutputFile -Command $later
        if ($null -eq $more) { return $null }
        $files += $more
        if ($later.exe -eq 'tee') { $files += @(Get-SgwTeeFile -Command $later) }
    }
    if (-not $files.Count) { return $null }
    return , $files
}

function Get-SgwTeeFile($Command) {
    $append = @($Command.arguments | Where-Object { $_.text -cmatch '^(?:-\w*a\w*|--append)$' }).Count -gt 0
    foreach ($word in $Command.arguments) {
        if (-not $word.text.StartsWith('-')) { @{ path = $word.text; append = $append } }
    }
}

# --- Python and Node programs that do nothing but write files ---
$script:PythonLiteral = '(?<prefix>\b[rRbBuUfF]{1,2})?(?<text>"""(?>(?s:[^\\]|\\.)*?""")|''''''(?>(?s:[^\\]|\\.)*?'''''')|"(?>[^"\\\r\n]|\\(?s:.))*"|''(?>[^''\\\r\n]|\\(?s:.))*'')|#[^\n]*'
$script:NodeLiteral = '"(?>[^"\\\r\n]|\\(?s:.))*"|''(?>[^''\\\r\n]|\\(?s:.))*''|\x60(?>[^\x60\\]|\\(?s:.))*\x60|//[^\n]*|/\*(?s:.*?)\*/'
$script:PythonModule = @('json', 'os', 'sys', 're', 'pathlib', 'csv', 'io', 'textwrap', 'datetime', 'time', 'random', 'string', 'hashlib', 'base64', 'math', 'itertools', 'collections', 'tempfile', 'shutil', 'typing', 'dataclasses', 'copy', 'glob', 'uuid')
$script:PythonDeny = '\b(?:exec|eval|(?<!\bre\.)compile|getattr|setattr|delattr|globals|locals|vars|subprocess|popen|system|startfile|spawn\w*|exec[lv]\w*|posix_spawn\w*|fork\w*|importlib|runpy|ctypes|modules|builtins)\b|__(?!name__|file__|main__)\w+__|\.\s*(?:os|sys)\b'
$script:PythonOs = '\bos\b(?!\s*\.\s*(?:path|makedirs|mkdir|environ|getcwd|sep|linesep|listdir|remove|unlink|rename|replace|chmod|chdir|fspath|walk|stat|getenv)\b)'
$script:NodeModule = '^(?:node:)?(?:fs|fs/promises|path|os|util|url|crypto)$'
$script:NodeDeny = '\b(?:child_process|exec\w*|spawn\w*|fork|eval|Function|constructor|binding|mainModule|dlopen|globalThis|global|vm|fetch|WebAssembly|module)\b|\]\s*\('

# The literals of a program that only writes files, or $null.
function Get-SgwProgramWrite([string]$Code, [string]$Language) {
    $literals = New-Object 'Collections.Generic.List[string]'
    $risky = @{ found = $false }
    $pattern = $script:PythonLiteral
    if ($Language -eq 'node') { $pattern = $script:NodeLiteral }
    $skeleton = [regex]::Replace($Code, $pattern, [Text.RegularExpressions.MatchEvaluator]{
            param($found)
            $value = $found.Value
            if ($Language -eq 'node') {
                if ($value.StartsWith('/')) { return ' ' }
                # Code inside a template is not a literal.
                if ($value[0] -eq [char]96 -and $value -match '\$\{[^}]*[(\[=]') { $risky.found = $true }
            }
            else {
                if ($value.StartsWith('#')) { return ' ' }
                if ($found.Groups['prefix'].Value -match 'f' -and $value -match '\{[^}]*[(\[]') { $risky.found = $true }
                $value = $found.Groups['text'].Value
            }
            $literals.Add(($value -replace '^(?:"""|''''''|["''\x60])|(?:"""|''''''|["''\x60])$', '').Replace('\n', "`n"))
            return ' "" '
        }, $script:Culture, $script:Timeout)
    if ($risky.found -or $skeleton.Replace('""', '') -match '["''\x60]') { return $null }
    $paths = New-Object 'Collections.Generic.List[string]'
    $total = 0
    if ($Language -eq 'node') {
        if ($skeleton -match $script:NodeDeny) { return $null }
        $loads = [regex]::Matches($Code, '\b(?:require\s*\(\s*|(?:from|import)\s+)(["''])([^"''\r\n]+)\1')
        if ($loads.Count -ne [regex]::Matches($skeleton, '\brequire\b|\bimport\b').Count) { return $null }
        foreach ($load in $loads) { if ($load.Groups[2].Value -notmatch $script:NodeModule) { return $null } }
        $total = [regex]::Matches($skeleton, '\b(?:(?:write|append)File(?:Sync)?|createWriteStream)\s*\(').Count
        $fixed = '\b(?:(?:write|append)File(?:Sync)?|createWriteStream)\s*\(\s*(["''])([^"''\r\n]+)\1\s*[,)]'
        $moves = '\b(?:rename|copyFile|cp|link|symlink)(?:Sync)?\s*\('
    }
    else {
        $imports = [regex]::Matches($skeleton, '(?m)(?:^|;)[ \t]*(?:import[ \t]+(?<names>[^;\r\n]+)|from[ \t]+(?<from>[\w.]+)[ \t]+import[ \t]+(?<names>[^;\r\n]+))')
        if ($imports.Count -ne [regex]::Matches($skeleton, '\bimport\b').Count) { return $null }
        foreach ($import in $imports) {
            $names = @($import.Groups['names'].Value.Split(',') | ForEach-Object { $_.Trim() })
            if ($import.Groups['from'].Success) {
                $top = $import.Groups['from'].Value.Split('.')[0]
                if ($script:PythonModule -cnotcontains $top -or $top -ceq 'sys') { return $null }
                if ($import.Groups['from'].Value -ceq 'os' -and @($names | Where-Object { $_ -cnotmatch '^(?:path|makedirs|environ|getcwd)$' }).Count) { return $null }
                if (@($names | Where-Object { $_ -cmatch '^(?:os|sys)\b|\*' }).Count) { return $null }
                continue
            }
            foreach ($name in $names) {
                if ($name -cnotmatch '^([\w.]+)(\s+as\s+\w+)?$') { return $null }
                $alias = $Matches.ContainsKey(2)
                $top = $Matches[1].Split('.')[0]
                if ($script:PythonModule -cnotcontains $top -or ($alias -and $top -cin 'os', 'sys')) { return $null }
            }
        }
        $rest = [regex]::Replace($skeleton, '(?m)(?:^|;)[ \t]*(?:import|from)[ \t][^;\r\n]*', ' ')
        if ($rest -cmatch $script:PythonDeny -or $rest -cmatch $script:PythonOs) { return $null }
        $total = [regex]::Matches($rest, '\.write_(?:text|bytes)\s*\(').Count + [regex]::Matches($Code, '\bopen\s*\([^\r\n]*?,\s*(?:mode\s*=\s*)?["''](?:[wax][bt+]*|r[bt]*\+[bt]*)["'']').Count + [regex]::Matches($rest, '\.open\s*\(').Count
        $fixed = '\b(?:open|Path)\s*\(\s*[rR]?(["''])([^"''\r\n]+)\1\s*(?:,\s*(?:mode\s*=\s*)?["''][wax][bt+]*["'']|\)\s*\.\s*write_(?:text|bytes)\s*\()'
        $moves = '\b(?:os|shutil)\s*\.\s*(?:rename|replace|move|copy\w*)\b|\.(?:rename|symlink_to|hardlink_to)\s*\('
    }
    foreach ($found in [regex]::Matches($Code, $fixed)) { $paths.Add($found.Groups[2].Value) }
    if ($total -eq 0) { return $null }
    return @{ paths = $paths.ToArray(); dynamic = ($total -ne $paths.Count -or $skeleton -match $moves); body = ($literals.ToArray() -join "`n") }
}

# The code given to "python -c", "node -e" or standard input of an interpreter.
function Get-SgwProgram($Command) {
    $language = ''
    if ($Command.exe -match '^python') { $language = 'python' } elseif ($Command.exe -eq 'node') { $language = 'node' }
    if (-not $language) { return $null }
    $arguments = $Command.arguments
    if ($Command.here.Count -eq 1) {
        if ($arguments.Count -and ($arguments.Count -gt 1 -or $arguments[0].text -ne '-')) { return $null }
        $here = $Command.here[0]
        if (-not $here.literal -and $here.body -match $script:Substitution) { return $null }
        return @{ language = $language; code = $here.body; start = $here.start; length = $here.length; blank = '' }
    }
    if ($Command.here.Count -or $arguments.Count -ne 2 -or $arguments[0].text -notin '-c', '-e', '--eval') { return $null }
    $word = $arguments[1]
    if ($word.text -match '^''([^'']*)''$') { $code = $Matches[1] }
    elseif ($word.text -match '^"(?s:.*)"$' -and $word.text -notmatch '[$\x60]') { $code = [regex]::Replace($word.text.Substring(1, $word.length - 2), '\\(["\\])', '$1') }
    else { return $null }
    return @{ language = $language; code = $code; start = $word.start; length = $word.length; blank = "''" }
}

# --- Could the written file run later in the same command? ---
function Test-SgwRun([string]$Path, [string]$Body, $Writer, [object[]]$Commands) {
    $leaf = Get-SgwLeaf -Word $Path
    if (-not $leaf -or $Path -match $script:AutoRun) { return $true }
    $data = ($leaf -match $script:DataExtension -and $leaf -notmatch $script:RunnerFile)
    $code = ($leaf -match '\.(?:py|js|mjs|cjs)$')
    $others = @($Commands | Where-Object { -not [object]::ReferenceEquals($_, $Writer) })
    $runners = @($others | Where-Object { $_.kind -in 'shell', 'feed', 'interpreter' -or (-not $data -and $_.kind -in 'runner', 'unknown') })
    # SQL that a program file sends through a library is not followed.
    if ($code -and $runners.Count -and $Body -match '\.(?:execute\w*|query|raw|exec|unsafe|\$(?:execute|query)Raw\w*)\s*\(|\bsql\x60') { return $true }
    foreach ($group in @($others | Group-Object { $_.pipe })) {
        $stages = $group.Group
        $text = @($stages | ForEach-Object { $_.words | ForEach-Object { Get-SgwPlain -Word $_.text; $_.text -replace '["'']', '' }; $_.redirects | ForEach-Object { Get-SgwPlain -Word $_.target; $_.target -replace '["'']', '' }; $_.here | ForEach-Object { $_.body } }) -join ' '
        $named = ($text.IndexOf($leaf, [StringComparison]::OrdinalIgnoreCase) -ge 0)
        $dynamic = @($stages | ForEach-Object { $_.words; $_.redirects | ForEach-Object { @{ text = $_.target } } } | Where-Object { Test-SgwDynamic -Word $_.text }).Count -gt 0
        $renamed = $false
        foreach ($command in $stages) {
            $saved = Get-SgwOutputFile -Command $command
            if ($null -eq $saved -or $saved.Count -or $command.exe -eq 'tee') { $renamed = $true }
        }
        foreach ($command in $stages) {
            if ($command.kind -in 'safe', 'none') {
                # "cat x.sh > y.sh" gives the text another name.
                if ($named -and $command.exe -ne 'git' -and $runners.Count -and $renamed) { return $true }
                if ($named -and $command.exe -eq 'git' -and $text -match '\b(?:bisect|rebase|foreach)\b') { return $true }
                continue
            }
            if ($command.kind -eq 'copy') { if ($named -and $runners.Count) { return $true }; continue }
            $program = @($command.arguments | Where-Object { -not $_.text.StartsWith('-') } | Select-Object -First 1)
            $inline = @($command.arguments | Where-Object { $_.text -match '^(?:-\w*c|-e|-m|-p|-command|-enc\w*|-ec|/c|--eval|-)$' }).Count -gt 0
            $piped = ($command.stage -gt 0 -or @($command.redirects | Where-Object { $_.op -match '^\d*<' }).Count -gt 0)
            $isScript = ($program.Count -gt 0 -and (Get-SgwPlain -Word $program[0].text).IndexOf($leaf, [StringComparison]::OrdinalIgnoreCase) -ge 0)
            if ($command.kind -eq 'shell') {
                if (-not $program.Count -or $command.exe -in 'eval', 'iex', 'invoke-expression') { return $true }
                if ($inline) { if ($named -or @($command.arguments | Where-Object { Test-SgwDynamic -Word $_.text -Whole }).Count) { return $true } }
                elseif ($isScript -or (Test-SgwDynamic -Word $program[0].text) -or ($named -and (-not $data -or $piped))) { return $true }
            }
            elseif ($command.kind -eq 'feed') {
                if ($named -or ($dynamic -and (-not $data -or $piped))) { return $true }
                if ($command.exe -in 'xargs', 'parallel', 'find' -and (-not $data -or $text -match '\b(?:ba|z|da)?sh\b')) { return $true }
                for ($i = 1; $i -lt $command.arguments.Count; $i++) {
                    if ($command.arguments[$i - 1].text -cmatch '^(?:-\w*f|--file)$' -and (Test-SgwDynamic -Word $command.arguments[$i].text)) { return $true }
                }
                if (-not $data -and $command.exe -in 'docker', 'podman') { return $true }
            }
            elseif ($command.kind -eq 'interpreter') {
                # Code given inline that names the file may read and run it.
                $inline = @($command.arguments | Where-Object { $_.text -match '^(?:-c|-e|-p|--eval|--print|-)$' }).Count -gt 0 -or $command.here.Count -gt 0
                # A Python or Node file is inspected as a program instead.
                if ($code) { if ($named -and $inline) { return $true }; continue }
                if ($named -and (-not $data -or $inline -or $piped -or $isScript)) { return $true }
            }
            elseif ($command.kind -eq 'runner') { if (-not $data -and -not $code) { return $true } }
            elseif ($command.exe.StartsWith('$') -or $command.exe.IndexOf($leaf, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
            elseif ($named -and -not $data -and -not $code) { return $true }
            elseif ($named -and @($command.arguments | Where-Object { $name = Get-SgwLeaf -Word $_.text; $script:Kind.shell -ccontains $name -or $script:Kind.feed -ccontains $name }).Count) { return $true }
        }
    }
    return $false
}

function Get-SumiGuardShellView {
    <#
    .SYNOPSIS
    Reads one shell command and separates written data from executed text.
    .OUTPUTS
    $null when the command cannot be read with certainty. Otherwise:
    text    the command without the text that is only written to files.
    lines   the command lines, without here-document bodies and comments.
    writes  { path, body, append, inspect }. inspect is true when the same
            command may run the file, so its content needs a check now.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)

    if ($Text.Length -gt $script:MaxChars) { return $null }
    $writes = New-Object 'Collections.Generic.List[object]'
    $cuts = New-Object 'Collections.Generic.List[object]'
    $lines = New-Object 'Collections.Generic.List[string]'
    try {
        $commands = Get-SgwCommandList -Text $Text -Lines $lines
        if ($null -eq $commands) { return $null }
        foreach ($command in $commands) {
            $parts = @()
            $body = ''
            $files = $null
            $literal = $true
            $runs = $false
            if ($command.exe -in 'cat', 'tee' -and $command.here.Count) {
                if ($command.exe -eq 'cat' -and @($command.arguments | Where-Object { $_.text -ne '-' }).Count) { continue }
                $files = Get-SgwSink -Command $command -Commands $commands
                foreach ($here in $command.here) {
                    $parts += @{ start = $here.start; length = $here.length; blank = '' }
                    $body = $here.body
                    if (-not $here.literal -and $here.body -match $script:Substitution) { $literal = $false }
                }
            }
            elseif ($command.exe -in 'echo', 'printf' -and $command.arguments.Count) {
                $files = Get-SgwSink -Command $command -Commands $commands
                foreach ($word in $command.arguments) {
                    $parts += @{ start = $word.start; length = $word.length; blank = 'X' }
                    # Single quotes hold no substitution. A bare "$(" reaches
                    # here as a word that ends in "$".
                    if ([regex]::Replace($word.text, '''[^'']*''', 'x') -match ($script:Substitution + '|\$$')) { $literal = $false }
                }
                $separator = ' '
                if ($command.exe -eq 'printf') { $separator = "`n" }
                $body = (@($command.arguments | ForEach-Object { if ($_.text -match '^''([^'']*)''$') { $Matches[1] } else { [regex]::Replace($_.text, '\\(["\\$\x60])|["'']', '$1') } }) -join $separator).Replace('\n', "`n")
            }
            else {
                $program = Get-SgwProgram -Command $command
                if ($null -eq $program) { continue }
                $written = Get-SgwProgramWrite -Code $program.code -Language $program.language
                if ($null -eq $written) { continue }
                if (@($commands | Where-Object { $_.pipe -eq $command.pipe -and $_.stage -gt $command.stage -and $_.kind -ne 'safe' }).Count) { continue }
                $files = Get-SgwOutputFile -Command $command
                if ($null -eq $files) { continue }
                foreach ($path in $written.paths) { $files += @{ path = $path; append = $true } }
                $body = $written.body
                $parts += @{ start = $program.start; length = $program.length; blank = $program.blank }
                if ($written.dynamic -and @($commands | Where-Object { -not [object]::ReferenceEquals($_, $command) -and $_.kind -notin 'safe', 'none' }).Count) { $runs = $true }
            }
            if ($null -eq $files) { continue }
            foreach ($file in $files) {
                $mayRun = Test-SgwRun -Path $file.path -Body $body -Writer $command -Commands $commands
                $runs = $runs -or $mayRun
                $active = @($commands | Where-Object { -not [object]::ReferenceEquals($_, $command) -and $_.kind -notin 'safe', 'none', 'copy' }).Count -gt 0
                $inspect = ($mayRun -or ($active -and $file.path -match '\.(?:py|js|mjs|cjs)["'']?$'))
                $writes.Add([pscustomobject]@{ path = $file.path; body = $body; append = $file.append; inspect = $inspect })
            }
            if ($literal -and -not $runs) { foreach ($part in $parts) { $cuts.Add($part) } }
        }
        $view = $Text
        foreach ($cut in @($cuts | Sort-Object { $_.start } -Descending)) {
            $view = $view.Substring(0, $cut.start) + $cut.blank + $view.Substring($cut.start + $cut.length)
        }
    }
    catch {
        # Not read with certainty: the caller keeps the original text.
        return $null
    }
    return [pscustomobject]@{ text = $view; lines = $lines.ToArray(); writes = $writes.ToArray() }
}

Export-ModuleMember -Function Get-SumiGuardShellView
