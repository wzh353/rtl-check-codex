function Read-RtlUartReceiverSettings($Settings, $Line, [string[]]$Signals) {
    if ($Settings -isnot [System.Collections.IDictionary] -or $Settings.Count -ne 5 -or
        $Settings['state'] -isnot [System.Collections.IDictionary] -or $Settings.state.Count -ne 5 -or
        $Settings['enable'] -isnot [System.Collections.IDictionary] -or $Settings.enable.Count -ne 2) {
        throw 'uart.receiverSampling requires clock, state, enable, startCycles and bitCycles.'
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $null = $seen.Add($Line.rx)
    if ($Line['reset']) { $null = $seen.Add($Line.reset.signal) }
    foreach ($pin in $Settings['clock'], $Settings.state['signal'], $Settings.enable['signal']) {
        if ($pin -isnot [string] -or $pin -cnotin $Signals -or !$seen.Add($pin)) {
            throw 'UART receiver clock, state and enable must be distinct selected signals.'
        }
    }
    $codes = @($Settings.state['idle'],$Settings.state['start'],$Settings.state['data'],$Settings.state['stop'])
    if (@($codes | Where-Object { $_ -isnot [string] -or $_ -cnotmatch '\A[01]+\z' }).Count -or
        @($codes | Sort-Object -Unique).Count -ne 4 -or
        $Settings.enable['value'] -isnot [string] -or $Settings.enable.value -cnotmatch '\A[01]+\z') {
        throw 'UART receiverSampling requires distinct binary state codes and a binary enable value.'
    }
    foreach ($field in 'startCycles','bitCycles') {
        $count = $Settings[$field]
        if (($count -isnot [int] -and $count -isnot [long]) -or $count -lt 1 -or $count -gt [int]::MaxValue) {
            throw "uart.receiverSampling.$field must be a positive integer clock count."
        }
    }
    return $Settings
}

function New-RtlUartReceiver($Settings, $Vcd, [string]$Rx, [string]$Reset) {
    $clock = $Vcd.variables[$Settings.clock]
    $state = $Vcd.variables[$Settings.state.signal]
    $enable = $Vcd.variables[$Settings.enable.signal]
    if ($clock.width -ne 1 -or $enable.width -ne $Settings.enable.value.Length -or
        (@($Settings.state.idle,$Settings.state.start,$Settings.state.data,$Settings.state.stop) |
            Where-Object { $_.Length -ne $state.width })) {
        throw 'UART receiverSampling codes must match the VCD widths, with a scalar clock.'
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $null = $seen.Add($Rx)
    if ($Reset) { $null = $seen.Add($Reset) }
    foreach ($variable in $clock,$state,$enable) {
        $ids = if ($variable['bitIds']) { $variable.bitIds } else { $variable.id }
        foreach ($id in $ids) {
            if (!$seen.Add($id)) { throw 'UART receiverSampling requires physically distinct VCD pins.' }
        }
    }
    $phases = @{}
    foreach ($phase in 'start','data','stop') { $phases[$Settings.state[$phase]] = $phase }
    return @{settings=$Settings; clock=$clock.id; state=$state; enable=$enable; phases=$phases; cycle=0;
        active=$null; frames=[Collections.Generic.List[object]]::new(); timingViolations=0; phaseViolations=0}
}

function Close-RtlUartReceiverFrame($Receiver, [decimal]$Tick, [string]$Status) {
    $Receiver.active.endTick = $Tick
    $Receiver.active.status = $Status
    $Receiver.active = $null
}

function Add-RtlUartReceiverTick($Window, [decimal]$Tick, $Values, $Before, $Multiple) {
    $receiver = $Window.receiver
    if ($Window.inReset -and $receiver.active) { Close-RtlUartReceiverFrame $receiver $Tick 'reset' }
    $clk = $receiver.clock
    if (!$Before.ContainsKey($clk)) { return }
    $levels = $Before[$clk] + $Values[$clk]
    if ($Multiple.Contains($clk) -or $levels -cnotin '01','10') {
        if ($receiver.active) { throw "Ambiguous UART receiver clock at tick $Tick." }
        return
    }
    if ($levels -cne '01') { return }
    $receiver.cycle++
    if ($Window.inReset -or ($Window.reset -and $Before.ContainsKey($Window.reset))) { return }
    $settings = $receiver.settings
    $description = "UART receiver state at tick $Tick"
    $stateBefore = Get-RtlVcdSignalBits $receiver.state $Values $Before $Multiple $description
    $stateAfter = Get-RtlVcdSignalBits $receiver.state $Values $null $null $description
    if ($stateBefore -ceq $settings.state.idle -and $stateAfter -ceq $settings.state.start) {
        if ($receiver.active) { Close-RtlUartReceiverFrame $receiver $Tick 'superseded' }
        $nominal = $Window.frame
        $bind = $nominal -and !$nominal['receiverFrame'] -and $nominal.samples.Count -eq 0 -and
            !$Before.ContainsKey($Window.rx) -and $Values[$Window.rx] -ceq '0'
        $receiver.active = [ordered]@{index=$receiver.frames.Count+1;
            nominalFrame=if ($bind) { $nominal.index }; wireStartTick=if ($bind) { $nominal.startTick }
            detectTick=$Tick; detectCycle=$receiver.cycle; endTick=$null; status='receiving';
            samples=[Collections.Generic.List[object]]::new()}
        if ($bind) { $nominal.receiverFrame = $receiver.active.index }
        $receiver.frames.Add($receiver.active)
        return
    }
    if (!$receiver.active -or !$stateBefore -or !$receiver.phases.ContainsKey($stateBefore)) { return }
    $enable = Get-RtlVcdSignalBits $receiver.enable $Values $Before $Multiple "UART receiver enable at tick $Tick"
    if ($enable -cne $settings.enable.value) { return }

    $frame = $receiver.active
    $position = $frame.samples.Count
    $phase = $receiver.phases[$stateBefore]
    $expectedPhase = if ($position -eq 0) { 'start' } elseif ($position -ge 9) { 'stop' } else { 'data' }
    $previous = if ($position) { $frame.samples[$position-1].cycle } else { $frame.detectCycle }
    $required = if ($position) { $settings.bitCycles } else { $settings.startCycles }
    $cycles = $receiver.cycle - $previous
    $nominalTick = if ($null -ne $frame.wireStartTick) { $frame.wireStartTick + ($position + [decimal]0.5) * $Window.periodTicks }
    $rx = $Values[$Window.rx]
    $changed = $Before.ContainsKey($Window.rx)
    $sample = [ordered]@{tick=$Tick; phase=$phase; expectedPhase=$expectedPhase; cycle=$receiver.cycle;
        cycles=$cycles; expectedCycles=$required; nominalTick=$nominalTick;
        offsetTicks=if ($null -ne $nominalTick) { $Tick - $nominalTick }
        rx=if ($changed -or $rx -cnotin '0','1','X','Z') { '?' } else { $rx }}
    if ($changed) {
        $sample.rxTransition = [ordered]@{before=$Before[$Window.rx]; after=$rx}
    }
    $frame.samples.Add($sample)
    if ($cycles -ne $required) { $receiver.timingViolations++ }
    if ($phase -cne $expectedPhase) { $receiver.phaseViolations++ }
    if ($phase -ceq 'stop') { Close-RtlUartReceiverFrame $receiver $Tick 'complete' }
    elseif ($phase -ceq 'start' -and $stateAfter -ceq $settings.state.idle) {
        Close-RtlUartReceiverFrame $receiver $Tick 'false_start'
    }
}
