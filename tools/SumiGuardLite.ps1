[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('Install', 'Status', 'Report', 'History', 'Uninstall', 'SelfTest')]
    [string]$Action,

    # Which Claude Code settings file to use, chosen every time:
    #   User    -> %USERPROFILE%\.claude\settings.json (all projects)
    #   Project -> <ProjectPath>\.claude\settings.local.json (this project only)
    [ValidateSet('User', 'Project')]
    [string]$Scope,

    # Project scope only. The project folder. Defaults to the current folder.
    [string]$ProjectPath,

    # Where records are kept. Default: %LOCALAPPDATA%\SumiGuard\lite-stores.
    # Kept outside any project so records are never committed by accident.
    [string]$StoreRoot,

    # Report and History. Local date yyyy-MM-dd. Default: today in Japan time.
    [string]$Date = '',

    # History only. One assessment status code (DETECTED, NO_DETECTION,
    # UNASSESSABLE, EVALUATION_FAILED). Default: every status.
    # These three History parameters are deliberately untyped: a script that
    # dot-sources Lite (as its tests do) would otherwise inherit a [string]
    # constraint on common names such as $status and $id. Values are passed on
    # as strings and checked by tools/Show-SumiGuardHistory.ps1.
    $Status = '',

    # History only. How many records to list, 1 through 200. Default: 20.
    $Limit = '',

    # History only. One assessment ID (32 lowercase hexadecimal characters):
    # show that record in detail instead of the list.
    $Id = ''
)

# SUMI Guard Lite: one entry point for the MONITOR hook only.
#   Install   - create the record stores if missing and register the MONITOR hook
#   Status    - say whether the hook is registered and the stores exist (reads only)
#   Report    - print today's daily report
#   History   - list one day's records newest first, or one record in detail
#               (reads the assessment store only; tools/Show-SumiGuardHistory.ps1)
#   Uninstall - remove the hook entry; records are kept
#   SelfTest  - run tools/Invoke-SumiGuardSelfTest.ps1 (reads settings, runs the
#               registered hooks with fixed events; docs/46)
#
# Lite never registers the enforcement hook and never deletes a record.
# The settings file is changed only by tools/Invoke-SumiGuardClaudeMonitorHookSetup.ps1
# (backup, read-back check, everything else in the file kept), and the report is
# tools/Show-SumiGuardDailyReport.ps1. Output is plain Japanese for people; each
# line that comes from a tool ends with its fixed code in brackets.
# Exit codes: 0 = done or nothing to do, 1 = refused or failed.

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:LiteToolsRoot = $PSScriptRoot
$script:LiteProjectRoot = Split-Path -Parent $PSScriptRoot
$script:LiteSetupScript = Join-Path $script:LiteToolsRoot 'Invoke-SumiGuardClaudeMonitorHookSetup.ps1'
$script:LiteReportScript = Join-Path $script:LiteToolsRoot 'Show-SumiGuardDailyReport.ps1'
$script:LiteSelfTestScript = Join-Path $script:LiteToolsRoot 'Invoke-SumiGuardSelfTest.ps1'
$script:LiteHistoryScript = Join-Path $script:LiteToolsRoot 'Show-SumiGuardHistory.ps1'
$script:LiteHookSetupManifest = Join-Path (Join-Path (Join-Path $script:LiteProjectRoot 'src') 'SumiGuard.HookSetup') 'SumiGuard.HookSetup.psd1'
$script:LiteStores = @(
    [pscustomobject]@{ folder = 'execution-store'; marker = '.sumi-guard-execution-store.json' },
    [pscustomobject]@{ folder = 'body-store'; marker = '.sumi-guard-store.json' },
    [pscustomobject]@{ folder = 'assessment-store'; marker = '.sumi-guard-assessment-store.json' }
)

function Get-SumiGuardLiteSettingsPath {
    param(
        [AllowEmptyString()][string]$LiteScope,
        [AllowEmptyString()][string]$LiteProjectPath,
        [AllowEmptyString()][string]$UserProfile
    )

    if ($LiteScope -ceq 'User') {
        if ([string]::IsNullOrWhiteSpace($UserProfile)) { return $null }
        return [IO.Path]::GetFullPath((Join-Path (Join-Path $UserProfile '.claude') 'settings.json'))
    }
    if ($LiteScope -ceq 'Project') {
        if ([string]::IsNullOrWhiteSpace($LiteProjectPath)) { return $null }
        return [IO.Path]::GetFullPath((Join-Path (Join-Path $LiteProjectPath '.claude') 'settings.local.json'))
    }
    return $null
}

