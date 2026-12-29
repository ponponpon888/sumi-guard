$list = Get-ChildItem
$list | Where-Object {
    $_ -and $_.Name -ne 'x'
} | Sort-Object Name
$list
