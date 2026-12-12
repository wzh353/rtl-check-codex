function Read-RtlXgmiiSettings($Settings, $Handshakes) {
    if ($Settings -isnot [System.Collections.IDictionary] -or
        @($Settings.Keys | Where-Object { $_ -cnotin 'channel','data','control','verdictChannel','interpacketGaps' }).Count -or
        $Settings['channel'] -isnot [string] -or $Settings['data'] -isnot [string] -or $Settings['control'] -isnot [string]) {
        throw 'xgmii requires channel, data and control.'
    }
    $domain = if ($Handshakes) {
        $Handshakes.domains.psbase.GetEnumerator() | Where-Object { $Settings.channel -cin $_.Value.channels.psbase.Keys }
    }
    if (!$domain) { throw 'xgmii.channel must name a configured handshake channel.' }
    $payload = $domain.Value.channels[$Settings.channel]['payload']
    if ($Settings.data -cnotin $payload -or $Settings.control -cnotin $payload -or $Settings.data -ceq $Settings.control) {
        throw 'xgmii.data and xgmii.control must name distinct pins in that channel payload.'
    }
    $verdict = $Settings['verdictChannel']
    if ($Settings.Contains('verdictChannel') -and ($verdict -isnot [string] -or $verdict -ceq $Settings.channel -or
        $verdict -cnotin $domain.Value.channels.psbase.Keys -or !$domain.Value.channels[$verdict]['payload'])) {
        throw 'xgmii.verdictChannel must name a distinct channel with payload in the same handshake domain.'
    }
    if ($Settings.Contains('interpacketGaps') -and $Settings.interpacketGaps -isnot [bool]) {
        throw 'xgmii.interpacketGaps must be a Boolean.'
    }
    $parsed = [ordered]@{domain=$domain.Key; channel=$Settings.channel; data=$Settings.data; control=$Settings.control; verdictChannel=$verdict}
    if ($Settings['interpacketGaps']) { $parsed.interpacketGaps = $true }
    return $parsed
}

function Update-RtlXgmiiCrc([uint32]$State, [byte]$Octet) {
    $State = $State -bxor $Octet
    for ($bit = 0; $bit -lt 8; $bit++) {
        $feedback = if ($State -band 1) { [uint32]0xedb88320L } else { [uint32]0 }
        $State = ($State -shr 1) -bxor $feedback
    }
    return $State
}

function Add-RtlXgmiiData($Frame, [decimal]$Tick, [int]$Lane, [string]$Bits, $Octet) {
    if ($Frame.tail.Count -eq 4) {
        $oldest = $Frame.tail.Dequeue()
        if ($null -eq $oldest.hex) { $Frame.crcKnown = $false }
        if ($Frame.crcKnown) { $Frame.crc = Update-RtlXgmiiCrc $Frame.crc ([Convert]::ToByte($oldest.hex,16)) }
    }
    $Frame.tail.Enqueue([ordered]@{tick=$Tick; lane=$Lane; bits=$Bits; hex=if ($null -ne $Octet) { $Octet.ToString('x2') }})
    $Frame.dataOctets++
}