function Get-SumiGuardLiteDefaultStoreRoot {
    param([AllowEmptyString()][string]$LocalAppData)

    if ([string]::IsNullOrWhiteSpace($LocalAppData)) { return $null }
    return [IO.Path]::GetFullPath((Join-Path (Join-Path $LocalAppData 'SumiGuard') 'lite-stores'))
}

function Get-SumiGuardLiteSetupMessage {
    param([AllowEmptyString()][string]$Status)

    switch -CaseSensitive ($Status) {
        'INSTALLED' { return 'SUMI Guard（見守りモード）を入れました。Claude Code の次のコマンドから記録されます（記録が増えないときは Claude Code を起動し直してください）。' }
        'UPDATED' { return 'SUMI Guard（見守りモード）の登録を新しい内容に入れ替えました。次のコマンドから新しい内容で記録されます。' }
        'ALREADY_INSTALLED' { return 'SUMI Guard（見守りモード）はすでに入っています。何も変えていません。' }
        'REMOVED' { return 'SUMI Guard の登録を外しました。これまでの記録は残してあります。' }
        'NOT_INSTALLED' { return 'SUMI Guard は登録されていませんでした。何も変えていません。' }
        'WHATIF' { return '確認だけ行いました（-WhatIf）。何も書き換えていません。' }
        'STORE_INIT_REQUIRES_WINDOWS' { return '記録の保存先は Windows でしか作れません。' }
        'STORE_INIT_FAILED' { return '記録の保存先を作れませんでした。' }
        'STORE_ROOT_IS_LINK' { return '記録の保存先がリンク（ジャンクション等）の中にあるため止めました。' }
        'POWERSHELL_NOT_FOUND' { return 'Windows PowerShell 5.1 が見つかりませんでした。' }
        'SETTINGS_FOLDER_MISSING' { return 'Claude Code の設定フォルダがありません。Claude Code を一度起動してから、もう一度実行してください。' }
        'SETTINGS_INVALID_JSON' { return 'Claude Code の設定ファイルが JSON として読めないため、触らずに止めました。' }
        'SETTINGS_NOT_OBJECT' { return 'Claude Code の設定ファイルの形が想定と違うため、触らずに止めました。' }
        'HOOKS_SHAPE_UNSUPPORTED' { return 'Claude Code の設定ファイルのフックの形が想定と違うため、触らずに止めました。' }
        'SETTINGS_CHANGED_DURING_WRITE' { return '書き換えの途中で別のプログラムが設定を変えたため、何も書かずに止めました。もう一度実行してください。' }
        'VERIFY_FAILED_RESTORED' { return '書いた内容の確認に失敗したため、元に戻しました。' }
        'WRITE_FAILED' { return '設定ファイルを置き換えられませんでした（設定は変わっていません）。このフォルダで開いている Claude Code をすべて閉じてから、もう一度実行してください。' }
        'SETTINGS_DIRECTORY_MISSING' { return 'Claude Code の設定フォルダがありません。' }
        'SETTINGS_PATH_IS_LINK' { return '設定ファイルがリンク（ジャンクション等）の中にあるため止めました。' }
        'SETTINGS_NOT_UTF8' { return 'Claude Code の設定ファイルが UTF-8 として読めないため、触らずに止めました。' }
        'STORES_NOT_READY' { return '記録の保存先がまだありません。' }
        default { return '止まりました。' }
    }
}

function Test-SumiGuardLiteStoresReady {
    param([Parameter(Mandatory = $true)][string]$Root)

    foreach ($store in $script:LiteStores) {
        if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $Root $store.folder) $store.marker) -PathType Leaf)) {
            return $false
        }
    }
    return $true
}

