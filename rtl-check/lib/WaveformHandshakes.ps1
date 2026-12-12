function Assert-RtlHandshakeLevel($Rule, [string[]]$Signals, [string]$Option) {
    if ($Rule -isnot [System.Collections.IDictionary] -or $Rule.Count -ne 2 -or
        $Rule['signal'] -isnot [string] -or $Rule.signal -cnotin $Signals -or
        ($Rule['active'] -isnot [int] -and $Rule['active'] -isnot [long]) -or $Rule.active -notin 0,1) {
        throw "$Option requires a selected signal and active level 0 or 1."
    }
}

function Read-RtlHandshakeSettings($Settings, $Edges, [string[]]$Signals) {
    if ($Settings -isnot [System.Collections.IDictionary] -or
        @($Settings.Keys | Where-Object { $_ -cnotin 'location','reset','channels' }).Count -or
        $Settings['location'] -isnot [string] -or !$Edges.Contains($Settings.location)) {
        throw 'handshakes.location must name a check with vcdSampleEdge.'
    }
    if ($Settings.Contains('reset')) {
        $reset = $Settings.reset
        if ($reset -isnot [System.Collections.IDictionary] -or $reset.Count -ne 2 -or $reset['signal'] -cnotin $Signals -or
            ($reset['active'] -isnot [int] -and $reset['active'] -isnot [long]) -or $reset.active -notin 0,1) {
            throw 'handshakes.reset requires a selected signal and active level 0 or 1.'
        }
    }
    if ($Settings['channels'] -isnot [System.Collections.IDictionary] -or !$Settings.channels.psbase.Count) { throw 'handshakes.channels must name at least one channel.' }
    foreach ($name in $Settings.channels.psbase.Keys) {
        $ch = $Settings.channels[$name]
        if ($name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_-]*\z' -or $ch -isnot [System.Collections.IDictionary] -or
            @($ch.Keys | Where-Object { $_ -cnotin 'valid','ready','payload','holdWhileStalled','payloadMasks','holdCancellation','payloadChangeWhen' }).Count -or
            $ch['valid'] -cnotin $Signals -or $ch['ready'] -cnotin $Signals) { throw "Invalid handshake channel '$name' or unselected valid/ready signal." }
        if ($ch.Contains('holdWhileStalled') -and $ch['holdWhileStalled'] -isnot [bool]) {
            throw "handshakes '$name' holdWhileStalled must be a Boolean."
        }
        if ($ch.Contains('holdCancellation')) {
            $option = "handshakes '$name' holdCancellation"
            if (!$ch['holdWhileStalled']) { throw "$option requires holdWhileStalled to be enabled." }
            $cancel = $ch.holdCancellation
            if ($cancel -isnot [System.Collections.IDictionary] -or $cancel.Count -ne 2) {
                throw "$option requires stalled and withdrawal settings."
            }
            foreach ($phase in 'stalled','withdrawal') {
                Assert-RtlHandshakeLevel $cancel[$phase] $Signals "$option.$phase"
            }
        }
        if ($ch.Contains('payload')) {
            if ($ch.payload -isnot [array]) { throw "handshakes '$name' payload must be a signal list." }
            $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            foreach ($pin in $ch.payload) {
                if ($pin -isnot [string] -or $pin -cnotin $Signals -or !$seen.Add($pin)) { throw "Invalid or duplicate handshake payload '$pin' in '$name'." }
            }
        }
        if ($ch.Contains('payloadMasks')) {
            $option = "handshakes '$name' payloadMasks"
            if (!$ch['holdWhileStalled']) { throw "$option requires holdWhileStalled to be enabled." }
            $masks = Read-RtlLaneMasks $ch.payloadMasks $option -Signals $ch['payload']
            $controls = @($ch.valid,$ch.ready) + @(if ($Settings['reset']) { $Settings.reset.signal })
            foreach ($entry in $masks.GetEnumerator()) {
                if ($entry.Key -cin $controls -or $entry.Value.mask -cin $controls) {
                    throw "$option requires separate payload and mask signals from the handshake and reset controls."
                }
            }
            $ch.payloadMasks = $masks
        }
        if ($ch.Contains('payloadChangeWhen')) {
            $option = "handshakes '$name' payloadChangeWhen"
            if (!$ch['holdWhileStalled']) { throw "$option requires holdWhileStalled to be enabled." }
            $permissions = $ch.payloadChangeWhen
            if ($permissions -isnot [System.Collections.IDictionary] -or !$permissions.psbase.Count) {
                throw "$option must map at least one payload signal to a condition."
            }
            foreach ($entry in $permissions.GetEnumerator()) {
                if ($entry.Key -cnotin $ch['payload']) { throw "$option requires '$($entry.Key)' to be listed in payload." }
                Assert-RtlHandshakeLevel $entry.Value $Signals "$option.$($entry.Key)"
            }
        }
    }
    return $Settings
}

