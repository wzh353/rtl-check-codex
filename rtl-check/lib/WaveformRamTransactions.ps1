function Read-RtlRamTransactionSettings($Settings, $Handshakes) {
    if ($Settings -isnot [System.Collections.IDictionary] -or
        @($Settings.Keys | Where-Object { $_ -cnotin 'write','request','response','readDuringWrite','retainMemoryOnReset','addressing','readResetBits' }).Count -or
        $Settings['readDuringWrite'] -isnot [string] -or $Settings.readDuringWrite -cnotin 'write_first','read_first','no_change','unspecified' -or
        $Settings['retainMemoryOnReset'] -isnot [bool]) {
        throw 'ramTransactions requires a readDuringWrite policy and Boolean retainMemoryOnReset.'
    }
    $roles = [ordered]@{write=@('address','data'); request=@('address'); response=@('data')}
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($role in $roles.Keys) {
        $port = $Settings[$role]
        $required = @('channel') + $roles[$role]
        $optional = if ($role -ceq 'write') { @('mask','bitsPerLane') } else { 'tag' }
        $allowed = $required + $optional
        if ($port -isnot [System.Collections.IDictionary] -or
            @($port.Keys | Where-Object { $_ -cnotin $allowed -or ($_ -cin ($required + 'tag') -and $port[$_] -isnot [string]) }).Count -or
            @($required | Where-Object { $port[$_] -isnot [string] -or !$port[$_] }).Count -or !$names.Add($port.channel)) {
            throw 'ramTransactions write, request and response must name three distinct channels and selected signals.'
        }
    }
    if ([bool]$Settings.request['tag'] -ne [bool]$Settings.response['tag']) {
        throw 'ramTransactions must declare both request and response tags or omit both.'
    }
    $domain = if ($Handshakes) {
        $Handshakes.domains.psbase.GetEnumerator() | Where-Object {
            $channels = $_.Value.channels.psbase.Keys
            @($names | Where-Object { $_ -cin $channels }).Count -eq $names.Count
        }
    }
    if (!$domain) { throw 'ramTransactions channels must be in one configured handshake domain.' }
    foreach ($role in $roles.Keys) {
        $port = $Settings[$role]
        $payload = $domain.Value.channels[$port.channel]['payload']
        foreach ($field in $roles[$role] + @(if ($port.Contains('tag')) { 'tag' })) {
            if ($port[$field] -cnotin $payload) { throw "ramTransactions.$role.$field must name a pin in its channel payload." }
        }
        if ($role -ceq 'write' -and ($port.Contains('mask') -or $port.Contains('bitsPerLane'))) {
            $null = Read-RtlLaneMasks @{($port.data)=@{mask=$port['mask']; bitsPerLane=$port['bitsPerLane']}} 'ramTransactions.write' -Signals $payload
        }
    }
    $resolved = [ordered]@{domain=$domain.Key; write=$Settings.write; request=$Settings.request; response=$Settings.response;
        readDuringWrite=$Settings.readDuringWrite; retainMemoryOnReset=$Settings.retainMemoryOnReset}
    if ($Settings.Contains('addressing')) {
        $addressing = $Settings.addressing
        if ($addressing -isnot [System.Collections.IDictionary] -or $addressing.Count -ne 1 -or
            $addressing.Keys -cnotcontains 'bitsPerLane' -or
            ($addressing.bitsPerLane -isnot [int] -and $addressing.bitsPerLane -isnot [long]) -or
            $addressing.bitsPerLane -lt 1 -or $addressing.bitsPerLane -gt [int]::MaxValue) {
            throw 'ramTransactions.addressing requires a positive integer bitsPerLane.'
        }
        $resolved.addressing = [ordered]@{bitsPerLane=[int]$addressing.bitsPerLane}
    }
    if ($Settings.Contains('readResetBits')) {
        if ($Settings.readDuringWrite -cne 'no_change' -or !$domain.Value['reset'] -or
            $Settings.readResetBits -isnot [string] -or $Settings.readResetBits -cnotmatch '\A[01XZ]+\z') {
            throw 'ramTransactions.readResetBits requires no_change, a configured reset and a four-state bit string.'
        }
        $resolved.readResetBits = $Settings.readResetBits
    }
    return $resolved
}

