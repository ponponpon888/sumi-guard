$list = Get-ChildItem
$list | ForEach-Object { & $_ }
