function Read-RtlSpiSettings($Settings, $Locations, [string[]]$Signals, $SampleEvents, $DriveEvent, [switch]$Compiled) {
    if ($Settings -isnot [System.Collections.IDictionary] -or
        @($Settings.Keys | Where-Object { $_ -cnotin 'sclk','chipSelect','mosi','miso','reset','mode','wordBits','bitOrder','publication' }).Count -or
        ($Settings['mode'] -isnot [int] -and $Settings['mode'] -isnot [long]) -or $Settings.mode -notin 0,1,2,3 -or
        ($Settings['wordBits'] -isnot [int] -and $Settings['wordBits'] -isnot [long]) -or
        $Settings.wordBits -lt 1 -or $Settings.wordBits -gt [int]::MaxValue -or
        $Settings['bitOrder'] -isnot [string] -or $Settings.bitOrder -cnotin 'msb_first','lsb_first') {
        throw 'spi requires mode 0 through 3, positive integer wordBits and a bitOrder of msb_first or lsb_first.'
    }
    Assert-RtlHandshakeLevel $Settings['chipSelect'] $Signals 'spi.chipSelect'
    $physical = @($Settings['sclk'], $Settings.chipSelect.signal, $Settings['mosi'])
    if ($Settings.Contains('miso')) { $physical += $Settings['miso'] }
    if ($Settings.Contains('reset')) {
        Assert-RtlHandshakeLevel $Settings['reset'] $Signals 'spi.reset'
        $physical += $Settings.reset.signal
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($pin in $physical) {
        if ($pin -isnot [string] -or $pin -cnotin $Signals -or !$seen.Add($pin)) {
            throw 'spi requires distinct selected signals for the physical pins.'
        }
    }
    if ($Settings.Contains('publication')) {
        $pub = $Settings['publication']
        if (!$Settings['reset'] -or $pub -isnot [System.Collections.IDictionary] -or
            @($pub.Keys | Where-Object { $_ -cnotin 'location','valid','data','line','requireSameDrive' }).Count -or
            $pub['location'] -isnot [string] -or $pub.location.StartsWith('@') -or !$Locations.Contains($pub.location) -or
            $pub['valid'] -isnot [string] -or $pub.valid -cnotin $Signals -or
            $pub['data'] -isnot [string] -or $pub.data -cnotin $Signals -or $pub.valid -ceq $pub.data -or
            $pub['line'] -isnot [string] -or $pub.line -cnotin 'mosi','miso' -or !$Settings[$pub.line]) {
            throw 'spi.publication requires a reset, an assertion location, selected valid and data signals, and a configured data line.'
        }
        if ($pub.Contains('requireSameDrive') -and $pub['requireSameDrive'] -isnot [bool]) {
            throw 'spi.publication.requireSameDrive must be a Boolean.'
        }
        if ($pub['requireSameDrive']) {
            $capture = $SampleEvents[$pub.location]
            if (!$Compiled -or !$DriveEvent -or !$capture -or
                $pub.valid -cnotin $capture.signals -or $pub.data -cnotin $capture.signals) {
                throw 'spi.publication.requireSameDrive requires a compiled testbench drive and original publication assertion operands.'
            }
            foreach ($pin in $Settings.sclk, $Settings.chipSelect.signal, $Settings.reset.signal, $Settings[$pub.line]) {
                if ($pin -cnotin $DriveEvent.signals) {
                    throw "spi.publication.requireSameDrive requires '$pin' in vcdDriveEvent.signals."
                }
            }
        }
    }
    return $Settings
}

function New-RtlSpiWindow($Settings, $Vcd) {
    $pins = [ordered]@{clock=$Settings.sclk; select=$Settings.chipSelect.signal; mosi=$Settings.mosi}
    if ($Settings['miso']) { $pins.miso = $Settings.miso }
    if ($Settings['reset']) { $pins.reset = $Settings.reset.signal }
    $ids = [ordered]@{}
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $pins.GetEnumerator()) {
        $variable = $Vcd.variables[$entry.Value]
        if ($variable.width -ne 1 -or !$seen.Add($variable.id)) {
            throw 'SPI physical pins must be distinct scalar VCD signals.'
        }
        $ids[$entry.Key] = $variable.id
    }
    $loggedNames = @{}
    if ($Settings['publication']) {
        $pub = $Settings.publication
        if ($Vcd.variables[$pub.valid].width -ne 1 -or $Vcd.variables[$pub.data].width -ne $Settings.wordBits) {
            throw 'SPI publication requires scalar valid and data matching wordBits.'
        }
        foreach ($role in 'valid','data') {
            $loggedNames[$role] = @(Get-RtlWaveformLoggedNames $Vcd.variables $pub[$role])
        }
    }
    $idle = if ($Settings.mode -ge 2) { '1' } else { '0' }
    $edge = if ($Settings.mode -in 0,3) { 'posedge' } else { 'negedge' }
    return @{
        settings=$Settings; ids=$ids; loggedNames=$loggedNames; idle=$idle; sampleEdge=$edge; lastTick=$Vcd.lastTick; inReset=$false; frame=$null
        frames=[Collections.Generic.List[object]]::new(); words=[Collections.Generic.List[object]]::new()
        bits=[Collections.Generic.List[object]]::new(); events=[Collections.Generic.List[object]]::new()
        interruptions=[Collections.Generic.List[object]]::new(); unpairedPublications=[Collections.Generic.List[object]]::new()
        counts=[ordered]@{frames=0; words=0; partialFrames=0; interruptedFrames=0; unknownBits=0; ambiguousBits=0
            publications=0; matched=0; mismatched=0; unavailable=0; unpairedPublications=0; pendingWords=0}
    }
}

