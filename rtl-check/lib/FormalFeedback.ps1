function Get-RtlFormalDecimals($Values, $PortTypes) {
    $decimals = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    if (!$PortTypes) { return $decimals }
    foreach ($name in $Values.psbase.Keys) {
        $type = $PortTypes[$name]
        # Internal SAT signals have only a direction. An unsigned flag already
        # carries its whole numeric meaning in its original one-character value.
        if ($type -isnot [System.Collections.IDictionary] -or (!$type.signed -and $type.width -eq 1)) { continue }
        $bits = [string]$Values[$name]
        $decimals[$name] = if ($bits.Length -eq $type.width) { ConvertFrom-RtlWaveBits $bits $type.signed }
    }
    return $decimals
}

function Get-RtlSignedFeedback($PortTypes, $DecimalMaps) {
    $result = [ordered]@{}
    if (!$PortTypes) { return $result }
    $signed = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $remaining = 384
    $omitted = 0
    foreach ($map in $DecimalMaps) {
        if ($null -eq $map) { continue }
        foreach ($name in $map.psbase.Keys) {
            if (!$PortTypes[$name].signed) { continue }
            $value = $map[$name]
            $cost = (ConvertTo-Json -Compress -InputObject $name).Length + ([string]$value).Length + 6
            if ($cost -gt $remaining) { $omitted++; continue }
            $signed.Add($name,$value)
            $remaining -= $cost
        }
    }
    if ($signed.psbase.Count) { $result.signedDecimal = $signed }
    if ($omitted) { $result.signedDecimalOmittedCount = $omitted }
    return $result
}

function ConvertTo-RtlFeedbackVector([string]$Value, [int]$Budget) {
    # All encodings follow the simulator's printed MSB-first order.
    $runs=[Collections.Generic.List[object]]::new()
    $match=[regex]::Match($Value,'([01xz])\1*')
    $runSize=0
    while ($match.Success -and $runSize -lt $Budget) {
        $runs.Add(@($match.Length,[string]$Value[$match.Index]))
        $runSize+=7+([string]$match.Length).Length
        $match=$match.NextMatch()
    }
    $n=[int][Math]::Ceiling($Value.Length/4)
    $rle=$null
    if (!$match.Success -and $runs.Count) {
        $entry=[ordered]@{width=$Value.Length;runs=$runs.ToArray()}
        $size=(ConvertTo-Json $entry -Depth 5 -Compress).Length
        if ($size -le $Budget) {
            if ($size -le $n+20) { return $entry }
            $rle=$entry
        }
    }
    if ($n+20 -gt $Budget) { return $rle }
    $padding=4*$n-$Value.Length
    $padded=$Value.PadLeft(4*$n,$Value[0])
    $digits=[Text.StringBuilder]::new($n)
    $parts=[Collections.Generic.List[string]]::new()
    $radix='h'
    $partWidth=0
    $completedChars=0
    for ($i=0;$i -lt $padded.Length;$i+=4) {
        $group=$padded.Substring($i,4)
        $width=if ($i -eq 0) { 4-$padding } else { 4 }
        $nextRadix='h'
        if ($group -ceq 'xxxx' -or $group -ceq 'zzzz') { $chunk=[string]$group[0] }
        elseif ($group -cmatch '^[01]{4}$') { $chunk=[string]'0123456789abcdef'[[Convert]::ToInt32($group,2)] }
        else {
            $nextRadix='b'
            $chunk=$group.Substring(4-$width)
        }
        if ($partWidth -and $radix -cne $nextRadix) {
            $part="$partWidth'$radix"+$digits.ToString()
            $parts.Add($part)
            $completedChars+=$part.Length+1
            $null=$digits.Clear()
            $partWidth=0
        }
        $radix=$nextRadix
        $partWidth+=$width
        $null=$digits.Append($chunk)
        if ($completedChars+$digits.Length -gt $Budget) { return $rle }
    }
    if (!$parts.Count -and $radix -ceq 'h') {
        $entry=[ordered]@{width=$Value.Length;hex=$digits.ToString()}
    } else {
        # A sized binary segment preserves individual X/Z bits in a mixed nibble.
        $parts.Add("$partWidth'$radix"+$digits.ToString())
        $entry=[ordered]@{width=$Value.Length;literal='{'+($parts -join ',')+'}'}
    }
    $entrySize=(ConvertTo-Json $entry -Compress).Length
    if ($entrySize -le $Budget -and (!$rle -or $entrySize -lt $size)) { return $entry }
    $rle
}