function Complete-RtlRamPending($Pending, [string]$State, [string]$Reason, [decimal]$Tick) {
    while ($Pending.Count) {
        $row = $Pending.Dequeue()
        $row.state = $State
        $row.end = [ordered]@{reason=$Reason; tick=$Tick}
    }
}

function Get-RtlRamLaneBits([string]$Bits, [int]$Lane, [int]$Width) {
    $Bits.Substring($Bits.Length - ($Lane + 1) * $Width, $Width)
}

function Merge-RtlRamWriteLanes([object[]]$Previous, [object[]]$Updates) {
    $lanes = if ($Previous) { ,($Previous.Clone()) } else { ,([object[]]::new($Updates.Length)) }
    for ($lane = 0; $lane -lt $Updates.Length; $lane++) {
        if ($Updates[$lane]) { $lanes[$lane] = $Updates[$lane] }
    }
    return ,$lanes
}

function New-RtlRamExpectation([object[]]$Lanes, $Origin, [bool]$ExposeLanes) {
    $packed = [Text.StringBuilder]::new()
    $complete = $true
    $reason = $Lanes[0].reason
    for ($lane = $Lanes.Length - 1; $lane -ge 0; $lane--) {
        $entry = $Lanes[$lane]
        if ($null -eq $entry.dataBits) { $complete = $false } else { $null = $packed.Append($entry.dataBits) }
        if ($reason -cne $entry.reason) { $reason = 'incomplete_lane_evidence' }
    }
    $expected = [ordered]@{dataBits=if ($complete) { $packed.ToString() }; origin=$Origin; reason=$reason}
    if ($ExposeLanes) { $expected.lanes = $Lanes }
    return $expected
}

function Get-RtlRamReadEvidence($Settings, [int]$LaneCount, [int]$Offset, [bool]$KnownAddress,
                              [object[]]$Previous, [object[]]$Updates) {
    $evidence = [object[]]::new($LaneCount)
    $origin = $null
    $collision = if ($KnownAddress) { 'none' } else { 'unknown_read_address' }
    for ($lane = $LaneCount - 1; $lane -ge 0; $lane--) {
        $wordLane = $Offset + $lane
        $entry = if ($Previous) { $Previous[$wordLane] }
        $update = if ($Updates) { $Updates[$wordLane] }
        if ($update) {
            if (!$update.reason) { $collision = 'same_address' }
            elseif ($collision -ceq 'none') { $collision = 'possible' }
            if ($Settings.readDuringWrite -cin 'write_first','unspecified') { $entry = $update }
        }
        $laneReason = if (!$KnownAddress) { 'unknown_read_address' }
            elseif ($update -and $Settings.readDuringWrite -ceq 'unspecified') { 'unspecified_collision' }
            elseif (!$entry) { 'no_known_value' } else { $entry.reason }
        $laneOrigin = if ($entry) { $entry.origin }
        $bits = if (!$laneReason) { $entry.dataBits }
        $evidence[$lane] = [ordered]@{lane=$lane; dataBits=$bits; writeTick=if ($laneOrigin) { $laneOrigin.tick }; reason=$laneReason}
        if ($Settings['addressing']) {
            $evidence[$lane].wordLane = if ($KnownAddress) { $wordLane }
            $evidence[$lane].writeLane = if ($entry) { $entry.writeLane }
        }
        if ($lane -eq $LaneCount - 1) { $origin = $laneOrigin }
        elseif (![object]::ReferenceEquals($origin, $laneOrigin)) { $origin = $null }
    }
    $exposeLanes = $Settings.write['mask'] -or $Settings['addressing'] -or $Settings.readDuringWrite -ceq 'no_change'
    $expected = New-RtlRamExpectation $evidence $origin $exposeLanes
    return [ordered]@{expected=$expected; collision=$collision}
}

function New-RtlRamOutputState($Layout, $Bits, $Reason, $Source) {
    $lanes = @(for ($lane = 0; $lane -lt $Layout.readLanes; $lane++) {
        [ordered]@{lane=$lane; dataBits=if ($Bits) { Get-RtlRamLaneBits $Bits $lane $Layout.bitsPerLane }
            writeTick=$null; reason=$Reason}
    })
    return [ordered]@{expected=New-RtlRamExpectation $lanes $null $true; source=$Source}
}

