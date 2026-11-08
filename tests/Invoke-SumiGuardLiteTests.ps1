[CmdletBinding()]
param()

# Synthetic tests for tools/SumiGuardLite.ps1. Every project and store is a
# disposable folder under the temp folder. Stores are marker files only, so no
# DPAPI or DACL is needed and the cases run on any host. The case that lets Lite
# create real stores runs only off Windows, where it must be refused; on
# Windows it is reported as not run (store creation needs DPAPI and is not
# exercised in CI, as in docs/42).

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$litePath = Join-Path (Join-Path $projectRoot 'tools') 'SumiGuardLite.ps1'
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$testRoot = [IO.Path]::GetFullPath((Join-Path $tempRoot ('sumi-guard-lite-tests-' + [Guid]::NewGuid().ToString('N'))))
$onWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
$hostExecutable = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$utf8 = New-Object System.Text.UTF8Encoding($false, $true)
$results = New-Object System.Collections.Generic.List[object]
$notRun = New-Object System.Collections.Generic.List[object]
$outputs = New-Object System.Collections.Generic.List[string]
$failure = $null
$currentCase = '<none>'

function Assert-Test {
    param(
        [Parameter(Mandatory = $true)][bool]$Condition,
        [Parameter(Mandatory = $true)][string]$Message
    )

    if (-not $Condition) {
        throw [InvalidOperationException]::new($Message)
    }
}

function Add-TestResult {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Evidence
    )

    $results.Add([pscustomobject][ordered]@{
        name = $Name
        passed = $true
        evidence = [pscustomobject]$Evidence
    })
}

function Invoke-Lite {
    param([Parameter(Mandatory = $true)][string[]]$Arguments)

    $all = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $litePath) + $Arguments
    $output = & $hostExecutable @all 2>&1
    $text = (@($output | ForEach-Object { [string]$_ }) -join "`n")
    $outputs.Add($text)
    return [pscustomobject]@{ exit_code = $LASTEXITCODE; text = $text }
}

function Get-MarkerStoreRoot {
    param([Parameter(Mandatory = $true)][string]$Name)

    $root = Join-Path $testRoot $Name
    foreach ($pair in @(
        @('execution-store', '.sumi-guard-execution-store.json'),
        @('body-store', '.sumi-guard-store.json'),
        @('assessment-store', '.sumi-guard-assessment-store.json'))) {
        $folder = Join-Path $root $pair[0]
        $null = New-Item -ItemType Directory -Path $folder -Force
        [IO.File]::WriteAllBytes((Join-Path $folder $pair[1]), $utf8.GetBytes('{}'))
    }
    return $root
}

function Get-TestProject {
    param([Parameter(Mandatory = $true)][string]$Name, [switch]$WithClaudeFolder)

    $path = Join-Path $testRoot $Name
    $null = New-Item -ItemType Directory -Path $path
    if ($WithClaudeFolder) { $null = New-Item -ItemType Directory -Path (Join-Path $path '.claude') }
    return $path
}

