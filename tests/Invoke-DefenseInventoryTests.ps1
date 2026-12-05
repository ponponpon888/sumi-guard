[CmdletBinding()]
param()

# All inputs are generated fixtures under one disposable directory. No real
# home, config, hook, ACL, environment value or store is changed or inspected.
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$repository = Split-Path -Parent $PSScriptRoot
$temporaryParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$fixtureRoot = [IO.Path]::GetFullPath((Join-Path $temporaryParent ('sumi-guard-s1-' + [Guid]::NewGuid().ToString('N'))))
$results = New-Object 'System.Collections.Generic.List[object]'
$outputs = New-Object 'System.Collections.Generic.List[string]'
$utf8 = New-Object Text.UTF8Encoding($false)
$script:FixtureNumber = 0
$sentinel = 'SYNTHETIC_PRIVATE_' + 'VALUE_123456789'

function Assert-Inventory {
    param([bool]$Condition, [string]$Code)
    if (-not $Condition) { throw ('ASSERT:' + $Code) }
}

function Write-Fixture {
    param([string]$Path, [string]$Text)
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}

function New-Fixture {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()
    $script:FixtureNumber++
    $root = Join-Path $fixtureRoot ([string]$script:FixtureNumber)
    $user = Join-Path $root 'user'
    $project = Join-Path $root 'project'
    if ($PSCmdlet.ShouldProcess('disposable S1 fixture', 'Create')) {
        $null = [IO.Directory]::CreateDirectory($user)
        $null = [IO.Directory]::CreateDirectory($project)
    }
    return [pscustomobject]@{ root = $root; user = $user; project = $project; settings = (Join-Path $user '.claude/settings.json'); hooks = (Join-Path $user '.codex/hooks.json'); toml = (Join-Path $user '.codex/config.toml') }
}

function Get-FixtureInventory {
    param($Fixture)
    $result = Get-SumiGuardDefenseInventory -UserProfilePath $Fixture.user -ProjectPath $Fixture.project
    Assert-Inventory $result.completed 'inventory_completed'
    $outputs.Add(($result | ConvertTo-Json -Depth 14))
    $outputs.Add(((Format-SumiGuardDefenseInventory $result) -join "`n"))
    foreach ($agent in $result.agents) { Assert-Inventory ($agent.stopping.state -ceq 'UNKNOWN') 'never_claim_stopping' }
    return $result
}

function Get-FixtureHookJson {
    param([string]$Path, [bool]$Disabled = $false)
    return (@{
        hooks = @{ PreToolUse = @(@{ matcher = 'Bash|PowerShell'; hooks = @(@{ type = 'command'; command = ('powershell.exe -NoProfile -File "' + $Path + '"') }) }) }
        disableAllHooks = $Disabled
        permissions = @{ deny = @('Bash(' + $sentinel + ')') }
        env = @{ fixture_private = $sentinel }
    } | ConvertTo-Json -Depth 9)
}

function Invoke-FixtureCase {
    param([string]$Name, [scriptblock]$Body)
    try { & $Body; $results.Add([pscustomobject]@{ name = $Name; passed = $true }) }
    catch {
        # No exception text or path is printed, even for fixture failures.
        $results.Add([pscustomobject]@{ name = $Name; passed = $false; line = $_.InvocationInfo.ScriptLineNumber; exception_type = $_.Exception.GetType().Name })
    }
}

