function Read-RtlFormalReachabilityExemptions($Entries) {
    if ($Entries -isnot [array]) { throw 'formal.reachabilityExemptions must be an array.' }
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $Entries) {
        if ($entry -isnot [System.Collections.IDictionary] -or $entry.Count -ne 3 -or
            $entry['id'] -isnot [string] -or [string]::IsNullOrWhiteSpace($entry.id) -or !$ids.Add($entry.id) -or
            $entry['fileSha256'] -isnot [string] -or $entry.fileSha256 -notmatch '\A[0-9a-fA-F]{64}\z' -or
            $entry['reason'] -isnot [string] -or [string]::IsNullOrWhiteSpace($entry.reason)) {
            throw 'Each reachability exemption needs a unique exact assertion id, its source fileSha256 and a reason.'
        }
        [ordered]@{id=$entry.id; fileSha256=$entry.fileSha256.ToUpperInvariant(); reason=$entry.reason}
    }
}

function Resolve-RtlFormalReachabilityExemptions($Entries, $Properties, [string[]]$Inputs, [string]$Work) {
    $hashes = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $Entries) {
        $property = $Properties | Where-Object id -CEQ $entry.id
        if (!$property -or !$property.file -or $property.file -cnotin $Inputs) {
            throw "Reachability exemption '$($entry.id)' does not identify an assertion in the formal snapshot."
        }
        if (!$hashes.ContainsKey($property.file)) {
            $hashes[$property.file] = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $Work $property.file)).Hash
        }
        if ($hashes[$property.file] -cne $entry.fileSha256) { throw "Reachability exemption '$($entry.id)' has a different source file SHA-256." }
        [ordered]@{id=$entry.id; file=$property.file; line=$property.line; fileSha256=$entry.fileSha256
            reason=$entry.reason; applied=!$property.reached}
    }
}