function Get-SumiGuardLiteHookState {
    param([Parameter(Mandatory = $true)][string]$SettingsFile)

    if (-not (Test-Path -LiteralPath $SettingsFile -PathType Leaf)) { return 'NOT_INSTALLED' }
    [byte[]]$bytes = [IO.File]::ReadAllBytes($SettingsFile)
    $offset = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $offset = 3 }
    try {
        $text = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes, $offset, $bytes.Length - $offset)
    }
    catch {
        return 'SETTINGS_NOT_UTF8'
    }
    $null = Import-Module -Name $script:LiteHookSetupManifest -Force -ErrorAction Stop
    # Planning a removal reads the file the same way the setup tool does and
    # writes nothing: REMOVE means a SUMI Guard monitor entry is there.
    $plan = SumiGuard.HookSetup\Get-SumiGuardClaudeMonitorHookPlan `
        -Action 'Uninstall' -SettingsText $text -PowerShellPath $null -HookArguments @()
    if (-not $plan.success) { return [string]$plan.status }
    if ([string]$plan.status -ceq 'REMOVE') { return 'INSTALLED' }
    return 'NOT_INSTALLED'
}

function Test-SumiGuardLiteToolRouteRegistered {
    param([Parameter(Mandatory = $true)][string]$SettingsFile)

    # Reads only. True when a hook entry that runs the SUMI Guard monitor hook
    # carries -TrustedPowerShellToolRoute in its args.
    try {
        [byte[]]$bytes = [IO.File]::ReadAllBytes($SettingsFile)
        $offset = 0
        if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $offset = 3 }
        $settings = (New-Object System.Text.UTF8Encoding($false, $true)).GetString($bytes, $offset, $bytes.Length - $offset) | ConvertFrom-Json
        foreach ($group in @($settings.hooks.PreToolUse)) {
            foreach ($entry in @($group.hooks)) {
                if ($null -eq $entry -or @($entry.PSObject.Properties.Name) -notcontains 'args') { continue }
                $entryArgs = @($entry.args | ForEach-Object { [string]$_ })
                $isMonitor = @($entryArgs | Where-Object { $_.EndsWith('Invoke-SumiGuardMonitorHook.ps1') }).Count -gt 0
                if ($isMonitor -and $entryArgs -ccontains '-TrustedPowerShellToolRoute') { return $true }
            }
        }
    }
    catch {
        return $false
    }
    return $false
}

function Invoke-SumiGuardLiteSetup {
    param([Parameter(Mandatory = $true)][hashtable]$Arguments)

    $raw = @(& $script:LiteSetupScript @Arguments)
    $code = $LASTEXITCODE
    $summary = $null
    foreach ($line in $raw) {
        $text = [string]$line
        if ($text.StartsWith('{')) {
            try { $summary = $text | ConvertFrom-Json } catch { $summary = $null }
        }
    }
    return [pscustomobject]@{ exit_code = $code; summary = $summary }
}

function Invoke-SumiGuardLite {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$LiteAction,
        [AllowEmptyString()][string]$LiteScope,
        [AllowEmptyString()][string]$LiteProjectPath,
        [AllowEmptyString()][string]$LiteDate,
        [AllowEmptyString()][string]$LiteStatus = '',
        [AllowEmptyString()][string]$LiteLimit = '',
        [AllowEmptyString()][string]$LiteId = '',
        [Parameter(Mandatory = $true)][ref]$ExitCode
    )

    $ExitCode.Value = 1
    if (($LiteAction -ceq 'Install' -or $LiteAction -ceq 'Report' -or $LiteAction -ceq 'History' -or
        $LiteAction -ceq 'SelfTest') -and
        [string]::IsNullOrWhiteSpace($script:LiteResolvedStoreRoot)) {
        Write-Output '記録の保存先を決められませんでした。-StoreRoot で指定してください。 [STORE_ROOT_UNKNOWN]'
        return
    }

    if ($LiteAction -ceq 'Report') {
        $assessmentStore = Join-Path $script:LiteResolvedStoreRoot 'assessment-store'
        if (-not (Test-SumiGuardLiteStoresReady -Root $script:LiteResolvedStoreRoot)) {
            Write-Output 'まだ記録がありません。先に Install を実行してください。 [STORES_NOT_READY]'
            return
        }
        $reportArguments = @{ StorePath = $assessmentStore }
        if (-not [string]::IsNullOrWhiteSpace($LiteDate)) { $reportArguments['Date'] = $LiteDate }
        & $script:LiteReportScript @reportArguments
        $ExitCode.Value = $LASTEXITCODE
        return
    }

    if ($LiteAction -ceq 'History') {
        # Reads the assessment store only. Stops the same way as Report when the
        # stores are not there; the tool itself never creates or repairs one.
        if (-not (Test-SumiGuardLiteStoresReady -Root $script:LiteResolvedStoreRoot)) {
            Write-Output 'まだ記録がありません。先に Install を実行してください。 [STORES_NOT_READY]'
            return
        }
        $historyArguments = @{ StorePath = (Join-Path $script:LiteResolvedStoreRoot 'assessment-store') }
        if (-not [string]::IsNullOrEmpty($LiteDate)) { $historyArguments['Date'] = $LiteDate }
        if (-not [string]::IsNullOrEmpty($LiteStatus)) { $historyArguments['Status'] = $LiteStatus }
        if (-not [string]::IsNullOrEmpty($LiteLimit)) { $historyArguments['Limit'] = $LiteLimit }
        if (-not [string]::IsNullOrEmpty($LiteId)) { $historyArguments['Id'] = $LiteId }
        & $script:LiteHistoryScript @historyArguments
        $ExitCode.Value = $LASTEXITCODE
        return
    }

    if ($LiteAction -ceq 'SelfTest') {
        # Changes no setting and no record store. Results go next to the
        # stores, in a selftest folder. -Scope is not needed: the user settings
        # are always read, and the project settings of -ProjectPath (default:
        # the current folder) are read when present.
        $selfTestArguments = @{ RecordRoot = (Join-Path $script:LiteResolvedStoreRoot 'selftest') }
        $userSettings = Get-SumiGuardLiteSettingsPath -LiteScope 'User' -LiteProjectPath '' -UserProfile $script:LiteUserProfile
        if ($null -ne $userSettings) { $selfTestArguments['SettingsPath'] = $userSettings }
        $selfTestProject = $LiteProjectPath
        if ([string]::IsNullOrWhiteSpace($selfTestProject)) { $selfTestProject = (Get-Location).ProviderPath }
        $projectSettings = Get-SumiGuardLiteSettingsPath -LiteScope 'Project' -LiteProjectPath $selfTestProject -UserProfile $script:LiteUserProfile
        if ($null -ne $projectSettings) { $selfTestArguments['ProjectSettingsPath'] = $projectSettings }
        & $script:LiteSelfTestScript @selfTestArguments
        $ExitCode.Value = $LASTEXITCODE
        return
    }

    if ([string]::IsNullOrWhiteSpace($LiteScope)) {
        Write-Output '-Scope を指定してください。User（全プロジェクト）か Project（このプロジェクトだけ）です。 [SCOPE_REQUIRED]'
        return
    }
    $resolvedProject = $LiteProjectPath
    if ($LiteScope -ceq 'Project' -and [string]::IsNullOrWhiteSpace($resolvedProject)) {
        $resolvedProject = (Get-Location).ProviderPath
    }
    if ($LiteScope -ceq 'Project' -and -not (Test-Path -LiteralPath $resolvedProject -PathType Container)) {
        Write-Output 'プロジェクトのフォルダが見つかりません。 [PROJECT_NOT_FOUND]'
        return
    }
    $settingsFile = Get-SumiGuardLiteSettingsPath -LiteScope $LiteScope -LiteProjectPath $resolvedProject -UserProfile $script:LiteUserProfile
    if ($null -eq $settingsFile) {
        Write-Output 'Claude Code の設定ファイルの場所を決められませんでした。 [SETTINGS_PATH_UNKNOWN]'
        return
    }
    $settingsFolder = Split-Path -Parent $settingsFile
    $scopeText = if ($LiteScope -ceq 'User') { '全プロジェクト共通の設定' } else { 'このプロジェクトだけの設定' }

    if ($LiteAction -ceq 'Status') {
        $state = Get-SumiGuardLiteHookState -SettingsFile $settingsFile
        $storesReady = (-not [string]::IsNullOrWhiteSpace($script:LiteResolvedStoreRoot)) -and
            (Test-SumiGuardLiteStoresReady -Root $script:LiteResolvedStoreRoot)
        switch -CaseSensitive ($state) {
            'INSTALLED' {
                Write-Output ('見守りモード: 入っています（' + $scopeText + '） [INSTALLED]')
                if (Test-SumiGuardLiteToolRouteRegistered -SettingsFile $settingsFile) {
                    Write-Output 'コマンドの判定: します（PowerShell として。版は確かめていません） [TOOL_ROUTE_ASSERTED]'
                }
                else {
                    Write-Output 'コマンドの判定: しません（古い登録です。Install をもう一度実行すると更新されます） [TOOL_ROUTE_NOT_ASSERTED]'
                }
            }
            'NOT_INSTALLED' { Write-Output ('見守りモード: 入っていません（' + $scopeText + '） [NOT_INSTALLED]') }
            default { Write-Output ('見守りモード: 設定ファイルを読み取れませんでした [' + $state + ']') }
        }
        if ($storesReady) {
            Write-Output '記録の保存先: あります [STORES_READY]'
        }
        else {
            Write-Output '記録の保存先: まだありません [STORES_NOT_READY]'
        }
        Write-Output '強制モード（止める機能）: Lite では扱いません'
        $ExitCode.Value = if ($state -ceq 'INSTALLED' -or $state -ceq 'NOT_INSTALLED') { 0 } else { 1 }
        return
    }

    $setupArguments = @{ Action = $LiteAction; SettingsPath = $settingsFile }
    if ($WhatIfPreference) { $setupArguments['WhatIf'] = $true }

    if ($LiteAction -ceq 'Install') {
        if (-not (Test-Path -LiteralPath $settingsFolder -PathType Container)) {
            if ($LiteScope -ceq 'User') {
                Write-Output ((Get-SumiGuardLiteSetupMessage -Status 'SETTINGS_FOLDER_MISSING') + ' [SETTINGS_FOLDER_MISSING]')
                return
            }
            # Project scope: the project folder exists, so its .claude folder is
            # the obvious place. Created only on a real run.
            if ($PSCmdlet.ShouldProcess('project .claude folder', 'Create')) {
                $null = New-Item -ItemType Directory -Path $settingsFolder -ErrorAction Stop
            }
            else {
                Write-Output 'このプロジェクトの .claude フォルダを作る予定です（-WhatIf のため作っていません）。 [WHATIF]'
                $ExitCode.Value = 0
                return
            }
        }
        $setupArguments['StoreRoot'] = $script:LiteResolvedStoreRoot
        # Lite registers the hook for Claude Code's PowerShell tool only, so it
        # states that route: commands are assessed as PowerShell language with
        # the version left unclaimed (docs/45).
        $setupArguments['AssertPowerShellToolRoute'] = $true
        if (-not (Test-SumiGuardLiteStoresReady -Root $script:LiteResolvedStoreRoot)) {
            $setupArguments['InitializeStores'] = $true
        }
    }
    elseif (-not (Test-Path -LiteralPath $settingsFolder -PathType Container)) {
        Write-Output ((Get-SumiGuardLiteSetupMessage -Status 'NOT_INSTALLED') + ' [NOT_INSTALLED]')
        $ExitCode.Value = 0
        return
    }

    $result = Invoke-SumiGuardLiteSetup -Arguments $setupArguments
    if ($null -eq $result.summary) {
        Write-Output '導入ツールの結果を読めませんでした。 [SETUP_OUTPUT_UNREADABLE]'
        return
    }
    $status = [string]$result.summary.status
    Write-Output ((Get-SumiGuardLiteSetupMessage -Status $status) + ' [' + $status + ']')
    if ($status -ceq 'WHATIF' -and $result.summary.PSObject.Properties.Name -contains 'planned_status') {
        Write-Output ('実行すると: ' + (Get-SumiGuardLiteSetupMessage -Status ([string]$result.summary.planned_status)) +
            ' [' + [string]$result.summary.planned_status + ']')
    }
    if ($result.summary.PSObject.Properties.Name -contains 'backup_file_name' -and
        -not [string]::IsNullOrEmpty([string]$result.summary.backup_file_name)) {
        Write-Output '元の設定ファイルは同じフォルダに「.sumi-guard-backup-」付きの名前で残してあります。'
    }
    if ($LiteAction -ceq 'Install' -and $result.exit_code -eq 0 -and -not $WhatIfPreference) {
        Write-Output '見守りモードは記録して警告するだけで、コマンドを止めません。'
        Write-Output '今日の記録は  .\tools\SumiGuardLite.ps1 Report  で見られます。'
    }
    $ExitCode.Value = $result.exit_code
}

$script:LiteUserProfile = $env:USERPROFILE
$script:LiteResolvedStoreRoot = if ([string]::IsNullOrWhiteSpace($StoreRoot)) {
    Get-SumiGuardLiteDefaultStoreRoot -LocalAppData $env:LOCALAPPDATA
}
else {
    [IO.Path]::GetFullPath($StoreRoot)
}

if ($MyInvocation.InvocationName -cne '.') {
    $liteExitCode = 1
    Invoke-SumiGuardLite `
        -LiteAction $Action `
        -LiteScope $Scope `
        -LiteProjectPath $ProjectPath `
        -LiteDate $Date `
        -LiteStatus ([string]$Status) `
        -LiteLimit ([string]$Limit) `
        -LiteId ([string]$Id) `
        -ExitCode ([ref]$liteExitCode)
    exit $liteExitCode
}