function Close-RtlSpiFrame($Window, [decimal]$Tick, [string]$Reason) {
    if (!$Window.frame) { return }
    $frame = $Window.frame
    $frame.endTick = $Tick
    $frame.endReason = $Reason
    $frame.trailingBits = $Window.bits.ToArray()
    if ($Reason -ceq 'deselected') {
        $frame.status = if ($Window.bits.Count) { 'partial' } elseif (!$frame.wordCount) { 'empty' } else { 'complete' }
        if ($frame.status -ceq 'partial') { $Window.counts.partialFrames++ }
    } else {
        $frame.status = if ($Reason -ceq 'end_of_capture') { 'open_at_end' } else { 'interrupted' }
        $Window.counts.interruptedFrames++
    }
    $Window.frame = $null
    $Window.bits.Clear()
}

function Add-RtlSpiInterruption($Window, [decimal]$Tick, [string]$Reason, $Before, $Values) {
    $ids = $Window.ids
    $event = [ordered]@{tick=$Tick; order=0; kind='interruption'; reason=$Reason
        selectBefore=if ($Before.ContainsKey($ids.select)) { $Before[$ids.select] } else { $Values[$ids.select] }
        selectAfter=$Values[$ids.select]
        clockBefore=if ($Before.ContainsKey($ids.clock)) { $Before[$ids.clock] } else { $Values[$ids.clock] }
        clockAfter=$Values[$ids.clock]}
    Close-RtlSpiFrame $Window $Tick $Reason
    $Window.interruptions.Add($event)
    $Window.events.Add($event)
}

function Read-RtlSpiDataBit($Window, [string]$Line, $Values, $Before, $Multiple, $Sample) {
    $id = $Window.ids[$Line]
    $value = $Values[$id]
    if (!$value -or $Before.ContainsKey($id)) {
        $Window.counts.ambiguousBits++
        $Sample[$Line + 'Transition'] = [ordered]@{before=$Before[$id]; after=$value; multiple=$Multiple.Contains($id)}
        return '?'
    }
    if ($value -cin 'X','Z') { $Window.counts.unknownBits++ }
    return $value
}

function Add-RtlSpiSample($Window, [decimal]$Tick, $Values, $Before, $Multiple) {
    $sample = [ordered]@{tick=$Tick}
    $sample.mosi = Read-RtlSpiDataBit $Window 'mosi' $Values $Before $Multiple $sample
    if ($Window.ids['miso']) { $sample.miso = Read-RtlSpiDataBit $Window 'miso' $Values $Before $Multiple $sample }
    $Window.bits.Add($sample)
    if ($Window.bits.Count -ne $Window.settings.wordBits) { return }
    $samples = $Window.bits.ToArray()
    $valueOrder = $samples.Clone()
    if ($Window.settings.bitOrder -ceq 'lsb_first') { [array]::Reverse($valueOrder) }
    $word = [ordered]@{index=$Window.words.Count; frame=$Window.frame.index; firstTick=$samples[0].tick; completeTick=$Tick
        mosiBits=$valueOrder.mosi -join ''; bitSamples=$samples; state='decoded'}
    if ($Window.ids['miso']) { $word.misoBits = $valueOrder.miso -join '' }
    $Window.words.Add($word)
    $Window.frame.wordCount++
    $Window.counts.words++
    $Window.bits.Clear()
    if ($Window.settings['publication']) { $Window.events.Add(@{tick=$Tick; order=1; kind='word'; word=$word}) }
}