function Read-RtlHandshakeDomains($Settings, $Edges, [string[]]$Signals) {
    if ($Settings -isnot [System.Collections.IDictionary] -or !$Settings.Contains('domains')) {
        $domain = Read-RtlHandshakeSettings $Settings $Edges $Signals
        return @{ named=$false; domains=[ordered]@{default=$domain} }
    }
    if ($Settings.psbase.Count -ne 1 -or $Settings.domains -isnot [System.Collections.IDictionary] -or
        !$Settings.domains.psbase.Count) {
        throw 'handshakes.domains must name at least one domain and replaces location, reset and channels.'
    }
    $domains = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $Settings.domains.psbase.GetEnumerator()) {
        if ($entry.Key -cnotmatch '\A[A-Za-z_][A-Za-z0-9_-]*\z') { throw "Invalid handshake domain '$($entry.Key)'." }
        $domain = Read-RtlHandshakeSettings $entry.Value $Edges $Signals
        foreach ($channel in $domain.channels.psbase.Keys) {
            if (!$names.Add($channel)) { throw "Handshake channel '$channel' is declared in more than one domain." }
        }
        $domains.Add($entry.Key,$domain)
    }
    return @{ named=$true; domains=$domains }
}

function New-RtlHandshakeWindow($Settings, $Edge, $Trace, $Vcd, [string]$Domain) {
    $kind = if ($Domain) { "handshake domain '$Domain'" } else { 'handshake' }
    $window = New-RtlClockSampleWindow $Settings $Edge $Trace $Vcd $kind
    $variables = $window.variables
    $counts = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $holds = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($name in $Settings.channels.psbase.Keys) {
        $ch = $Settings.channels[$name]
        $controls = @($ch.valid,$ch.ready)
        if ($Settings['reset']) { $controls += $Settings.reset.signal }
        if ($ch['holdCancellation']) { $controls += @($ch.holdCancellation.stalled.signal,$ch.holdCancellation.withdrawal.signal) }
        if ($ch['payloadChangeWhen']) { $controls += @($ch.payloadChangeWhen.psbase.Values | ForEach-Object signal) }
        foreach ($pin in $controls) {
            if ($Vcd.variables[$pin].width -ne 1) { throw "Handshake control '$pin' must be scalar." }
            $variables[$pin] = $Vcd.variables[$pin]
        }
        foreach ($pin in $ch['payload']) { $variables[$pin] = $Vcd.variables[$pin] }
        if ($ch['payloadMasks']) {
            foreach ($entry in $ch.payloadMasks.GetEnumerator()) {
                $width = $variables[$entry.Key].width
                $maskWidth = $variables[$entry.Value.mask].width
                if ($width -ne [long]$maskWidth * $entry.Value.bitsPerLane) {
                    throw "Handshake '$name' payloadMasks width for '$($entry.Key)' must equal the width of '$($entry.Value.mask)' times bitsPerLane."
                }
            }
        }
        $counts[$name] = [ordered]@{ transfers=0; indeterminate=0; reset=0; noTransfer=0 }
        if ($ch['holdWhileStalled']) {
            $holds[$name] = [ordered]@{stalledEdges=0; possibleStallEdges=0; held=0; violations=0; indeterminate=0;
                resetAborts=0; pending='none'; firstViolation=$null}
            if ($ch['holdCancellation']) { $holds[$name].cancellations = 0 }
            if ($ch['payloadChangeWhen']) { $holds[$name].allowedPayloadChangeEdges = 0 }
        }
    }
    $window.counts = $counts
    if ($holds.psbase.Count) { $window.holds = $holds }
    $window.rows = [Collections.Generic.List[object]]::new()
    return $window
}

