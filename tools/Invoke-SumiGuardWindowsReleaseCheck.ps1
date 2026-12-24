<#
    Release check for Windows PowerShell 5.1. Run it before publishing.

      powershell.exe -NoProfile -ExecutionPolicy Bypass -File tools\Invoke-SumiGuardWindowsReleaseCheck.ps1

    - STOP pipeline tests and the whole stop corpus.
    - The approval screen: stop, approve with "y", pass once, stop again.

    The approval part uses a copy of the command under a temporary home and
    synthetic robot input. Keys go to this console only, never to another
    window. It does not install anything, change PATH, or touch the real
    ~/.sumi, ~/.claude or ~/.codex. No stopped operation is ever run.
    Installing on Windows and real AI hooks are not covered.
    Exit code: 0 all passed; 1 something failed.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if ($PSVersionTable.PSVersion.Major -ne 5 -or [Environment]::OSVersion.Platform -ne 'Win32NT') {
    throw 'Run this with powershell.exe (Windows PowerShell 5.1).'
}
$root = Split-Path -Parent $PSScriptRoot
$consoleTimeoutSeconds = 60
$hostPath = (Get-Process -Id $PID).Path
$results = New-Object 'System.Collections.Generic.List[object]'
$sandbox = Join-Path ([IO.Path]::GetTempPath()) ('sumi-release-check-' + [guid]::NewGuid().ToString('N'))
$guard = Join-Path $sandbox '.sumi/guard'
$app = Join-Path $guard 'app'
$OutputEncoding = New-Object Text.ASCIIEncoding

function Invoke-Check {
    param([string]$Name, [scriptblock]$Body)
    $detail = ''
    $passed = $true
    try { $detail = [string](& $Body) }
    catch { $passed = $false; $detail = $_.Exception.Message }
    $results.Add([pscustomobject]@{ name = $Name; passed = $passed })
    $label = 'FAIL'
    if ($passed) { $label = 'PASS' }
    '{0}  {1}  {2}' -f $label, $Name, $detail
}

function Assert-Check {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Invoke-SyntheticStop {
    param([int]$Altitude)
    $probe = '{"agent":"synthetic","kind":"robot_motion","tool":"move","content":"altitude_m=' + $Altitude + '"}'
    $text = $probe | & $hostPath -NoProfile -ExecutionPolicy Bypass -File "$app/hooks/Invoke-SumiGuardStopHook.ps1" -Agent generic -ConfigDirectory $guard -EventsDirectory "$guard/events"
    return ($text | Out-String).Trim()
}

function Invoke-SandboxProcess {
    # Standard input stays this console, as when a person types the command.
    param([string]$Arguments, [string]$Answer, [string]$FileName = $env:ComSpec)
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $FileName
    $info.Arguments = $Arguments
    $info.WorkingDirectory = $sandbox
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.StandardOutputEncoding = [Console]::OutputEncoding
    $info.EnvironmentVariables['USERPROFILE'] = $sandbox
    $info.EnvironmentVariables['HOME'] = $sandbox
    $info.EnvironmentVariables['HOMEDRIVE'] = $sandbox.Substring(0, 2)
    $info.EnvironmentVariables['HOMEPATH'] = $sandbox.Substring(2)
    [SumiReleaseCheck.ConsoleKeys]::Clear()
    $process = [Diagnostics.Process]::Start($info)
    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $watch = [Diagnostics.Stopwatch]::StartNew()
        do {
            # Send again in case the keys were dropped while the child started.
            [SumiReleaseCheck.ConsoleKeys]::Clear()
            [SumiReleaseCheck.ConsoleKeys]::Send($Answer + "`r")
            $exited = $process.WaitForExit(10000)
        } until ($exited -or $watch.Elapsed.TotalSeconds -ge $consoleTimeoutSeconds)
        if (-not $exited) {
            & $env:ComSpec /d /c "taskkill /T /F /PID $($process.Id) >nul 2>&1"
            throw 'The approval screen did not take the keys in time.'
        }
        return [pscustomobject]@{ code = $process.ExitCode; text = $output.Result }
    }
    finally {
        $process.Dispose()
        # A key that was not read must not reach the operator's prompt.
        [SumiReleaseCheck.ConsoleKeys]::Clear()
    }
}

function Invoke-SandboxApprove {
    param([string]$Option, [string]$Answer)
    return (Invoke-SandboxProcess -Arguments ('/d /c ""' + $app + '\bin\sumi-guard.cmd" approve ' + $Option + '"') -Answer $Answer)
}