function Add-RtlSpiTick($Window, [decimal]$Tick, $Values, $Before, $Multiple) {
    if (!$Before.Count) { return }
    $ids = $Window.ids
    if ($ids['reset']) {
        $level = $Values[$ids.reset]
        if ($Multiple.Contains($ids.reset) -or $level -cnotin '0','1') {
            if ($Before.ContainsKey($ids.reset) -or $Window.frame) { Add-RtlSpiInterruption $Window $Tick 'unknown_reset' $Before $Values }
            $Window.inReset = $false
            return
        }
        if ($level -ceq [string]$Window.settings.reset.active) {
            if (!$Window.inReset) { Add-RtlSpiInterruption $Window $Tick 'reset' $Before $Values }
            $Window.inReset = $true
            return
        }
        $Window.inReset = $false
    }
    $select = $Values[$ids.select]
    $selectChanged = $Before.ContainsKey($ids.select)
    $clockChanged = $Before.ContainsKey($ids.clock)
    if ($Multiple.Contains($ids.select) -or $select -cnotin '0','1') {
        if ($selectChanged -or $Window.frame) { Add-RtlSpiInterruption $Window $Tick 'ambiguous_select' $Before $Values }
        return
    }
    $active = [string]$Window.settings.chipSelect.active
    if ($select -cne $active) {
        if ($Window.frame -and $clockChanged) { Add-RtlSpiInterruption $Window $Tick 'select_clock_same_tick' $Before $Values }
        else { Close-RtlSpiFrame $Window $Tick 'deselected' }
        return
    }
    if ($selectChanged) {
        if ($clockChanged -or $Values[$ids.clock] -cne $Window.idle -or $Before[$ids.select] -cnotin '0','1') {
            Add-RtlSpiInterruption $Window $Tick 'unconfirmed_select_start' $Before $Values
            return
        }
        $Window.frame = [ordered]@{index=$Window.frames.Count; selectTick=$Tick; wordCount=0; status='open'}
        $Window.frames.Add($Window.frame)
        $Window.counts.frames++
        return
    }
    if (!$Window.frame -or !$clockChanged) { return }
    $transition = $Before[$ids.clock] + $Values[$ids.clock]
    if ($Multiple.Contains($ids.clock) -or $transition -cnotin '01','10') {
        Add-RtlSpiInterruption $Window $Tick 'ambiguous_clock' $Before $Values
        return
    }
    if (($transition -ceq '01') -eq ($Window.sampleEdge -ceq 'posedge')) {
        Add-RtlSpiSample $Window $Tick $Values $Before $Multiple
    }
}

function Close-RtlSpiPending($Pending, [string]$State, [string]$Reason) {
    while ($Pending.Count) {
        $word = $Pending.Dequeue()
        $word.state = $State
        $word.reason = $Reason
    }
}

function Get-RtlSpiWordDrive($Window, $Trace, $Word) {
    $drives = $Trace.drivesByTick[[ulong]$Word.completeTick]
    if ($drives.Count -ne 1) {
        throw "SPI word ending at tick $($Word.completeTick) requires one original input drive at that tick."
    }
    $drive = $drives[0]
    $settings = $Window.settings
    $line = $settings.publication.line
    $bit = $Word.bitSamples[-1][$line]
    $clockLevel = if ($Window.sampleEdge -ceq 'posedge') { '1' } else { '0' }
    if ($drive.actual[$settings.sclk] -cne $clockLevel -or
        $drive.actual[$settings.chipSelect.signal] -cne [string]$settings.chipSelect.active -or
        $drive.actual[$settings.reset.signal] -cne [string](1 - $settings.reset.active) -or
        ($bit -cne '?' -and $drive.actual[$settings[$line]] -cne $bit)) {
        throw "SPI word ending at tick $($Word.completeTick) disagrees with the physical pins of its original input drive."
    }
    return $drive.eventRecord
}