function Measure-RtlStallRuns($Rows, [string]$Name, $Stats) {
    # Each hold event describes the previous edge. Read its antecedent to reuse
    # the exact four-state stall decision, including unknown reset and ready.
    $runs = [ordered]@{total=0; heldToTransfer=0; longest=$null; longestHeldToTransfer=$null
        endings=[ordered]@{transfer=0; reset=0; cancelled=0; withdrawn=0; uncertain=0; windowEnd=0}}
    $open = $null
    $measured = 0
    for ($i=0; $i -lt $Rows.Count; $i++) {
        $row = $Rows[$i]
        $next = if ($i+1 -lt $Rows.Count) { $Rows[$i+1] }
        $event = if ($next -and $next['holds']) { $next.holds[$Name] }
        $stall = if ($next) { $event -and $event.antecedent -ceq 'stalled' } else { $Stats.pending -ceq 'stalled' }
        if ($stall) {
            if (!$open) {
                $open = [ordered]@{edges=0; fromTick=$row.tick; lastTick=$row.tick; endTick=$null
                    ending='windowEnd'; violations=0; indeterminate=0}
            }
            $open.edges++
            $open.lastTick = $row.tick
            if ($event -and $event.status -ceq 'violation') { $open.violations++ }
            if ($event -and $event.status -ceq 'indeterminate') { $open.indeterminate++ }
            if ($next) { continue }
        }
        if (!$open) { continue }
        if (!$stall) {
            $closing = $row.holds[$Name]
            $open.endTick = $row.tick
            $open.ending = if ($row.channels[$Name] -ceq 'transfer') { 'transfer' }
                elseif ($closing.status -ceq 'reset_abort') { 'reset' }
                elseif ($closing.status -ceq 'cancelled') { 'cancelled' }
                elseif ($closing.reason -ceq 'valid_dropped') { 'withdrawn' }
                else { 'uncertain' }
        }
        $runs.total++
        $runs.endings[$open.ending]++
        $measured += $open.edges
        # Equal lengths retain the earliest interval. A transfer on a corrupt
        # or indeterminate payload is still a transfer, never a verified hold.
        if (!$runs.longest -or $open.edges -gt $runs.longest.edges) { $runs.longest = $open }
        if ($open.ending -ceq 'transfer' -and !$open.violations -and !$open.indeterminate) {
            $runs.heldToTransfer++
            if (!$runs.longestHeldToTransfer -or $open.edges -gt $runs.longestHeldToTransfer.edges) {
                $runs.longestHeldToTransfer = $open
            }
        }
        $open = $null
    }
    if ($measured -ne $Stats.stalledEdges) { throw "Incomplete stalled-edge accounting for '$Name'." }
    return $runs
}

function Get-RtlHandshakeWindowEvidence($Window) {
    $evidence = [ordered]@{
        edge=$Window.edge; firstTick=$Window.rows[0].tick; lastTick=$Window.rows[-1].tick
        settings=$Window.settings; counts=$Window.counts; samples=$Window.rows
    }
    if ($Window['holds']) { $evidence.holds = $Window.holds }
    return $evidence
}

function Test-RtlKnownHoldChange([string]$Before, [string]$After) {
    if ($Before -ceq $After) { return $false }
    for ($i=0; $i -lt $Before.Length; $i++) {
        if ($Before[$i] -cin '0','1' -and $After[$i] -cin '0','1' -and $Before[$i] -cne $After[$i]) { return $true }
    }
    return $false
}