function Get-RtlRamPossibleCapture($Stored, $Held) {
    $lanes = @(for ($lane = 0; $lane -lt $Stored.lanes.Length; $lane++) {
        $storedLane = $Stored.lanes[$lane]
        $heldLane = $Held.lanes[$lane]
        $agrees = $null -ne $storedLane.dataBits -and $storedLane.dataBits -ceq $heldLane.dataBits
        $sameWrite = $agrees -and $null -ne $storedLane.writeTick -and $storedLane.writeTick -eq $heldLane.writeTick -and
            $storedLane['wordLane'] -eq $heldLane['wordLane'] -and $storedLane['writeLane'] -eq $heldLane['writeLane']
        $entry = [ordered]@{lane=$lane; dataBits=if ($agrees) { $storedLane.dataBits }
            writeTick=if ($sameWrite) { $storedLane.writeTick }
            reason=if (!$agrees) { 'possible_collision' }
            alternatives=[ordered]@{heldBits=$heldLane.dataBits; storedBits=$storedLane.dataBits}}
        if ($storedLane.Contains('wordLane')) {
            $entry.wordLane = if ($sameWrite) { $storedLane.wordLane }
            $entry.writeLane = if ($sameWrite) { $storedLane.writeLane }
        }
        $entry
    })
    $origin = if ([object]::ReferenceEquals($Stored.origin,$Held.origin)) { $Stored.origin }
    return New-RtlRamExpectation $lanes $origin $true
}

function Get-RtlRamOutputCapture($Read, $PreviousOutput, [decimal]$Tick, [string]$Address) {
    if ($Read.collision -ceq 'same_address') {
        return [ordered]@{action='held'; expected=$PreviousOutput.expected; source=$PreviousOutput.source}
    }
    $source = [ordered]@{kind='read'; tick=$Tick; addressBits=$Address}
    if ($Read.collision -ceq 'none') {
        return [ordered]@{action='captured'; expected=$Read.expected; source=$source}
    }
    $source.kind = 'uncertain_read'
    $expected = if ($Read.collision -ceq 'possible') {
        Get-RtlRamPossibleCapture $Read.expected $PreviousOutput.expected
    } else { $Read.expected }
    return [ordered]@{action='uncertain'; expected=$expected; source=$source; priorSource=$PreviousOutput.source}
}

function Compare-RtlRamDataBits($Expected, [string]$Actual) {
    if ($null -eq $Expected) { return 'unavailable' }
    if ($Expected -ceq $Actual) { return 'matched' }
    return 'mismatch'
}

function Compare-RtlRamReadResponse($Expected, $Response, [int]$LaneWidth) {
    if (!$Expected.Contains('lanes')) { return Compare-RtlRamDataBits $Expected.dataBits $Response.dataBits }
    $Response.lanes = @(foreach ($lane in $Expected.lanes) {
        $bits = Get-RtlRamLaneBits $Response.dataBits $lane.lane $LaneWidth
        [ordered]@{lane=$lane.lane; dataBits=$bits; status=Compare-RtlRamDataBits $lane.dataBits $bits}
    })
    if ($Response.lanes.status -ccontains 'mismatch') { return 'mismatch' }
    if ($Response.lanes.status -ccontains 'unavailable') { return 'unavailable' }
    return 'matched'
}

