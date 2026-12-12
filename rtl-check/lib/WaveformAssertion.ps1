function Read-RtlSourceAssertionSettings($Settings, $Suite, [string]$Key) {
    $definition = $Settings[$Key]
    $engine = $Key.Substring(0, $Key.Length - 'Assertion'.Length)
    if ($Suite.Simulator.engine -cne $engine -or $Settings['expectedSource'] -cne 'testbench' -or $Settings['verifyVcd'] -ne $true -or
        $Settings.Contains('observer') -or $Settings.Contains('observerTop')) {
        throw "$Key requires the $engine simulator, verifyVcd, expectedSource=testbench, and uses its built-in capture."
    }
    if ($definition -isnot [System.Collections.IDictionary] -or $definition.Count -ne 1 -or
        $definition['randomSeeds'] -isnot [System.Collections.IDictionary]) {
        throw "$Key requires a randomSeeds object. Use an empty object for a deterministic testbench."
    }
    if ($Settings['locations'] -isnot [System.Collections.IDictionary] -or !$Settings.locations.PSBase.Count -or
        !$Settings.Contains('vcdDriveEvent')) {
        throw "$Key requires assertion locations and an original input assignment in vcdDriveEvent."
    }
    $seeds = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($name in $definition.randomSeeds.Keys) {
        $seed = $definition.randomSeeds[$name]
        if ($name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_]*\z' -or $seed -isnot [string] -or $seed -cnotmatch '\A-?\d+\z') {
            throw "Invalid $Key.randomSeeds entry '$name'. Use decimal strings for seed values."
        }
        $seeds[$name] = $seed
    }
    return @{status=if ($seeds.Count) {'recorded'} else {'not_used'}; values=$seeds; source='configuration'}
}

function Confirm-RtlIcarusTraceMarkers([string]$Program, $Markers) {
    # The built-in probe binds its own events. Any other compiled reference
    # to an original marker can attach a waiter, event control or callback.
    $names = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $references = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    $line = 0
    foreach ($raw in [IO.File]::ReadLines($Program)) {
        $line++
        if (!$raw.Contains('E_',[StringComparison]::Ordinal)) { continue }
        $op = $raw.Trim()
        if ($op.StartsWith('#') -or $op.StartsWith(';') -or $op -cmatch '^%event\s+E_\w+;$') { continue }
        if ($op -cmatch '^(E_\w+)\s+\.event\s+"([^"]+)";$') {
            if ($Markers.Contains($Matches[1])) { $names.Add($Matches[1],$Matches[2]) }
            continue
        }
        foreach ($reference in [regex]::Matches($op,'(?<!\w)E_\w+')) {
            if ($Markers.Contains($reference.Value)) { $null = $references.TryAdd($reference.Value,$line) }
        }
    }
    foreach ($marker in $Markers) {
        if (!$names.ContainsKey($marker)) { throw 'An event on the assertion path lacks an original named-event declaration.' }
        if ($references.ContainsKey($marker)) {
            throw "Original Icarus event '$($names[$marker])' has a compiled reference at VVP line $($references[$marker]) beyond its declaration and blocking triggers."
        }
    }
}

