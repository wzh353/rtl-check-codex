. (Join-Path $PSScriptRoot 'WaveformFifo.ps1')
. (Join-Path $PSScriptRoot 'WaveformPhase.ps1')
. (Join-Path $PSScriptRoot 'WaveformDivision.ps1')

function Read-RtlOrderedPipelineSettings($Settings, $Handshakes) {
    if ($Settings -isnot [Collections.IDictionary] -or
        @($Settings.psbase.Keys | Where-Object { $_ -cnotin 'domain','input','output','expectedEdges','fifo','phaseVector','division' }).Count -or
        !$Handshakes -or $Settings['domain'] -isnot [string] -or $Settings.domain -cnotin $Handshakes.domains.psbase.Keys) {
        throw 'orderedPipeline requires a selected handshake domain, input and output.'
    }
    $domain = $Handshakes.domains[$Settings.domain]
    if (!$domain['reset']) { throw 'orderedPipeline requires a reset in its handshake domain.' }
    foreach ($role in 'input','output') {
        if ($Settings[$role] -isnot [string] -or $Settings[$role] -cnotin $domain.channels.psbase.Keys) {
            throw "orderedPipeline.$role must name a handshake channel in the selected domain."
        }
    }
    $sink = $domain.channels[$Settings.output]
    if ($Settings.input -ceq $Settings.output -or !$sink['holdWhileStalled'] -or $sink['holdCancellation']) {
        throw 'orderedPipeline requires distinct channels and an output with holdWhileStalled and no holdCancellation.'
    }
    if ($Settings.Contains('expectedEdges') -and
        (($Settings.expectedEdges -isnot [int] -and $Settings.expectedEdges -isnot [long]) -or
        $Settings.expectedEdges -lt 1 -or $Settings.expectedEdges -gt [int]::MaxValue)) {
        throw 'orderedPipeline.expectedEdges must be a positive integer clock count.'
    }
    if ($Settings.Contains('division')) {
        if ($Settings.Contains('fifo') -or $Settings.Contains('phaseVector')) {
            throw 'orderedPipeline.division cannot be combined with fifo or phaseVector.'
        }
        Assert-RtlDivision $Settings.division $domain.channels[$Settings.input] $sink $domain.reset
    }
    if ($Settings.Contains('phaseVector')) {
        if ($Settings.Contains('fifo')) { throw 'Select only one of orderedPipeline.phaseVector and fifo.' }
        Assert-RtlPhaseVector $Settings.phaseVector $domain.channels[$Settings.input] $sink $domain.reset
    }
    if ($Settings.Contains('fifo')) {
        Assert-RtlPipelineFifo $Settings.fifo $domain.channels[$Settings.input] $sink
    }
    return $Settings
}

function Get-RtlPipelinePayload($Row, $Channel) {
    $pins = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($signal in $Channel['payload']) { $pins.Add($signal,$Row.pins[$signal]) }
    return $pins
}

function Read-RtlOrderedPipelineWindow($Settings, $Window) {
    if ($Settings['expectedEdges'] -and $Window.rows.Count -ne $Settings.expectedEdges) {
        throw "Ordered pipeline expected $($Settings.expectedEdges) handshake edges but observed $($Window.rows.Count)."
    }
    $reset = $Window.settings.reset
    $source = $Window.settings.channels[$Settings.input]
    $sink = $Window.settings.channels[$Settings.output]
    $queue = [Collections.Generic.Queue[object]]::new()
    $records = [Collections.Generic.List[object]]::new()
    $gaps = [Collections.Generic.List[object]]::new()
    $counts = [ordered]@{inputTransfers=0; outputTransfers=0; delivered=0; discardedOnReset=0; pendingAtEnd=0
        unresolvedInputs=0; unpairedOutputs=0; peakInFlight=0; stalledCycles=0}
    $unknown = 'before_observed_reset'
    $epoch = 0
    $inReset = $false
    for ($i=0; $i -lt $Window.rows.Count; $i++) {
        $row = $Window.rows[$i]
        $level = $row.pins[$reset.signal]
        if ($level -ceq [string]$reset.active) {
            if (!$inReset) { $epoch++ }
            $inReset = $true
            while ($queue.Count) {
                $old = $queue.Dequeue()
                $old.status = 'reset'
                $old.resetTick = $row.tick
                $counts.discardedOnReset++
            }
            $unknown = $null
            continue
        }
        $inReset = $false
        $accept = $row.channels[$Settings.input]
        $retire = $row.channels[$Settings.output]
        $valid = $row.pins[$sink.valid]
        # An unobserved handshake can change the owner of every later word.
        $reason = if ($level -cnotin '0','1') { 'unknown_reset' }
            elseif ($accept -ceq 'indeterminate' -or $retire -ceq 'indeterminate') { 'indeterminate_handshake' }
            elseif ($valid -cnotin '0','1') { 'unknown_output_valid' }
            elseif ($unknown) { $unknown }
            elseif ($valid -ceq '1' -and !$queue.Count -and $accept -cne 'transfer') { 'output_without_input' }
            elseif ($valid -ceq '0' -and $queue.Count -and $null -ne $queue.Peek().firstValidTick) { 'valid_withdrawn' }
        if ($accept -ceq 'transfer') {
            $counts.inputTransfers++
            $sample = [ordered]@{index=$counts.inputTransfers; epoch=$epoch; status='pending'; inputTick=$row.tick
                inputEdge=$i; inputPayload=Get-RtlPipelinePayload $row $source; firstValidTick=$null; firstValidCycles=$null
                firstPayload=$null; transferTick=$null; transferCycles=$null; outputPayload=$null; stalledCycles=0}
            $records.Add($sample)
            $queue.Enqueue($sample)
        }
        if ($retire -ceq 'transfer') { $counts.outputTransfers++ }
        if ($reason) {
            if ($reason -cne $unknown -or $queue.Count -or $valid -cne '0') {
                $gaps.Add([ordered]@{tick=$row.tick; reason=$reason; inputState=$accept; outputState=$retire; outputValid=$valid})
            }
            while ($queue.Count) {
                $old = $queue.Dequeue()
                $old.status = 'unresolved'
                $old.lostTick = $row.tick
                $old.lossReason = $reason
                $counts.unresolvedInputs++
            }
            if ($retire -ceq 'transfer') { $counts.unpairedOutputs++ }
            if ($reason -cne 'before_observed_reset') { $unknown = 'awaiting_reset' }
            continue
        }
        if ($valid -ceq '1') {
            $head = $queue.Peek()
            if ($null -eq $head.firstValidTick) {
                $head.firstValidTick = $row.tick
                $head.firstValidCycles = $i - $head.inputEdge
                $head.firstPayload = Get-RtlPipelinePayload $row $sink
            } elseif ($row['holds'] -and $row.holds[$Settings.output] -and
                      $row.holds[$Settings.output].status -ceq 'violation' -and !$head.Contains('firstHoldViolationTick')) {
                $head.firstHoldViolationTick = $row.tick
            }
            if ($retire -ceq 'transfer') {
                $null = $queue.Dequeue()
                $head.status = 'delivered'
                $head.transferTick = $row.tick
                $head.transferCycles = $i - $head.inputEdge
                $head.outputPayload = Get-RtlPipelinePayload $row $sink
                $counts.delivered++
            } else {
                $head.stalledCycles++
                $counts.stalledCycles++
            }
        }
        $counts.peakInFlight = [Math]::Max($counts.peakInFlight,$queue.Count)
    }
    $counts.pendingAtEnd = $queue.Count
    $pipeline = @{counts=$counts; samples=$records.ToArray(); gaps=$gaps.ToArray()}
    if ($Settings['fifo']) { $pipeline.fifo = Read-RtlFifoWindow $Settings $Window }
    if ($Settings['phaseVector']) { $pipeline.phaseVector = Read-RtlPhaseVectorWindow $Settings.phaseVector $Window $pipeline }
    if ($Settings['division']) { $pipeline.division = Read-RtlDivisionWindow $Settings $Window $pipeline }
    return $pipeline
}

