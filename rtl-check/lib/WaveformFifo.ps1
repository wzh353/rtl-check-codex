function Assert-RtlPipelineFifo($Rule, $Source, $Sink) {
    if ($Rule -isnot [Collections.IDictionary] -or $Rule.psbase.Count -ne 2 -or
        'depth' -cnotin $Rule.psbase.Keys -or 'fields' -cnotin $Rule.psbase.Keys -or
        ($Rule.depth -isnot [int] -and $Rule.depth -isnot [long]) -or $Rule.depth -lt 1 -or $Rule.depth -gt [int]::MaxValue -or
        $Rule.fields -isnot [array] -or !$Rule.fields.Count) {
        throw 'orderedPipeline.fifo requires a positive integer depth and a non-empty fields array.'
    }
    foreach ($role in 'input','output') {
        $channel = if ($role -ceq 'input') { $Source } else { $Sink }
        if (!$channel['holdWhileStalled'] -or $channel['holdCancellation'] -or $channel['payloadChangeWhen'] -or $channel['payloadMasks']) {
            throw "orderedPipeline.fifo requires stable, unmasked $role payloads with no cancellation."
        }
        $pins = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($field in $Rule.fields) {
            if ($field -isnot [Collections.IDictionary] -or $field.psbase.Count -ne 2 -or $role -cnotin $field.psbase.Keys -or
                $field[$role] -isnot [string] -or $field[$role] -cnotin $channel['payload'] -or !$pins.Add($field[$role])) {
                throw "orderedPipeline.fifo.fields must map each $role payload signal exactly once."
            }
        }
        if ($pins.Count -ne $channel.payload.Count) { throw "orderedPipeline.fifo.fields is incomplete for $role." }
    }
}