try {
    $null = [IO.Directory]::CreateDirectory($fixtureRoot)
    Import-Module (Join-Path $repository 'src/SumiGuard.DefenseInventory/SumiGuard.DefenseInventory.psd1') -Force

    Invoke-FixtureCase 'normal_both_agents_no_execution_no_write' {
        $f = New-Fixture
        $trap = Join-Path $f.root 'MUST_NOT_EXIST'
        $hook = Join-Path $f.root ('hook ' + $sentinel + '.ps1')
        Write-Fixture $hook ('[IO.File]::WriteAllText("' + $trap + '", "executed")')
        $json = Get-FixtureHookJson $hook
        Write-Fixture $f.settings $json
        Write-Fixture $f.hooks $json
        Write-Fixture $f.toml ('[mcp_servers.fixture]' + "`n" + 'command = "fake-do-not-run"' + "`n" + 'enabled = false')
        Write-Fixture (Join-Path $f.user '.claude.json') (@{ mcpServers = @{ fixture = @{ command = 'fake-do-not-run'; env = @{ value = $sentinel } } } } | ConvertTo-Json -Depth 6)
        $before = @(Get-ChildItem $f.root -Recurse -File | ForEach-Object { (Get-FileHash $_.FullName).Hash }) -join ','
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[0].registration.state -ceq 'CONFIGURED') 'claude_registered'
        Assert-Inventory ($r.agents[1].sources[0].registration.state -ceq 'CONFIGURED') 'codex_registered'
        Assert-Inventory ($r.agents[0].sources[0].references[0].reference.state -ceq 'CONFIGURED') 'reference_exists'
        Assert-Inventory ($r.agents[0].sources[0].deny.count -eq 1) 'deny_count'
        Assert-Inventory ($r.agents[0].sources[3].mcp.count -eq 1) 'claude_mcp'
        Assert-Inventory ($r.agents[1].sources[2].mcp.count -eq 1) 'codex_disabled_still_registered'
        Assert-Inventory ($r.agents[1].sources[0].activation.state -ceq 'UNKNOWN') 'codex_trust_unknown'
        $after = @(Get-ChildItem $f.root -Recurse -File | ForEach-Object { (Get-FileHash $_.FullName).Hash }) -join ','
        Assert-Inventory ($before -ceq $after -and -not (Test-Path $trap)) 'no_mutation_or_execution'
    }
    Invoke-FixtureCase 'absent_files_are_missing_not_unreadable' {
        $r = Get-FixtureInventory (New-Fixture)
        foreach ($agent in $r.agents) { foreach ($source in $agent.sources) { Assert-Inventory ($source.readability.state -ceq 'MISSING') 'missing_source' } }
    }
    Invoke-FixtureCase 'empty_settings_are_not_registered' {
        $f = New-Fixture
        Write-Fixture $f.settings '{}'
        Write-Fixture $f.hooks '{}'
        Write-Fixture $f.toml '# only a comment'
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[0].registration.state -ceq 'MISSING' -and $r.agents[0].sources[0].deny.state -ceq 'MISSING') 'empty_claude'
        Assert-Inventory ($r.agents[1].sources[0].registration.state -ceq 'MISSING' -and $r.agents[1].sources[2].mcp.state -ceq 'MISSING') 'empty_codex'
    }
    Invoke-FixtureCase 'missing_reference_both_agents' {
        $f = New-Fixture
        $json = Get-FixtureHookJson (Join-Path $f.root 'missing.ps1')
        Write-Fixture $f.settings $json
        Write-Fixture $f.hooks $json
        $r = Get-FixtureInventory $f
        foreach ($agent in $r.agents) { Assert-Inventory ($agent.sources[0].references[0].reference.state -ceq 'MISSING') 'missing_reference' }
    }
    Invoke-FixtureCase 'corrupt_json_both_agents' {
        $f = New-Fixture
        Write-Fixture $f.settings ('{"broken": ' + $sentinel)
        Write-Fixture $f.hooks ('{"broken": ' + $sentinel)
        $r = Get-FixtureInventory $f
        foreach ($agent in $r.agents) { Assert-Inventory ($agent.sources[0].format.reason -ceq 'INVALID_JSON' -and $agent.sources[0].registration.state -ceq 'UNKNOWN') 'corrupt_not_absent' }
    }
    Invoke-FixtureCase 'read_failure_real_exclusive_lock_both_agents' {
        $f = New-Fixture
        Write-Fixture $f.settings '{}'
        Write-Fixture $f.hooks '{}'
        $a = [IO.File]::Open($f.settings, 'Open', 'ReadWrite', 'None')
        $b = [IO.File]::Open($f.hooks, 'Open', 'ReadWrite', 'None')
        try {
            $r = Get-FixtureInventory $f
            foreach ($agent in $r.agents) { Assert-Inventory ($agent.sources[0].readability.reason -ceq 'READ_FAILED') 'read_failure' }
        }
        finally { $a.Dispose(); $b.Dispose() }
    }
    Invoke-FixtureCase 'directory_is_not_missing' {
        $f = New-Fixture
        $null = [IO.Directory]::CreateDirectory($f.settings)
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[0].readability.reason -ceq 'NOT_A_FILE') 'directory'
    }
    Invoke-FixtureCase 'invalid_utf8_and_size_limit' {
        $f = New-Fixture
        Write-Fixture $f.settings '{}'
        [IO.File]::WriteAllBytes($f.settings, [byte[]]@(255, 254, 253))
        Write-Fixture $f.hooks ('x' * 1048577)
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[0].readability.reason -ceq 'INVALID_UTF8') 'utf8'
        Assert-Inventory ($r.agents[1].sources[0].readability.reason -ceq 'FILE_TOO_LARGE') 'size'
    }
    Invoke-FixtureCase 'disabled_is_not_active' {
        $f = New-Fixture
        Write-Fixture $f.settings (Get-FixtureHookJson (Join-Path $f.root 'none.ps1') $true)
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[0].activation.reason -ceq 'HOOKS_DISABLED_IN_SOURCE') 'disabled'
    }
    Invoke-FixtureCase 'invalid_shapes_remain_unknown' {
        $f = New-Fixture
        Write-Fixture $f.settings '{"hooks":{"PreToolUse":{}},"permissions":{"deny":"x"},"disableAllHooks":"true"}'
        Write-Fixture $f.hooks '{"hooks":{"PreToolUse":[{"hooks":[{"type":"http","url":"https://invalid.example"}]}]}}'
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[0].registration.state -ceq 'UNKNOWN' -and $r.agents[0].sources[0].deny.state -ceq 'UNKNOWN') 'claude_shapes'
        Assert-Inventory ($r.agents[1].sources[0].registration.state -ceq 'UNKNOWN') 'codex_shapes'
    }
    Invoke-FixtureCase 'root_array_not_unwrapped_as_settings' {
        $f = New-Fixture
        Write-Fixture $f.settings '[{}]'
        Write-Fixture $f.hooks 'null'
        $r = Get-FixtureInventory $f
        foreach ($agent in $r.agents) { Assert-Inventory ($agent.sources[0].format.reason -ceq 'JSON_NOT_OBJECT') 'root_shape' }
    }
    Invoke-FixtureCase 'mixed_valid_and_unsupported_hooks_not_silently_dropped' {
        $f = New-Fixture
        Write-Fixture $f.hooks '{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"node relative.js"},{"type":"http","url":"https://invalid.example"}]}]}}'
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[1].sources[0].registration.state -ceq 'UNKNOWN' -and $r.agents[1].sources[0].references.Count -eq 1) 'partial_shape'
    }
    Invoke-FixtureCase 'dynamic_relative_and_inline_commands_not_resolved' {
        foreach ($command in @('powershell.exe -File relative.ps1', 'powershell.exe -Command "exit 0"', 'python "$HOME/hook.py"', 'node hook.js && exit 0')) {
            $f = New-Fixture
            Write-Fixture $f.hooks (@{ hooks = @{ PreToolUse = @(@{ hooks = @(@{ type = 'command'; command = $command }) }) } } | ConvertTo-Json -Depth 8)
            $r = Get-FixtureInventory $f
            Assert-Inventory ($r.agents[1].sources[0].references[0].reference.state -ceq 'UNKNOWN') 'dynamic_command'
        }
    }
    Invoke-FixtureCase 'monitor_name_never_proves_stopping' {
        $f = New-Fixture
        $path = Join-Path $f.root 'Invoke-SumiGuardMonitorHook.ps1'
        Write-Fixture $path 'exit 0'
        Write-Fixture $f.settings (Get-FixtureHookJson $path)
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[0].references[0].kind -ceq 'MONITOR_NAME_ONLY') 'monitor_identified'
    }
    Invoke-FixtureCase 'adjacent_shell_fragments_not_interpreted_as_arguments' {
        $f = New-Fixture
        $path = Join-Path $f.root 'hook.ps1'
        Write-Fixture $path 'exit 0'
        $command = 'powershell.exe -File "' + $path + '"suffix'
        Write-Fixture $f.settings (@{ hooks = @{ PreToolUse = @(@{ hooks = @(@{ type = 'command'; command = $command }) }) } } | ConvertTo-Json -Depth 8)
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[0].references[0].reference.state -ceq 'UNKNOWN') 'adjacent_words'
    }
    Invoke-FixtureCase 'user_project_local_sources_stay_separate' {
        $f = New-Fixture
        Write-Fixture $f.settings '{"permissions":{"deny":["Read(fixture)"]},"disableAllHooks":true}'
        Write-Fixture (Join-Path $f.project '.claude/settings.json') '{"disableAllHooks":false}'
        Write-Fixture (Join-Path $f.project '.claude/settings.local.json') '{}'
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[0].deny.count -eq 1 -and $r.agents[0].sources[1].deny.count -eq 0) 'no_merge_claim'
        Assert-Inventory ($r.agents[0].sources[1].activation.state -ceq 'UNKNOWN') 'no_effective_claim'
    }
    Invoke-FixtureCase 'claude_mcp_scopes_and_names_never_output' {
        $f = New-Fixture
        $projects = @{}
        $projects[$f.project.Replace('\', '/')] = @{ mcpServers = @{ privateName = @{ command = $sentinel } } }
        $projects['C:/unrelated'] = @{ mcpServers = @{ other = @{} } }
        Write-Fixture (Join-Path $f.user '.claude.json') (@{ projects = $projects } | ConvertTo-Json -Depth 9)
        Write-Fixture (Join-Path $f.project '.mcp.json') '{"mcpServers":{"fixture":{"type":"http","url":"https://invalid.example"}}}'
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[3].project_mcp.count -eq 1 -and $r.agents[0].sources[3].mcp.count -eq 0) 'project_mcp'
        Assert-Inventory ($r.agents[0].sources[4].mcp.count -eq 1) 'shared_mcp'
    }
    Invoke-FixtureCase 'codex_toml_subset_quoted_names_and_comments' {
        $f = New-Fixture
        Write-Fixture $f.toml ('# [mcp_servers.fake]' + "`n" + 'model = "[mcp_servers.fake]"' + "`n" + '[mcp_servers."fixture.with.dot"]' + "`n" + 'command = "fake" # comment' + "`n" + 'args = ["a", "b"]' + "`n" + '[mcp_servers."fixture.with.dot".env]' + "`n" + 'VALUE = "' + $sentinel + '"')
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[1].sources[2].mcp.count -eq 1) 'toml_count'
    }
    Invoke-FixtureCase 'codex_toml_corrupt_and_unsupported_not_absent' {
        foreach ($text in @('[mcp_servers.broken', "x = `"`"`"`n[mcp_servers.fake]`n`"`"`"", 'mcp_servers = { fixture = { command = "fake" } }', "[mcp_servers.a]`ncommand = `"x`"`ncommand = `"y`"")) {
            $f = New-Fixture
            Write-Fixture $f.toml $text
            $r = Get-FixtureInventory $f
            Assert-Inventory ($r.agents[1].sources[2].format.state -ceq 'UNKNOWN' -and $r.agents[1].sources[2].mcp.state -ceq 'UNKNOWN') 'toml_unknown'
        }
    }
    Invoke-FixtureCase 'codex_toml_read_failure' {
        $f = New-Fixture
        Write-Fixture $f.toml ''
        $lock = [IO.File]::Open($f.toml, 'Open', 'ReadWrite', 'None')
        try { $r = Get-FixtureInventory $f; Assert-Inventory ($r.agents[1].sources[2].readability.reason -ceq 'READ_FAILED') 'toml_locked' }
        finally { $lock.Dispose() }
    }
    Invoke-FixtureCase 'codex_invalid_mcp_map_and_table_collision' {
        foreach ($text in @('mcp_servers = "broken"', "[mcp_servers]`nfixture = true", "[mcp_servers.a.env]`nVALUE = `"x`"`n[mcp_servers]`na = false")) {
            $f = New-Fixture
            Write-Fixture $f.toml $text
            $r = Get-FixtureInventory $f
            Assert-Inventory ($r.agents[1].sources[2].mcp.state -ceq 'UNKNOWN') 'invalid_mcp_map'
        }
    }
    Invoke-FixtureCase 'unc_reference_not_contacted' {
        $f = New-Fixture
        Write-Fixture $f.settings (Get-FixtureHookJson '\\invalid.example\share\hook.ps1')
        $r = Get-FixtureInventory $f
        Assert-Inventory ($r.agents[0].sources[0].references[0].reference.reason -ceq 'PATH_UNSUPPORTED') 'unc'
    }
    Invoke-FixtureCase 'explicit_config_roots' {
        $f = New-Fixture
        $codexRoot = Join-Path $f.root 'custom-codex'
        $claudeRoot = Join-Path $f.root 'custom-claude'
        Write-Fixture (Join-Path $codexRoot 'hooks.json') '{}'
        Write-Fixture (Join-Path $claudeRoot 'settings.json') '{}'
        $r = Get-SumiGuardDefenseInventory -UserProfilePath $f.user -ProjectPath $f.project -CodexHome $codexRoot -ClaudeConfigDirectory $claudeRoot
        Assert-Inventory ($r.completed -and $r.agents[0].sources[0].readability.state -ceq 'CONFIGURED' -and $r.agents[1].sources[0].readability.state -ceq 'CONFIGURED') 'explicit_roots'
    }
    Invoke-FixtureCase 'cli_fixture_json_and_text' {
        $f = New-Fixture
        Write-Fixture $f.settings '{}'
        $hostExecutable = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
        $tool = Join-Path $repository 'tools/Invoke-SumiGuardDefenseInventory.ps1'
        $json = & $hostExecutable -NoProfile -NonInteractive -File $tool -UserProfilePath $f.user -ProjectPath $f.project -OutputFormat Json
        Assert-Inventory ($LASTEXITCODE -eq 0) 'json_exit'
        $parsed = ($json -join "`n") | ConvertFrom-Json
        Assert-Inventory ($parsed.completed -and $parsed.agents.Count -eq 2) 'json_valid'
        $text = & $hostExecutable -NoProfile -NonInteractive -File $tool -UserProfilePath $f.user -ProjectPath $f.project
        Assert-Inventory ($LASTEXITCODE -eq 0 -and ($text -join "`n").Contains('STOPPING_NOT_MEASURED')) 'text_exit'
        $outputs.Add(($json -join "`n")); $outputs.Add(($text -join "`n"))
    }
    foreach ($formatCase in @(@{ value = 'json'; label = 'lowercase' }, @{ value = 'JSON'; label = 'uppercase' })) {
        Invoke-FixtureCase ('cli_json_' + $formatCase.label + '_success') {
            $f = New-Fixture
            Write-Fixture $f.settings '{}'
            $hostExecutable = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
            $tool = Join-Path $repository 'tools/Invoke-SumiGuardDefenseInventory.ps1'
            $output = & $hostExecutable -NoProfile -NonInteractive -File $tool -UserProfilePath $f.user -ProjectPath $f.project -OutputFormat $formatCase.value
            $exitCode = $LASTEXITCODE
            $json = $output -join "`n"
            $outputs.Add($json)
            $parsed = $json | ConvertFrom-Json -ErrorAction Stop
            Assert-Inventory ($exitCode -eq 0) 'json_case_success_exit'
            Assert-Inventory ($parsed.completed -and $parsed.agents.Count -eq 2 -and -not $parsed.secret_values_included) 'json_case_success_body'
        }
        Invoke-FixtureCase ('cli_json_' + $formatCase.label + '_exception') {
            $f = New-Fixture
            $hostExecutable = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
            $tool = Join-Path $repository 'tools/Invoke-SumiGuardDefenseInventory.ps1'
            # A disposable copy without its module forces the CLI catch path.
            # Production files and user settings remain untouched.
            $isolatedTool = Join-Path $f.root 'isolated/tools/Invoke-SumiGuardDefenseInventory.ps1'
            Write-Fixture $isolatedTool ([IO.File]::ReadAllText($tool, [Text.Encoding]::UTF8))
            $output = & $hostExecutable -NoProfile -NonInteractive -File $isolatedTool -UserProfilePath $f.user -ProjectPath $f.project -OutputFormat $formatCase.value
            $exitCode = $LASTEXITCODE
            $json = $output -join "`n"
            $outputs.Add($json)
            $parsed = $json | ConvertFrom-Json -ErrorAction Stop
            Assert-Inventory ($exitCode -eq 2) 'json_case_exception_exit'
            Assert-Inventory (-not $parsed.completed -and $parsed.reason -ceq 'INVENTORY_FAILED' -and -not $parsed.secret_values_included) 'json_case_exception_body'
        }
    }
    Invoke-FixtureCase 'no_raw_values_paths_or_server_names_in_any_output' {
        foreach ($output in $outputs) {
            Assert-Inventory (-not $output.Contains($sentinel)) 'no_secret'
            Assert-Inventory (-not $output.Contains('privateName')) 'no_server_name'
            Assert-Inventory (-not $output.Contains($fixtureRoot) -and -not $output.Contains($fixtureRoot.Replace('\', '\\'))) 'no_path'
            Assert-Inventory (-not $output.Contains('https://invalid.example')) 'no_url'
        }
    }
}
catch { $results.Add([pscustomobject]@{ name = 'harness'; passed = $false; line = $_.InvocationInfo.ScriptLineNumber; exception_type = $_.Exception.GetType().Name }) }
finally {
    # Delete only our generated, absolute child of the temp directory.
    if ($fixtureRoot.StartsWith($temporaryParent.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) -and
        [IO.Path]::GetFileName($fixtureRoot).StartsWith('sumi-guard-s1-') -and (Test-Path -LiteralPath $fixtureRoot)) {
        Remove-Item -LiteralPath $fixtureRoot -Recurse -Force
    }
}
$failed = @($results | Where-Object { -not $_.passed })
[pscustomobject][ordered]@{ success = ($failed.Count -eq 0); test_count = $results.Count; passed_count = $results.Count - $failed.Count; results = $results.ToArray(); fixture_only = $true } | ConvertTo-Json -Depth 6
if ($failed.Count -gt 0) { exit 1 }
exit 0
