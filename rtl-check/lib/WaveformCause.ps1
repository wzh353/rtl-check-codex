function Read-RtlWaveformCauseMark($States, [string[]]$Fields, [ulong]$LastTick) {
    $id = $Fields[1]
    $state = $States[$id]
    if (-not $state -or $Fields.Count -lt 3) { throw "Unknown process edge monitor '$id'." }
    if ($Fields[2] -ceq 'registered' -and $Fields.Count -eq 3 -and -not $state.registered) { $state.registered = $true; return }
    $sequence = [long]0
    $tick = [ulong]0
    if (-not $state.registered -or $Fields.Count -lt 5 -or -not [long]::TryParse($Fields[3],[ref]$sequence) -or
        -not [ulong]::TryParse($Fields[4],[ref]$tick) -or $tick -gt $LastTick -or $tick -lt $state.armTick) { throw "Invalid process wait record for '$id'." }
    if ($Fields[2] -ceq 'arm' -and $Fields.Count -eq 5 -and -not $state.waiting -and $sequence -eq $state.sequence+1) {
        $state.sequence = $sequence
        $state.armTick = $tick
        $state.waiting = $true
        $state.candidates.Clear()
        $state.counts[0] = $state.counts[1] = 0
        return
    }
    if ($Fields[2] -cne 'edge' -or $Fields.Count -ne 8 -or -not $state.waiting -or $sequence -ne $state.sequence -or $Fields[5] -cnotin @('0','1')) {
        throw "Invalid edge inside the original wait for '$id'."
    }
    $index = [int]$Fields[5]
    $term = $state.terms[$index]
    $before, $after = $Fields[6], $Fields[7]
    $pattern = if ($term.edge -ceq 'posedge') { '^(0[1XZ]|[XZ]1)$' } else { '^(1[0XZ]|[XZ]0)$' }
    if (($before+$after) -cnotmatch $pattern -or $before.Length -ne 1 -or $after.Length -ne 1) { throw "Unexpected $($term.edge) transition '$before->$after' for '$id'." }
    $state.counts[$index]++
    $state.candidates.Add([ordered]@{signal=$term.signal; edge=$term.edge; from=$before; to=$after; tick=$tick})
}

function Complete-RtlWaveformCause($State, $Site, $Lane, $Values, [long]$Ordinal, [ulong]$Tick) {
    if (-not $State.waiting -or $State.sequence -ne $Ordinal -or -not $State.candidates.Count -or
        ($State.candidates | Where-Object { $_.tick -ne $Tick })) { throw "Process activation #$Ordinal at tick $Tick has no matching eligible transition inside its original wait." }
    $counts = @(foreach ($i in 0,1) {
        $private = $Site.causeCounters[$i]
        $held = $Lane.signals[$private]
        $word = $Values[$held]
        if ($word -cnotmatch '^[01]{64}$' -or [Convert]::ToUInt64($word,2) -ne $State.counts[$i]) {
            throw "Held VCD edge counter for '$($State.terms[$i].signal)' disagrees with the native transition log at tick $Tick."
        }
        [ordered]@{signal=$State.terms[$i].signal; edge=$State.terms[$i].edge; count=$State.counts[$i]; sampledSignal=$held}
    })
    $State.waiting = $false
    $count = $State.candidates.Count
    $first = [Math]::Max(0,$count-8)
    $hex = -join $(for ($i=$first; $i -lt $count; $i++) {
        $edge = $State.candidates[$i]
        $role = [int]($edge.signal -ceq $State.terms[1].signal)
        $byte = 16*$role + 4*'01XZ'.IndexOf($edge.from) + '01XZ'.IndexOf($edge.to)
        $byte.ToString('X2')
    })
    $historySignal = $Lane.signals[$Site.causeHistory]
    $historyBits = $Values[$historySignal]
    if ($historyBits -cnotmatch '^[01]{64}$' -or [Convert]::ToUInt64($historyBits,2).ToString('X16') -cne $hex.PadLeft(16,'0')) {
        throw "Held GTKWave transition order differs from the native process log for activation #$Ordinal at tick $Tick."
    }
    $Site.candidateCount += $count
    if ($count -gt 1) { $Site.ambiguousCount++ }
    return [ordered]@{status=if ($count -eq 1) { 'unique' } else { 'multiple' }; armSequence=$Ordinal; armedTick=$State.armTick
        candidates=$State.candidates.ToArray(); counters=$counts
        vcdHistory=[ordered]@{sampledSignal=$historySignal; firstCandidate=$first+1; count=$count-$first; hex=$hex}}
}
