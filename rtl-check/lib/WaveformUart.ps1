function Read-RtlUartTime($Value, [string]$Field, [switch]$AllowZero) {
    if (($Value -isnot [int] -and $Value -isnot [long] -and $Value -isnot [double] -and $Value -isnot [decimal]) -or
        ([double]::IsNaN([double]$Value)) -or ([double]::IsInfinity([double]$Value)) -or
        $Value -lt 0 -or (!$AllowZero -and [decimal]$Value -eq 0)) {
        throw "uart.$Field must be a valid duration in ns."
    }
    return [decimal]$Value
}

function Read-RtlUartSettings($Settings, $Locations, [string[]]$Signals) {
    if ($Settings -isnot [System.Collections.IDictionary] -or
        @($Settings.Keys | Where-Object { $_ -cnotin 'rx','reset','bitPeriodNs','publication','receiverSampling' }).Count -or
        $Settings['rx'] -isnot [string] -or $Settings.rx -cnotin $Signals) {
        throw 'uart requires a selected rx signal and a bitPeriodNs for 8N1.'
    }
    $Settings.bitPeriodNs = Read-RtlUartTime $Settings['bitPeriodNs'] 'bitPeriodNs'
    if ($Settings.Contains('reset')) { Assert-RtlHandshakeLevel $Settings.reset $Signals 'uart.reset' }
    if ($Settings.Contains('receiverSampling')) {
        $Settings.receiverSampling = Read-RtlUartReceiverSettings $Settings.receiverSampling $Settings $Signals
    }
    if ($Settings.Contains('publication')) {
        $pub = $Settings.publication
        if ($pub -isnot [System.Collections.IDictionary] -or $pub.Count -ne 5 -or
            $pub['location'] -isnot [string] -or $pub.location.StartsWith('@') -or !$Locations.Contains($pub.location)) {
            throw 'uart.publication requires an assertion location, valid, error, data and maxDelayNs.'
        }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($role in 'valid','error','data') {
            if ($pub[$role] -isnot [string] -or $pub[$role] -cnotin $Signals -or !$seen.Add($pub[$role])) {
                throw 'uart.publication requires distinct selected valid, error and data signals.'
            }
        }
        $pub.maxDelayNs = Read-RtlUartTime $pub['maxDelayNs'] 'publication.maxDelayNs' -AllowZero
    }
    return $Settings
}

function New-RtlUartWindow($Settings, $Vcd) {
    $rx = $Vcd.variables[$Settings.rx]
    $reset = if ($Settings['reset']) { $Vcd.variables[$Settings.reset.signal] }
    if ($rx.width -ne 1 -or ($reset -and ($reset.width -ne 1 -or $reset.id -ceq $rx.id))) {
        throw 'UART rx and reset must be distinct scalar VCD signals.'
    }
    $loggedNames = @{}
    if ($Settings['publication']) {
        $pub = $Settings.publication
        if ($Vcd.variables[$pub.valid].width -ne 1 -or $Vcd.variables[$pub.error].width -ne 1 -or
            $Vcd.variables[$pub.data].width -ne 8 -or $Vcd.variables[$pub.valid].id -ceq $Vcd.variables[$pub.error].id) {
            throw 'UART publication requires separate scalar valid and error signals and an 8-bit data signal.'
        }
        foreach ($role in 'valid','error','data') { $loggedNames[$role] = @(Get-RtlWaveformLoggedNames $Vcd.variables $pub[$role]) }
    }
    return @{
        settings=$Settings; rx=$rx.id; reset=if ($reset) { $reset.id }
        periodTicks=$Settings.bitPeriodNs / $Vcd.tickNs; lastTick=$Vcd.lastTick; armed=$false; inReset=$false
        maxDelayTicks=if ($Settings['publication']) { $Settings.publication.maxDelayNs / $Vcd.tickNs }
        frame=$null; loggedNames=$loggedNames; frames=[Collections.Generic.List[object]]::new()
        resetStarts=[Collections.Generic.List[decimal]]::new(); unpairedPublications=[Collections.Generic.List[object]]::new()
        receiver=if ($Settings['receiverSampling']) { New-RtlUartReceiver $Settings.receiverSampling $Vcd $rx.id $(if ($reset) { $reset.id }) }
    }
}

