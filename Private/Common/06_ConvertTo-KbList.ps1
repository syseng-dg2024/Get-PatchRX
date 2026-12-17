function ConvertTo-KbList {
    # Parses "5134786, KB5143581" into validated KB strings. Throws on a bad value.
    param([string[]]$Text)
    $list = @($Text | ForEach-Object { $_ -split '[,;\s]+' } | Where-Object { $_ } |
              ForEach-Object { 'KB' + ($_ -replace '\D', '') } | Select-Object -Unique)
    foreach ($k in $list) { if ($k -notmatch '^KB\d{6,8}$') { throw "Invalid KB: $k" } }
    $list
}