[CmdletBinding()]
param(
    [string]$OutputDirectory,
    [string]$CertificateThumbprint,
    [uri]$TimestampServer
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$tag = [IO.File]::ReadAllText("$root/VERSION").Trim()
if ($tag -cnotmatch '^v\d+\.\d+\.\d+(-preview)?$') { throw 'Invalid VERSION.' }
if ($env:CI_COMMIT_TAG -and $env:CI_COMMIT_TAG -cne $tag) { throw 'CI tag does not match VERSION.' }
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $root "dist/$tag" }
$dest = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (Test-Path -LiteralPath $dest) { throw "Use a new output directory: $dest" }
$stage = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$payload = Join-Path $stage 'payload'
$out = Join-Path $stage 'assets'
$signer = Join-Path $PSScriptRoot 'Sign-SumiGuardRelease.ps1'
$sign = @{ CertificateThumbprint = $CertificateThumbprint; TimestampServer = $TimestampServer }
$files = @(
    'VERSION','LICENSE','bin/sumi.cmd','sumi.ps1','uninstall.ps1',
    'config/install.ja.json','config/stop-messages.ja.json','config/stop-rules.default.json',
    'hooks/Invoke-SumiGuardStopHook.ps1','tools/Install-SumiGuard.ps1',
    'tools/Invoke-SumiGuardStopHookSetup.ps1','tools/Invoke-SumiGuardDoctor.ps1',
    'tools/SumiGuard.Installation.ps1','tools/SumiGuardApprove.ps1',
    'tools/Test-SumiGuardAction.ps1','tools/Get-SumiGuardUpdate.ps1',
    'src/SumiGuard.SecretScanner/SumiGuard.SecretScanner.messages.json'
)
foreach ($name in 'Action','Approval','EventExport','StopPolicy','SecretScanner') {
    $module = "src/SumiGuard.$name/SumiGuard.$name"
    $files += "$module.psd1", "$module.psm1"
}
try {
    $null = [IO.Directory]::CreateDirectory($out)
    foreach ($file in $files) {
        $target = Join-Path $payload $file
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        [IO.File]::Copy((Join-Path $root $file), $target)
    }
    if ($CertificateThumbprint) {
        $scripts = @(Get-ChildItem -LiteralPath $payload -Recurse -File |
            Where-Object { $_.Extension -in '.ps1','.psm1','.psd1' } | Select-Object -ExpandProperty FullName)
        if (-not (& $signer -Path $scripts @sign)) { throw 'Signing requested but unavailable.' }
    }
    else { Write-Warning 'UNSIGNED candidate for local checks only. Do not publish.' }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zipName = "sumi-guard-$tag.zip"
    $zip = Join-Path $out $zipName
    [IO.Compression.ZipFile]::CreateFromDirectory($payload, $zip)
    $digest = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    # Bind the immutable archive digest into the bootstrap before signing.
    $bootstrap = Join-Path $out 'install.ps1'
    $template = [IO.File]::ReadAllText("$root/install.ps1")
    $rendered = $template.Replace('@RELEASE_TAG@', $tag).Replace('@ARCHIVE_SHA256@', $digest)
    [IO.File]::WriteAllText($bootstrap, $rendered, [Text.Encoding]::ASCII)
    if ($CertificateThumbprint -and -not (& $signer -Path $bootstrap @sign)) { throw 'Bootstrap unsigned.' }
    $scriptHash = (Get-FileHash -LiteralPath $bootstrap -Algorithm SHA256).Hash
    [IO.File]::WriteAllLines("$out/SHA256SUMS.txt", [string[]]@("$digest  $zipName", "$scriptHash  install.ps1"), [Text.Encoding]::ASCII)
    $null = [IO.Directory]::CreateDirectory($dest)
    foreach ($file in $zipName,'install.ps1','SHA256SUMS.txt') {
        [IO.File]::Copy((Join-Path $out $file), (Join-Path $dest $file))
    }
    "SUMI Guard $tag -> $dest"
}
finally { if ([IO.Directory]::Exists($stage)) { [IO.Directory]::Delete($stage, $true) } }