function Get-RtlMaskedHold($Rule, [string]$Before, [string]$After, [string]$MaskBefore, [string]$MaskAfter) {
    $compared = [char[]]::new($MaskBefore.Length)
    $changed = [Collections.Generic.List[int]]::new()
    $unknownMask = $false
    $unknownPayload = $false
    for ($i=0; $i -lt $MaskBefore.Length; $i++) {
        $compared[$i] = '0'
        if ($MaskBefore[$i] -cnotin '0','1' -or $MaskAfter[$i] -cnotin '0','1') { $unknownMask = $true; continue }
        if ($MaskBefore[$i] -cne '1' -or $MaskAfter[$i] -cne '1') { continue }
        $compared[$i] = '1'
        $offset = $i*$Rule.bitsPerLane
        $left = $Before.Substring($offset,$Rule.bitsPerLane)
        $right = $After.Substring($offset,$Rule.bitsPerLane)
        if ($left -match '[xz]' -or $right -match '[xz]') { $unknownPayload = $true }
        if (Test-RtlKnownHoldChange $left $right) { $changed.Add($MaskBefore.Length-1-$i) }
    }
    @{
        state=[ordered]@{mask=$Rule.mask; before=$MaskBefore; after=$MaskAfter; comparedLanes=(-join $compared)}
        changedLanes=$changed.ToArray(); unknownMask=$unknownMask; unknownPayload=$unknownPayload
    }
}

function Set-RtlHandshakePayloadHold($Channel, $Before, $After, $Event) {
    $changes = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $masks = $Channel['payloadMasks']
    $permissions = $Channel['payloadChangeWhen']
    $allowed = if ($permissions) { [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal) }
    $uncertain = if ($permissions) { [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal) }
    if ($masks) {
        $Event.maskStates = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $maskSignals = @($masks.psbase.Values | ForEach-Object mask)
    }
    $unknownMask = $false
    $unknownPayload = $false
    foreach ($pin in $Channel['payload']) {
        $left = $Before[$pin]
        $right = $After[$pin]
        $rule = if ($masks) { $masks[$pin] }
        $permission = if ($permissions) { $permissions[$pin] }
        $level = if ($permission) { $Before[$permission.signal] }
        $change = $null
        $result = $null
        if ($rule) {
            $result = Get-RtlMaskedHold $rule $left $right $Before[$rule.mask] $After[$rule.mask]
            $Event.maskStates[$pin] = $result.state
            if ($result.changedLanes.Count) { $change = [ordered]@{before=$left; after=$right; lanes=$result.changedLanes} }
        } else {
            $changed = if ($masks -and $pin -cin $maskSignals) { Test-RtlKnownHoldChange $left $right } else { $left -cne $right }
            if ($changed) { $change = [ordered]@{before=$left; after=$right} }
        }
        if ($change -and $permission) {
            $change.condition = [ordered]@{signal=$permission.signal; value=$level; active=$permission.active}
        }
        if ($permission -and $level -ceq [string]$permission.active) {
            if ($change) { $allowed[$pin] = $change }
            continue
        }
        if ($result) {
            $unknownMask = $unknownMask -or $result.unknownMask
            $unknownPayload = $unknownPayload -or $result.unknownPayload
        }
        if ($change) {
            if ($permission -and $level -cnotin '0','1') { $uncertain[$pin] = $change }
            else { $changes[$pin] = $change }
        }
    }
    if ($allowed -and $allowed.psbase.Count) { $Event.allowedChanges = $allowed }
    if ($uncertain -and $uncertain.psbase.Count) { $Event.uncertainChanges = $uncertain }
    if ($changes.psbase.Count) {
        $Event.status = 'violation'
        $Event.reason = 'payload_changed'
        $Event.changes = $changes
    } elseif ($Event['uncertainChanges'] -or $unknownMask -or $unknownPayload) {
        $Event.status = 'indeterminate'
        $Event.reason = if ($Event['uncertainChanges']) { 'unknown_payload_change_condition' }
            elseif ($unknownMask) { 'unknown_payload_mask' } else { 'unknown_masked_payload' }
    } elseif ($Event['allowedChanges']) {
        $Event.status = 'payload_change_allowed'
    }
}

