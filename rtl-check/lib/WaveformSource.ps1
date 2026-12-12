function Read-RtlWaveformAnchor([string]$Root, $Spec, $Allowed, [string]$Label) {
    if ($Spec['anchor'] -isnot [string] -or [string]::IsNullOrWhiteSpace($Spec.anchor) -or $Spec.anchor -match '[\r\n]') {
        throw "$Label.anchor must identify a single source statement."
    }
    $file = Resolve-RtlProjectItem $Root $Spec['file']
    if ($file -cnotin $Allowed) { throw "$Label.file must belong to the selected public RTL or testbench inputs for this role." }
    return @{ file = $file; anchor = $Spec.anchor.Trim() }
}

function Resolve-RtlVvpSignal($Aliases, [string]$Operand) {
    $visited = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    while ($Aliases.ContainsKey($Operand)) {
        if (-not $visited.Add($Operand)) { throw "Cyclic Icarus signal alias for '$Operand'." }
        $Operand = $Aliases[$Operand]
    }
    return $Operand
}

function Find-RtlWaveformInputCapture($Trace, $Sample, [long]$DriveSequence = 0) {
    $rows = $Trace.captureRecords[$Sample.site]
    $lo = 0
    $hi = if ($rows) { $rows.Count } else { 0 }
    while ($lo -lt $hi) {
        $mid = $lo + (($hi - $lo) -shr 1)
        if ($rows[$mid].nativeOrder -lt $Sample.eventRecord.nativeOrder -and
            (-not $DriveSequence -or [long]$rows[$mid].precedingDriveSequence -le $DriveSequence)) { $lo = $mid + 1 } else { $hi = $mid }
    }
    $row = if ($lo) { $rows[$lo-1] }
    $drive = if ($row -and $row.precedingDriveSequence) { $Trace.driveSamples[[int]$row.precedingDriveSequence-1].eventRecord }
    if (-not $drive -or ($DriveSequence -and $drive.sequence -ne $DriveSequence) -or $drive.tick -ne $Sample.driveTick -or $row.tick -lt $Sample.driveTick) {
        throw "No clocked input capture for the declared drive at tick $($Sample.driveTick) precedes the assertion at tick $($Sample.sampleTick)."
    }
    # An untagged mixed-sensitivity sample explicitly identifies the last process
    # entry and its physical pins. One reset drive may span several clock entries.
    if ($lo -gt 1 -and ($DriveSequence -or -not $row['cause'])) {
        $older = $rows[$lo-2]
        if ($older.precedingDriveSequence -and (($DriveSequence -and $older.precedingDriveSequence -eq $DriveSequence) -or
            (-not $DriveSequence -and $Trace.driveSamples[[int]$older.precedingDriveSequence-1].sampleTick -eq $Sample.driveTick))) {
            throw "Multiple clocked input captures refer to drive tick $($Sample.driveTick). A unique sampled transaction is required."
        }
    }
    foreach ($name in $drive.values.Keys) {
        if ($row.values[$name] -cne $drive.values[$name]) { throw "Clocked input '$name' at tick $($row.tick) differs from drive #$($drive.sequence)." }
    }
    return $row
}