function Complete-RtlSpiWindow($Window, $Trace) {
    Close-RtlSpiFrame $Window $Window.lastTick 'end_of_capture'
    $pub = $Window.settings['publication']
    if (!$pub) { return }
    $samples = @($Trace.samples | Where-Object { $_.site -ceq $pub.location })
    if (!$samples.Count) { throw "No SPI publication samples at '$($pub.location)'." }
    $requireSameDrive = $pub['requireSameDrive']
    $checksByDrive = if ($requireSameDrive) { [Collections.Generic.Dictionary[long,object]]::new() }
    $publicationTimes = [Collections.Generic.HashSet[ulong]]::new()
    foreach ($sample in $samples) {
        $valid = Get-RtlWaveformLoggedValue $sample.actual $Window.loggedNames.valid
        $data = Get-RtlWaveformLoggedValue $sample.actual $Window.loggedNames.data
        if (!$valid -or !$data) {
            throw "SPI publication '$($pub.location)' must log the selected valid and data values."
        }
        if ($valid -ceq '0' -and !$requireSameDrive) { continue }
        $event = @{tick=$sample.sampleTick; order=2; kind='publication'; valid=$valid
            dataBits=$data; location=$sample.location; scene=$sample.scene}
        if ($requireSameDrive) {
            $drive = $sample.eventRecord.drive
            if (!$sample.Contains('compiledDriveSequence') -or $drive.sequence -ne $sample.compiledDriveSequence -or
                !$checksByDrive.TryAdd($drive.sequence,$event)) {
                throw "SPI publication '$($pub.location)' requires one original assertion per input drive."
            }
            $event.drive = $drive
        }
        if ($valid -ceq '0') { continue }
        if (!$publicationTimes.Add([ulong]$sample.sampleTick)) {
            throw "Duplicate SPI publication sample at tick $($sample.sampleTick)."
        }
        $Window.events.Add($event)
    }
    $pending = [Collections.Generic.Queue[object]]::new()
    $alignment = 'before_observed_reset'
    $bitsKey = $pub.line + 'Bits'
    foreach ($event in $Window.events | Sort-Object -Property { $_.tick }, { $_.order } -Stable) {
        if ($event.kind -ceq 'interruption') {
            if ($event.reason -ceq 'reset') {
                Close-RtlSpiPending $pending 'discarded' 'reset'
                $alignment = 'anchored'
            } else {
                $alignment = $event.reason
                Close-RtlSpiPending $pending 'unpaired' $alignment
            }
            continue
        }
        if ($event.kind -ceq 'word') {
            $word = $event.word
            if ($alignment -ceq 'anchored') {
                if ($requireSameDrive) {
                    $drive = Get-RtlSpiWordDrive $Window $Trace $word
                    $check = $checksByDrive[$drive.sequence]
                    if (!$check -or $check.valid -cne '1' -or $check.tick -le $word.completeTick) {
                        throw "SPI word ending at tick $($word.completeTick) has no later valid publication for original drive #$($drive.sequence)."
                    }
                    $word.driveSequence = $drive.sequence
                }
                $word.state = 'pending'
                $pending.Enqueue($word)
            } else {
                $word.state = 'unpaired'
                $word.reason = $alignment
            }
            continue
        }
        $publication = [ordered]@{tick=$event.tick; valid=$event.valid; dataBits=$event.dataBits; location=$event.location; scene=$event.scene}
        if ($requireSameDrive) { $publication.drive = $event.drive }
        if ($event.valid -ceq '1') {
            $Window.counts.publications++
            if ($pending.Count -and $pending.Peek().completeTick -lt $event.tick) {
                $word = $pending.Dequeue()
                if ($requireSameDrive -and $word.driveSequence -ne $event.drive.sequence) {
                    throw "SPI publication at tick $($event.tick) belongs to another original input drive."
                }
                $expected = $word[$bitsKey]
                $publication.status = if ($publication.dataBits -cnotlike $expected) { 'mismatched' }
                    elseif ($expected.Contains('?')) { 'unavailable' } else { 'matched' }
                $word.publication = $publication
                $word.state = 'published'
                $Window.counts[$publication.status]++
                continue
            }
            if ($alignment -ceq 'anchored') {
                if ($requireSameDrive) { throw "SPI publication at tick $($event.tick) has no word for original drive #$($event.drive.sequence)." }
                $alignment = if ($pending.Count) { 'publication_on_sample_tick' } else { 'no_completed_word' }
            }
        } else { $alignment = 'uncertain_publication' }
        Close-RtlSpiPending $pending 'unpaired' $alignment
        $publication.reason = $alignment
        $Window.unpairedPublications.Add($publication)
    }
    $Window.counts.unpairedPublications = $Window.unpairedPublications.Count
    $Window.counts.pendingWords = $pending.Count
    Close-RtlSpiPending $pending 'pending_at_end' 'end_of_capture'
}