function Add-RtlHandshakeHold($Window, [string]$Name, $Channel, $Row, [string]$ResetState) {
    $stats = $Window.holds[$Name]
    $valid = $Row.pins[$Channel.valid]
    $ready = $Row.pins[$Channel.ready]
    if ($stats.pending -cne 'none') {
        $previous = $Window.rows[-1]
        $event = [ordered]@{fromTick=$previous.tick; tick=$Row.tick; antecedent=$stats.pending; status='held'; reason=$null}
        if ($ResetState -ceq 'active') {
            $event.status = 'reset_abort'
        } elseif ($stats.pending -ceq 'possible' -or $ResetState -ceq 'unknown' -or $valid -cnotin '0','1') {
            $event.status = 'indeterminate'
            $event.reason = if ($ResetState -ceq 'unknown') { 'unknown_reset' }
                elseif ($stats.pending -ceq 'possible') { 'uncertain_stall' } else { 'unknown_valid' }
        } elseif ($valid -ceq '0') {
            $event.status = 'violation'
            $event.reason = 'valid_dropped'
            $event.changes = [ordered]@{$Channel.valid=[ordered]@{before=$previous.pins[$Channel.valid]; after=$valid}}
            if ($Channel['holdCancellation']) {
                $event.cancellation = [ordered]@{}
                $pins = @{stalled=$previous.pins; withdrawal=$Row.pins}
                $verdicts = foreach ($phase in 'stalled','withdrawal') {
                    $rule = $Channel.holdCancellation[$phase]
                    $level = $pins[$phase][$rule.signal]
                    $event.cancellation[$phase] = [ordered]@{signal=$rule.signal; value=$level; active=$rule.active}
                    if ($level -ceq [string]$rule.active) { 'match' }
                    elseif ($level -cin '0','1') { 'mismatch' }
                    else { 'unknown' }
                }
                if ('mismatch' -cnotin $verdicts) {
                    $event.status = if ('unknown' -cin $verdicts) { 'indeterminate' } else { 'cancelled' }
                    $event.reason = if ($event.status -ceq 'indeterminate') { 'unknown_hold_cancellation' } else { $null }
                }
            }
        } else {
            Set-RtlHandshakePayloadHold $Channel $previous.pins $Row.pins $event
        }
        if ($event['allowedChanges']) { $stats.allowedPayloadChangeEdges++ }
        switch -CaseSensitive ($event.status) {
            'held' { $stats.held++ }
            'reset_abort' { $stats.resetAborts++ }
            'cancelled' { $stats.cancellations++ }
            'indeterminate' { $stats.indeterminate++ }
            'violation' {
                $stats.violations++
                if ($null -eq $stats.firstViolation) { $stats.firstViolation = $event }
            }
        }
        if (!$Row.Contains('holds')) { $Row.holds = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal) }
        $Row.holds[$Name] = $event
    }
    $stats.pending = if ($ResetState -ceq 'active' -or $valid -ceq '0' -or $ready -ceq '1') { 'none' }
        elseif ($ResetState -ceq 'inactive' -and $valid -ceq '1' -and $ready -ceq '0') { $stats.stalledEdges++; 'stalled' }
        else { $stats.possibleStallEdges++; 'possible' }
}

function Add-RtlHandshakeEdge($Window, [decimal]$Tick, $Values, $Before, $Multiple) {
    $pins = Get-RtlClockSamplePins $Window $Tick $Values $Before $Multiple
    if ($null -eq $pins) { return }
    $reset = $Window.settings['reset']
    $resetLevel = if ($reset) { $pins[$reset.signal] }
    $resetState = if (!$reset) { 'inactive' } elseif ($resetLevel -ceq [string]$reset.active) { 'active' }
        elseif ($resetLevel -cin '0','1') { 'inactive' } else { 'unknown' }
    $channels = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $sample = $Window.samples[$Tick]
    $row = [ordered]@{tick=$Tick; scene=$sample.scene; location=$sample.location; pins=$pins; channels=$channels}
    foreach ($name in $Window.settings.channels.psbase.Keys) {
        $ch = $Window.settings.channels[$name]
        $counts = $Window.counts[$name]
        $valid = $pins[$ch.valid]
        $ready = $pins[$ch.ready]
        if ($resetState -ceq 'active') { $state='reset'; $counts.reset++ }
        elseif ($valid -ceq '0' -or $ready -ceq '0') { $state='noTransfer'; $counts.noTransfer++ }
        elseif ($valid -ceq '1' -and $ready -ceq '1' -and $resetState -ceq 'inactive') {
            $state='transfer'; $counts.transfers++
        } else { $state='indeterminate'; $counts.indeterminate++ }
        $channels[$name] = $state
        if ($ch['holdWhileStalled']) { Add-RtlHandshakeHold $Window $name $ch $row $resetState }
    }
    $Window.rows.Add($row)
}