function Get-RtlRamLayout($Settings, $Variables) {
    $writePort = $Settings.write
    $requestPort = $Settings.request
    $responsePort = $Settings.response
    $writeAddressWidth = $Variables[$writePort.address].width
    $readAddressWidth = $Variables[$requestPort.address].width
    $writeDataWidth = $Variables[$writePort.data].width
    $readDataWidth = $Variables[$responsePort.data].width
    if ((!$Settings['addressing'] -and ($writeAddressWidth -ne $readAddressWidth -or $writeDataWidth -ne $readDataWidth)) -or
        ($requestPort['tag'] -and $Variables[$requestPort.tag].width -ne $Variables[$responsePort.tag].width)) {
        throw 'RAM transaction address, data and tag pairs must have matching VCD widths.'
    }

    $maskWidth = if ($writePort['mask']) { $Variables[$writePort.mask].width } else { 1 }
    $maskLaneWidth = if ($writePort['mask']) { $writePort.bitsPerLane } else { $writeDataWidth }
    if ($writeDataWidth -ne [long]$maskWidth * $maskLaneWidth) {
        throw 'RAM transaction write data width must equal write mask width times bitsPerLane.'
    }
    $laneWidth = if ($Settings['addressing']) { $Settings.addressing.bitsPerLane } else { $maskLaneWidth }
    if ($writeDataWidth % $laneWidth -or $readDataWidth % $laneWidth) {
        throw 'RAM transaction addressing.bitsPerLane must divide both port data widths.'
    }
    if ($maskLaneWidth % $laneWidth) {
        throw 'RAM transaction write mask bits must cover whole addressed lanes.'
    }
    $wordWidth = [Math]::Max($writeDataWidth,$readDataWidth)
    $narrowWidth = [Math]::Min($writeDataWidth,$readDataWidth)
    $ratio = [int]($wordWidth / $narrowWidth)
    if (($wordWidth % $narrowWidth) -or ($ratio -band ($ratio - 1))) {
        throw 'RAM transaction mixed-width layout requires a power-of-two ratio between port data widths.'
    }
    $selectorWidth = [int][Math]::Log2($ratio)
    $writeSelectorWidth = if ($writeDataWidth -lt $readDataWidth) { $selectorWidth } else { 0 }
    $readSelectorWidth = if ($readDataWidth -lt $writeDataWidth) { $selectorWidth } else { 0 }
    $wordAddressWidth = $writeAddressWidth - $writeSelectorWidth
    if ($wordAddressWidth -lt 1 -or $wordAddressWidth -ne $readAddressWidth - $readSelectorWidth) {
        throw 'RAM transaction mixed-width layout requires the narrow port address to add the lane selector bits.'
    }
    return [ordered]@{bitsPerLane=$laneWidth; writeLanes=[int]($writeDataWidth / $laneWidth); readLanes=[int]($readDataWidth / $laneWidth);
        wordLanes=[int]($wordWidth / $laneWidth); wordAddressWidth=$wordAddressWidth;
        writeSelectorWidth=$writeSelectorWidth; readSelectorWidth=$readSelectorWidth; lanesPerMaskBit=[int]($maskLaneWidth / $laneWidth)}
}

function Get-RtlRamSubwordSlots([string]$Selector) {
    if (!$Selector) { return 0 }
    if ($Selector -cmatch '^[01]+$') { return [Convert]::ToInt32($Selector,2) }
    $pattern = '\A' + ($Selector -creplace '[XZ]','[01]') + '\z'
    $choices = 1 -shl $Selector.Length
    for ($slot = 0; $slot -lt $choices; $slot++) {
        if ([Convert]::ToString($slot,2).PadLeft($Selector.Length,'0') -cmatch $pattern) { $slot }
    }
}

