function Read-RtlAxisStreamSettings($Settings, $Handshakes) {
    if ($Settings -isnot [System.Collections.IDictionary] -or
        @($Settings.psbase.Keys | Where-Object { $_ -cnotin 'domain','input','output','expectedEdges' }).Count -or
        $Settings['domain'] -isnot [string] -or !$Handshakes -or $Settings.domain -cnotin $Handshakes.domains.psbase.Keys) {
        throw 'axisStream requires a handshake domain, input and output.'
    }
    if ($Settings.Contains('expectedEdges') -and
        (($Settings.expectedEdges -isnot [int] -and $Settings.expectedEdges -isnot [long]) -or
         $Settings.expectedEdges -lt 1 -or $Settings.expectedEdges -gt [int]::MaxValue)) {
        throw 'axisStream.expectedEdges must be a positive integer clock count.'
    }
    $domain = $Handshakes.domains[$Settings.domain]
    if (!$domain['reset']) { throw 'axisStream requires a reset in its handshake domain.' }
    foreach ($role in 'input','output') {
        $port = $Settings[$role]
        if ($port -isnot [System.Collections.IDictionary] -or
            @($port.Keys | Where-Object { $_ -cnotin 'channel','data','keep','last' }).Count -or
            $port['channel'] -isnot [string] -or $port.channel -cnotin $domain.channels.psbase.Keys) {
            throw "axisStream.$role requires a channel in the selected handshake domain."
        }
        $pins = @($port['data'],$port['last'])
        if ($port.Contains('keep')) { $pins += $port['keep'] }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($pin in $pins) {
            if ($pin -isnot [string] -or $pin -cnotin $domain.channels[$port.channel]['payload'] -or !$seen.Add($pin)) {
                throw "axisStream.$role data, last and optional keep must be distinct payload signals."
            }
        }
    }
    if ($Settings.input.channel -ceq $Settings.output.channel) { throw 'axisStream requires distinct channels.' }
    return $Settings
}

function ConvertTo-RtlAxisBeat($Port, $Row) {
    $data = $Row.pins[$Port.data]
    $keep = if ($Port['keep']) { $Row.pins[$Port.keep] } else { '1' * ($data.Length / 8) }
    $last = $Row.pins[$Port.last]
    $beat = [ordered]@{tick=$Row.tick; scene=$Row.scene; location=$Row.location; dataBits=$data; keep=$keep; last=$last}
    if ($keep -cnotmatch '\A[01]+\z' -or $last -cnotin '0','1') {
        $beat.tokens = $null
        return $beat
    }
    $beat.tokens = @(
        for ($lane = 0; $lane -lt $keep.Length; $lane++) {
            $position = $keep.Length - 1 - $lane
            if ($keep[$position] -ceq '1') {
                [ordered]@{kind='byte'; tick=$Row.tick; lane=$lane; bits=$data.Substring(8*$position,8)}
            }
        }
        if ($last -ceq '1') { [ordered]@{kind='end'; tick=$Row.tick} }
    )
    return $beat
}

