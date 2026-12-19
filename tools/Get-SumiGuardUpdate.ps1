# Explicit request only. No configuration, machine or local version in the URL.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$msg = ConvertFrom-Json ([IO.File]::ReadAllText("$root/config/install.ja.json"))
$current = [IO.File]::ReadAllText("$root/VERSION").Trim()
function ConvertTo-ReleaseVersion([string]$Tag) {
    if ($Tag -cnotmatch '^v(\d+\.\d+\.\d+)(-preview)?$') { throw 'Invalid release tag.' }
    $rank = if ($Matches[2]) { 0 } else { 1 }
    return [version]($Matches[1] + '.' + $rank)
}
try {
    $uri = 'https://gitlab.com/api/v4/projects/shingokumon-group%2Fsumi-guard/releases/permalink/latest'
    $release = Invoke-RestMethod -Method Get -Uri $uri -TimeoutSec 15
    $latest = [string]$release.tag_name
    if ((ConvertTo-ReleaseVersion $latest) -gt (ConvertTo-ReleaseVersion $current)) {
        $msg.updateAvailable -f $current, $latest, "https://gitlab.com/shingokumon-group/sumi-guard/-/releases/$latest"
    }
    else { $msg.updateCurrent -f $current, $latest }
}
catch { $msg.updateFailed }