try {
    $null = New-Item -ItemType Directory -Path $testRoot

    $currentCase = 'path_helpers'
    . $litePath -Action Status
    $userPath = Get-SumiGuardLiteSettingsPath -LiteScope 'User' -LiteProjectPath '' -UserProfile $testRoot
    $projectPath = Get-SumiGuardLiteSettingsPath -LiteScope 'Project' -LiteProjectPath $testRoot -UserProfile ''
    Assert-Test ($userPath -ceq [IO.Path]::GetFullPath((Join-Path (Join-Path $testRoot '.claude') 'settings.json'))) 'User settings path is wrong.'
    Assert-Test ($projectPath -ceq [IO.Path]::GetFullPath((Join-Path (Join-Path $testRoot '.claude') 'settings.local.json'))) 'Project settings path is wrong.'
    Assert-Test ($null -eq (Get-SumiGuardLiteSettingsPath -LiteScope 'User' -LiteProjectPath '' -UserProfile '')) 'Missing profile was not refused.'
    Assert-Test ($null -eq (Get-SumiGuardLiteSettingsPath -LiteScope '' -LiteProjectPath $testRoot -UserProfile $testRoot)) 'Missing scope was not refused.'
    $defaultRoot = Get-SumiGuardLiteDefaultStoreRoot -LocalAppData $testRoot
    Assert-Test ($defaultRoot -ceq [IO.Path]::GetFullPath((Join-Path (Join-Path $testRoot 'SumiGuard') 'lite-stores'))) 'Default store root is wrong.'
    Assert-Test ($null -eq (Get-SumiGuardLiteDefaultStoreRoot -LocalAppData '')) 'Missing LOCALAPPDATA was not refused.'
    Assert-Test ((Get-SumiGuardLiteSetupMessage -Status 'SOMETHING_NEW') -ceq '止まりました。') 'Unknown status got a specific message.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ checked = 7 })

    $stores = Get-MarkerStoreRoot -Name 'stores'

    $currentCase = 'scope_is_required'
    $noScope = Invoke-Lite -Arguments @('Install', '-StoreRoot', $stores)
    Assert-Test ($noScope.exit_code -eq 1 -and $noScope.text.Contains('[SCOPE_REQUIRED]')) 'Install without -Scope was not refused.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ exit_code = $noScope.exit_code })

    $currentCase = 'status_before_install'
    $fresh = Get-TestProject -Name 'fresh'
    $emptyStores = Join-Path $testRoot 'no-stores'
    $before = Invoke-Lite -Arguments @('Status', '-Scope', 'Project', '-ProjectPath', $fresh, '-StoreRoot', $emptyStores)
    Assert-Test ($before.exit_code -eq 0) ('Status exit code was ' + $before.exit_code)
    Assert-Test ($before.text.Contains('[NOT_INSTALLED]') -and $before.text.Contains('[STORES_NOT_READY]')) 'Fresh status is wrong.'
    Assert-Test (-not (Test-Path -LiteralPath (Join-Path $fresh '.claude'))) 'Status created a folder.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ wrote_nothing = $true })

    $currentCase = 'install_whatif_writes_nothing'
    $whatIf = Invoke-Lite -Arguments @('Install', '-Scope', 'Project', '-ProjectPath', $fresh, '-StoreRoot', $stores, '-WhatIf')
    Assert-Test ($whatIf.exit_code -eq 0 -and $whatIf.text.Contains('[WHATIF]')) 'WhatIf did not report.'
    Assert-Test (-not (Test-Path -LiteralPath (Join-Path $fresh '.claude'))) 'WhatIf created the .claude folder.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ folder_created = $false })

    $currentCase = 'install_creates_project_folder_and_registers'
    $created = Invoke-Lite -Arguments @('Install', '-Scope', 'Project', '-ProjectPath', $fresh, '-StoreRoot', $stores)
    $freshSettings = Join-Path (Join-Path $fresh '.claude') 'settings.local.json'
    Assert-Test ($created.exit_code -eq 0 -and $created.text.Contains('[INSTALLED]')) ('Install failed: ' + $created.exit_code)
    Assert-Test (Test-Path -LiteralPath $freshSettings -PathType Leaf) 'Settings file was not written.'
    $freshText = [IO.File]::ReadAllText($freshSettings)
    Assert-Test ($freshText.Contains('Invoke-SumiGuardMonitorHook.ps1')) 'Monitor hook is not registered.'
    Assert-Test (-not $freshText.Contains('EnforcementHook')) 'Lite registered the enforcement hook.'
    Assert-Test ($freshText.Contains('-TrustedPowerShellToolRoute')) 'Lite did not state the PowerShell tool route.'
    Assert-Test (-not $freshText.Contains('-TrustedWindowsPowerShellRoute')) 'Lite claimed Windows PowerShell.'
    Assert-Test ($created.text.Contains('コマンドを止めません')) 'Install did not say it only monitors.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ settings_written = $true })

    $currentCase = 'install_keeps_other_settings_and_is_idempotent'
    $existing = Get-TestProject -Name 'existing' -WithClaudeFolder
    $existingSettings = Join-Path (Join-Path $existing '.claude') 'settings.local.json'
    [IO.File]::WriteAllBytes($existingSettings, $utf8.GetBytes('{"permissions":{"deny":["Bash(rm -rf:*)"]},"env":{"X":"日本語"}}'))
    $first = Invoke-Lite -Arguments @('Install', '-Scope', 'Project', '-ProjectPath', $existing, '-StoreRoot', $stores)
    Assert-Test ($first.exit_code -eq 0 -and $first.text.Contains('[INSTALLED]')) 'Install over existing settings failed.'
    Assert-Test ($first.text.Contains('.sumi-guard-backup-')) 'Backup was not mentioned.'
    $parsed = [IO.File]::ReadAllText($existingSettings) | ConvertFrom-Json
    Assert-Test ([string]$parsed.permissions.deny[0] -ceq 'Bash(rm -rf:*)' -and [string]$parsed.env.X -ceq '日本語') 'Other settings were changed.'
    [byte[]]$afterFirst = [IO.File]::ReadAllBytes($existingSettings)
    $second = Invoke-Lite -Arguments @('Install', '-Scope', 'Project', '-ProjectPath', $existing, '-StoreRoot', $stores)
    [byte[]]$afterSecond = [IO.File]::ReadAllBytes($existingSettings)
    Assert-Test ($second.exit_code -eq 0 -and $second.text.Contains('[ALREADY_INSTALLED]')) 'Second install was not a no-op.'
    Assert-Test ([Convert]::ToBase64String($afterFirst) -ceq [Convert]::ToBase64String($afterSecond)) 'Second install changed the file.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ second_status = 'ALREADY_INSTALLED' })

    $currentCase = 'status_after_install'
    $status = Invoke-Lite -Arguments @('Status', '-Scope', 'Project', '-ProjectPath', $existing, '-StoreRoot', $stores)
    Assert-Test ($status.exit_code -eq 0 -and $status.text.Contains('[INSTALLED]') -and $status.text.Contains('[STORES_READY]')) 'Status after install is wrong.'
    Assert-Test ($status.text.Contains('[TOOL_ROUTE_ASSERTED]')) 'Status does not say commands are assessed.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ installed = $true })

    $currentCase = 'old_registration_is_reported_and_updated'
    $old = Get-TestProject -Name 'old-registration' -WithClaudeFolder
    $oldSettings = Join-Path (Join-Path $old '.claude') 'settings.local.json'
    $setupTool = Join-Path (Join-Path $projectRoot 'tools') 'Invoke-SumiGuardClaudeMonitorHookSetup.ps1'
    $null = & $hostExecutable -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $setupTool -Action Install -SettingsPath $oldSettings -StoreRoot $stores 2>&1
    Assert-Test ($LASTEXITCODE -eq 0 -and -not [IO.File]::ReadAllText($oldSettings).Contains('-TrustedPowerShellToolRoute')) 'Old-style registration was not set up.'
    $oldStatus = Invoke-Lite -Arguments @('Status', '-Scope', 'Project', '-ProjectPath', $old, '-StoreRoot', $stores)
    Assert-Test ($oldStatus.exit_code -eq 0 -and $oldStatus.text.Contains('[TOOL_ROUTE_NOT_ASSERTED]')) 'Old registration was not reported.'
    $upgrade = Invoke-Lite -Arguments @('Install', '-Scope', 'Project', '-ProjectPath', $old, '-StoreRoot', $stores)
    Assert-Test ($upgrade.exit_code -eq 0 -and $upgrade.text.Contains('[UPDATED]')) ('Install did not update the old registration: ' + $upgrade.exit_code)
    $upgradedText = [IO.File]::ReadAllText($oldSettings)
    Assert-Test ($upgradedText.Contains('-TrustedPowerShellToolRoute')) 'Upgrade did not add the route.'
    Assert-Test (([regex]::Matches($upgradedText, 'Invoke-SumiGuardMonitorHook\.ps1')).Count -eq 1) 'Upgrade left two hook entries.'
    $newStatus = Invoke-Lite -Arguments @('Status', '-Scope', 'Project', '-ProjectPath', $old, '-StoreRoot', $stores)
    Assert-Test ($newStatus.text.Contains('[TOOL_ROUTE_ASSERTED]')) 'Status after upgrade is wrong.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ upgraded = $true })

    $currentCase = 'status_on_broken_settings_fails'
    $broken = Get-TestProject -Name 'broken' -WithClaudeFolder
    $brokenSettings = Join-Path (Join-Path $broken '.claude') 'settings.local.json'
    [IO.File]::WriteAllBytes($brokenSettings, $utf8.GetBytes('{ not json'))
    $brokenStatus = Invoke-Lite -Arguments @('Status', '-Scope', 'Project', '-ProjectPath', $broken, '-StoreRoot', $stores)
    Assert-Test ($brokenStatus.exit_code -eq 1 -and $brokenStatus.text.Contains('[SETTINGS_INVALID_JSON]')) 'Broken settings were not reported.'
    $brokenInstall = Invoke-Lite -Arguments @('Install', '-Scope', 'Project', '-ProjectPath', $broken, '-StoreRoot', $stores)
    Assert-Test ($brokenInstall.exit_code -eq 1 -and [IO.File]::ReadAllText($brokenSettings) -ceq '{ not json') 'Broken settings were touched.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ untouched = $true })

    $currentCase = 'uninstall_removes_entry_and_keeps_stores'
    $removed = Invoke-Lite -Arguments @('Uninstall', '-Scope', 'Project', '-ProjectPath', $existing)
    Assert-Test ($removed.exit_code -eq 0 -and $removed.text.Contains('[REMOVED]')) 'Uninstall failed.'
    $afterRemove = [IO.File]::ReadAllText($existingSettings)
    Assert-Test (-not $afterRemove.Contains('SumiGuard')) 'Hook entry is still there.'
    Assert-Test ((($afterRemove | ConvertFrom-Json).permissions.deny[0]) -ceq 'Bash(rm -rf:*)') 'Uninstall changed other settings.'
    Assert-Test (Test-Path -LiteralPath (Join-Path (Join-Path $stores 'assessment-store') '.sumi-guard-assessment-store.json')) 'Uninstall removed a store.'
    $again = Invoke-Lite -Arguments @('Uninstall', '-Scope', 'Project', '-ProjectPath', $existing)
    Assert-Test ($again.exit_code -eq 0 -and $again.text.Contains('[NOT_INSTALLED]')) 'Second uninstall was not a no-op.'
    $none = Invoke-Lite -Arguments @('Uninstall', '-Scope', 'Project', '-ProjectPath', (Get-TestProject -Name 'never'))
    Assert-Test ($none.exit_code -eq 0 -and $none.text.Contains('[NOT_INSTALLED]')) 'Uninstall without .claude folder failed.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ stores_kept = $true })

    $currentCase = 'report_needs_stores'
    $noReport = Invoke-Lite -Arguments @('Report', '-StoreRoot', $emptyStores)
    Assert-Test ($noReport.exit_code -eq 1 -and $noReport.text.Contains('[STORES_NOT_READY]')) 'Report without stores was not refused.'
    $markerReport = Invoke-Lite -Arguments @('Report', '-StoreRoot', $stores, '-Date', '2026-11-08')
    # Marker-only stores are not real stores, so the report tool must fail with its fixed line, not crash.
    Assert-Test ($markerReport.exit_code -eq 1 -and $markerReport.text.Contains('Daily report: failed [')) 'Report did not pass through the fixed failure.'
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ refused = $true })

    $currentCase = 'store_creation_refused_off_windows'
    if (-not $onWindows) {
        $needsStores = Get-TestProject -Name 'needs-stores' -WithClaudeFolder
        $init = Invoke-Lite -Arguments @('Install', '-Scope', 'Project', '-ProjectPath', $needsStores, '-StoreRoot', (Join-Path $testRoot 'new-stores'))
        Assert-Test ($init.exit_code -eq 1 -and $init.text.Contains('[STORE_INIT_REQUIRES_WINDOWS]')) 'Store creation off Windows was not refused.'
        Assert-Test (-not (Test-Path -LiteralPath (Join-Path (Join-Path $needsStores '.claude') 'settings.local.json'))) 'Settings were written although stores could not be made.'
        Add-TestResult -Name $currentCase -Evidence ([ordered]@{ refused = $true })
    }
    else {
        $notRun.Add([pscustomobject][ordered]@{
            name = $currentCase
            reason = 'On Windows Lite would create DPAPI stores; store creation is not exercised in CI (docs/42).'
        })
    }

    $currentCase = 'output_carries_no_path'
    $leaks = @($outputs | Where-Object {
        $_.IndexOf($testRoot, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
        $_.Contains('sumi-guard-lite-tests-') }).Count
    Assert-Test ($leaks -eq 0) ('Output exposed a path in ' + $leaks + ' runs.')
    Add-TestResult -Name $currentCase -Evidence ([ordered]@{ outputs_checked = $outputs.Count; leaks = $leaks })
}
catch {
    $ownAssertion = $_.Exception -is [InvalidOperationException] -and
        $_.Exception.GetType() -eq [InvalidOperationException]
    $failure = [pscustomobject][ordered]@{
        failure_stage = $currentCase
        failure_line = $_.InvocationInfo.ScriptLineNumber
        type = $_.Exception.GetType().FullName
        message = if ($ownAssertion) { $_.Exception.Message } else { '<withheld>' }
    }
}
finally {
    if (Test-Path -LiteralPath $testRoot) {
        $resolvedForDelete = [IO.Path]::GetFullPath($testRoot)
        if ($resolvedForDelete.StartsWith($tempRoot, [StringComparison]::OrdinalIgnoreCase) -and
            (Split-Path -Leaf $resolvedForDelete) -like 'sumi-guard-lite-tests-*') {
            Remove-Item -LiteralPath $resolvedForDelete -Recurse -Force
        }
    }
}

$summary = [pscustomobject][ordered]@{
    success = $null -eq $failure
    powershell_version = $PSVersionTable.PSVersion.ToString()
    test_count = $results.Count
    results = $results.ToArray()
    not_run = $notRun.ToArray()
    failure = $failure
    failure_stage = if ($null -ne $failure) { $failure.failure_stage } else { $null }
    failure_line = if ($null -ne $failure) { $failure.failure_line } else { $null }
    failure_exception_type = if ($null -ne $failure) { $failure.type } else { $null }
    failed_cases = if ($null -ne $failure) { @($failure.failure_stage + ': ' + $failure.message) } else { @() }
    test_root_cleaned = -not (Test-Path -LiteralPath $testRoot)
}
$summary | ConvertTo-Json -Depth 10
if ($null -ne $failure) { exit 1 }
