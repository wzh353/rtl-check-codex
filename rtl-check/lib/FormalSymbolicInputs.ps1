function Get-RtlFormalSignalType($Signal, [string]$Direction) {
    $low=[long]$Signal['offset']
    $high=$low+$Signal.bits.Count-1
    [ordered]@{direction=$Direction; width=$Signal.bits.Count; signed=[bool][int]$Signal['signed'];
        msbIndex=$(if ($Signal['upto']) {$low} else {$high}); lsbIndex=$(if ($Signal['upto']) {$high} else {$low})}
}

function Get-RtlFormalSymbolicSources($Module) {
    foreach ($entry in $Module.cells.GetEnumerator()) {
        $cell=$entry.Value
        if ($cell.type -cnotin '$anyconst','$anyseq') { continue }
        $bits=@($cell.connections.Y)
        $vector=$bits -join ','
        $source=[string]$cell.attributes['src']
        $nets=@($Module.netnames.GetEnumerator() | Where-Object {
            !$_.Value.hide_name -and ($_.Value.bits -join ',') -ceq $vector
        } | Sort-Object -CaseSensitive -Property Key)
        $declared=$nets | Where-Object {
            $_.Value['attributes'] -and $_.Value.attributes['src'] -ceq $source
        } | Select-Object -First 1
        $display=$declared ?? ($nets | Select-Object -First 1)
        $shape=if ($display) { $display.Value } else { @{bits=$bits} }
        $name=if ($display) { $display.Key } else { $entry.Key }
        [ordered]@{id=$entry.Key; bits=$bits; name=$name; kind=$cell.type.Substring(1);
            source=$source; scope=$entry.Key -creplace '\$\d+\z',''; netNames=@($nets | ForEach-Object Key)}+
            (Get-RtlFormalSignalType $shape 'symbolic')
    }
}

function Add-RtlFormalSymbolicWitnessPorts($Module, $Ports, [string]$Tag) {
    $index=0
    foreach ($choice in @(Get-RtlFormalSymbolicSources $Module)) {
        do {
            $alias="${Tag}_symbolic_$index"
            $index++
        } while ($Module.netnames.Contains($alias) -or $Module.ports.Contains($alias))
        $Module.ports[$alias]=@{direction='output';bits=$choice.bits}
        $Module.netnames[$alias]=@{hide_name=0;bits=$choice.bits;attributes=@{}}
        $choice.Remove('bits')
        $choice.Remove('id')
        $choice.witnessSignal=$alias
        $Ports[$alias]=$choice
        $choice
    }
}

function Add-RtlReplaySymbolicPorts($Module, $Sources, [string]$Tag) {
    if (!$Sources) { return }
    $available=@(Get-RtlFormalSymbolicSources $Module)
    $bound=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $index=0
    foreach ($choice in $Sources) {
        $candidates=@($available | Where-Object {
            $choice.source -and $_.source -ceq $choice.source -and $_.kind -ceq $choice.kind -and $_.width -eq $choice.width
        })
        $matches=@($candidates | Where-Object { $_.netNames | Where-Object { $_ -cin $choice.netNames } })
        if (!$matches.Count) {
            # Generated numeric cell IDs can change when the native DUT is blackboxed.
            $matches=@($candidates | Where-Object {
                $_.scope -ceq $choice.scope -and (!$_.netNames.Count -or !$choice.netNames.Count)
            })
        }
        $alias=$choice.witnessSignal
        if ($matches.Count -ne 1 -or !$bound.Add($matches[0].id) -or $Module.ports.Contains($alias) -or $Module.netnames.Contains($alias)) {
            throw [NotSupportedException]::new("The replay harness could not bind symbolic input '$($choice.name)' at '$($choice.source)' uniquely.")
        }
        $matched=$matches[0]
        $Module.cells.Remove($matched.id)
        $Module.ports[$alias]=@{direction='input';bits=$matched.bits}
        $Module.netnames[$alias]=@{hide_name=0;bits=$matched.bits;attributes=@{}}
        $local="symbolic_input_$index"
        $index++
        [ordered]@{name=$alias; local=$local; direction='input'; width=$choice.width; signed=$choice.signed;
            msbIndex=$choice.msbIndex; lsbIndex=$choice.lsbIndex;
            symbolic=$choice+[ordered]@{vcdSignal="${Tag}_tb.$local"}}
    }
}

function Confirm-RtlFormalSymbolicWitness($Sources, [array]$Frames, $Target) {
    foreach ($choice in $Sources) {
        $alias=$choice.witnessSignal
        $initial=$null
        foreach ($frame in $Frames) {
            $values=$frame['symbolicInputs']
            $bits=if ($values) { $values[$alias] }
            if ($bits -isnot [string] -or $bits.Length -ne $choice.width -or $bits -cnotmatch '\A[01]+\z') {
                $Target.status='inconclusive'
                $Target.reason='unknown_symbolic_input'
                $Target.firstUnknownSymbolicInput=[ordered]@{step=$frame.step;name=$choice.name;witnessSignal=$alias;
                    solver=$(if ($null -ne $bits) { [string]$bits })}
                return $false
            }
            if ($choice.kind -ceq 'anyconst') {
                if ($null -eq $initial) { $initial=$bits }
                elseif ($bits -cne $initial) { throw "The constant symbolic input '$($choice.name)' changed at step $($frame.step)." }
            }
        }
    }
    return $true
}