function Get-RtlIcarusFollowingChecks($Region, [int]$Start, [string]$Origin, [string[]]$DrivePins, $Markers) {
    $pending = [Collections.Generic.Stack[int]]::new()
    $visited = [Collections.Generic.HashSet[int]]::new()
    $following = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $pending.Push($Start)
    while ($pending.Count) {
        $offset = $pending.Pop()
        if (!$visited.Add($offset)) { continue }
        $point = $Region.points[$offset]
        if ($point) {
            $null = $following.Add($point.id)
            continue
        }
        if ($offset -ge $Region.ops.Count) { throw "An Icarus path after '$Origin' exits before the final selected check." }
        if ($Region.comparisonBody.Contains($offset)) { throw "A compiled branch after '$Origin' enters a comparison past its original check anchor." }
        $op = $Region.ops[$offset]
        if (!$op -or $op.StartsWith('#') -or $op.StartsWith(';') -or $op.StartsWith('%file_line ') -or
            $op -cmatch '^[A-Za-z_][\w.]*\s*;$') {
            $pending.Push($offset+1)
            continue
        }
        if ($op -cmatch '^%jmp(?:/(0|1|0xz|1xz))?\s+([A-Za-z_][\w.]*)(?:,\s*(\d+))?;$') {
            $conditional = $Matches.ContainsKey(1)
            $label = $Matches[2]
            if ($conditional -ne $Matches.ContainsKey(3) -or !$Region.labels.ContainsKey($label) -or
                $Region.labels[$label] -le $offset) {
                throw "The Icarus jump after '$Origin' must target a later instruction before the final selected check."
            }
            $pending.Push($Region.labels[$label])
            if (!$conditional) { continue }
        } elseif ($op -cmatch '^%event\s+(E_\w+);$') {
            $null = $Markers.Add($Matches[1])
        } elseif ($op -cnotmatch '^%(?:load|store|pushi|addi|subi|add|sub|concat|wait|delay)(?:/|\s|;)' -and
            $op -cnotmatch '^%(?:(?:cmp|cmpi)/\w+(?:\s+[^;]+)?|flag_(?:get|set)/vec4\s+\d+);$' -and
            $op -cnotmatch '^%(?:and|nor/r);$' -and
            $op -cnotmatch '^%split/vec4\s+[1-9]\d*;$') {
            throw "icarusAssertion cannot prove an Icarus path after '$Origin': unsupported instruction '$op'."
        }
        if ($op -cmatch '^%store(?:/\w+)*\s+(v\w+),' -and $Matches[1] -cin $DrivePins) {
            throw "A selected input is stored again on the Icarus path after '$Origin'."
        }
        $pending.Push($offset+1)
    }
    return $following
}

function Get-RtlIcarusAssertionSuccessors([string]$Program, $Drive, $Checks, $EntryCounts, [string[]]$DrivePins, $Markers) {
    $firstLine = $Drive.lastInstruction + 1
    $lastLine = $Checks[-1].line
    $ops = [Collections.Generic.List[string]]::new()
    $labels = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    $localEntries = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    $points = [Collections.Generic.Dictionary[int,object]]::new()
    $comparisonBody = [Collections.Generic.HashSet[int]]::new()
    foreach ($check in $Checks) {
        $points.Add($check.line-$firstLine,$check)
        for ($bodyLine = $check.line + 1; $bodyLine -le $check.lastInstruction; $bodyLine++) {
            $null = $comparisonBody.Add($bodyLine-$firstLine)
        }
    }
    $line = 0
    foreach ($raw in [IO.File]::ReadLines($Program)) {
        $line++
        if ($line -lt $firstLine) { continue }
        if ($line -gt $lastLine) { break }
        $op = $raw.Trim()
        if ($op -cmatch '^(?:(?:[A-Za-z_][\w.]*\s+)?\.scope\b|\.thread\b|%end;)') {
            throw 'The selected Icarus drive and assertions must belong to the same compiled routine.'
        }
        if ($op -cmatch '^([A-Za-z_][\w.]*)\s*;$') { $labels.Add($Matches[1],$ops.Count) }
        if ($op -cmatch '^(?:%(?:jmp|fork|callf)(?:/\w+)*|\.thread)\s+([A-Za-z_][\w.]*)\s*[,;]') {
            $localEntries[$Matches[1]] = $localEntries[$Matches[1]] + 1
        }
        $ops.Add($op)
    }
    foreach ($label in $labels.Keys) {
        if ($EntryCounts[$label] -ne $localEntries[$label]) {
            throw 'An Icarus jump or routine can enter the assertion path after the selected input drive.'
        }
    }
    $region = @{ops=$ops;points=$points;labels=$labels;comparisonBody=$comparisonBody}
    $successors = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $start = 0
    $previous = '@drive'
    $origin = $Drive.anchor
    $reached = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($check in $Checks) {
        $next = @(Get-RtlIcarusFollowingChecks $region $start $origin $DrivePins $Markers)
        $successors[$previous] = @($Checks | Where-Object { $_.id -cin $next } | ForEach-Object { $_.id })
        foreach ($id in $next) { $null = $reached.Add($id) }
        if (!$reached.Contains($check.id)) { throw "The selected Icarus check '$($check.anchor)' is unreachable after the original drive." }
        if ($check.line -lt $lastLine) {
            $resume = $check.passLabel
            if (!$resume -or !$labels.ContainsKey($resume) -or $EntryCounts[$resume] -ne 1 -or
                $labels[$resume] -le ($check.lastInstruction-$firstLine)) {
                throw "icarusAssertion cannot bind a unique success branch after '$($check.anchor)'."
            }
            $start = $labels[$resume]
            $previous = $check.id
            $origin = $check.anchor
        }
    }
    $successors[$Checks[-1].id] = @()
    return $successors
}

