function Read-RtlI2sSettings($Settings, $Edges, [string[]]$Signals, $SampleEvents, [switch]$Compiled) {
    if ($Settings -isnot [System.Collections.IDictionary] -or
        @($Settings.Keys | Where-Object { $_ -cnotin 'location','wordSelect','serialData','wordBits','slotBits','reset','publication' }).Count -or
        $Settings['location'] -isnot [string] -or !$Edges.Contains($Settings.location)) {
        throw 'i2s.location must name a check with vcdSampleEdge.'
    }
    foreach ($key in 'wordBits','slotBits') {
        $n = $Settings[$key]
        if (($n -isnot [int] -and $n -isnot [long]) -or $n -lt 1 -or $n -gt [int]::MaxValue) {
            throw "i2s.$key must be a positive integer."
        }
    }
    if ($Settings.wordBits -gt $Settings.slotBits) { throw 'i2s.wordBits cannot exceed i2s.slotBits.' }
    $pins = @($Settings['wordSelect'], $Settings['serialData'])
    if ($Settings.Contains('reset')) {
        $reset = $Settings['reset']
        if ($reset -isnot [System.Collections.IDictionary] -or $reset.psbase.Count -ne 2 -or
            ($reset['active'] -isnot [int] -and $reset['active'] -isnot [long]) -or $reset.active -notin 0,1) {
            throw 'i2s.reset requires a selected signal and active level 0 or 1.'
        }
        $pins += $reset['signal']
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $null = $seen.Add($Edges[$Settings.location].signal)
    foreach ($pin in $pins) {
        if ($pin -isnot [string] -or $pin -cnotin $Signals -or !$seen.Add($pin)) {
            throw 'The I2S clock, wordSelect, serialData and optional reset must name distinct selected signals.'
        }
    }
    if ($Settings.Contains('publication')) {
        $publication = $Settings.publication
        if (!$Compiled -or $publication -isnot [System.Collections.IDictionary] -or $publication.psbase.Count -ne 4 -or
            $publication['location'] -isnot [string] -or $publication.location -ceq $Settings.location -or
            !$SampleEvents.Contains($publication.location)) {
            throw 'i2s.publication requires a separate original output assertion location and compiled input drives.'
        }
        $outputs = $SampleEvents[$publication.location].signals
        foreach ($key in 'valid','channel','sample') {
            $pin = $publication[$key]
            if ($pin -isnot [string] -or $pin -cnotin $outputs -or !$seen.Add($pin)) {
                throw 'i2s.publication.valid, channel and sample must name distinct signals in its output assertion.'
            }
        }
    }
    return $Settings
}

function New-RtlI2sWindow($Settings, $Edge, $Trace, $Vcd) {
    $window = New-RtlClockSampleWindow $Settings $Edge $Trace $Vcd 'I2S'
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $null = $ids.Add($window.clock)
    $pins = @($Settings.wordSelect, $Settings.serialData)
    if ($Settings['reset']) { $pins += $Settings.reset.signal }
    foreach ($pin in $pins) {
        $variable = $Vcd.variables[$pin]
        if ($variable.width -ne 1 -or !$ids.Add($variable.id)) {
            throw "I2S pin '$pin' must have a distinct scalar VCD signal."
        }
        $window.variables[$pin] = $variable
    }
    $window.counts = [ordered]@{edges=0; words=0; left=0; right=0; unknownPayloads=0; lengthMismatches=0;
        interruptedSlots=0; resetEdges=0; unknownControlEdges=0; unalignedEdges=0; trailingBits=0}
    $window.words = [Collections.Generic.List[object]]::new()
    $window.issues = [Collections.Generic.List[object]]::new()
    $window.bits = [Text.StringBuilder]::new()
    $window.ticks = [Collections.Generic.List[decimal]]::new()
    $window.openTick = $null
    $window.lastWs = $null
    $window.received = 0
    return $window
}

function Add-RtlI2sEdge($Window, [decimal]$Tick, $Values, $Before, $Multiple) {
    $pins = Get-RtlClockSamplePins $Window $Tick $Values $Before $Multiple
    if ($null -eq $pins) { return }
    $counts = $Window.counts
    $counts.edges++
    $settings = $Window.settings
    $ws = $pins[$settings.wordSelect]
    $reset = $settings['reset']
    $resetPin = if ($reset) { $pins[$reset.signal] }
    $gap = if ($reset -and $resetPin -ceq [string]$reset.active) { 'reset' }
        elseif ($ws -cnotin '0','1' -or ($reset -and $resetPin -cnotin '0','1')) { 'unknown_control' }
    if ($gap) {
        if ($gap -ceq 'reset') { $counts.resetEdges++ } else { $counts.unknownControlEdges++ }
        if ($null -ne $Window.openTick) {
            $counts.interruptedSlots++
            $Window.issues.Add([ordered]@{reason=$gap; wordSelect=$Window.lastWs; openingTick=$Window.openTick;
                endTick=$Tick; observedBits=$Window.received})
        }
        $Window.openTick = $null
        $Window.lastWs = $null
        $Window.received = 0
        $counts.trailingBits = 0
        return
    }
    # The transition edge still carries the preceding slot's final bit.
    if ($null -ne $Window.openTick) {
        $Window.received++
        if ($Window.received -le $settings.slotBits) {
            $null = $Window.bits.Append($pins[$settings.serialData])
            $Window.ticks.Add($Tick)
        }
    }
    $boundary = $null -ne $Window.lastWs -and $Window.lastWs -cne $ws
    if ($boundary) {
        if ($null -ne $Window.openTick) {
            if ($Window.received -eq $settings.slotBits) {
                $bits = $Window.bits.ToString()
                $word = $bits.Substring(0, $settings.wordBits)
                $channel = if ($Window.lastWs -ceq '0') { 'left' } else { 'right' }
                $counts.words++
                $counts[$channel]++
                if ($word -cmatch '[XZ]') { $counts.unknownPayloads++ }
                $Window.words.Add([ordered]@{channel=$channel; wordSelect=$Window.lastWs; openingTick=$Window.openTick;
                    msbTick=$Window.ticks[0]; lastPayloadTick=$Window.ticks[$settings.wordBits-1]; closingTick=$Tick;
                    payloadBits=$word; paddingBits=$bits.Substring($settings.wordBits); bitTicks=$Window.ticks.ToArray()})
            } else {
                $counts.lengthMismatches++
                $Window.issues.Add([ordered]@{reason='slot_length'; wordSelect=$Window.lastWs; openingTick=$Window.openTick;
                    endTick=$Tick; observedBits=$Window.received})
            }
        }
        $Window.openTick = $Tick
        $Window.received = 0
        $null = $Window.bits.Clear()
        $Window.ticks.Clear()
    } elseif ($null -eq $Window.openTick) {
        $counts.unalignedEdges++
    }
    $Window.lastWs = $ws
    $counts.trailingBits = $Window.received
}

function Complete-RtlI2sWindow($Window, $Trace) {
    $publication = $Window.settings['publication']
    if (!$publication) { return }

    $outputs = [Collections.Generic.Dictionary[long,object]]::new()
    foreach ($sample in $Trace.samples) {
        if ($sample.site -cne $publication.location) { continue }
        if (!$sample.Contains('compiledDriveSequence') -or !$outputs.TryAdd($sample.compiledDriveSequence,$sample)) {
            throw 'An I2S publication check needs a unique original input drive.'
        }
    }
    foreach ($edge in $Window.samples.Values) {
        $drive = $edge.compiledDriveSequence
        $after = $outputs[$drive]
        if (!$after -or $after.sampleTick -lt $edge.sampleTick -or
            $after.eventRecord.nativeOrder -le $edge.eventRecord.nativeOrder) {
            throw "The I2S bit clock at tick $($edge.sampleTick) has no following publication check for drive #$drive."
        }
    }

    $decoded = [Collections.Generic.Dictionary[long,object]]::new()
    foreach ($word in $Window.words) {
        $edge = $Window.samples[$word.closingTick]
        $drive = $edge.compiledDriveSequence
        if (!$decoded.TryAdd($drive,$word)) { throw "Multiple decoded I2S slots close on drive #$drive." }
    }
    foreach ($sample in $outputs.Values) {
        $drive = $sample.compiledDriveSequence
        $word = $decoded[$drive]
        $expectedValid = if ($word) { '1' } else { '0' }
        if ($sample.actual[$publication.valid] -cne $expectedValid) {
            throw "I2S publication flag at tick $($sample.sampleTick) differs from the decoded slots for drive #$drive."
        }
        if (!$word) { continue }
        if ($sample.actual[$publication.channel] -cne $word.wordSelect -or
            $sample.actual[$publication.sample] -cne $word.payloadBits) {
            throw "I2S publication at tick $($sample.sampleTick) differs from the decoded channel or payload for drive #$drive."
        }
        $word.publication = [ordered]@{site=$sample.site; location=$sample.location; sampleTick=$sample.sampleTick;
            sequence=$sample.eventRecord.sequence; driveSequence=$drive}
    }
    $Window.counts.publicationChecks = $decoded.Count
}