function Read-RtlRamTransactionWindow($Settings, $Window) {
    $writePort = $Settings.write
    $requestPort = $Settings.request
    $responsePort = $Settings.response
    $layout = Get-RtlRamLayout $Settings $Window.variables
    $trackOutput = $Settings.readDuringWrite -ceq 'no_change'
    if ($Settings['readResetBits'] -and $Settings.readResetBits.Length -ne $layout.readLanes * $layout.bitsPerLane) {
        throw 'RAM transaction readResetBits must match the response data width.'
    }

    $memory = [Collections.Generic.Dictionary[string,object[]]]::new([StringComparer]::Ordinal)
    $pending = [Collections.Generic.Queue[object]]::new()
    $transactions = [Collections.Generic.List[object]]::new()
    $writes = [Collections.Generic.List[object]]::new()
    $unpairedResponses = [Collections.Generic.List[object]]::new()
    $interruptions = [Collections.Generic.List[object]]::new()
    $counts = [ordered]@{writes=0; uncertainWrites=0; requests=0; responses=0; paired=0; matched=0;
        mismatched=0; unavailable=0; discarded=0; unpairedRequests=0; unpairedResponses=0; pendingAtEnd=0}
    if ($writePort['mask']) { $counts.maskedOffWrites = 0 }
    if ($trackOutput) {
        $counts.heldCaptures = 0
        $counts.uncertainCaptures = 0
        $output = New-RtlRamOutputState $layout $null 'no_previous_capture' $null
    }
    $reset = $Window.settings['reset']
    $pairing = 'before_observed_reset'
    $inReset = $false

    foreach ($row in $Window.rows) {
        $resetLevel = if ($reset) { $row.pins[$reset.signal] }
        if ($reset -and $resetLevel -ceq [string]$reset.active) {
            if (!$inReset) {
                $interruptions.Add([ordered]@{tick=$row.tick; reason='reset'})
                if ($trackOutput) {
                    $reason = if (!$Settings['readResetBits']) { 'reset_output_unspecified' }
                    $output = New-RtlRamOutputState $layout $Settings['readResetBits'] $reason ([ordered]@{kind='reset'; tick=$row.tick})
                }
            }
            $inReset = $true
            Complete-RtlRamPending $pending 'discarded' 'reset' $row.tick
            $pairing = 'anchored'
            if (!$Settings.retainMemoryOnReset) { $memory.Clear() }
            continue
        }
        $inReset = $false
        $unknownReset = $reset -and $resetLevel -cnotin '0','1'
        $writeState = $row.channels[$writePort.channel]
        $readState = $row.channels[$requestPort.channel]
        $responseState = $row.channels[$responsePort.channel]

        if ($unknownReset -or $responseState -ceq 'indeterminate') {
            $pairing = if ($unknownReset) { 'unknown_reset' } else { 'uncertain_response' }
            $interruptions.Add([ordered]@{tick=$row.tick; reason=$pairing})
            Complete-RtlRamPending $pending 'unpaired' $pairing $row.tick
            if ($unknownReset -and !$Settings.retainMemoryOnReset) { $memory.Clear() }
        }
        if ($responseState -ceq 'transfer') {
            $counts.responses++
            $response = [ordered]@{tick=$row.tick; dataBits=$row.pins[$responsePort.data];
                tagBits=if ($responsePort['tag']) { $row.pins[$responsePort.tag] }}
            if ($pending.Count) {
                $transaction = $pending.Dequeue()
                $transaction.response = $response
                $transaction.state = 'responded'
                $response.dataStatus = Compare-RtlRamReadResponse $transaction.expected $response $layout.bitsPerLane
                $response.tagStatus = if (!$requestPort['tag']) { 'not_configured' }
                    elseif ($transaction.tagBits -ceq $response.tagBits) { 'matched' } else { 'mismatch' }
                $counts.paired++
                if ($response.dataStatus -ceq 'mismatch' -or $response.tagStatus -ceq 'mismatch') { $counts.mismatched++ }
                elseif ($response.dataStatus -ceq 'unavailable') { $counts.unavailable++ }
                else { $counts.matched++ }
            } else {
                $response.reason = if ($pairing -ceq 'anchored') { 'no_pending_request' } else { $pairing }
                $unpairedResponses.Add($response)
            }
        }
        if (!$unknownReset -and $readState -ceq 'indeterminate') {
            $pairing = 'uncertain_request'
            $interruptions.Add([ordered]@{tick=$row.tick; reason=$pairing})
            Complete-RtlRamPending $pending 'unpaired' $pairing $row.tick
        }
        if ($trackOutput -and ($unknownReset -or $readState -ceq 'indeterminate')) {
            $reason = if ($unknownReset) { 'unknown_reset' } else { 'uncertain_request' }
            $output = New-RtlRamOutputState $layout $null $reason ([ordered]@{kind=$reason; tick=$row.tick})
        }

        $readAddress = if ($readState -ceq 'transfer') { $row.pins[$requestPort.address] }
        $knownReadAddress = $readAddress -cmatch '^[01]+$'
        $readWordAddress = if ($readAddress) { $readAddress.Substring(0,$layout.wordAddressWidth) }
        $previous = $null
        if ($knownReadAddress) { $previous = $memory[$readWordAddress] }
        $readUpdates = $null
        if ($writeState -cin 'transfer','indeterminate') {
            $address = $row.pins[$writePort.address]
            $knownAddress = $address -cmatch '^[01]+$'
            $acceptedAddress = $knownAddress -and $writeState -ceq 'transfer'
            $wordAddress = $address.Substring(0,$layout.wordAddressWidth)
            $selector = $address.Substring($layout.wordAddressWidth)
            $mask = if ($writePort['mask']) { $row.pins[$writePort.mask] } else { '1' }
            $write = [ordered]@{tick=$row.tick; addressBits=$address; dataBits=$row.pins[$writePort.data]; transfer=$writeState;
                status=if ($mask -cmatch '^0+$') { 'masked_off' }
                    elseif ($acceptedAddress -and $mask -cmatch '^[01]+$') { 'written' } else { 'uncertain' }}
            if ($writePort['mask']) { $write.maskBits = $mask }
            if ($Settings['addressing']) {
                $write.wordAddressBits = $wordAddress
                $write.selectorBits = $selector
            }
            $writes.Add($write)
            if ($write.status -ceq 'masked_off') {
                $counts.maskedOffWrites++
            } else {
                if ($write.status -ceq 'written') { $counts.writes++ } else { $counts.uncertainWrites++ }
                $slots = @(Get-RtlRamSubwordSlots $selector)
                $updates = [object[]]::new($layout.wordLanes)
                for ($lane = 0; $lane -lt $layout.writeLanes; $lane++) {
                    $maskLane = [int][Math]::Floor($lane / $layout.lanesPerMaskBit)
                    $enable = $mask[$mask.Length - 1 - $maskLane]
                    if ($enable -ceq '0') { continue }
                    $known = $acceptedAddress -and $enable -ceq '1'
                    $entry = [ordered]@{origin=$write; writeLane=$lane
                        dataBits=if ($known) { Get-RtlRamLaneBits $write.dataBits $lane $layout.bitsPerLane }
                        reason=if (!$known) { 'uncertain_write' }}
                    foreach ($slot in $slots) { $updates[$slot * $layout.writeLanes + $lane] = $entry }
                }
                $pattern = '\A' + ($wordAddress -creplace '[XZ]','[01]') + '\z'
                $affectedAddresses = if ($wordAddress -cmatch '^[01]+$') { $wordAddress }
                    else { @($memory.Keys | Where-Object { $_ -cmatch $pattern }) }
                foreach ($key in $affectedAddresses) {
                    $memory[$key] = Merge-RtlRamWriteLanes $memory[$key] $updates
                }
                if ($knownReadAddress -and $readWordAddress -cmatch $pattern) { $readUpdates = $updates }
            }
        }
        if ($readState -cne 'transfer') { continue }
        $readSelector = $readAddress.Substring($layout.wordAddressWidth)
        $readOffset = if ($knownReadAddress -and $readSelector) { [Convert]::ToInt32($readSelector,2) * $layout.readLanes } else { 0 }
        $evidence = Get-RtlRamReadEvidence $Settings $layout.readLanes $readOffset $knownReadAddress $previous $readUpdates
        $transaction = [ordered]@{index=$transactions.Count; requestTick=$row.tick; addressBits=$readAddress;
            tagBits=if ($requestPort['tag']) { $row.pins[$requestPort.tag] }; collision=$evidence.collision;
            expected=$evidence.expected;
            response=$null; state='pending'; end=$null}
        if ($Settings['addressing']) {
            $transaction.wordAddressBits = $readWordAddress
            $transaction.selectorBits = $readSelector
        }
        if ($trackOutput) {
            $output = Get-RtlRamOutputCapture $evidence $output $row.tick $readAddress
            $transaction.expected = $output.expected
            $transaction.capture = [ordered]@{action=$output.action; source=$output.source}
            if ($output['priorSource']) { $transaction.capture.priorSource = $output.priorSource }
            if ($output.action -ceq 'held') { $counts.heldCaptures++ }
            elseif ($output.action -ceq 'uncertain') { $counts.uncertainCaptures++ }
        }
        if ($pairing -ceq 'anchored') { $pending.Enqueue($transaction) }
        else {
            $transaction.state = 'unpaired'
            $transaction.end = [ordered]@{reason=$pairing; tick=$row.tick}
        }
        $transactions.Add($transaction)
    }
    Complete-RtlRamPending $pending 'pending_at_end' 'window_end' $Window.last
    $counts.requests = $transactions.Count
    $counts.unpairedResponses = $unpairedResponses.Count
    foreach ($transaction in $transactions) {
        switch -CaseSensitive ($transaction.state) {
            'discarded' { $counts.discarded++ }
            'unpaired' { $counts.unpairedRequests++ }
            'pending_at_end' { $counts.pendingAtEnd++ }
        }
    }
    $result = [ordered]@{counts=$counts; transactions=$transactions.ToArray(); writes=$writes.ToArray();
        interruptions=$interruptions.ToArray(); unpairedResponses=$unpairedResponses.ToArray()}
    if ($Settings['addressing']) { $result.layout = $layout }
    return $result
}