function Test-RtlIcarusLiteralPadding($Operand, [int]$OutputWidth) {
    # VVP uses separate value and unknown masks. Signed padding must repeat both
    # bits of the sign symbol to preserve X and Z in case-inequality comparisons.
    $extensionMask = ([bigint]1 -shl ($Operand.paddingWidth - $OutputWidth)) - 1
    foreach ($field in 'value','unknown') {
        $bits = [bigint]0
        foreach ($part in $Operand.parts) {
            $mask = ([bigint]1 -shl $part.width) - 1
            $bits = ($bits -shl $part.width) -bor ($part[$field] -band $mask)
        }
        $extension = if ($Operand.signedPadding -and (($bits -shr ($OutputWidth-1)) -band 1)) { $extensionMask } else { 0 }
        if (($bits -shr $OutputWidth) -ne $extension) { return $false }
    }
    return $true
}

function Read-RtlIcarusAssertionCondition($Instructions, $EntryCounts) {
    if ($Instructions.Count -lt 3 -or $Instructions[-1] -cnotmatch '^%jmp/0xz\s+([A-Za-z_][\w.]*),\s*6;$') { return }
    $passLabel = $Matches[1]
    $end = $Instructions.Count - 1
    $index = 0
    $comparisons = [Collections.Generic.List[object]]::new()
    $branches = [Collections.Generic.Stack[object]]::new()
    $savedFlags = [Collections.Generic.HashSet[int]]::new()
    # A successful disjunction of case mismatches evaluates every leaf.
    # Each short circuit must jump over exactly its right operand and restore.
    while ($index -lt $end) {
        $start = $index
        while ($index -lt $end -and $Instructions[$index] -cnotmatch '^%cmp(?:i)?/') { $index++ }
        if ($index -eq $end) { return }
        $comparison = Read-RtlVvpComparison $Instructions[$start..$index]
        if (!$comparison) { return }
        $comparisons.Add($comparison)
        $index++
        while ($index -lt $end -and $Instructions[$index] -cmatch '^%flag_or 6,\s*(\d+);$') {
            $flag = [int]$Matches[1]
            if (!$branches.Count -or $index+1 -ge $end) { return }
            $branch = $branches.Pop()
            $labelPattern = '^' + [regex]::Escape($branch.label) + '\s*;$'
            if ($branch.flag -ne $flag -or $Instructions[$index+1] -cnotmatch $labelPattern) { return }
            $null = $savedFlags.Remove($flag)
            $index += 2
        }
        if ($index -eq $end) { break }
        if ($index+1 -ge $end -or $Instructions[$index] -cnotmatch '^%jmp/1\s+([A-Za-z_][\w.]*),\s*6;$') { return }
        $label = $Matches[1]
        if ($label -ceq $passLabel -or $EntryCounts[$label] -ne 1 -or
            $Instructions[$index+1] -cnotmatch '^%flag_mov (\d+),\s*6;$') { return }
        $flag = [int]$Matches[1]
        if ($flag -lt 8 -or !$savedFlags.Add($flag)) { return }
        $branches.Push(@{label=$label;flag=$flag})
        $index += 2
    }
    if ($branches.Count) { return }
    return @{passLabel=$passLabel;comparisons=$comparisons.ToArray()}
}