function Complete-RtlXgmiiFrame($State, [decimal]$Tick, $Lane, [string]$Kind) {
    $active = $State.active
    $State.active = $null
    $fcs = [ordered]@{status='unavailable'; received=$null; computed=$null; bytes=@()}
    $bodyOctets = $null
    if ($Kind -ceq 'terminated' -and $active.tail.Count -eq 4) {
        $bodyOctets = $active.dataOctets - 4
        $bytes = $active.tail.ToArray()
        $fcs.bytes = $bytes
        if (!($bytes | Where-Object { $null -eq $_.hex })) {
            $fcs.received = $bytes[3].hex + $bytes[2].hex + $bytes[1].hex + $bytes[0].hex
        }
        if ($active.crcKnown) { $fcs.computed = ([uint32]$active.crc -bxor [uint32]::MaxValue).ToString('x8') }
        $fcs.status = if (!$fcs.received -or !$fcs.computed) { 'indeterminate' }
            elseif ($fcs.received -ceq $fcs.computed) { 'matched' } else { 'mismatch' }
    }
    $frame = [ordered]@{index=$State.frames.Count; epoch=$active.epoch; start=$active.start;
        end=[ordered]@{kind=$Kind; tick=$Tick; lane=$Lane}; preambleOctets=$active.preamble;
        dataOctets=$active.dataOctets; bodyOctets=$bodyOctets; fcs=$fcs; issues=$active.issues}
    if ($State.settings.verdictChannel) {
        $frame.verdict = if ($Kind -cnotin 'terminated','aborted_idle') { [ordered]@{state='not_applicable'} }
            elseif ($State.pairing -ceq 'anchored') { [ordered]@{state='pending'} }
            else { [ordered]@{state='unpaired'; reason=$State.pairing} }
        if ($frame.verdict.state -ceq 'pending') { $State.pending.Enqueue($frame) }
    }
    $State.frames.Add($frame)
    return $frame
}

function Clear-RtlXgmiiVerdictQueue($State, [string]$Reason) {
    while ($State.pending.Count) {
        $frame = $State.pending.Dequeue()
        $frame.verdict = [ordered]@{state='unpaired'; reason=$Reason}
    }
}

function Add-RtlXgmiiWord($State, $Row) {
    $data = $Row.pins[$State.settings.data]
    $controls = $Row.pins[$State.settings.control]
    $idlePrefix = $true
    $closed = $null
    for ($lane = 0; $lane -lt 8; $lane++) {
        $control = $controls[7-$lane]
        $bits = $data.Substring((7-$lane)*8,8)
        $octet = if ($bits -cmatch '^[01]{8}$') { [Convert]::ToByte($bits,2) }
        $idle = $control -ceq '1' -and $octet -eq 7
        $unknownControl = $control -cnotin '0','1' -or ($control -ceq '1' -and $null -eq $octet)
        $active = $State.active
        if ($closed) {
            if (!$idle) { $closed.issues.Add([ordered]@{kind='trailing_lane'; tick=$Row.tick; lane=$lane; control=[string]$control; bits=$bits}) }
            continue
        }
        if ($unknownControl) {
            $State.uncertainLanes.Add([ordered]@{tick=$Row.tick; lane=$lane; control=[string]$control; bits=$bits})
            if ($active) { $null = Complete-RtlXgmiiFrame $State $Row.tick $lane 'unknown_control' }
            $State.pairing = 'indeterminate'
            Clear-RtlXgmiiVerdictQueue $State 'indeterminate'
            break
        }
        if (!$active) {
            if ($control -ceq '1' -and $octet -eq 251) {
                $State.active = @{epoch=$State.epoch; start=[ordered]@{tick=$Row.tick; lane=$lane}; preamble=0; dataOctets=0
                    crc=[uint32]::MaxValue; crcKnown=$true; tail=[Collections.Generic.Queue[object]]::new();
                    issues=[Collections.Generic.List[object]]::new()}
                if ($lane -ne 0 -and ($lane -ne 4 -or !$idlePrefix)) {
                    $State.active.issues.Add([ordered]@{kind='start_lane'; tick=$Row.tick; lane=$lane})
                }
            }
            $idlePrefix = $idlePrefix -and $idle
        } elseif ($idle -or ($control -ceq '1' -and $octet -eq 253)) {
            $kind = if ($idle) { 'aborted_idle' } else { 'terminated' }
            if ($active.preamble -ne 7) { $active.issues.Add([ordered]@{kind='short_preamble'; tick=$Row.tick; lane=$lane}) }
            if ($idle) { $active.issues.Add([ordered]@{kind='idle_in_frame'; tick=$Row.tick; lane=$lane}) }
            $closed = Complete-RtlXgmiiFrame $State $Row.tick $lane $kind
        } elseif ($active.preamble -lt 7) {
            $expected = if ($active.preamble -eq 6) { 213 } else { 85 }
            if ($control -cne '0' -or $octet -ne $expected) {
                $active.issues.Add([ordered]@{kind='preamble_or_sfd'; tick=$Row.tick; lane=$lane; control=[string]$control; bits=$bits})
            }
            $active.preamble++
        } elseif ($control -ceq '0') {
            Add-RtlXgmiiData $active $Row.tick $lane $bits $octet
        } else {
            $kind = if ($octet -eq 254) { 'error_character' } else { 'unexpected_control' }
            $active.issues.Add([ordered]@{kind=$kind; tick=$Row.tick; lane=$lane; control=[string]$control; bits=$bits})
        }
    }
}

