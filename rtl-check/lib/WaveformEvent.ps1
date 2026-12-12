function Read-RtlWaveformSampleEvent($Spec, [string]$Id, [string]$Top, [string[]]$Selected, [switch]$Compiled) {
    $drive = $Id -ceq '@drive'
    $label = if ($drive) { 'vcdDriveEvent' } else { "Check '$Id' vcdSampleEvent" }
    $keys = if ($drive) { @('file','anchor','sources','trigger','signals','slots') }
        else { @('trigger','signals','slots','driveSequenceSignal','driveCaptureEdge','terminalSample') }
    if ($Compiled) { $keys = if ($drive) { @('file','anchor','signals','slots') } else { @('signals','slots') } }
    if ($Spec -isnot [System.Collections.IDictionary] -or
        ($Spec.Keys | Where-Object { $_ -cnotin $keys }) -or
        (!$Compiled -and ($Spec['trigger'] -isnot [string] -or -not $Spec.trigger.StartsWith("$Top.", [StringComparison]::Ordinal) -or
        $Spec.trigger -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*(?:\.[A-Za-z_][A-Za-z0-9_$]*)+\z')) -or
        $Spec['signals'] -isnot [array] -or -not $Spec.signals.Count) {
        throw "$label requires a public testbench trigger and selected signals."
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in $Spec.signals) {
        if ($name -isnot [string] -or $name -cnotin $Selected -or -not $seen.Add($name)) {
            throw "$label.signals must list each selected signal at most once."
        }
    }
    $slots = if ($Spec.Contains('slots')) { $Spec['slots'] } else { 1 }
    if (($slots -isnot [int] -and $slots -isnot [long]) -or $slots -lt 1 -or $slots -gt [int]::MaxValue) {
        throw "$label.slots must be a positive integer."
    }
    $capture = @($Spec.signals)
    $tag = $Spec['driveSequenceSignal']
    if ($Spec.Contains('driveSequenceSignal')) {
        if ($tag -isnot [string] -or $tag -cnotin $Selected) { throw "$label.driveSequenceSignal must name a selected signal." }
        if ($tag -cnotin $capture) { $capture += $tag }
    }
    $terminal = $Spec['terminalSample']
    if ($Spec.Contains('terminalSample')) {
        if ($terminal -isnot [System.Collections.IDictionary] -or $terminal.Count -ne 2 -or
            $terminal['expectedSignal'] -isnot [string] -or !$terminal.expectedSignal.StartsWith("$Top.",[StringComparison]::Ordinal) -or
            $terminal['driveTickSignal'] -isnot [string]) {
            throw "$label.terminalSample requires expectedSignal and driveTickSignal. The expected signal must belong to the public testbench."
        }
        foreach ($name in @($terminal.expectedSignal,$terminal.driveTickSignal)) {
            if ($name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*(?:\.[A-Za-z_][A-Za-z0-9_$]*)+\z' -or $name -cin $capture) {
                throw "$label.terminalSample requires distinct packed signals apart from the captured outputs and drive sequence."
            }
            $capture += $name
        }
    }
    if ($Spec.Contains('driveCaptureEdge')) {
        $edge = $Spec['driveCaptureEdge']
        if ($edge -isnot [System.Collections.IDictionary] -or ($edge.Keys | Where-Object { $_ -cnotin @('signal','edge','file','anchor','async','slots') }) -or
            $edge['signal'] -isnot [string] -or $edge['signal'] -cnotin $Selected -or $edge['edge'] -cnotin @('posedge','negedge') -or
            -not $edge.Contains('file') -or -not $edge.Contains('anchor')) {
            throw "$label.driveCaptureEdge requires an original clocked RTL process and a selected clock."
        }
        if ($edge.Contains('async')) {
            $other = $edge['async']
            if ($other -isnot [System.Collections.IDictionary] -or $other.Count -ne 2 -or $other['signal'] -isnot [string] -or
                $other['signal'] -cnotin $Selected -or $other['signal'] -ceq $edge.signal -or $other['edge'] -cnotin @('posedge','negedge')) {
                throw "$label.driveCaptureEdge.async requires a distinct selected scalar input and its active edge."
            }
        }
        if ($edge.Contains('slots') -and (-not $edge.Contains('async') -or ($edge.slots -isnot [int] -and $edge.slots -isnot [long]) -or
            $edge.slots -lt 1 -or $edge.slots -gt [int]::MaxValue)) { throw "$label.driveCaptureEdge.slots requires a positive integer and async." }
    }
    # Every native VCD variable requires at least this many header bytes, even with a one-byte name.
    if ([long]$slots * ($capture.Count + 1 + [int]$Spec.Contains('sources') + [int]($Compiled -and !$drive)) * 20 -gt 32MB) { throw "$label event lanes exceed the 32 MiB VCD capture limit." }
    return [ordered]@{ trigger = $Spec['trigger']; signals = [string[]]$Spec.signals; capture = [string[]]$capture
        driveSequenceSignal = $tag; driveCaptureEdge = $Spec['driveCaptureEdge']; terminalSample = $terminal; slots = [int]$slots }
}

function New-RtlWaveformEventProbe($Events, [string]$Probe, [switch]$ModelSim) {
    $lines = [Collections.Generic.List[string]]::new()
    $dump = [Collections.Generic.List[string]]::new()
    $view = [Collections.Generic.List[string]]::new()
    $sites = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $marker = "RTL_SAMPLE_$Probe"
    $initialCount = if ($ModelSim) { ' = 0' } else { '' }
    foreach ($id in $Events.Keys) {
        $event = $Events[$id]
        $prefix = "s$($sites.Count)_$($id -creplace '[^A-Za-z0-9_]','_')"
        $count = "n_$prefix"
        $capture = @($event.capture)
        $expectedSignal = $null
        if ($event['compiledRole']) {
            if (!$ModelSim) { $lines.Add("event $($event.trigger.Substring($Probe.Length + 1));") }
            if ($event.compiledRole -ceq 'assertion') {
                $expectedName = "expected_$prefix"
                $expectedHigh = (($event.signals | ForEach-Object { '$bits(' + $_ + ')' }) -join '+') + '-1'
                $lines.Add("reg [${expectedHigh}:0] $expectedName;")
                $expectedSignal = "$Probe.$expectedName"
                $capture += $expectedSignal
                $dump.Add($expectedSignal)
            }
        }
        if ($event['terminalSample']) {
            $dump.Add($event.terminalSample.expectedSignal)
            $dump.Add($event.terminalSample.driveTickSignal)
        }
        if ($event['sources']) {
            $origin = "$Probe.drive_origin"
            $lines.Add('reg [31:0] drive_origin;')
            $dump.Add($origin)
            $capture += $origin
        }
        if ($event['captureFor'] -and !$ModelSim) { $lines.Add("event $($event.trigger.Substring($Probe.Length + 1));") }
        $causeCounters = $null
        if ($event['captureFor'] -and $event.clock['async']) {
            $causeCounters = @(foreach ($role in @('clock','async')) {
                $counter = "edges_${prefix}_$role"
                $lines.Add("reg [63:0] $counter;")
                $dump.Add("$Probe.$counter")
                "$Probe.$counter"
            })
            $capture += $causeCounters
            $history = "$Probe.history_$prefix"
            $lines.Add("reg [63:0] history_$prefix;")
            $dump.Add($history)
            $capture += $history
            if (!$ModelSim) {
                $arm = "wait_$prefix"
                $lines.Add("event $arm;")
                $arguments = @(foreach ($n in 0,1) {
                    $inputEdge = if ($n) { $event.clock.async } else { $event.clock }
                    $inputEdge.signal
                    if ($inputEdge.edge -ceq 'posedge') { 1 } else { 2 }
                    $causeCounters[$n]
                })
                $lines.Add(('initial $rtlcheck_trace_wait("{0}_CAUSE|{1}", {2}, {3}, {4}, {5});' -f $marker,$id,$arm,$event.trigger,($arguments -join ', '),$history))
            }
        }
        $lines.Add("reg [63:0] $count$initialCount;")
        if ($event.trigger) { $dump.Add($event.trigger) }
        $dump.Add("$Probe.$count")
        $view.Add("$Probe.$count")
        $lanes = @(for ($i = 1; $i -le $event.slots; $i++) {
            $lane = "$($prefix)_$i"
            $seq = "n_$lane"
            $lines.Add("reg [63:0] $seq$initialCount;")
            $dump.Add("$Probe.$seq")
            $view.Add("$Probe.$seq")
            $signals = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            foreach ($source in $capture) {
                $leaf = $source.Substring($source.LastIndexOf('.') + 1)
                $held = "held_$($lane)_$($signals.Count)_$leaf"
                # A direct packed declaration uses the elaborated signal width, including DUT parameter overrides.
                if ($source.StartsWith("$Probe.",[StringComparison]::Ordinal)) {
                    # These generated registers have fixed widths. A hierarchical
                    # self-reference in $bits can be unresolved during Icarus elaboration.
                    $high = if ($source -ceq $expectedSignal) { $expectedHigh } elseif ($source -ceq "$Probe.drive_origin") { 31 } else { 63 }
                    $lines.Add("reg [${high}:0] $held;")
                } else { $lines.Add("reg [`$bits($source)-1:0] $held;") }
                $signals[$source] = "$Probe.$held"
                $dump.Add("$Probe.$held")
                $view.Add("$Probe.$held")
            }
            [ordered]@{ slot = $i; sequenceSignal = "$Probe.$seq"; signals = $signals }
        })
        if (!$ModelSim) {
            $taskArguments = [Collections.Generic.List[string]]::new()
            $taskArguments.Add(('"{0}|{1}"' -f $marker,$id))
            $taskArguments.AddRange([string[]]@($event.trigger, $count, $capture.Count, $event.slots))
            $taskArguments.AddRange([string[]]$capture)
            foreach ($lane in $lanes) {
                $taskArguments.Add($lane.sequenceSignal)
                foreach ($heldSignal in $lane.signals.Values) { $taskArguments.Add($heldSignal) }
            }
            $lines.Add(('initial $rtlcheck_trace_site({0});' -f ($taskArguments -join ', ')))
        }
        $sites[$id] = [ordered]@{ trigger = $event.trigger; signals = $event.signals; slots = $event.slots
            counterSignal = "$Probe.$count"; lanes = $lanes; sampleCount = 0; maxAtOneTick = 0 }
        if ($event['driveSequenceSignal']) { $sites[$id].driveSequenceSignal = $event.driveSequenceSignal }
        if ($event['sources']) { $sites[$id].sources = $event.sources; $sites[$id].originSignal = $origin }
        if ($event['driveCaptureEdge']) { $sites[$id].driveCaptureEdge = $event.driveCaptureEdge }
        if ($event['terminalSample']) { $sites[$id].terminalSample = $event.terminalSample }
        if ($event['compiledRole']) { $sites[$id].compiledRole = $event.compiledRole }
        if ($expectedSignal) { $sites[$id].expectedSignal = $expectedSignal }
        if ($event['captureFor']) { $sites[$id].captureFor = $event.captureFor; $sites[$id].clock = $event.clock }
        if ($causeCounters) { $sites[$id].causeCounters = $causeCounters; $sites[$id].causeHistory = $history }
    }
    return @{ marker = $marker; sites = $sites; lines = $lines; dump = $dump; view = $view
        compiledAssertions = [bool]($sites.Values | Where-Object { $_['compiledRole'] })
        hasTerminalSample = [bool]($sites.Values | Where-Object { $_['terminalSample'] }) }
}

function Build-RtlWaveformEventModule([string]$Compiler, [string]$Replay, [int]$TimeoutSeconds) {
    $builderName = if ($IsWindows) { 'iverilog-vpi.exe' } else { 'iverilog-vpi' }
    $builder = Join-Path (Split-Path -Parent $Compiler) $builderName
    if (-not [IO.File]::Exists($builder)) { $builder = Find-RtlExecutable $builderName }
    $directory = [IO.Directory]::CreateDirectory((Join-Path $Replay 'event-probe')).FullName
    [IO.File]::Copy((Join-Path $PSScriptRoot 'rtl_event.c'), (Join-Path $directory 'rtl_event.c'))
    $path = New-RtlToolPath $directory
    try {
        $build = Invoke-RtlProcess $builder @('rtl_event.c') $path.execution (Join-Path $directory 'build') $TimeoutSeconds
        Restore-RtlReportedToolPath $build $path
        return $build
    } finally { Remove-RtlToolPath $path }
}

function Read-RtlVvpComparison([string[]]$Instructions) {
    if ($Instructions.Count -lt 2) { return }
    $reads = @($Instructions[0..($Instructions.Count-2)])
    if ($Instructions[-1] -cmatch '^%cmpi/ne (\d+,\s*\d+,\s*\d+);$') {
        $reads += "%pushi/vec4 $($Matches[1]);"
    } elseif ($Instructions[-1] -cne '%cmp/ne;') { return }

    $vectors = [Collections.Generic.Stack[object]]::new()
    for ($index = 0; $index -lt $reads.Count; $index++) {
        $op = $reads[$index]
        if ($op -cmatch '^%concat/vec4;') {
            if ($vectors.Count -lt 2) { return }
            $lower = $vectors.Pop()
            $upper = $vectors.Peek()
            if ($lower.paddingWidth -or $upper.paddingWidth) { return }
            $upper.parts.AddRange($lower.parts)
            continue
        }
        if ($op -cmatch '^%pad/([us]) ([1-9]\d*);$') {
            if (!$vectors.Count -or $vectors.Peek().paddingWidth) { return }
            $vector = $vectors.Peek()
            $vector.signedPadding = $Matches[1] -ceq 's'
            $vector.paddingWidth = [int]$Matches[2]
            continue
        }
        $append = $false
        if ($op -cmatch '^%load/vec4 (v\w+);$') {
            $part = @{variable=$Matches[1]}
        } elseif ($op -cmatch '^%(pushi|concati)/vec4 (\d+),\s*(\d+),\s*([1-9]\d*);$') {
            $append = $Matches[1] -ceq 'concati'
            $part = @{variable=$null;value=[bigint]$Matches[2];unknown=[bigint]$Matches[3];width=[int]$Matches[4]}
        } else { return }
        if (!$append) {
            $vectors.Push(@{start=$index;parts=[Collections.Generic.List[object]]::new();paddingWidth=0;signedPadding=$false})
        }
        if (!$vectors.Count -or $vectors.Peek().paddingWidth) { return }
        $vectors.Peek().parts.Add($part)
    }
    if ($vectors.Count -ne 2) { return }
    $expected = $vectors.Pop()
    $actual = $vectors.Pop()
    if ($expected.paddingWidth -or ($actual.parts | Where-Object { !$_.variable })) { return }
    $actualPins = @($actual.parts | ForEach-Object { $_.variable })
    if ($expected.parts | Where-Object { $_.variable -and $_.variable -cin $actualPins }) { return }
    return @{actual=$actualPins;parts=$expected.parts.ToArray();instructions=$reads[$expected.start..($reads.Count-1)];
        paddingWidth=$actual.paddingWidth;signedPadding=$actual.signedPadding}
}

function Confirm-RtlTerminalSampleOperands($Site, [string[]]$Operands, $Instructions, [string]$Anchor) {
    $expected = $Site.terminalSample.expectedSignal
    $sources = @($Site.lanes[0].signals.Keys)
    $position = [Array]::IndexOf($sources, $expected)
    $actual = if ($Operands.Count -ge $sources.Count + 3) { @(foreach ($pin in $Site.signals) { $Operands[3 + [Array]::IndexOf($sources, $pin)] }) }
    $binding = if ($Instructions -and $Instructions.Count -ge 3 -and $Instructions[-1] -cmatch '^%jmp/0xz\s+[^,]+,\s*6;$') {
        Read-RtlVvpComparison $Instructions[0..($Instructions.Count-2)]
    }
    if ($position -lt 0 -or !$binding -or $binding.paddingWidth -or $binding.parts.Count -ne 1 -or
        ($binding.actual -join ',') -cne ($actual -join ',') -or $binding.parts[0].variable -cne $Operands[3 + $position]) {
        throw "terminalSample.expectedSignal '$expected' must be the right operand of the original four-state comparison at $Anchor, with the captured signals in declaration order."
    }
}

function Confirm-RtlWaveformEventBindings($Plan, $Locations, [string]$Program) {
    # Use the actual event operand linked into the generated VPI registration. This also
    # distinguishes names shadowed by other tasks or module instances.
    $files = [Collections.Generic.List[string]]::new()
    $table = $false
    foreach ($line in [IO.File]::ReadLines($Program)) {
        if ($table) {
            if ($line -cmatch '^\s*"([^"]+)";\s*$') { $files.Add(($Matches[1].Replace('\','/') -creplace '^\./','')) }
        } elseif ($line.StartsWith(':file_names ', [StringComparison]::Ordinal)) { $table = $true }
    }
    $probeIndex = $files.IndexOf('../probe.sv')
    if ($probeIndex -lt 0) { throw 'Cannot bind assertion events: the Icarus replay has no source map for its native probe.' }
    $registrations = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $emitters = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $driveOperands = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $terminalOperands = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $terminalAnchors = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($id in $Plan.sites.Keys) {
        if ($Plan.sites[$id]['terminalSample']) { $null = $terminalAnchors.Add($Locations[$id].Replace('\','/')) }
    }
    $comparison = $null
    $bindDrive = $Plan.sites.Contains('@drive')
    $assignment = $null
    $precedingTrigger = $null
    $lastMarker = $null
    $pending = $null
    foreach ($line in [IO.File]::ReadLines($Program)) {
        $op = $line.Trim()
        if (-not $op -or $op.StartsWith('#')) { continue }
        $marker = $null
        if ($op.StartsWith('%file_line ') -and $op -cmatch '^%file_line (\d+) (\d+) "([^"]+)";$') {
            $file = [int]$Matches[1]
            if ($file -ge $files.Count) { throw 'Invalid Icarus file index in the assertion source map.' }
            $number = [int]$Matches[2]
            $marker = @{ file = $file; line = $number; kind = $Matches[3]; location = "$($files[$file]):$number" }
        }
        if ($bindDrive) {
            if ($marker) {
                if ($marker.kind -ceq 'Event trigger statement.') { $marker.assignment = $assignment }
                $assignment = if ($marker.kind -ceq 'Blocking assignment.' -and $Locations['@drive'] -and $marker.location -ceq $Locations['@drive'].Replace('\','/')) {
                    @{ location = $marker.location; file = $marker.file; destinations = [Collections.Generic.List[string]]::new() }
                }
            } elseif ($assignment) {
                if ($op -cmatch '^%store/vec4\s+([^,\s]+),') { $assignment.destinations.Add($Matches[1]) }
                elseif (-not $op.StartsWith('%') -or $op -cmatch '^%(?:jmp|delay|wait|fork|join|end|disable|event|vpi_call)') { $assignment = $null }
            }
        }
        # A branch label, delay or other instruction between the trigger and the
        # assertion breaks the direct control-flow relationship.
        if ($null -ne $comparison) {
            if ($marker) { $comparison = $null }
            elseif (!$op.StartsWith(';')) { $comparison.Add($op) }
        }
        if ($pending) {
            $pending.next = $marker
            if ($marker -and $terminalAnchors.Contains($marker.location)) {
                $comparison = [Collections.Generic.List[string]]::new()
                $pending.comparison = $comparison
            }
            $pending = $null
        }
        if ($lastMarker -and $lastMarker.file -eq $probeIndex -and
            $op -cmatch '^%vpi_call(?:/\w+)? \d+ \d+ "\$rtlcheck_trace_site", "([^"|]+)\|([^"]+)", (E_[^,\s]+),\s*(.+)$' -and
            $Matches[1] -ceq $Plan.marker) {
            $registrations.Add($Matches[2], $Matches[3])
            if ($Plan.sites[$Matches[2]]['terminalSample']) { $terminalOperands.Add($Matches[2], ($Matches[4] -split ',\s*')) }
            if ($Matches[2] -ceq '@drive') {
                # After counter, signal count and slot count, VVP lists the input handles in registration order.
                $argsForSite = $Matches[4] -split ',\s*'
                for ($n = 0; $n -lt $Plan.sites['@drive'].signals.Count; $n++) { $null = $driveOperands.Add($argsForSite[3 + $n]) }
            }
        }
        if ($op.StartsWith('%event') -and $op -cmatch '^%event(?<mode>/\w+)?\s+(?<event>[^,;\s]+)[;,]') {
            $operand = $Matches.event
            $synchronous = -not $Matches['mode']
            if (-not $emitters.ContainsKey($operand)) { $emitters[$operand] = [Collections.Generic.List[object]]::new() }
            $pending = @{ previous = $lastMarker; next = $null; synchronous = $synchronous; precedingTrigger = $precedingTrigger }
            $emitters[$operand].Add($pending)
            $precedingTrigger = if ($bindDrive -and $synchronous) { $operand }
        } elseif ($precedingTrigger -and -not $marker -and $op -cnotmatch '^%delay 0, 0;$' -and
            $op -cnotmatch '^%(?:load|store|pushi|push|pop|pad|parti|part|concat|split|cast|ix|add|sub|mul|and|or|xor|inv|cmp|flag)(?:/|\s|;)') {
            # Only straight-line data operations and #0 can connect these two original
            # triggers. A label, jump, task call, wait or unknown opcode ends the proof.
            $precedingTrigger = $null
        }
        $lastMarker = $marker
    }
    foreach ($id in $Plan.sites.Keys) {
        $site = $Plan.sites[$id]
        if ($site['captureFor'] -or $site['sources']) { continue }
        $anchor = $Locations[$id].Replace('\','/')
        $operand = $registrations[$id]
        $matchesForSite = @(if ($operand -and $emitters.ContainsKey($operand)) { $emitters[$operand].ToArray() })
        if ($matchesForSite.Count -ne 1) {
            throw "Event '$($site.trigger)' for anchor $anchor has $($matchesForSite.Count) identifiable trigger statements in the compiled replay. It requires one."
        }
        $emit = $matchesForSite[0]
        if ($id -ceq '@drive') {
            $previous = $emit.previous
            $write = if ($previous) { $previous['assignment'] }
            if (-not $emit.synchronous -or -not $write -or $write.file -ne $previous.file -or
                -not $driveOperands.Overlaps($write.destinations)) {
                throw "Drive event '$($site.trigger)' is not bound directly after a blocking assignment to a selected input at anchor $anchor."
            }
            $site.triggerLocation = $previous.location
            $site.assignmentLocation = $write.location
            continue
        }
        if (-not $emit.synchronous -or -not $emit.previous -or -not $emit.next -or $emit.next.location -cne $anchor -or
            $emit.previous.file -ne $emit.next.file -or $emit.previous.kind -cne 'Event trigger statement.' -or
            $emit.next.kind -cnotin @('If statement.', 'Assert statement.')) {
            $actual = if ($emit.previous) { $emit.previous.location } else { 'unresolved source line' }
            throw "Event '$($site.trigger)' is not bound directly to the executable assertion at anchor $anchor. Its compiled trigger is at $actual."
        }
        $site.triggerLocation = $emit.previous.location
        $site.assertionLocation = $emit.next.location
        if ($site['terminalSample']) {
            Confirm-RtlTerminalSampleOperands $site $terminalOperands[$id] $emit['comparison'] $anchor
        }
        if ($bindDrive) { $site.directDrivePath = $emit.precedingTrigger -ceq $registrations['@drive'] }
    }
}

function Get-RtlWaveformComparedValues($SignalNames, $Values, [string]$Word, [string]$Description) {
    $expected = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $actual = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $offset = 0
    foreach ($name in $SignalNames) {
        $value = $Values[$name]
        if ($offset + $value.Length -gt $Word.Length) { throw "$Description expected operand has a different packed width." }
        $expected[$name] = $Word.Substring($offset, $value.Length)
        if ($value -cne $expected[$name]) { throw "$Description disagrees with its original expected operand for '$name'." }
        $actual[$name] = $value
        $offset += $value.Length
    }
    if ($offset -ne $Word.Length) { throw "$Description expected operand has a different packed width." }
    return @{expected=$expected; actual=$actual}
}

function Complete-RtlTerminalWaveformSample($Sample, $Site, $Record, $Trace) {
    $options = $Site.terminalSample
    $timeBits = $Record.values[$options.driveTickSignal]
    if ($timeBits -cnotmatch '\A[01]{1,64}\z') {
        throw "Terminal check '$($Record.site)' has no known drive tick in '$($options.driveTickSignal)'."
    }
    $driveTick = [Convert]::ToUInt64($timeBits, 2)
    if ($driveTick -gt $Record.tick -or -not $Trace.drivesByTick.ContainsKey($driveTick)) {
        throw "Terminal check '$($Record.site)' has no corresponding drive at tick $driveTick."
    }
    $compared = Get-RtlWaveformComparedValues $Site.signals $Record.values $Record.values[$options.expectedSignal] "Terminal check '$($Record.site)'"
    $Sample.scene = "$($Record.site) 末次断言"
    $Sample.site = $Record.site
    $Sample.driveTick = $driveTick
    $Sample.expected = $compared.expected
    $Sample.actual = $compared.actual
    if (-not $Trace.nativeDrives) { $Sample.inputs = $Trace.drivesByTick[$driveTick][0].actual }
    $Record.sampleSource = 'native_terminal_assertion'
    $Record.expectedValues = $compared.expected
}

function Read-RtlWaveformEventEvidence($Plan, $Trace, $Vcd, $PublicVariables, [string]$LogPath, [string]$RawVcd) {
    $queues = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $armed = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $waitStates = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $last = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($id in $Plan.sites.Keys) {
        $queues[$id] = [Collections.Generic.Queue[object]]::new()
        $site = $Plan.sites[$id]
        if ($site['causeCounters']) {
            $site.candidateCount = $site.ambiguousCount = 0
            $waitStates[$id] = @{terms=@($site.clock,$site.clock.async); candidates=[Collections.Generic.List[object]]::new()
                registered=$false; waiting=$false; sequence=[long]0; armTick=[ulong]0; counts=[long[]]@(0,0)}
        }
        foreach ($lane in $site.lanes) {
            foreach ($source in $lane.signals.Keys) {
                if ($Vcd.variables[$source].width -ne $Vcd.variables[$lane.signals[$source]].width) {
                    throw "Event '$id' sampled width differs from '$source'."
                }
            }
        }
    }
    foreach ($sample in $Trace.samples) {
        if ($queues.Contains($sample.site)) { $queues[$sample.site].Enqueue($sample) }
    }
    if ($Plan.sites.Contains('@drive')) {
        foreach ($drive in $Trace.driveSamples) { $queues['@drive'].Enqueue($drive) }
    }
    $records = [Collections.Generic.List[object]]::new()
    $sequenceChecks = [Collections.Generic.List[object]]::new()
    $Trace.captureRecords = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $lastDriveOrdinal = 0
    $prefix = $Plan.marker + '|'
    $causePrefix = $Plan.marker + '_CAUSE|'
    $endPrefix = 'RTL_EVENT_END|' + $prefix
    $endings = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $terminal = $null
    $compiled = if ($Plan['compiledAssertions']) {
        $successors = $Plan['sourceAssertionSuccessors']
        if (!$successors) {
            $order = $Plan['sourceAssertionOrder'] ?? @($Plan.sites.Keys | Where-Object { $Plan.sites[$_]['compiledRole'] -ceq 'assertion' })
            $successors = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            $previous = '@drive'
            foreach ($id in $order) { $successors[$previous] = @($id); $previous = $id }
            $successors[$previous] = @()
        }
        @{pending=$null;successors=$successors;next=@();lastTick=0;samples=[Collections.Generic.List[object]]::new()}
    }
    foreach ($line in [IO.File]::ReadLines($LogPath)) {
        if ($Plan['hasTerminalSample'] -and $line.StartsWith($endPrefix,[StringComparison]::Ordinal)) {
            $fields = $line.Substring($endPrefix.Length).Split('|')
            $endTick = [ulong]0
            $endOrdinal = [long]0
            if ($fields.Count -ne 3 -or -not $Plan.sites.Contains($fields[0]) -or
                -not [ulong]::TryParse($fields[1], [ref]$endTick) -or -not [long]::TryParse($fields[2], [ref]$endOrdinal) -or
                -not $endings.TryAdd($fields[0], @{tick=$endTick; sequence=$endOrdinal})) { throw 'Invalid native event end record.' }
            continue
        }
        if ($line.StartsWith($causePrefix,[StringComparison]::Ordinal)) {
            Read-RtlWaveformCauseMark $waitStates $line.Split('|') $Vcd.lastTick
            continue
        }
        if (-not $line.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
        $fields = $line.Split('|')
        $id = $fields[1]
        $site = $Plan.sites[$id]
        if ($fields.Count -eq 3 -and $fields[2] -ceq 'armed' -and $site -and $armed.Add($id)) { continue }
        $tick = [ulong]0
        $ordinal = [long]0
        if (-not $site -or -not $armed.Contains($id) -or $fields.Count -ne 4 + $site.lanes[0].signals.Count -or
            -not [ulong]::TryParse($fields[2], [ref]$tick) -or -not [long]::TryParse($fields[3], [ref]$ordinal) -or
            $tick -gt $Vcd.lastTick -or $ordinal -ne $site.sampleCount + 1 -or ($last[$id] -and $tick -lt $last[$id].tick)) {
            throw "Invalid native event sequence for '$id'."
        }
        $recoverTerminal = $false
        if ($site['captureFor']) {
            $sample = @{sampleTick=$tick; location=$site.processLocation; actual=@{}}
        } elseif ($site['compiledRole']) {
            $sourceLocation = if ($id -ceq '@drive') { $site.assignmentLocation } else { $site.assertionLocation }
            $sample = @{sampleTick=$tick; location=$sourceLocation; actual=@{}}
        } elseif ($queues[$id].Count) {
            $sample = $queues[$id].Dequeue()
        } elseif ($site['terminalSample'] -and $site['assertionLocation'] -and !$terminal -and $tick -eq $Vcd.lastTick -and
            (!$last[$id] -or $last[$id].tick -ne $tick)) {
            $recoverTerminal = $true
            $sample = @{sampleTick=$tick; location=$site.assertionLocation; actual=@{}}
        } else {
            throw "Native event '$id' #$ordinal at tick $tick has no observer sample."
        }
        if ($sample.sampleTick -ne $tick) { throw "Native event '$id' #$ordinal at tick $tick differs from observer tick $($sample.sampleTick)." }
        $occurrence = if ($last[$id] -and $last[$id].tick -eq $tick) { $last[$id].slot + 1 } else { 1 }
        if ($occurrence -gt $site.slots) {
            $setting = if ($site['causeCounters']) { 'driveCaptureEdge' } elseif ($id -ceq '@drive') { 'vcdDriveEvent' } else { 'vcdSampleEvent' }
            throw "Native event '$id' fired at least $occurrence times at tick $tick. Set $setting.slots to at least $occurrence."
        }
        $lane = $site.lanes[$occurrence - 1]
        $actual = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        foreach ($entry in $sample.actual.GetEnumerator()) {
            $path = (Find-RtlWaveformAcceptanceVariable $PublicVariables $entry.Key).name
            if (-not $path -or $path -cnotin $site.signals -or $actual.Contains($path)) {
                throw "Observer values for event '$id' must match its configured signals exactly."
            }
            $actual[$path] = $entry.Value
        }
        $bits = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $held = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $origin = $null
        $sample.eventVcdValues = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $sources = @($lane.signals.Keys)
        for ($i = 0; $i -lt $sources.Count; $i++) {
            $source = $sources[$i]
            $value = $fields[4 + $i].ToUpperInvariant()
            if ($value -cnotmatch '\A[01XZ]+\z' -or $value.Length -ne $Vcd.variables[$source].width -or
                (-not $site['captureFor'] -and -not $site['compiledRole'] -and -not $recoverTerminal -and
                    $source -cin $site.signals -and (-not $actual.Contains($source) -or $value -cne $actual[$source]))) {
                throw "Native event '$id' #$ordinal at tick $tick for '$source' sampled $value. Observer logged '$($actual[$source])'."
            }
            if ($source -ceq $site['originSignal']) {
                if ($value -cnotmatch '\A[01]{32}\z' -or ($code = [Convert]::ToUInt32($value,2)) -lt 1 -or $code -gt $site.sourceMap.Count) { throw "Unknown compiled drive source $value at tick $tick." }
                $origin = $site.sourceMap[$code-1]
                $sequenceChecks.Add(@{tick=$tick; kind='Drive source'; values=@{$lane.signals[$source]=$value}})
                continue
            }
            $sample.eventVcdValues[$lane.signals[$source]] = $value
            if ($site['causeCounters'] -and ($source -cin $site.causeCounters -or $source -ceq $site.causeHistory)) { continue }
            $bits[$source] = $value
            $held[$source] = $lane.signals[$source]
        }
        $sample.eventSlot = $occurrence
        $sample.eventOrdinal = $ordinal
        $record = [ordered]@{ site = $id; trigger = $site.trigger; tick = $tick; sequence = $ordinal; slot = $occurrence
            location = $sample.location; values = $bits; sampledSignals = $held }
        $sample.eventRecord = $record
        if ($recoverTerminal) {
            Complete-RtlTerminalWaveformSample $sample $site $record $Trace
            $terminal = $sample
        }
        if ($Trace.nativeDrives) { $record.nativeOrder = $records.Count + 1 }
        if ($site['compiledRole']) { Add-RtlCompiledAssertionSample $compiled $Trace $Site $Sample $Record }
        if ($id -ceq '@drive') { $lastDriveOrdinal = $ordinal }
        if ($origin) {
            $record.sourceId = $origin.id
            $record.sourceCode = $origin.code
            $record.sourceSignal = $lane.signals[$site.originSignal]
            $record.location = $origin.assignmentLocation
            $record.triggerLocation = $origin.triggerLocation
        }
        if ($site['captureFor']) {
            if ($site['causeCounters']) {
                $record.cause = Complete-RtlWaveformCause $waitStates[$id] $site $lane $sample.eventVcdValues $ordinal $tick
                if ($site['binding'] -ceq 'modelsim_process_wait') {
                    $record.cause.source = if ($tick -eq 0) { 'modelsim_list' } else { 'modelsim_vcd' }
                }
            } else {
                $level = if ($site.clock.edge -ceq 'posedge') { '1' } else { '0' }
                if ($bits[$site.clock.signal] -cne $level) { throw "DUT clock at $($site.processLocation) did not have the declared active level at tick $tick." }
                $sequenceChecks.Add(@{tick=$tick; kind='Clocked process edge'; edge=$site.clock; values=@{}})
                $record.clock = $site.clock.signal
                $record.edge = $site.clock.edge
            }
            $sequenceChecks.Add(@{tick=$tick; kind='Process inputs'; values=$sample.eventVcdValues})
            $record.check = $site.captureFor
            $record.precedingDriveSequence = if ($lastDriveOrdinal) { $lastDriveOrdinal }
            if (-not $Trace.captureRecords.ContainsKey($site.captureFor)) { $Trace.captureRecords[$site.captureFor] = [Collections.Generic.List[object]]::new() }
            $Trace.captureRecords[$site.captureFor].Add($record)
        }
        $records.Add($record)
        $number = [Convert]::ToString($ordinal, 2).PadLeft(64, '0')
        $sequenceChecks.Add(@{ tick = $tick; kind = 'Event sequence'; changedSignal = $lane.sequenceSignal; values = @{$lane.sequenceSignal = $number} })
        $site.sampleCount = $ordinal
        $site.maxAtOneTick = [Math]::Max($site.maxAtOneTick, $occurrence)
        $last[$id] = $record
    }
    foreach ($id in $Plan.sites.Keys) {
        if (-not $armed.Contains($id)) { throw "The native sampler for event '$id' did not register before simulation." }
        if ($queues[$id].Count) { throw "Observer sample for '$id' at tick $($queues[$id].Peek().sampleTick) has no native event." }
        $site = $Plan.sites[$id]
        if ($site['causeCounters']) {
            $state = $waitStates[$id]
            if (-not $state.registered -or $state.sequence -ne $site.sampleCount+[int]$state.waiting) { throw "Incomplete process waits for '$id'." }
            if ($state.waiting -and $state.candidates.Count) {
                $site.unresumedWait = [ordered]@{sequence=$state.sequence; armedTick=$state.armTick; candidates=$state.candidates.ToArray()}
            }
        }
        $number = [Convert]::ToString([long]$site.sampleCount, 2).PadLeft(64, '0')
        $sequenceChecks.Add(@{ tick = $Vcd.lastTick; kind = 'Final event count'; values = @{$site.counterSignal = $number} })
    }
    $null = Confirm-RtlVcdRecords $RawVcd $Vcd $sequenceChecks.ToArray() -TrackEdges
    if ($compiled) {
        if ($compiled.pending) { throw "A compiled input drive has no following assertion '$($compiled.next -join "' or '")'." }
        $Trace.samples = $compiled.samples.ToArray()
    }
    if ($terminal) {
        $event = $terminal.eventRecord
        $ending = if ($endings.ContainsKey($event.site)) { $endings[$event.site] }
        if (![object]::ReferenceEquals($records[$records.Count - 1], $event) -or -not $ending -or
            $ending.tick -ne $event.tick -or $ending.sequence -ne $event.sequence) {
            throw 'The missing observer sample does not match the final native event and simulation end.'
        }
        $options = $Plan.sites[$event.site].terminalSample
        $Trace.samples += $terminal
        $Trace.terminalSample = [ordered]@{site=$event.site; sequence=$event.sequence; tick=[string]$event.tick;
            driveTick=[string]$terminal.driveTick; expectedSignal=$options.expectedSignal; driveTickSignal=$options.driveTickSignal}
    }
    return $records.ToArray()
}

function Connect-RtlWaveformDriveEvents($Plan, $Trace, $NativeBindings) {
    $driveTrigger = $Plan.sites['@drive'].trigger
    $previousChecks = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($sample in $Trace.samples) {
        $candidates = $Trace.drivesByTick[$sample.driveTick]
        $check = $sample['eventRecord']
        $site = $Plan.sites[$sample.site]
        $tag = if ($site) { $site['driveSequenceSignal'] }
        $drive = $null
        $capture = $null
        $captureEdge = if ($site) { $site['driveCaptureEdge'] }
        if (-not $tag -and -not $captureEdge -and $check -and (($driveTrigger -and $check.trigger -ceq $driveTrigger) -or $site['directDrivePath']) -and $sample.driveTick -ne $sample.sampleTick) {
            throw "The original drive and assertion execute in the same tick. Check '$($sample.site)' at tick $($sample.sampleTick) declares drive tick $($sample.driveTick)."
        }
        if ($tag) {
            $bits = $check.values[$tag]
            $significant = $bits.TrimStart('0')
            if ($bits -cnotmatch '\A[01]+\z' -or -not $significant -or $significant.Length -gt 31 -or
                ($sequence = [Convert]::ToInt32($significant, 2)) -gt $Trace.driveSamples.Count) {
                throw "Invalid drive sequence $bits sampled from '$tag' at tick $($sample.sampleTick)."
            }
            $drive = $Trace.driveSamples[$sequence - 1]
            $method = 'sampled_sequence'
        } elseif ($captureEdge) {
            $capture = Find-RtlWaveformInputCapture $Trace $sample
            $drive = $Trace.driveSamples[[int]$capture.precedingDriveSequence-1]
            $method = if ($capture['cause']) { 'process_activation' } else { 'clocked_process' }
        } elseif ($sample.Contains('compiledDriveSequence')) {
            $drive = $Trace.driveSamples[$sample.compiledDriveSequence - 1]
            $method = if ($site['binding'] -ceq 'modelsim_source_assertion') { 'modelsim_source' } else { 'compiled_source' }
        } elseif ($sample.driveTick -lt $sample.sampleTick -and $candidates.Count -eq 1) {
            $drive = $candidates[0]
            $method = 'unique_tick'
        } elseif ($check -and $sample.driveTick -eq $sample.sampleTick) {
            if ($check.trigger -ceq $driveTrigger) {
                $drive = $Trace.driveSamples[[int]$check.sequence - 1]
                $method = 'shared_event'
            } else {
                for ($i = $candidates.Count - 1; $i -ge 0; $i--) {
                    if ($candidates[$i].eventRecord.nativeOrder -lt $check.nativeOrder) { $drive = $candidates[$i]; break }
                }
                if ($i -gt 0) {
                    $previous = $previousChecks[$sample.site]
                    $older = $candidates[$i - 1].eventRecord
                    if (-not $site.directDrivePath -or -not $previous -or $previous.tick -ne $check.tick -or
                        $previous.nativeOrder -le $older.nativeOrder -or $previous.nativeOrder -ge $drive.eventRecord.nativeOrder) {
                        throw "Multiple input drives precede check '$($sample.site)' at tick $($sample.sampleTick) without a provable alternating drive/assertion path. Supply the original scoreboard driveSequenceSignal."
                    }
                }
                $method = 'preceding_event'
            }
        } else {
            throw "Cannot identify the input drive at tick $($sample.driveTick) for check '$($sample.site)' at tick $($sample.sampleTick). Use vcdSampleEvent and, for delayed responses to repeated drives, driveSequenceSignal."
        }
        if (-not $drive -or $drive.sampleTick -ne $sample.driveTick) {
            throw "The assertion at tick $($sample.sampleTick) has no corresponding input drive at the declared tick $($sample.driveTick)."
        }
        $record = $drive.eventRecord
        if ($check -and $drive.sampleTick -eq $sample.sampleTick) {
            # Callback order for two probes on the very same named event is simulator-defined.
            $future = if ($driveTrigger -and $check.trigger -ceq $driveTrigger) { $record.sequence -gt $check.sequence }
                else { $record.nativeOrder -ge $check.nativeOrder }
            if ($future) { throw "The assertion at tick $($sample.sampleTick) references future input drive #$($record.sequence)." }
            if ($NativeBindings -and $method -ceq 'preceding_event' -and $site.directDrivePath -and
                ($NativeBindings[$record.nativeOrder - 1].context -cne $NativeBindings[$check.nativeOrder - 1].context -or
                ($site['directDriveSourceCode'] -and $site.directDriveSourceCode -ne $record['sourceCode']))) {
                throw "ModelSim input drive #$($record.sequence) and check '$($sample.site)' at tick $($sample.sampleTick) lack a common drive source and task call. Supply the original scoreboard driveSequenceSignal."
            }
        }
        $binding = [ordered]@{ sequence = $record.sequence; tick = $record.tick; slot = $record.slot; method = $method; location = $record.location }
        if ($record['sourceId']) { $binding.sourceId = $record.sourceId }
        if ($captureEdge -and $tag) { $capture = Find-RtlWaveformInputCapture $Trace $sample $record.sequence }
        if ($capture) {
            $binding.meaning = if ($tag) { 'scoreboard_transaction' } elseif ($capture['cause']) { 'inputs_at_process' } else { 'inputs_at_clock' }
            $binding.capture = [ordered]@{tick=$capture.tick; sequence=$capture.sequence; nativeOrder=$capture.nativeOrder; location=$capture.location}
            if ($capture['cause']) { $binding.capture.cause = $capture.cause }
            else { $binding.capture.signal = $capture.clock; $binding.capture.edge = $capture.edge }
        }
        if ($tag) { $binding.sequenceSignal = $tag; $binding.sequenceBits = $check.values[$tag] }
        $sample.inputs = $drive.actual
        $sample.driveBinding = $binding
        if ($check) { $check.drive = $binding; $previousChecks[$sample.site] = $check }
    }
}