# A non-bypassing, single-clock queue. Only use observed transfers to update the model.
# Compare the old head before consuming a full slot and reusing it on the same edge.
function Read-RtlFifoWindow($Settings, $Window) {
    $rule = $Settings.fifo
    $source = $Window.settings.channels[$Settings.input]
    $sink = $Window.settings.channels[$Settings.output]
    $reset = $Window.settings.reset
    foreach ($field in $rule.fields) {
        if ($Window.variables[$field.input].width -ne $Window.variables[$field.output].width) {
            throw "FIFO payload width mismatch between $($field.input) and $($field.output)."
        }
    }
    $fifo = [Collections.Generic.Queue[object]]::new()
    $edges = [Collections.Generic.List[object]]::new()
    $summary = [ordered]@{status='inconclusive'; depth=$rule.depth; checkedHeads=0; matchedHeads=0; matchedTransfers=0
        fullReplacements=0; stalledFullEdges=0; discardedOnReset=0; mismatchEdges=0; unknownEdges=0}
    $synced = $false
    $index = 0
    foreach ($row in $Window.rows) {
        $pins = $row.pins
        $level = $pins[$reset.signal]
        $push = $row.channels[$Settings.input] -ceq 'transfer'
        $pop = $row.channels[$Settings.output] -ceq 'transfer'
        $edge = [ordered]@{tick=$row.tick; before=$null; after=$null; push=$push; pop=$pop; status='matched'
            expectedValid=$null; valid=$pins[$sink.valid]; expectedReady=$null; ready=$pins[$source.ready]}
        $edges.Add($edge)
        if ($synced) { $edge.before = $fifo.Count }
        if ($level -ceq [string]$reset.active) {
            $edge.status = 'reset'
            $summary.discardedOnReset += $fifo.Count
            $fifo.Clear()
            $synced = $true
            $edge.after = 0
            continue
        }
        if ($push) { $index++ }
        $reasons = [Collections.Generic.List[string]]::new()
        $bad = $false
        if ($level -cnotin '0','1') {
            $reasons.Add('unknown_reset')
            $synced = $false
        } elseif (!$synced) {
            $reasons.Add('awaiting_reset')
        } else {
            $full = $fifo.Count -eq $rule.depth
            $edge.expectedValid = if ($fifo.Count) { '1' } else { '0' }
            $edge.expectedReady = if (!$full) { '1' } else { $pins[$sink.ready] }
            if ($edge.valid -cnotin '0','1') { $reasons.Add('unknown_output_valid') }
            elseif ($edge.valid -cne $edge.expectedValid) {
                $bad = $true
                $reasons.Add($(if ($fifo.Count) { 'missing_head' } else { 'empty_output' }))
            }
            if ($edge.ready -cnotin '0','1') { $reasons.Add('unknown_input_ready') }
            if ($edge.expectedReady -cnotin '0','1') { $reasons.Add('unknown_output_ready') }
            elseif ($edge.ready -cin '0','1' -and $edge.ready -cne $edge.expectedReady) {
                $bad = $true
                $reasons.Add('wrong_input_ready')
            }
            if ($fifo.Count -and $edge.valid -ceq '1') {
                $head = $fifo.Peek()
                $edge.headIndex = $head.index
                $edge.headTick = $head.tick
                $summary.checkedHeads++
                $edge.fields = @(foreach ($field in $rule.fields) {
                    $expected = $head.pins[$field.input]
                    $actual = $pins[$field.output]
                    $status = 'matched'
                    if (Test-RtlKnownHoldChange $expected $actual) {
                        $bad = $true
                        $status = 'mismatch'
                        $reasons.Add("payload_mismatch/$($field.output)")
                    } elseif ($expected -match '[xz]' -or $actual -match '[xz]') {
                        $status = 'inconclusive'
                        $reasons.Add("unknown_payload/$($field.output)")
                    }
                    [ordered]@{input=$field.input; output=$field.output; expected=$expected; actual=$actual; status=$status}
                })
                if ($edge.fields.status -cnotcontains 'mismatch' -and $edge.fields.status -cnotcontains 'inconclusive') {
                    $summary.matchedHeads++
                    if ($pop) { $summary.matchedTransfers++ }
                }
            }
            # Unknown data does not change ownership. A lost transfer or impossible
            # occupancy does. Don't attribute any more words until an observed reset.
            if ($row.channels[$Settings.input] -ceq 'indeterminate' -or $row.channels[$Settings.output] -ceq 'indeterminate') {
                $reasons.Add('indeterminate_handshake')
                $synced = $false
            }
            # With ready low even X/Z valid cannot retire a word. Keep its owner
            # so a later known corruption is visible without a second reset.
            if (($edge.valid -cin '0','1' -and $edge.valid -cne $edge.expectedValid) -or
                ($push -and $full -and !$pop)) { $synced = $false }
            if ($synced) {
                if ($full -and $push -and $pop) { $summary.fullReplacements++ }
                if ($full -and $pins[$sink.ready] -ceq '0') { $summary.stalledFullEdges++ }
                if ($pop) { $null = $fifo.Dequeue() }
                if ($push) { $fifo.Enqueue(@{index=$index; tick=$row.tick; pins=$pins}) }
                $edge.after = $fifo.Count
            }
        }
        if (!$synced) { $fifo.Clear() }
        if ($reasons.Count) {
            $edge.reasons = $reasons.ToArray()
            if ($bad) { $edge.status = 'mismatch'; $summary.mismatchEdges++ }
            else { $edge.status = 'inconclusive'; $summary.unknownEdges++ }
        }
    }
    if ($summary.mismatchEdges) { $summary.status = 'mismatch' }
    elseif (!$summary.unknownEdges -and $summary.matchedTransfers) { $summary.status = 'matched' }
    return [ordered]@{summary=$summary; edges=$edges.ToArray()}
}

function Format-RtlFifoWindow($Fifo, [decimal]$TickNs) {
    $s = $Fifo.summary
    ''
    '### 同步 FIFO 队首核对'
    ''
    "深度 $($s.depth)，满载同拍读写 $($s.fullReplacements) 次，满载受阻 $($s.stalledFullEdges) 拍。按复位后的实际入队记录检查旧队首，$($s.checkedHeads) 次可见队首中 $($s.matchedHeads) 次逐位一致，含 $($s.matchedTransfers) 次交付。"
    "诊断结果 $($s.status)，不符 $($s.mismatchEdges) 拍，无法判定 $($s.unknownEdges) 拍。假定空时无旁路，满时读出即可接收。此诊断不改变原断言和独立验收结果。"
    foreach ($state in 'mismatch','inconclusive') {
        $issue = $Fifo.edges | Where-Object { $_.status -ceq $state } | Select-Object -First 1
        if (!$issue) { continue }
        $when = ($issue.tick * $TickNs).ToString('0.######',[Globalization.CultureInfo]::InvariantCulture)
        "首次 $state 在 $when ns，$($issue.reasons -join '、')。"
        if ($issue.reasons -ccontains 'wrong_input_ready') { "输入 ready 预期 $($issue.expectedReady)，实测 $($issue.ready)，沿前占用 $($issue.before)。" }
        foreach ($field in $issue['fields']) {
            if ($field.status -cne 'matched') { "$($field.output) 预期 $($field.expected)，实测 $($field.actual)，来自入队样本 $($issue.headIndex)。" }
        }
    }
}