function Read-RtlXgmiiGaps($Settings, $Rows, $Frames) {
    $counts = [ordered]@{measured=0; nonIdle=0; unavailable=0}
    $intervals = [Collections.Generic.List[object]]::new()
    $rowAt = [Collections.Generic.Dictionary[decimal,int]]::new()
    for ($i = 0; $i -lt $Rows.Count; $i++) { $rowAt.Add([decimal]$Rows[$i].tick,$i) }
    for ($i = 1; $i -lt $Frames.Count; $i++) {
        $previous = $Frames[$i-1]
        if ($previous.end.kind -cne 'terminated') { continue }
        $next = $Frames[$i]
        $first = $rowAt[[decimal]$previous.end.tick]
        $last = $rowAt[[decimal]$next.start.tick]
        $gap = [ordered]@{fromFrame=$previous.index; toFrame=$next.index; terminate=$previous.end; start=$next.start
            status='measured'; octetTimes=$null; idleOctets=$null; firstNonIdle=$null; blockedBy=$null}
        $idleOctets = 0L
        :words for ($word = $first; $word -le $last; $word++) {
            $row = $Rows[$word]
            $transfer = $row.channels[$Settings.channel]
            if ($transfer -cne 'transfer') {
                $gap.blockedBy = [ordered]@{reason=$transfer; tick=$row.tick; lane=$null}
                break
            }
            $low = if ($word -eq $first) { $previous.end.lane + 1 } else { 0 }
            $high = if ($word -eq $last) { $next.start.lane } else { 8 }
            $controls = $row.pins[$Settings.control]
            $data = $row.pins[$Settings.data]
            for ($lane = $low; $lane -lt $high; $lane++) {
                $control = [string]$controls[7-$lane]
                $bits = $data.Substring(8*(7-$lane),8)
                if ($control -ceq '1' -and $bits -ceq '00000111') { $idleOctets++; continue }
                $reason = if ($control -cnotin '0','1') { 'unknown_control' }
                    elseif ($control -ceq '1' -and $bits -cnotmatch '^[01]{8}$') { 'unknown_control_octet' }
                    elseif ($control -ceq '1' -and $bits -cin '11111011','11111101') { 'unexpected_delimiter' }
                if ($reason) {
                    $gap.blockedBy = [ordered]@{reason=$reason; tick=$row.tick; lane=$lane; control=$control; bits=$bits}
                    break words
                }
                if (!$gap.firstNonIdle) {
                    $gap.firstNonIdle = [ordered]@{tick=$row.tick; lane=$lane; control=$control; bits=$bits}
                }
            }
        }
        if ($gap.blockedBy) {
            $gap.status = 'unavailable'
            $counts.unavailable++
        } else {
            $gap.octetTimes = 8*([long]$last-$first)+$next.start.lane-$previous.end.lane
            $gap.idleOctets = $idleOctets
            if ($gap.firstNonIdle) {
                $gap.status = 'non_idle'
                $counts.nonIdle++
            } else { $counts.measured++ }
        }
        $intervals.Add($gap)
    }
    return [ordered]@{units='octet_times'; boundary='terminate_inclusive_start_exclusive'; counts=$counts; intervals=$intervals.ToArray()}
}