function Close-RtlUartFrame($Window, [decimal]$Tick, [string]$Status, [string]$Reason) {
    $frame = $Window.frame
    $bits = @($frame.samples | Where-Object phase -CEQ 'data' | ForEach-Object value)
    $frame.wireBits = $bits -join ''
    [Array]::Reverse($bits)
    $frame.dataBits = if ($bits.Count -eq 8) { $bits -join '' }
    $frame.decisionTick = $Tick
    $frame.status = $Status
    $frame.reason = $Reason
    $frame.Remove('nextTick')
    $Window.frames.Add($frame)
    $Window.frame = $null
}

function Add-RtlUartSample($Window, [decimal]$Tick, [string]$Before, [string]$After, [bool]$Multiple) {
    $frame = $Window.frame
    $position = $frame.samples.Count
    $phase = if ($position -eq 0) { 'start' } elseif ($position -eq 9) { 'stop' } else { 'data' }
    $value = if (!$Multiple -and $Before -ceq $After -and $After -cin '0','1','X','Z') { $After } else { '?' }
    $frame.samples.Add([ordered]@{
        tick=$Tick; phase=$phase; bitIndex=if ($phase -ceq 'data') { $position - 1 }
        value=$value; before=$Before; settled=$After; multipleChanges=$Multiple
    })
    if ($phase -ceq 'start' -and $value -cne '0') {
        if ($value -ceq '1') { Close-RtlUartFrame $Window $Tick 'false_start' 'start_midpoint_high' }
        else { Close-RtlUartFrame $Window $Tick 'indeterminate' 'unknown_start_sample' }
        $Window.armed = $value -ceq '1'
    } elseif ($phase -ceq 'stop') {
        $unknown = $frame.samples | Where-Object { $_.phase -ceq 'data' -and $_.value -cnotin '0','1' } | Select-Object -First 1
        if ($value -ceq '0') { Close-RtlUartFrame $Window $Tick 'framing_error' 'stop_midpoint_low' }
        elseif ($value -cne '1') { Close-RtlUartFrame $Window $Tick 'indeterminate' 'unknown_stop_sample' }
        elseif ($unknown) { Close-RtlUartFrame $Window $Tick 'indeterminate' 'unknown_data_sample' }
        else { Close-RtlUartFrame $Window $Tick 'valid' 'stop_midpoint_high' }
        $Window.armed = $value -ceq '1'
    } else {
        $frame.nextTick = $frame.startTick + ($frame.samples.Count + [decimal]0.5) * $Window.periodTicks
    }
}

function Add-RtlUartTick($Window, [decimal]$Tick, $Values, $Before, $Multiple) {
    $rx = $Values[$Window.rx]
    $previousRx = if ($Before.ContainsKey($Window.rx)) { $Before[$Window.rx] } else { $rx }
    while ($Window.frame -and $Window.frame.nextTick -lt $Tick) {
        Add-RtlUartSample $Window $Window.frame.nextTick $previousRx $previousRx $false
    }
    $resetChanged = $false
    if ($Window.reset) {
        $level = $Values[$Window.reset]
        $resetChanged = $Before.ContainsKey($Window.reset)
        $resetKnown = $level -cin '0','1' -and !$Multiple.Contains($Window.reset)
        if (!$resetKnown -or $level -ceq [string]$Window.settings.reset.active) {
            if (!$Window.inReset) { $Window.resetStarts.Add($Tick) }
            $Window.inReset = $true
            $Window.armed = $false
            if ($Window.frame) {
                $reason = if ($resetKnown) { 'reset' } else { 'unknown_reset' }
                Close-RtlUartFrame $Window $Tick 'interrupted' $reason
            }
            return
        }
        $Window.inReset = $false
    }
    $multipleRx = $Multiple.Contains($Window.rx)
    if ($Window.frame -and $Window.frame.nextTick -eq $Tick) {
        Add-RtlUartSample $Window $Tick $previousRx $rx $multipleRx
    }
    if (!$Window.frame) {
        if ($Window.armed -and !$resetChanged -and !$multipleRx -and $previousRx -ceq '1' -and $rx -ceq '0') {
            $Window.frame = [ordered]@{
                index=$Window.frames.Count + 1; startTick=$Tick; resetEpoch=$Window.resetStarts.Count
                nextTick=$Tick + $Window.periodTicks / 2
                samples=[Collections.Generic.List[object]]::new(); publication=$null
            }
        }
        $Window.armed = !$multipleRx -and $rx -ceq '1'
    }
}