try {
    'SUMI Guard {0} / Windows PowerShell {1}' -f [IO.File]::ReadAllText("$root/VERSION").Trim(), $PSVersionTable.PSVersion
    'This takes several minutes. Do not type in this window until RESULT appears.'

    Invoke-Check 'STOP pipeline' {
        $text = & $hostPath -NoProfile -ExecutionPolicy Bypass -File "$root/tests/Invoke-StopPipelineTests.ps1" | Out-String
        $code = $LASTEXITCODE
        $report = ConvertFrom-Json -InputObject $text
        $failed = @($report.failures | Where-Object { $_ } | ForEach-Object { $_.name }) -join ','
        Assert-Check ($code -eq 0 -and $report.success) ('{0}/{1} {2}' -f $report.passed, $report.total, $failed)
        '{0}/{1}' -f $report.passed, $report.total
    }

    Invoke-Check 'Stop corpus' {
        $text = & $hostPath -NoProfile -ExecutionPolicy Bypass -File "$root/tools/Measure-SumiGuardStopRules.ps1" -Format Json | Out-String
        $report = ConvertFrom-Json -InputObject $text
        $ran = $report.totals.stop + $report.totals.pass
        $mistakes = @($report.mistakes | Where-Object { $_ }).Count
        $line = 'cases={0} mistakes={1} timeouts={2} max_ms={3}' -f $ran, $mistakes, $report.timing.timeouts, $report.timing.max_ms
        Assert-Check ($ran -ge 1345 -and $mistakes -eq 0 -and $report.timing.timeouts -eq 0) $line
        $line
    }

    $null = [IO.Directory]::CreateDirectory($app)
    foreach ($name in 'src', 'hooks', 'config', 'tools', 'bin', 'VERSION', 'sumi.ps1') {
        Copy-Item -LiteralPath (Join-Path $root $name) -Destination $app -Recurse
    }
    [IO.File]::WriteAllText("$guard/installation.json", '{"registrations":[],"pathAdded":false}')

    Invoke-Check 'Approval screen' {
        Assert-Check (-not [Console]::IsInputRedirected) 'Open a normal PowerShell window and run this there.'
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace SumiReleaseCheck {
    public static class ConsoleKeys {
        [StructLayout(LayoutKind.Explicit, CharSet = CharSet.Unicode)]
        struct Record {
            [FieldOffset(0)] public ushort EventType;
            [FieldOffset(4)] public int KeyDown;
            [FieldOffset(8)] public ushort Repeat;
            [FieldOffset(10)] public ushort Key;
            [FieldOffset(12)] public ushort Scan;
            [FieldOffset(14)] public char Character;
            [FieldOffset(16)] public uint State;
        }
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern IntPtr GetStdHandle(int kind);
        [DllImport("kernel32.dll", SetLastError = true)]
        static extern bool FlushConsoleInputBuffer(IntPtr handle);
        [DllImport("kernel32.dll", EntryPoint = "WriteConsoleInputW", SetLastError = true)]
        static extern bool WriteConsoleInput(IntPtr handle, [In] Record[] records, uint count, out uint written);
        public static void Clear() {
            if (!FlushConsoleInputBuffer(GetStdHandle(-10))) { throw new Win32Exception(); }
        }
        public static void Send(string text) {
            var records = new Record[text.Length * 2];
            for (int i = 0; i < records.Length; i++) {
                char c = text[i / 2];
                records[i].EventType = 1;
                records[i].KeyDown = i % 2 == 0 ? 1 : 0;
                records[i].Repeat = 1;
                records[i].Key = (ushort)Char.ToUpperInvariant(c);
                records[i].Character = c;
            }
            uint written;
            if (!WriteConsoleInput(GetStdHandle(-10), records, (uint)records.Length, out written) || written != records.Length) {
                throw new Win32Exception();
            }
        }
    }
}
'@
        # Stop here unless the command really uses the temporary home.
        $probe = Invoke-SandboxProcess -FileName $hostPath -Arguments '-NoProfile -Command "$HOME"' -Answer ''
        Assert-Check ($probe.text.Trim() -eq $sandbox) 'The temporary home is not used.'

        Assert-Check ((Invoke-SyntheticStop 50) -match '"deny"') 'Not stopped.'
        # The command would use the real home here, so call its script directly.
        $piped = 'y' | & $hostPath -NoProfile -ExecutionPolicy Bypass -File "$app/tools/SumiGuardApprove.ps1" Approve -ConfigDirectory $guard -EventsDirectory "$guard/events" | Out-String
        Assert-Check ((Invoke-SyntheticStop 50) -match '"deny"') ('Piped answer approved. ' + $piped)
        $no = Invoke-SandboxApprove '' ''
        Assert-Check ($no.code -eq 1 -and (Invoke-SyntheticStop 50) -match '"deny"') 'Enter alone approved.'
        $yes = Invoke-SandboxApprove '' 'y'
        Assert-Check ($yes.code -eq 0) ('approve + y: ' + $yes.text)
        Assert-Check (-not (Invoke-SyntheticStop 50)) 'Approved operation was stopped.'
        Assert-Check ((Invoke-SyntheticStop 50) -match '"deny"') 'Passed twice.'

        # 50 is pending again. Add 60 and 70. The newest is number 1.
        Start-Sleep -Milliseconds 50
        $null = Invoke-SyntheticStop 60
        Start-Sleep -Milliseconds 50
        $null = Invoke-SyntheticStop 70
        $pick = Invoke-SandboxApprove '' '2'
        Assert-Check ($pick.code -eq 0 -and -not (Invoke-SyntheticStop 60)) ('Choice by number: ' + $pick.text)
        $last = Invoke-SandboxApprove '--last' 'y'
        Assert-Check ($last.code -eq 0 -and -not (Invoke-SyntheticStop 70)) ('--last: ' + $last.text)
        'y, Enter, number, --last, piped y, once only'
    }
}
finally {
    if ([IO.Directory]::Exists($sandbox)) { [IO.Directory]::Delete($sandbox, $true) }
}

$failed = @($results | Where-Object { -not $_.passed }).Count
if ($failed -or $results.Count -ne 3) { "RESULT: FAIL ($failed)"; exit 1 }
'RESULT: PASS'
exit 0