function Read-RtlXgmiiWindow($Settings, $Window) {
    if ($Window.variables[$Settings.data].width -ne 64 -or $Window.variables[$Settings.control].width -ne 8) {
        throw 'XGMII requires 64-bit data and 8-bit control VCD pins.'
    }
    $state = @{settings=$Settings; frames=[Collections.Generic.List[object]]::new();
        pending=[Collections.Generic.Queue[object]]::new(); unpairedVerdicts=[Collections.Generic.List[object]]::new();
        uncertainEdges=[Collections.Generic.List[object]]::new(); uncertainLanes=[Collections.Generic.List[object]]::new();
        active=$null; epoch=0; inReset=$false; pairing='before_observed_reset'}
    $verdictPins = if ($Settings.verdictChannel) { $Window.settings.channels[$Settings.verdictChannel]['payload'] }
    foreach ($row in $Window.rows) {
        $source = $row.channels[$Settings.channel]
        if ($source -ceq 'reset') {
            if (!$state.inReset) { $state.epoch++ }
            $state.inReset = $true
            if ($state.active) { $null = Complete-RtlXgmiiFrame $state $row.tick $null 'reset' }
            Clear-RtlXgmiiVerdictQueue $state 'reset'
            $state.pairing = 'anchored'
            continue
        }
        $state.inReset = $false
        if ($source -ceq 'indeterminate') {
            $state.uncertainEdges.Add([ordered]@{tick=$row.tick; channel=$Settings.channel; pins=$row.pins})
            if ($state.active) { $null = Complete-RtlXgmiiFrame $state $row.tick $null 'unknown_transfer' }
            $state.pairing = 'indeterminate'
            Clear-RtlXgmiiVerdictQueue $state 'indeterminate'
        } elseif ($source -ceq 'transfer') {
            Add-RtlXgmiiWord $state $row
        }
        if (!$verdictPins) { continue }
        $verdict = $row.channels[$Settings.verdictChannel]
        if ($verdict -ceq 'indeterminate') {
            $state.uncertainEdges.Add([ordered]@{tick=$row.tick; channel=$Settings.verdictChannel; pins=$row.pins})
            $state.pairing = 'indeterminate'
            Clear-RtlXgmiiVerdictQueue $state 'indeterminate'
        } elseif ($verdict -ceq 'transfer') {
            $values = [ordered]@{}
            foreach ($pin in $verdictPins) { $values[$pin] = $row.pins[$pin] }
            if ($state.pending.Count) {
                $frame = $state.pending.Dequeue()
                $frame.verdict = [ordered]@{state='observed'; tick=$row.tick; values=$values}
            } else {
                $reason = if ($state.pairing -ceq 'anchored') { 'no_frame_at_edge' } else { $state.pairing }
                $state.unpairedVerdicts.Add([ordered]@{tick=$row.tick; reason=$reason; values=$values})
            }
        }
    }
    if ($state.active) { $null = Complete-RtlXgmiiFrame $state $Window.last $null 'window_end' }
    Clear-RtlXgmiiVerdictQueue $state 'window_end'

    $counts = [ordered]@{frames=$state.frames.Count; terminated=0; interrupted=0; matched=0; mismatch=0; indeterminate=0;
        unavailable=0; formatIssues=0; verdictsPaired=0; verdictsUnmatched=$state.unpairedVerdicts.Count}
    foreach ($frame in $state.frames) {
        if ($frame.end.kind -ceq 'terminated') { $counts.terminated++ } else { $counts.interrupted++ }
        $counts[$frame.fcs.status]++
        if ($frame.issues.Count) { $counts.formatIssues++ }
        if ($frame['verdict'] -and $frame.verdict.state -ceq 'observed') { $counts.verdictsPaired++ }
    }
    $result = [ordered]@{counts=$counts; frames=$state.frames.ToArray(); uncertainEdges=$state.uncertainEdges.ToArray();
        uncertainLanes=$state.uncertainLanes.ToArray(); unpairedVerdicts=$state.unpairedVerdicts.ToArray()}
    if ($Settings['interpacketGaps']) {
        $result.interpacketGaps = Read-RtlXgmiiGaps $Settings $Window.rows $result.frames
    }
    return $result
}