function New-RtlWaveformSourceProgram($Plan, $Locations, [string]$Directory) {
    if ($Plan['compiledAssertions']) { return New-RtlIcarusAssertionProgram $Plan $Locations $Directory }
    $original = Join-Path $Directory 'simulation.vvp'
    $sourced = Join-Path $Directory 'simulation.sourced.vvp'
    Confirm-RtlWaveformEventBindings $Plan $Locations $original
    $files = [Collections.Generic.List[string]]::new()
    $inFiles = $false
    foreach ($raw in [IO.File]::ReadLines($original)) {
        if ($inFiles -and $raw -cmatch '^\s*"([^"]+)";\s*$') { $files.Add(($Matches[1].Replace('\','/') -creplace '^\./','')) }
        elseif ($raw.StartsWith(':file_names ')) { $inFiles = $true }
    }
    $probeFile = $files.IndexOf('../probe.sv')
    $probeName = $Plan.marker.Substring('RTL_SAMPLE_'.Length)
    $drive = $Plan.sites['@drive']
    $anchors = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($name in $drive['sources']) {
        if (-not $anchors.TryAdd($Locations["@source/$name"].Replace('\','/'), $name)) {
            throw 'Each vcdDriveEvent source must identify a distinct original assignment.'
        }
    }
    $captureLocations = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($id in $Plan.sites.Keys) { if ($Plan.sites[$id]['captureFor']) { $null = $captureLocations.Add($Locations[$id].Replace('\','/')) } }
    $registrations = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $aliases = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $edges = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $combined = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $monitors = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $armEvents = [Collections.Generic.Dictionary[int,object]]::new()
    $modules = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $emitters = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $waits = [Collections.Generic.List[object]]::new()
    $before = [Collections.Generic.Dictionary[int,string]]::new()
    $after = [Collections.Generic.Dictionary[int,object]]::new()
    $number = 0
    $assignment = $lastMarker = $activeWait = $privateRegister = $null
    $inProbe = $false
    $scope = ''
    foreach ($raw in [IO.File]::ReadLines($original)) {
        $number++
        $op = $raw.Trim()
        if (-not $op -or $op.StartsWith('#')) { continue }
        if ($op -cmatch '^(S_\w+)\s+\.scope\s+(\w+),\s*"([^"]+)"') {
            $scope = $Matches[1]; $kind = $Matches[2]; $inProbe = $Matches[3] -ceq $probeName
            if ($kind -ceq 'module') { $modules[$scope] = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal) }
        } elseif ($op -cmatch '^\.scope (S_\w+);$') { $scope = $Matches[1]; $inProbe = $false }
        if ($modules.ContainsKey($scope)) {
            $ports = $modules[$scope]
            if ($op -cmatch '^\.port_info \d+ /(INPUT|INOUT) \d+ "([^"]+)";') { $ports[$Matches[2]] = '' }
            elseif ($op -cmatch '^(v\w+)\s+\.(?:net|var)(?:/\w+)* "([^"]+)",' -and $ports.ContainsKey($Matches[2])) { $ports[$Matches[2]] = $Matches[1] }
        }
        if ($inProbe -and $op -cmatch '^(v\w+) \.var "drive_origin", 31 0;$') { $privateRegister = $Matches[1] }
        if ($op -cmatch '^(v\w+)\s+\.net(?:/\w+)*\s+"[^"]+",\s*-?\d+\s+-?\d+,\s*(v\w+);') { $aliases[$Matches[1]] = $Matches[2] }
        if ($op -cmatch '^(E_\w+(?:/\d+)?)\s+\.event (posedge|negedge),\s*(v\w+(?:,\s*v\w+)?);$') {
            $edges[$Matches[1]] = @{edge=$Matches[2]; signals=@($Matches[3] -split ',\s*')}
        }
        if ($op -cmatch '^(E_\w+)\s+\.event/or (E_\w+(?:/\d+)?),\s*(E_\w+(?:/\d+)?);$') { $combined[$Matches[1]] = @($Matches[2],$Matches[3]) }
        $marker = $null
        if ($op -cmatch '^%file_line (\d+) (\d+) "([^"]+)";$') {
            $file = [int]$Matches[1]
            $marker = @{file=$file; location="$($files[$file]):$($Matches[2])"; kind=$Matches[3]}
            if ($marker.kind -ceq 'Event trigger statement.') { $marker.assignment = $assignment }
            $assignment = if ($marker.kind -ceq 'Blocking assignment.' -and $anchors.ContainsKey($marker.location)) {
                @{at=$marker.location; operands=[Collections.Generic.List[string]]::new()}
            }
        } elseif ($assignment) {
            if ($op -cmatch '^%store/vec4\s+(v\w+),') { $assignment.operands.Add($Matches[1]) }
            elseif (-not $op.StartsWith('%') -or $op -cmatch '^%(?:jmp|delay|wait|fork|join|end|disable|event|vpi_call)') { $assignment = $null }
        }
        if ($lastMarker -and $lastMarker.file -eq $probeFile -and
            $op -cmatch '^%vpi_call(?:/\w+)? \d+ \d+ "\$rtlcheck_trace_site", "([^"|]+)\|([^"]+)", (E_\w+),\s*(.+)$' -and $Matches[1] -ceq $Plan.marker) {
            $id = $Matches[2]; $eventOperand = $Matches[3]; $argsForSite = $Matches[4] -split ',\s*'
            $paths = @($Plan.sites[$id].lanes[0].signals.Keys)
            $values = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
            for ($i = 0; $i -lt $paths.Count; $i++) { $values.Add($paths[$i], $argsForSite[3+$i]) }
            $registrations.Add($id, @{event=$eventOperand; values=$values})
        }
        if ($lastMarker -and $lastMarker.file -eq $probeFile -and
            $op -cmatch '^%vpi_call(?:/\w+)? \d+ \d+ "\$rtlcheck_trace_wait", "([^"|]+)\|([^"]+)", (E_\w+), (E_\w+), (v\w+), [^,]+, (v\w+), (v\w+), [^,]+, (v\w+), (v\w+)\s' -and
            $Matches[1] -ceq ($Plan.marker+'_CAUSE')) {
            $monitors.Add($Matches[2], @{arm=$Matches[3]; capture=$Matches[4]; pins=@($Matches[5],$Matches[7]); counters=@($Matches[6],$Matches[8]); history=$Matches[9]})
        }
        if ($op -cmatch '^%event(?<mode>/\w+)?\s+(?<operand>E_\w+)[;,]') {
            $operand = $Matches.operand; $sync = -not $Matches['mode']
            if (-not $emitters.ContainsKey($operand)) { $emitters[$operand] = [Collections.Generic.List[object]]::new() }
            $emitters[$operand].Add(@{line=$number; marker=$lastMarker; synchronous=$sync})
        }
        if ($op -cmatch '^%wait (E_\w+);$') {
            $operand = $Matches[1]
            if ($activeWait) { $activeWait.suspends = $true }
            $activeWait = if ($lastMarker -and $lastMarker.kind -ceq 'Event wait (@) statement.' -and $captureLocations.Contains($lastMarker.location)) {
                @{at=$lastMarker.location; line=$number; operand=$operand; scope=$scope; suspends=$false; writes=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)}
            }
            if ($activeWait) { $waits.Add($activeWait) }
        } elseif ($activeWait) {
            if ($op -cmatch '^%(?:assign|store)/vec4(?:/\w+)?\s+(v\w+),') { $null = $activeWait.writes.Add($Matches[1]) }
            elseif ($op -cmatch '^%(?:delay|wait|fork|join)') { $activeWait.suspends = $true }
            elseif ($op -cmatch '^(?:\.thread|\.scope|%end)') { $activeWait = $null }
        }
        $lastMarker = $marker
    }
    if ($drive['sources']) {
        $registration = $registrations['@drive']
        if (-not $registration -or -not $privateRegister -or $registration.values[$drive.originSignal] -cne $privateRegister) {
            throw 'Could not bind the private 32-bit drive-origin register of the generated Icarus probe.'
        }
        $observed = $emitters[$registration.event]
        if (-not $observed -or $observed.Count -ne $anchors.Count) { throw "vcdDriveEvent.sources must cover every compiled emitter of '$($drive.trigger)' exactly once." }
        $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $sources = [Collections.Generic.List[object]]::new()
        foreach ($emitter in $observed) {
            $m = $emitter.marker
            $write = if ($m) { $m['assignment'] }
            if (-not $emitter.synchronous -or -not $write -or $m.kind -cne 'Event trigger statement.') { throw "Unbound drive emitter for '$($drive.trigger)': a declared blocking assignment must immediately precede its synchronous trigger." }
            $assigned = @(foreach ($name in $drive.signals) {
                if ($write.operands.Contains((Resolve-RtlVvpSignal $aliases $registration.values[$name]))) { $name }
            })
            $id = $anchors[$write.at]
            if (-not $assigned.Count -or -not $ids.Add($id)) { throw "Drive source '$id' must write a selected input and bind exactly one emitter." }
            $code = $sources.Count + 1
            $sources.Add([ordered]@{code=$code; id=$id; assignmentLocation=$write.at; triggerLocation=$m.location; assignedSignals=$assigned; instructionLine=$emitter.line})
            $before.Add($emitter.line, "    %pushi/vec4 $code, 0, 32;`n    %store/vec4 $privateRegister, 0, 32;")
        }
        $drive.sourceMap = $sources.ToArray()
    }
    foreach ($id in $Plan.sites.Keys) {
        $capture = $Plan.sites[$id]
        if (-not $capture['captureFor']) { continue }
        $registration = $registrations[$id]
        $assertion = $registrations[$capture.captureFor]
        if (-not $registration -or -not $assertion -or $emitters.ContainsKey($registration.event)) { throw "Invalid private input-capture event for '$($capture.captureFor)'." }
        $clock = Resolve-RtlVvpSignal $aliases $registration.values[$capture.clock.signal]
        $other = $capture.clock['async']
        if ($other) {
            $monitor = $monitors[$id]
            $asyncPin = Resolve-RtlVvpSignal $aliases $registration.values[$other.signal]
            if (-not $monitor -or $monitor.capture -cne $registration.event -or $emitters.ContainsKey($monitor.arm) -or $clock -ceq $asyncPin -or
                (Resolve-RtlVvpSignal $aliases $monitor.pins[0]) -cne $clock -or (Resolve-RtlVvpSignal $aliases $monitor.pins[1]) -cne $asyncPin -or
                $registration.values[$capture.causeCounters[0]] -cne $monitor.counters[0] -or $registration.values[$capture.causeCounters[1]] -cne $monitor.counters[1] -or
                $registration.values[$capture.causeHistory] -cne $monitor.history) {
                throw "Could not bind two distinct scalar process inputs and the private edge monitor for '$($capture.captureFor)'."
            }
        }
        $matchesForClock = @(foreach ($wait in $waits) {
            if ($wait.suspends -or $wait.at -cne $Locations[$id].Replace('\','/')) { continue }
            $children = if ($combined.ContainsKey($wait.operand)) { $combined[$wait.operand] } else { $wait.operand }
            $clockMatched = $asyncMatched = $false
            $terms = 0
            $resolved = $true
            foreach ($operand in $children) {
                $edge = $edges[$operand]
                if (-not $edge) { $resolved = $false; break }
                foreach ($wire in $edge.signals) {
                    $terms++
                    $pin = Resolve-RtlVvpSignal $aliases $wire
                    if ($pin -ceq $clock -and $edge.edge -ceq $capture.clock.edge) { $clockMatched = $true }
                    if ($other -and $pin -ceq $asyncPin -and $edge.edge -ceq $other.edge) { $asyncMatched = $true }
                }
            }
            if (-not $resolved -or -not $clockMatched -or ($other -and (-not $asyncMatched -or $terms -ne 2)) -or
                (-not $other -and ($terms -ne 1 -or $combined.ContainsKey($wait.operand)))) { continue }
            $ports = $modules[$wait.scope]
            if (-not $ports) { continue }
            $inputs = @(foreach ($port in $ports.Values) { if ($port) { Resolve-RtlVvpSignal $aliases $port } })
            if ($other -and ($clock -cnotin $inputs -or $asyncPin -cnotin $inputs)) { continue }
            $unconnected = @($drive.signals | Where-Object { (Resolve-RtlVvpSignal $aliases $registration.values[$_]) -cnotin $inputs })
            $missing = @($Plan.sites[$capture.captureFor].signals | Where-Object {
                -not $wait.writes.Contains((Resolve-RtlVvpSignal $aliases $assertion.values[$_]))
            })
            if (-not $unconnected.Count -and -not $missing.Count) { $wait }
        })
        if ($matchesForClock.Count -ne 1) {
            if ($other) { throw "driveCaptureEdge.async for '$($capture.captureFor)' must match both complete scalar sensitivity terms of one original process at $($Locations[$id]), its input pins and its checked outputs." }
            throw "driveCaptureEdge for '$($capture.captureFor)' requires one original $($capture.clock.edge) clock process at $($Locations[$id]) with directly connected selected inputs and assignments to all selected assertion outputs."
        }
        $wait = $matchesForClock[0]
        $capture.processLocation = $wait.at
        $capture.waitInstructionLine = $wait.line
        if ($other) {
            if (-not $armEvents.ContainsKey($wait.line)) { $armEvents[$wait.line] = [Collections.Generic.List[string]]::new() }
            $armEvents[$wait.line].Add("    %event $($monitor.arm);")
        }
        if (-not $after.ContainsKey($wait.line)) { $after[$wait.line] = [Collections.Generic.List[string]]::new() }
        $after[$wait.line].Add("    %event $($registration.event);")
    }
    $writer = [IO.StreamWriter]::new($sourced, $false, [Text.UTF8Encoding]::new($false))
    $writer.NewLine = "`n"
    $number = 0
    try {
        foreach ($raw in [IO.File]::ReadLines($original)) {
            $number++
            if ($before.ContainsKey($number)) { $writer.WriteLine($before[$number]) }
            if ($armEvents.ContainsKey($number)) { foreach ($line in $armEvents[$number]) { $writer.WriteLine($line) } }
            $writer.WriteLine($raw)
            if ($after.ContainsKey($number)) { foreach ($line in $after[$number]) { $writer.WriteLine($line) } }
        }
    } finally { $writer.Dispose() }
    return [ordered]@{originalPath=$original; originalSha256=(Get-FileHash -LiteralPath $original).Hash
        replayPath=$sourced; replaySha256=(Get-FileHash -LiteralPath $sourced).Hash; driveEmitters=$before.Count; clockWaits=$after.Count}
}
