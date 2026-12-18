# ASCII bootstrap for Windows PowerShell 5.1 and PowerShell 7.
# Use a child scope even when pasted into an interactive session.
& {
    param($ScriptPath)
    $ErrorActionPreference = 'Stop'
    if ($ScriptPath) {
        & (Join-Path (Split-Path -Parent $ScriptPath) 'tools/Install-SumiGuard.ps1')
        return
    }
    $temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($temp)
    try {
        $zip = Join-Path $temp 'guard.zip'
        $url = 'https://gitlab.com/shingokumon-group/sumi-guard/-/archive/master/sumi-guard-master.zip'
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $zip
        Expand-Archive -LiteralPath $zip -DestinationPath $temp
        $setup = Join-Path $temp 'sumi-guard-master/tools/Install-SumiGuard.ps1'
        if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
            $engine = 'powershell.exe'
            if ($PSVersionTable.PSVersion.Major -ge 7) { $engine = 'pwsh.exe' }
            & (Join-Path $PSHOME $engine) -NoProfile -ExecutionPolicy Bypass -File $setup
            if ($LASTEXITCODE -ne 0) { throw 'SUMI Guard installation failed.' }
            $bin = Join-Path $HOME '.sumi/guard/app/bin'
            if (($env:Path -split ';') -notcontains $bin) { $env:Path += ";$bin" }
        }
        else { & $setup }
    }
    finally { [IO.Directory]::Delete($temp, $true) }
} $MyInvocation.MyCommand.Path