function Connect-RtlUartPublications($Window, $Trace, $Counts) {
    $location = $Window.settings.publication.location
    $frames = @($Window.frames | Where-Object { $_.samples.Count -eq 10 })
    $first = 0
    $last = 0
    $epoch = 0
    foreach ($sample in $Trace.samples) {
        if ($sample.site -cne $location) { continue }
        $valid = Get-RtlWaveformLoggedValue $sample.actual $Window.loggedNames.valid
        $errorBit = Get-RtlWaveformLoggedValue $sample.actual $Window.loggedNames.error
        $data = Get-RtlWaveformLoggedValue $sample.actual $Window.loggedNames.data
        if (!$valid -or !$errorBit -or !$data) { throw "UART publication '$location' must log valid, error and data." }
        if ($valid -ceq '0' -and $errorBit -ceq '0') { continue }
        $time = $sample.sampleTick
        $publication = [ordered]@{tick=$time; valid=$valid; frameError=$errorBit; dataBits=$data; scene=$sample.scene; source=$sample.location}
        $Counts.publications++
        while ($epoch -lt $Window.resetStarts.Count -and $Window.resetStarts[$epoch] -le $time) { $epoch++ }
        while ($first -lt $frames.Count -and ($frames[$first].resetEpoch -lt $epoch -or
                $time - $frames[$first].decisionTick -gt $Window.maxDelayTicks)) { $first++ }
        if ($last -lt $first) { $last = $first }
        while ($last -lt $frames.Count -and $frames[$last].resetEpoch -eq $epoch -and
            $frames[$last].decisionTick -le $time) { $last++ }
        $matches = $last - $first
        if ($valid -cnotin '0','1' -or $errorBit -cnotin '0','1') { $publication.reason = 'unknown_result' }
        elseif ($matches -eq 0) { $publication.reason = 'no_frame_in_window' }
        elseif ($matches -gt 1) { $publication.reason = 'overlapping_frames' }
        elseif ($frames[$first].publication) { $publication.reason = 'duplicate_result' }
        else {
            $frame = $frames[$first]
            $publication.status = switch ($frame.status) {
                'valid' { if ($valid -ceq '1' -and $errorBit -ceq '0' -and $data -ceq $frame.dataBits) { 'matched' } else { 'mismatched' } }
                'framing_error' { if ($valid -ceq '0' -and $errorBit -ceq '1') { 'matched' } else { 'mismatched' } }
                default { 'unavailable' }
            }
            $frame.publication = $publication
            if ($Window.receiver -and $frame['receiverFrame']) {
                $sampledFrame = $Window.receiver.frames[$frame.receiverFrame-1]
                if ($sampledFrame.status -ceq 'complete') { $publication.receiverStopTick = $sampledFrame.endTick }
            }
            $Counts[$publication.status]++
            continue
        }
        $Window.unpairedPublications.Add($publication)
    }
    $Counts.unpairedPublications = $Window.unpairedPublications.Count
    $Counts.missingPublications = @($frames | Where-Object { !$_.publication -and $_.status -cne 'indeterminate' }).Count
}

function Complete-RtlUartWindow($Window, $Trace) {
    if ($Window.frame) { Close-RtlUartFrame $Window $Window.lastTick 'truncated' 'end_of_capture' }
    $counts = [ordered]@{frames=$Window.frames.Count; valid=0; framingErrors=0; falseStarts=0; indeterminate=0
        interrupted=0; truncated=0; publications=0; matched=0; mismatched=0; unavailable=0
        missingPublications=0; unpairedPublications=0}
    $keys = @{valid='valid'; framing_error='framingErrors'; false_start='falseStarts'; indeterminate='indeterminate'
        interrupted='interrupted'; truncated='truncated'}
    foreach ($frame in $Window.frames) { $counts[$keys[$frame.status]]++ }
    if ($Window.settings['publication']) { Connect-RtlUartPublications $Window $Trace $counts }
    if ($Window.receiver) {
        $receiver = $Window.receiver
        if ($receiver.active) { Close-RtlUartReceiverFrame $receiver $Window.lastTick 'truncated' }
        $counts.receiverFrames = $receiver.frames.Count
        $counts.receiverTimingViolations = $receiver.timingViolations
        $counts.receiverPhaseViolations = $receiver.phaseViolations
        $counts.unpairedReceiverFrames = @($receiver.frames | Where-Object { $null -eq $_.nominalFrame }).Count
    }
    $Window.counts = $counts
}