function Get-RtlFeedbackPorts([string]$Field, $Values, [int]$Budget) {
    $summary=[ordered]@{$Field=$Values}
    if (!$Values -or (ConvertTo-Json $summary -Depth 4 -Compress).Length -le $Budget) { return $summary }
    $plain=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $encoded=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $remaining=$Budget-110 # reserve the small field names and omission counters
    $summary[$Field]=$plain
    foreach ($entry in $Values.GetEnumerator() | Sort-Object {([string]$_.Value).Length} -Stable) {
        $value=[string]$entry.Value
        $nameSize=(ConvertTo-Json -InputObject $entry.Key -Compress).Length+2
        $room=$remaining-$nameSize
        if ($room -lt 2) { continue }
        if (($value.Length -gt 128 -or $value.Length+2 -gt $room) -and $value -cmatch '^[01xz]+$') {
            $packed=ConvertTo-RtlFeedbackVector $value $room
            if ($packed) {
                $cost=(ConvertTo-Json $packed -Depth 5 -Compress).Length
                if ($cost -le $room -and $cost -lt $value.Length+2) {
                    $encoded[$entry.Key]=$packed; $remaining-=$nameSize+$cost
                    continue
                }
            }
        }
        $valueSize=if ($null -eq $entry.Value){4}else{$value.Length+2}
        if ($valueSize -le $room) {
            $plain[$entry.Key]=$entry.Value
            $remaining-=$nameSize+$valueSize
        }
    }
    if ($plain.psbase.Count -lt $Values.psbase.Count) { $summary["${Field}Omitted"]=$true }
    if ($encoded.psbase.Count) { $summary['encoded'+[char]::ToUpperInvariant($Field[0])+$Field.Substring(1)]=$encoded }
    $excluded=$Values.psbase.Count-$plain.psbase.Count-$encoded.psbase.Count
    if ($excluded) { $summary["${Field}OmittedCount"]=$excluded }
    $summary
}

function Get-RtlFeedbackSolverSamples($Formal) {
    $rows=$Formal['failureSamples']
    if (!$rows) { return }
    $plain = @(foreach ($row in $rows) { [ordered]@{step=$row.step; inputs=$row.inputs; outputs=$row.outputs} })
    $fits = (ConvertTo-Json -InputObject $plain -Depth 6 -Compress).Length -le 4000
    $budget=[int][Math]::Floor(3800/$rows.Count)
    $symbolicBudget=[int][Math]::Floor(1600/$rows.Count)
    foreach ($row in $rows) {
        $signed = Get-RtlSignedFeedback $Formal['portTypes'] @($row['decimalInputs'],$row['decimalOutputs'])
        $symbolic=if ($row['symbolicInputs']) { Get-RtlFeedbackPorts 'symbolicInputs' $row.symbolicInputs $symbolicBudget } else { @{} }
        if ($fits) { [ordered]@{step=$row.step;inputs=$row.inputs;outputs=$row.outputs}+$signed+$symbolic; continue }
        $outputSize=(ConvertTo-Json -InputObject $row.outputs -Compress).Length+18
        $inputBudget=[Math]::Max([int]($budget/2),$budget-$outputSize)
        $inputs=Get-RtlFeedbackPorts 'inputs' $row.inputs $inputBudget
        $available=$budget-(ConvertTo-Json $inputs -Depth 7 -Compress).Length
        $outputs=Get-RtlFeedbackPorts 'outputs' $row.outputs $available
        [ordered]@{step=$row.step}+$inputs+$outputs+$signed+$symbolic
    }
}

function Get-RtlFeedbackDifference($Trace, [string]$Kind, $Ports) {
    $point=$Trace[$Kind]
    if (!$point -or ([string]$point.actual).Length -le 128) { return $point }
    $value=[string]$point.actual
    $solver=[string]$point.solver
    $summary=[ordered]@{step=$point.step;port=$point.port;width=$value.Length}
    if ($value.Length -ne $solver.Length) { $summary.valuesOmitted=$true; return $summary }
    if ($point.Contains('offsetFromMsb')) { $offset=[int]$point.offsetFromMsb }
    else {
        # Older reports retain the original binary strings but not the bit offset.
        $offset=0
        while ($offset -lt $value.Length) {
            $unknown=$value[$offset] -cin 'x','z' -or $solver[$offset] -cin 'x','z'
            if (($Kind -ceq 'firstUnknown' -and $unknown) -or
                ($Kind -ceq 'firstDifference' -and !$unknown -and $value[$offset] -cne $solver[$offset])) { break }
            $offset++
        }
    }
    if ($offset -lt 0 -or $offset -ge $value.Length) { $summary.valuesOmitted=$true; return $summary }
    $start=[Math]::Clamp($offset-15,0,$value.Length-32)
    $summary.offsetFromMsb=$offset; $summary.windowOffsetFromMsb=$start
    $summary.actual=$value.Substring($start,32); $summary.solver=$solver.Substring($start,32)
    foreach ($key in 'mask','lane','maskBit','declaredBit') {
        if ($point.Contains($key)) { $summary[$key]=$point[$key] }
    }
    $port=$Ports|Where-Object name -CEQ $point.port|Select-Object -First 1
    if ($port -and $port.Contains('msbIndex') -and $port.Contains('lsbIndex')) {
        $direction=[Math]::Sign([long]$port.lsbIndex-[long]$port.msbIndex)
        $summary.declaredBit=$port.msbIndex+$direction*$offset
        $summary.windowLeftIndex=$port.msbIndex+$direction*$start
        $summary.windowRightIndex=$summary.windowLeftIndex+$direction*31
    }
    $summary
}