function Format-RtlOrderedPipeline($Pipeline, [decimal]$TickNs) {
    $c = $Pipeline.counts
    ''
    "按输入输出一一对应、顺序不变的约定配对。接收 $($c.inputTransfers) 个样本，配对交付 $($c.delivered) 个，复位取消 $($c.discardedOnReset) 个，窗口结束待发 $($c.pendingAtEnd) 个。"
    '首次有效和交付只统计复位未激活的采样沿。同步复位沿前仍能检查旧值，复位优先，取消在途样本。'
    "按采样沿间隔计算周期。首次有效取该样本第一次占用输出端的沿，交付取有效且就绪的沿。可追踪区间内，沿后最多在途 $($c.peakInFlight) 个，输出受阻 $($c.stalledCycles) 个周期。"
    $changed = $Pipeline.samples | Where-Object { $_.Contains('firstHoldViolationTick') } | Select-Object -First 1
    if ($changed) {
        $when = ($changed.firstHoldViolationTick * $TickNs).ToString('0.######',[Globalization.CultureInfo]::InvariantCulture)
        "样本 $($changed.index) 在 $when ns 发生背压保持违规。交付时刻仅说明握手发生，载荷变化见逐沿保持检查。"
    }
    if ($Pipeline.gaps.Count) {
        $gap = $Pipeline.gaps[0]
        $when = ($gap.tick * $TickNs).ToString('0.######',[Globalization.CultureInfo]::InvariantCulture)
        "首次无法配对在 $when ns，原因为 $($gap.reason)。未定位的输入 $($c.unresolvedInputs) 个，未配对的输出 $($c.unpairedOutputs) 个。"
    }
    ''
    '| 样本 | 输入接收 | 输出首次有效 | 输出交付 | 首次有效延迟（周期） | 交付延迟（周期） | 受阻周期 | 状态 |'
    '| --- | --- | --- | --- | --- | --- | --- | --- |'
    foreach ($item in $Pipeline.samples | Select-Object -First 12) {
        $times = @(foreach ($tick in $item.inputTick,$item.firstValidTick,$item.transferTick) {
            if ($null -eq $tick) { '未指定' }
            else { ($tick * $TickNs).ToString('0.######',[Globalization.CultureInfo]::InvariantCulture) + ' ns' }
        })
        "| $($item.index) | $($times[0]) | $($times[1]) | $($times[2]) | $($item.firstValidCycles ?? '未指定') | $($item.transferCycles ?? '未指定') | $($item.stalledCycles) | $($item.status) |"
    }
    ''
    '[全部输入、首次有效、交付与复位记录](ordered-pipeline.json)'
    if ($Pipeline['fifo']) { Format-RtlFifoWindow $Pipeline.fifo $TickNs }
    if ($Pipeline['phaseVector']) { Format-RtlPhaseVector $Pipeline.phaseVector }
    if ($Pipeline['division']) { Format-RtlDivision $Pipeline.division }
}
