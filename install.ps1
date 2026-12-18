# Release bootstrap. Build-SumiGuardRelease stamps both values before signing.
[CmdletBinding()]
param([ValidatePattern('^v[0-9]+\.[0-9]+\.[0-9]+(-preview)?$')][string]$Version)
$ErrorActionPreference = 'Stop'
$builtTag = '@RELEASE_TAG@'
$archiveHash = '@ARCHIVE_SHA256@'
$sourceTree = $builtTag.StartsWith('@')
if (-not $Version) {
    if ($sourceTree) { $Version = [IO.File]::ReadAllText("$PSScriptRoot/VERSION").Trim() }
    else { $Version = $builtTag }
}
if ($Version -cnotmatch '\Av[0-9]+\.[0-9]+\.[0-9]+(-preview)?\z') { throw 'Invalid release version.' }
$baseUrl = "https://gitlab.com/shingokumon-group/sumi-guard/-/releases/$Version/downloads"
$temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($temp)
try {
    if ($Version -cne $builtTag) {
        # Use the requested release's signed digest, never the current archive's.
        $other = Join-Path $temp 'install.ps1'
        Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/install.ps1" -OutFile $other -TimeoutSec 60
        $sig = Get-AuthenticodeSignature -LiteralPath $other
        if ($sig.Status -ne 'Valid') { throw 'Invalid release installer signature.' }
        if (-not $sourceTree) {
            $self = Get-AuthenticodeSignature -LiteralPath $PSCommandPath
            if ($self.Status -ne 'Valid' -or $self.SignerCertificate.Thumbprint -ne $sig.SignerCertificate.Thumbprint) {
                throw 'Signer changed. Review the requested release before installing.'
            }
        }
        $line = '$builtTag = ' + "'$Version'"
        if ([IO.File]::ReadAllLines($other) -cnotcontains $line) { throw 'Wrong installer version.' }
        & $other -Version $Version
        return
    }

    $zipName = "sumi-guard-$Version.zip"
    $zip = Join-Path $temp $zipName
    $sums = Join-Path $temp 'SHA256SUMS.txt'
    Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/SHA256SUMS.txt" -OutFile $sums -TimeoutSec 60
    $pattern = '^([0-9a-fA-F]{64})  ' + [regex]::Escape($zipName) + '$'
    $lines = @([IO.File]::ReadAllLines($sums) | Where-Object { $_ -cmatch $pattern })
    if ($lines.Count -ne 1 -or $lines[0].Substring(0,64) -ne $archiveHash) { throw 'Invalid release SHA256SUMS.' }
    Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/$zipName" -OutFile $zip -TimeoutSec 120
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $archiveHash) { throw 'ZIP SHA256 mismatch.' }

    $payload = Join-Path $temp 'payload'
    Expand-Archive -LiteralPath $zip -DestinationPath $payload
    if ([IO.File]::ReadAllText("$payload/VERSION").Trim() -cne $Version) { throw 'ZIP version mismatch.' }
    & (Join-Path $payload 'tools/Install-SumiGuard.ps1')
}
finally { [IO.Directory]::Delete($temp, $true) }
