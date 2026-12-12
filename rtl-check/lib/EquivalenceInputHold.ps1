function Read-RtlInputHolds($Settings, $Bound, $Guards) {
    if (-not $Bound) { throw 'equivalence.inputHolds requires equivalence.bounded.' }
    if ($Settings -isnot [array] -or -not $Settings.Count) {
        throw 'equivalence.inputHolds must be a nonempty array of channels.'
    }
    $validNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for ($index = 0; $index -lt $Settings.Count; $index++) {
        $channel = $Settings[$index]
        $label = "equivalence.inputHolds[$index]"
        if ($channel -isnot [Collections.IDictionary] -or $channel.Count -ne 3 -or
            ($channel.Keys | Where-Object { $_ -cnotin @('valid', 'ready', 'payload') }) -or
            $channel['payload'] -isnot [array]) {
            throw "$label requires valid, ready, and a payload array."
        }
        foreach ($name in @($channel['valid'], $channel['ready']) + $channel['payload']) {
            if ($name -isnot [string] -or $name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z') {
                throw "$label must use exact RTL port names."
            }
        }
        if ($Guards -and $Guards.Contains($channel.ready)) {
            throw "Ready port '$($channel.ready)' in $label must remain unconditionally observed."
        }
        if (-not $validNames.Add($channel.valid)) {
            throw "Duplicate valid port '$($channel.valid)' in $label."
        }
        $inputs = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($name in @($channel.valid) + $channel.payload) {
            if ($name -cin @($Bound.clock, $Bound.reset) -or -not $inputs.Add($name)) {
                throw "$label repeats an input or uses the bounded clock or reset."
            }
        }
        [ordered]@{ valid = $channel.valid; ready = $channel.ready; payload = $channel.payload }
    }
}

function Assert-RtlInputHoldPorts([array]$Channels, $Ports) {
    foreach ($channel in $Channels) {
        $valid = $Ports[$channel.valid]
        $ready = $Ports[$channel.ready]
        if (-not $valid -or $valid.direction -cne 'input' -or $valid.bits.Count -ne 1 -or
            -not $ready -or $ready.direction -cne 'output' -or $ready.bits.Count -ne 1) {
            throw "Input hold '$($channel.valid)' requires a scalar valid input and a scalar ready output."
        }
        foreach ($name in $channel.payload) {
            $port = $Ports[$name]
            if (-not $port -or $port.direction -cne 'input') {
                throw "Input hold '$($channel.valid)' payload port '$name' must be an input."
            }
        }
    }
}

function Get-RtlInputHoldMonitor($Result) {
    $bound = $Result.bounded
    $widths = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    foreach ($port in $Result.ports) { $widths.Add($port.name, $port.width) }
    $released = "(in_$($bound.reset) === 1'b$(1 - $bound.resetValue))"
    $checks = for ($index = 0; $index -lt $Result.inputHolds.Count; $index++) {
        $channel = $Result.inputHolds[$index]
        $inputs = @($channel.valid) + $channel.payload
        $width = ($inputs | ForEach-Object { $widths[$_] } | Measure-Object -Sum).Sum
        $signals = $inputs | ForEach-Object { "in_$_" }
        @{
            width = $width; signals = "{$($signals -join ', ')}"
            pending = "hold_pending_$index"; previous = "hold_previous_$index"; active = "hold_active_$index"
            stall = "$released && (in_$($channel.valid) === 1'b1) && (gold_$($channel.ready) === 1'b0)"
        }
    }
    foreach ($check in $checks) {
        "reg $($check.pending);"
        "reg [$($check.width - 1):0] $($check.previous);"
        "always @(posedge in_$($bound.clock)) begin"
        "    $($check.pending) <= $($check.stall);"
        "    $($check.previous) <= $($check.signals);"
        'end'
        "assign $($check.active) = $released && ($($check.pending) === 1'b1);"
    }
    $legal = $checks | ForEach-Object { "(!$($_.active) || ($($_.previous) === $($_.signals)))" }
    "assign inputs_legal = $($legal -join ' && ');"
}

function Get-RtlInputHoldChecks($Result, [array]$Frames, [string]$ReadyGroup) {
    $reset = $Result.bounded.reset
    $released = [string](1 - $Result.bounded.resetValue)
    for ($index = 1; $index -lt $Frames.Count; $index++) {
        $previous = $Frames[$index - 1]
        $current = $Frames[$index]
        if ($previous.inputs[$reset] -cne $released -or $current.inputs[$reset] -cne $released) { continue }
        foreach ($channel in $Result.inputHolds) {
            if ($previous.inputs[$channel.valid] -cne '1' -or $previous[$ReadyGroup][$channel.ready] -cne '0') { continue }
            $changed = @(foreach ($name in @($channel.valid) + $channel.payload) {
                if ($previous.inputs[$name] -cne $current.inputs[$name]) { $name }
            })
            [ordered]@{ valid = $channel.valid; ready = $channel.ready; previousStep = $previous.step
                step = $current.step; changedInputs = $changed }
        }
    }
}
