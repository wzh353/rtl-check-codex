function Read-RtlOutputGuards($Settings, [string]$Option) {
    if ($Settings -isnot [System.Collections.IDictionary]) { throw "$Option must be an object." }
    $identifier = '\A[A-Za-z_][A-Za-z0-9_$]*\z'
    $guards = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($name in $Settings.psbase.Keys) {
        $guard = $Settings[$name]
        if ($name -cnotmatch $identifier -or $guard -isnot [string] -or $guard -cnotmatch $identifier) {
            throw "$Option maps each payload output to a scalar output name."
        }
        $guards.Add($name, $guard)
    }
    foreach ($guard in $guards.psbase.Values) {
        if ($guards.Contains($guard)) { throw "Output guard '$guard' must remain unconditionally observed." }
    }
    $guards
}

function Read-RtlLaneMasks($Settings, [string]$Option, [string[]]$Signals) {
    if ($Settings -isnot [System.Collections.IDictionary]) { throw "$Option must be an object." }
    $identifier = '\A[A-Za-z_][A-Za-z0-9_$]*\z'
    $masks = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($name in $Settings.psbase.Keys) {
        $entry = $Settings[$name]
        if ($entry -isnot [System.Collections.IDictionary] -or
            @($entry.psbase.Keys | Where-Object { $_ -cnotin 'mask','bitsPerLane' }).Count -or
            $entry['mask'] -isnot [string] -or
            ($entry['bitsPerLane'] -isnot [int] -and $entry['bitsPerLane'] -isnot [long]) -or
            $entry['bitsPerLane'] -lt 1 -or $entry['bitsPerLane'] -gt [int]::MaxValue) {
            throw "$Option maps each payload signal to a mask signal and an integer bitsPerLane greater than zero."
        }
        $mask = $entry['mask']
        if ($PSBoundParameters.ContainsKey('Signals')) {
            if ($name -cnotin $Signals -or $mask -cnotin $Signals) {
                throw "$Option requires '$name' and '$mask' to be listed in payload."
            }
        } elseif ($name -cnotmatch $identifier -or $mask -cnotmatch $identifier) {
            throw "$Option requires formal top port names for '$name' and '$mask'."
        }
        $masks.Add($name, [ordered]@{mask=$mask; bitsPerLane=[int]$entry['bitsPerLane']})
    }
    foreach ($rule in $masks.psbase.Values) {
        if ($masks.Contains($rule.mask)) { throw "$Option must leave mask signals free of lane masking." }
    }
    $masks
}

function Read-RtlReplayOutputMasks($Settings, $Guards) {
    $option = 'formal.replay.outputMasks'
    $masks = Read-RtlLaneMasks $Settings $option
    foreach ($name in $masks.psbase.Keys) {
        $mask = $masks[$name].mask
        if ($Guards -and $name -cin $Guards.psbase.Values) {
            throw "$option must leave scalar guard outputs free of lane masking."
        }
        if ($Guards -and [string]$Guards[$name] -cne [string]$Guards[$mask]) {
            throw "$option requires the same scalar output guard for '$name' and its mask '$mask' when either is guarded."
        }
    }
    $masks
}
