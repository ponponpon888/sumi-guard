[CmdletBinding()]
param(
    [string]$OutputDirectory,
    [string]$CertificateThumbprint,
    [uri]$TimestampServer,
    [switch]$UpdateDocuments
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
    'VERSION','LICENSE','bin/sumi-guard.cmd','bin/sumi-guard','sumi.ps1','uninstall.ps1',
    'config/install.ja.json','config/stop-messages.ja.json','config/stop-rules.default.json',
    'hooks/Invoke-SumiGuardStopHook.ps1','tools/Install-SumiGuard.ps1',
    'tools/Invoke-SumiGuardStopHookSetup.ps1','tools/Invoke-SumiGuardDoctor.ps1',
    'tools/SumiGuard.Installation.ps1','tools/SumiGuardApprove.ps1',
    'tools/Test-SumiGuardAction.ps1','tools/Get-SumiGuardUpdate.ps1',
    'src/SumiGuard.SecretScanner/SumiGuard.SecretScanner.messages.json'
)
foreach ($name in 'Action','Approval','EventExport','StopPolicy','SecretScanner','Inspection','ShellWrite') {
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
    [IO.File]::Copy("$root/tools/Install-SumiGuardArchive.ps1", "$payload/install.ps1")
    if ($CertificateThumbprint) {
        if ($CertificateThumbprint -notmatch '^[0-9A-Fa-f]{40}$') { throw 'Invalid certificate thumbprint.' }
        $scripts = @(Get-ChildItem -LiteralPath $payload -Recurse -File |
            Where-Object { $_.Extension -in '.ps1','.psm1','.psd1' } | Select-Object -ExpandProperty FullName)
        if (-not (& $signer -Path $scripts @sign)) { throw 'Signing requested but unavailable.' }
    }
    elseif ($tag -cnotin 'v0.5.0-preview','v0.6.0-preview','v0.7.0-preview','v0.8.0-preview','v0.9.0-preview','v0.10.0-preview') { throw 'This release requires a signing certificate.' }

    # Stable entry order, timestamps and paths: README and release notes
    # are outside the archive so updating their digest cannot change it.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zipName = "sumi-guard-$tag.zip"
    $zip = Join-Path $out $zipName
    $archive = [IO.Compression.ZipFile]::Open($zip, 'Create')
    try {
        foreach ($file in $files + @('install.ps1')) {
            $entry = $archive.CreateEntry($file, [IO.Compression.CompressionLevel]::NoCompression)
            $entry.LastWriteTime = [DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
            $stream = $entry.Open()
            try {
                $bytes = [IO.File]::ReadAllBytes((Join-Path $payload $file))
                $stream.Write($bytes,0,$bytes.Length)
            } finally { $stream.Dispose() }
        }
    } finally { $archive.Dispose() }
    $digest = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
    $url = "https://gitlab.com/shingokumon-group/sumi-guard/-/releases/$tag/downloads/$zipName"
    $mode = 'unsigned'
    $signatureCheck = 'if ($s.Status -ne "NotSigned") { throw "Unexpected signature status" }'
    if ($CertificateThumbprint) {
        $mode = 'signed'
        $signatureCheck = 'if ($s.Status -ne "Valid" -or $s.SignerCertificate.Thumbprint -ne "' + $CertificateThumbprint + '") { throw "Invalid signature" }'
    }
    $template = [IO.File]::ReadAllText("$root/tools/release-command.txt").Trim()
    $command = $template.Replace('@URL@',$url).Replace('@SHA@',$digest).Replace('@TAG@',$tag).Replace('@CHECK@',$signatureCheck)
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText("$out/SHA256SUMS.txt", "$digest  $zipName" + [Environment]::NewLine, [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText("$out/install-command.txt", $command, $utf8)

    foreach ($doc in 'README.md','docs/release-notes-template.md') {
        $text = [IO.File]::ReadAllText("$root/$doc")
        $start = '<!-- SUMI-RELEASE-BEGIN -->'
        $end = '<!-- SUMI-RELEASE-END -->'
        $a = $text.IndexOf($start)
        $b = $text.IndexOf($end)
        if ($a -lt 0 -or $b -le $a) { throw "Missing release markers: $doc" }
        $block = @($start, "$tag / $mode", '', '```powershell', $command, '```', $end) -join [char]10
        $text = $text.Substring(0, $a) + $block + $text.Substring($b + $end.Length)
        $name = if ($doc -eq 'README.md') { 'README.md' } else { 'RELEASE-NOTES.md' }
        [IO.File]::WriteAllText("$out/$name", $text, $utf8)
    }
    $null = [IO.Directory]::CreateDirectory($dest)
    foreach ($file in $zipName,'SHA256SUMS.txt','install-command.txt','README.md','RELEASE-NOTES.md') {
        [IO.File]::Copy((Join-Path $out $file), (Join-Path $dest $file))
    }
    if ($UpdateDocuments) {
        [IO.File]::Copy("$out/README.md", "$root/README.md", $true)
        [IO.File]::Copy("$out/RELEASE-NOTES.md", "$root/docs/release-notes-$tag.md", $true)
    }
    "SUMI Guard $tag -> $dest"
}
finally { if ([IO.Directory]::Exists($stage)) { [IO.Directory]::Delete($stage, $true) } }
