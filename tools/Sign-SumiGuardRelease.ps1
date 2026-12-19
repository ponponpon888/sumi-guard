# Signs staged files only. Never import or export a private key.
[CmdletBinding()]
param(
    [string[]]$Path,
    [string]$CertificateThumbprint,
    [uri]$TimestampServer
)
$ErrorActionPreference = 'Stop'
if (-not $CertificateThumbprint -or [Environment]::OSVersion.Platform -ne 'Win32NT') {
    Write-Warning 'No signing certificate selected. On Windows specify -CertificateThumbprint from Cert:\CurrentUser\My. No files changed.'
    return
}
$cert = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert |
    Where-Object { $_.Thumbprint -eq $CertificateThumbprint -and $_.HasPrivateKey -and
        $_.NotBefore -le (Get-Date) -and $_.NotAfter -gt (Get-Date) } | Select-Object -First 1
if (-not $cert) {
    Write-Warning 'No usable code signing certificate with a private key. No files changed.'
    return
}
if (-not $Path) { throw 'Specify staged PowerShell files with -Path or run Build-SumiGuardRelease.ps1.' }
$options = @{ Certificate = $cert; HashAlgorithm = 'SHA256' }
if ($TimestampServer) { $options.TimestampServer = $TimestampServer.AbsoluteUri }
foreach ($item in $Path) {
    if ([IO.Path]::GetExtension($item) -notin '.ps1','.psm1','.psd1') { throw "Unexpected file: $item" }
    $null = Set-AuthenticodeSignature -LiteralPath $item @options
    $result = Get-AuthenticodeSignature -LiteralPath $item
    if ($result.Status -ne 'Valid' -or $result.SignerCertificate.Thumbprint -ne $cert.Thumbprint -or
        ($TimestampServer -and -not $result.TimeStamperCertificate)) { throw "Signature verification failed: $item" }
}
return $true