function Read-RtlAxisStreamWindow($Settings, $Window) {
    if ($Settings['expectedEdges'] -and $Window.rows.Count -ne $Settings.expectedEdges) {
        throw "AXI-Stream expected $($Settings.expectedEdges) handshake edges but observed $($Window.rows.Count)."
    }
    foreach ($role in 'input','output') {
        $port = $Settings[$role]
        $width = $Window.variables[$port.data].width
        if ($width -le 0 -or $width % 8 -or $Window.variables[$port.last].width -ne 1 -or
            ($port['keep'] -and $Window.variables[$port.keep].width * 8 -ne $width)) {
            throw "axisStream.$role requires whole data bytes, a keep bit per byte and a scalar last."
        }
    }
    $pending = [Collections.Generic.Queue[object]]::new()
    $comparisons = [Collections.Generic.List[object]]::new()
    $resets = [Collections.Generic.List[object]]::new()
    $gaps = [Collections.Generic.List[object]]::new()
    $counts = [ordered]@{inputTransfers=0; outputTransfers=0; inputBytes=0; outputBytes=0; inputEnds=0; outputEnds=0;
        inputEmptyEnds=0; outputEmptyEnds=0; matchedBytes=0; matchedEnds=0; mismatched=0; unexpected=0;
        discardedOnReset=0; pendingAtEnd=0; unpairedInputTransfers=0; unpairedOutputTransfers=0; indeterminateEdges=0}
    $firstDifference = $null
    $reset = $Window.settings.reset
    $inReset = $false
    $unpaired = 'before_observed_reset'
    foreach ($row in $Window.rows) {
        $level = $row.pins[$reset.signal]
        if ($level -ceq [string]$reset.active) {
            if (!$inReset) {
                $resets.Add([ordered]@{tick=$row.tick; discarded=$pending.ToArray()})
                $counts.discardedOnReset += $pending.Count
                $pending.Clear()
            }
            $inReset = $true
            $unpaired = $null
            continue
        }
        $inReset = $false
        $reason = if ($level -cnotin '0','1') { 'unknown_reset' }
        $beats = @{}
        foreach ($role in 'input','output') {
            $port = $Settings[$role]
            $state = $row.channels[$port.channel]
            if (!$reason -and $state -ceq 'indeterminate') { $reason = 'indeterminate_handshake' }
            if ($state -cne 'transfer') { continue }
            $beat = ConvertTo-RtlAxisBeat $port $row
            $beats[$role] = $beat
            $counts[$role+'Transfers']++
            if ($null -eq $beat.tokens) {
                if (!$reason) { $reason = 'indeterminate_keep_or_last' }
                continue
            }
            $counts[$role+'Bytes'] += @($beat.tokens | Where-Object kind -CEQ 'byte').Count
            if ($beat.last -ceq '1') {
                $counts[$role+'Ends']++
                if ($beat.tokens.Count -eq 1) { $counts[$role+'EmptyEnds']++ }
            }
        }
        if ($reason -or ($unpaired -and $beats.Count)) {
            $gap = [ordered]@{tick=$row.tick; reason=($reason ?? $unpaired); resetLevel=$level;
                inputState=$row.channels[$Settings.input.channel]; outputState=$row.channels[$Settings.output.channel];
                inputBeat=$beats['input']; outputBeat=$beats['output']}
            if ($reason) {
                $gap.pending = $pending.ToArray()
                $pending.Clear()
                $unpaired = 'after_indeterminate_edge'
                $counts.indeterminateEdges++
            }
            $gaps.Add($gap)
            if ($beats.ContainsKey('input')) { $counts.unpairedInputTransfers++ }
            if ($beats.ContainsKey('output')) { $counts.unpairedOutputTransfers++ }
            continue
        }
        if ($beats.ContainsKey('input')) {
            foreach ($token in $beats.input.tokens) { $pending.Enqueue($token) }
        }
        if (!$beats.ContainsKey('output')) { continue }
        foreach ($actual in $beats.output.tokens) {
            $expected = if ($pending.Count) { $pending.Dequeue() }
            $status = if (!$expected) { 'unexpected' }
                elseif ($expected.kind -cne $actual.kind -or $expected['bits'] -cne $actual['bits']) { 'mismatched' }
                else { 'matched' }
            $match = [ordered]@{status=$status; epoch=$resets.Count; expected=$expected; actual=$actual}
            $comparisons.Add($match)
            if ($status -ceq 'matched') {
                if ($actual.kind -ceq 'byte') { $counts.matchedBytes++ } else { $counts.matchedEnds++ }
            } else {
                $counts[$status]++
                if (!$firstDifference) { $firstDifference = $match }
            }
        }
    }
    $counts.pendingAtEnd = $pending.Count
    return @{counts=$counts; comparisons=$comparisons.ToArray(); firstDifference=$firstDifference;
        resets=$resets.ToArray(); indeterminate=$gaps.ToArray(); pending=$pending.ToArray()}
}

function Format-RtlAxisToken($Token, [decimal]$TickNs) {
    if (!$Token) { return '未指定' }
    $time = ($Token.tick * $TickNs).ToString('0.######',[Globalization.CultureInfo]::InvariantCulture)
    if ($Token.kind -ceq 'end') { return "$time ns · 帧尾" }
    $value = if ($Token.bits -cmatch '\A[01]+\z') { '0x{0:X2}' -f [Convert]::ToInt32($Token.bits,2) } else { $Token.bits }
    return "$time ns · lane $($Token.lane) · $value"
}