function Get-RtlIcarusExpectedOperand($Operand, $PinWidths, [string]$Anchor) {
    $outputWidth = 0
    foreach ($pin in $Operand.actual) {
        if (!$PinWidths[$pin]) { throw "The compiled output operand at $Anchor has no resolved width." }
        $outputWidth += $PinWidths[$pin]
    }
    $expectedWidth = 0
    $hasVariable = $false
    foreach ($part in $Operand.parts) {
        if ($part.variable) {
            if (!$PinWidths[$part.variable]) { throw "The compiled expected operand at $Anchor has no resolved width." }
            $hasVariable = $true
            $expectedWidth += $PinWidths[$part.variable]
        } else { $expectedWidth += $part.width }
    }
    $read = $Operand.instructions
    $comparisonWidth = $outputWidth
    if ($Operand.paddingWidth) {
        $comparisonWidth = $Operand.paddingWidth
        if (!$outputWidth -or $comparisonWidth -le $outputWidth -or $expectedWidth -ne $comparisonWidth -or
            $hasVariable -or !(Test-RtlIcarusLiteralPadding $Operand $outputWidth)) {
            throw "The operand at $Anchor does not preserve the original comparison when projected to the configured output width."
        }
        $read += "%pad/u $outputWidth;"
    }
    if (!$outputWidth -or $expectedWidth -ne $comparisonWidth) {
        throw "The expected operand at $Anchor does not match the compiled comparison width."
    }
    return @{instructions=$read;width=$outputWidth}
}

function New-RtlIcarusAssertionProgram($Plan, $Locations, [string]$Directory) {
    $original = Join-Path $Directory 'simulation.vvp'
    $replay = Join-Path $Directory 'simulation.sourced.vvp'
    $files = [Collections.Generic.List[string]]::new()
    $fileTable = $false
    foreach ($raw in [IO.File]::ReadLines($original)) {
        if ($fileTable -and $raw -cmatch '^\s*"([^"]+)";\s*$') { $files.Add(($Matches[1].Replace('\','/') -creplace '^\./','')) }
        elseif ($raw.StartsWith(':file_names ',[StringComparison]::Ordinal)) { $fileTable = $true }
    }
    $probeIndex = $files.IndexOf('../probe.sv')
    if ($probeIndex -lt 0) { throw 'The Icarus replay lacks the generated probe source map.' }
    $anchors = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($id in $Plan.sites.PSBase.Keys) {
        if (!$anchors.TryAdd($Locations[$id].Replace('\','/'),$id)) {
            throw 'icarusAssertion needs a distinct source location for the drive and each original check.'
        }
    }
    $sections = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $registrations = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $widths = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    $entryCounts = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    $emitters = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $section = $null
    $lastFile = -1
    $line = 0
    foreach ($raw in [IO.File]::ReadLines($original)) {
        $line++
        $op = $raw.Trim()
        if (!$op -or $op.StartsWith('#') -or $op.StartsWith(';')) { continue }
        if ($op -cmatch '^%file_line (\d+) (\d+) "([^"]+)";$') {
            $lastFile = [int]$Matches[1]
            $source = "$($files[$lastFile]):$($Matches[2])"
            $section = $null
            if ($anchors.ContainsKey($source)) {
                $id = $anchors[$source]
                $kind = if ($id -ceq '@drive') { 'Blocking assignment.' } else { 'If statement.' }
                if ($Matches[3] -ceq $kind) {
                    $section = @{id=$id; anchor=$source; line=$line; instructions=[Collections.Generic.List[string]]::new();
                        skipLabels=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)}
                    if (!$sections.TryAdd($id,$section)) { throw "The Icarus source anchor '$source' compiled to multiple sites." }
                }
            }
            continue
        }
        if ($lastFile -eq $probeIndex -and
            $op -cmatch '^%vpi_call(?:/\w+)? \d+ \d+ "\$rtlcheck_trace_site", "([^"|]+)\|([^"]+)", (E_\w+),\s*(.+)$' -and
            $Matches[1] -ceq $Plan.marker) {
            $id = $Matches[2]
            $keys = @($Plan.sites[$id].lanes[0].signals.Keys)
            $argsForSite = $Matches[4] -split ',\s*'
            $operands = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
            for ($pin = 0; $pin -lt $keys.Count; $pin++) { $operands.Add($keys[$pin],$argsForSite[3 + $pin]) }
            $registrations.Add($id,@{event=$Matches[3];signals=$operands})
        }
        if ($op -cmatch '^(v\w+)\s+\.(?:net|var)(?:/\w+)*\s+"[^"]+",\s*(-?\d+)\s+(-?\d+)[,;]') {
            $widths[$Matches[1]] = [Math]::Abs([int]$Matches[2] - [int]$Matches[3]) + 1
        }
        if (!$Plan.seedValues.Count -and $op -cmatch '^%vpi_(?:func|call)(?:/\w+)?\s+.+ "\$(?:random|urandom|urandom_range|dist_\w+|srandom)"') {
            throw 'The compiled testbench calls an HDL random function. Declare its original seed arguments in icarusAssertion.randomSeeds.'
        }
        if ($op -cmatch '^%event(?:/\w+)?\s+(E_\w+)[,;]') { $null = $emitters.Add($Matches[1]) }
        if ($op -cmatch '^(?:%(?:jmp|fork|callf)(?:/\w+)*|\.thread)\s+([A-Za-z_][\w.]*)\s*[,;]') {
            $entryCounts[$Matches[1]] = $entryCounts[$Matches[1]] + 1
        }
        if ($section) {
            $internalLabel = $op -cmatch '^([A-Za-z_][\w.]*)\s*;$' -and $section.skipLabels.Remove($Matches[1])
            if ($op.StartsWith('%') -or $internalLabel) {
                if ($section.id -cne '@drive' -and $op -cmatch '^%jmp/1\s+([A-Za-z_][\w.]*),\s*6;$') {
                    $null = $section.skipLabels.Add($Matches[1])
                }
                $section.instructions.Add($op)
                $section.lastInstruction = $line
            } else { $section = $null }
        }
        $lastFile = -1
    }
    if ($sections.Count -ne $anchors.Count) {
        throw 'Icarus did not compile the original drive assignment and all selected If statements.'
    }
    $drive = $Plan.sites['@drive']
    $drivePoint = $sections['@drive']
    $checks = @($sections.Values | Where-Object { $_.id -cne '@drive' } | Sort-Object line)
    if ($drivePoint.line -ge $checks[0].line) {
        throw 'icarusAssertion needs the original drive before all selected comparisons in their compiled routine.'
    }
    $events = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($id in $Plan.sites.PSBase.Keys) {
        $probe = $registrations[$id]
        if (!$probe -or $emitters.Contains($probe.event) -or !$events.Add($probe.event)) {
            throw 'The Icarus probes must have separate private drive and assertion events.'
        }
    }
    $driveProbe = $registrations['@drive']
    $drivePins = @($drive.signals | ForEach-Object { $driveProbe.signals[$_] })
    $driveInstructions = $drivePoint.instructions
    if (!$driveInstructions.Count -or $driveInstructions[-1] -cnotmatch '^%store/vec4 (v\w+), 0, (\d+);$' -or
        $Matches[1] -cnotin $drivePins -or $Matches[2] -ne $widths[$Matches[1]]) {
        throw "icarusAssertion drive anchor $($drivePoint.anchor) must end in an original full-width blocking store to a selected input."
    }
    $drive.assignmentLocation = $drivePoint.anchor
    $drive.triggerLocation = $drivePoint.anchor
    $insertions = [Collections.Generic.Dictionary[int,string[]]]::new()
    $evidence = @(foreach ($point in $checks) {
        $check = $Plan.sites[$point.id]
        $checkProbe = $registrations[$point.id]
        $actual = @($check.signals | ForEach-Object { $checkProbe.signals[$_] })
        $condition = Read-RtlIcarusAssertionCondition $point.instructions $entryCounts
        $bound = if ($condition) { @($condition.comparisons | ForEach-Object { $_.actual }) }
        $latch = $checkProbe.signals[$check.expectedSignal]
        if (!$condition -or ($bound -join ',') -cne ($actual -join ',')) {
            throw "icarusAssertion must bind a direct full-width !== comparison or disjunction at $($point.anchor), in the configured output order."
        }
        $read = [Collections.Generic.List[string]]::new()
        $sum = 0
        foreach ($comparison in $condition.comparisons) {
            $operand = Get-RtlIcarusExpectedOperand $comparison $widths $point.anchor
            $read.AddRange([string[]]$operand.instructions)
            if ($sum) { $read.Add('%concat/vec4;') }
            $sum += $operand.width
        }
        if ($widths[$latch] -ne $sum) {
            throw "The compiled comparison width at $($point.anchor) differs from the captured outputs."
        }
        $point.passLabel = $condition.passLabel
        $check.assertionLocation = $point.anchor
        $check.triggerLocation = $point.anchor
        $read.Add("%store/vec4 $latch, 0, $sum;")
        $read.Add("%event $($checkProbe.event);")
        $insertions.Add($point.line, [string[]]@($read | ForEach-Object { "    $_" }))
        [ordered]@{id=$point.id; assertionLocation=$point.anchor; expectedWidth=$sum}
    })
    $markers = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $successors = Get-RtlIcarusAssertionSuccessors $original $drivePoint $checks $entryCounts $drivePins $markers
    if ($markers.Count) { Confirm-RtlIcarusTraceMarkers $original $markers }
    $Plan.sourceAssertionSuccessors = $successors
    $writer = [IO.StreamWriter]::new($replay, $false, [Text.UTF8Encoding]::new($false))
    $writer.NewLine = "`n"
    try {
        $line = 0
        foreach ($raw in [IO.File]::ReadLines($original)) {
            $line++
            if ($insertions.ContainsKey($line)) {
                foreach ($op in $insertions[$line]) { $writer.WriteLine($op) }
            }
            $writer.WriteLine($raw)
            if ($line -eq $drivePoint.lastInstruction) { $writer.WriteLine("    %event $($driveProbe.event);") }
        }
    } finally { $writer.Dispose() }
    $program = [ordered]@{originalPath=$original; originalSha256=(Get-FileHash -LiteralPath $original).Hash;
        replayPath=$replay; replaySha256=(Get-FileHash -LiteralPath $replay).Hash;
        driveLocation=$drivePoint.anchor; binding='icarus_compiled_assertion'}
    if ($evidence.Count -eq 1) {
        $program.assertionLocation = $evidence[0].assertionLocation
        $program.expectedWidth = $evidence[0].expectedWidth
    } else { $program.checks = $evidence }
    foreach ($id in $successors.Keys) {
        if ($successors[$id].Count -gt 1) { $program.checkSuccessors = $successors; break }
    }
    return $program
}

function Add-RtlCompiledAssertionSample($State, $Trace, $Site, $Sample, $Record) {
    $Sample.site = $Record.site
    if ($Site.compiledRole -ceq 'drive') {
        if ($State.pending) { throw "Overlapping compiled input drives at tick $($Record.tick) before the next assertion." }
        $Sample.actual = $Record.values
        if (!$Trace.drivesByTick.ContainsKey($Record.tick)) {
            $Trace.drivesByTick[$Record.tick] = [Collections.Generic.List[object]]::new()
        }
        $Trace.drivesByTick[$Record.tick].Add($Sample)
        $Trace.driveSamples.Add($Sample)
        $Record.sampleSource = $Site['binding'] ?? 'native_compiled_assignment'
        $State.pending = $Sample
        $State.next = $State.successors['@drive']
        $State.lastTick = $Record.tick
        return
    }
    $drive = $State.pending
    if (!$drive -or $drive.sampleTick -gt $Record.tick) { throw "Compiled assertion '$($Record.site)' at tick $($Record.tick) has no preceding input drive." }
    if ($Record.site -cnotin $State.next -or $State.lastTick -gt $Record.tick) {
        $locations = $State.next -join "' or '"
        throw "Unexpected original assertion '$($Record.site)' for drive #$($drive.eventRecord.sequence). Expected '$locations' at or after tick $($State.lastTick)."
    }
    $compared = Get-RtlWaveformComparedValues $Site.signals $Record.values $Record.values[$Site.expectedSignal] "Compiled assertion '$($Record.site)'"
    $Sample.scene = "$($Record.site) #$($drive.eventRecord.sequence)"
    $Sample.driveTick = $drive.sampleTick
    $Sample.compiledDriveSequence = $drive.eventRecord.sequence
    $Sample.actual = $compared.actual
    $Sample.expected = $compared.expected
    $Record.sampleSource = $Site['binding'] ?? 'native_compiled_assertion'
    $Record.expectedValues = $compared.expected
    $State.samples.Add($Sample)
    $State.lastTick = $Record.tick
    $State.next = $State.successors[$Record.site]
    if (!$State.next.Count) { $State.pending = $null }
}
