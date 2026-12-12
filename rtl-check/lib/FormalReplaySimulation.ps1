function Get-RtlFormalReplayStimulus($Driven, [array]$Frames) {
    $lines = foreach ($frame in $Frames) {
        if (!$Driven.Count) { '0'; continue }
        $bits = foreach ($p in $Driven) {
            $values = if ($p['symbolic']) { $frame.symbolicInputs } else { $frame.inputs }
            $value = [string]$values[$p.name]
            if ($value.Length -ne $p.width -or $value -cnotmatch '\A[01]+\z') { throw "Missing binary stimulus for '$($p.name)' at step $($frame.step)." }
            $value
        }
        $bits -join ''
    }
    ($lines -join [Environment]::NewLine) + [Environment]::NewLine
}

function Add-RtlMulticlockReplayFrame($Plan, $Driven, [int]$Width, $Lines) {
    $clockNames = @($Plan.multiclock.clocks | ForEach-Object signal)
    $clockPins = [Collections.Generic.List[string]]::new()
    $clockBits = [Collections.Generic.List[string]]::new()
    $dataPins = [Collections.Generic.List[string]]::new()
    $dataBits = [Collections.Generic.List[string]]::new()
    $local = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $offset = $Width
    foreach ($p in $Driven) {
        $high = $offset-1
        $offset -= $p.width
        $slice = if ($p.width -eq 1) { "$offset" } else { "${high}:$offset" }
        if ($p.name -cin $clockNames) {
            $local.Add($p.name,$p.local)
            $clockPins.Add($p.local)
            $clockBits.Add("drives[frame][$slice]")
        } else {
            $dataPins.Add($p.local)
            $dataBits.Add("drives[frame][$slice]")
        }
    }
    if ($clockNames.Count) { $Lines.Add('            flags_before_clock=flags;') }
    if ($Plan['globalClockPort']) {
        # The observer samples old pins in the active region. Physical edges in
        # the same time slot still see the old observer state before NBA updates.
        $Lines.Add('            if (frame > 1) begin')
        $Lines.Add("                global_step_clock=1'b1; #0;")
        $Lines.Add('            end')
    }
    if ($clockPins.Count) { $Lines.Add('            {' + ($clockPins -join ', ') + '}={' + ($clockBits -join ', ') + '};') }
    # All declared clocks transition together. The held inputs settle separately.
    $Lines.Add('            #2; initial_frame=(frame==1);')
    if ($Plan['globalClockPort']) { $Lines.Add("            global_step_clock=1'b0;") }
    if ($dataPins.Count) { $Lines.Add('            {' + ($dataPins -join ', ') + '}={' + ($dataBits -join ', ') + '};') }
    $Lines.Add('            #3; sample_number=frame; sampled_flags=flags;')
    foreach ($site in $Plan.sites) {
        if (!$site['triggers']) { continue }
        $offset = 2*$site.index
        $transitions = @(foreach ($term in $site.triggers) {
            $pin = $local[$term.signal]
            $bits = if ($term.edge -ceq 'posedge') { '01' } else { '10' }
            "({sampled_$pin,$pin} === 2'b$bits)"
        }) -join ' || '
        $Lines.Add("            sampled_flags[$offset +: 2]=flags_before_clock[$offset +: 2];")
        $Lines.Add("            if (frame==1 || !($transitions)) sampled_flags[$offset]=1'b0;")
    }
}

function Write-RtlFormalReplayBench($Plan, $Target, $Driven, [string]$Stimulus, [string]$Work, [string]$Engine) {
    $top = "$($Plan.tag)_tb"
    $marker = $Plan.tag.ToUpperInvariant()
    $flags = 2 * $Plan.sites.Count
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('`timescale 1ns/1ps')
    $lines.Add("module $top;")
    $signals = [Collections.Generic.List[string]]::new()
    $links = @(foreach ($p in $Plan.ports) {
        $range = if ($p.width -gt 1) { " [$($p.width-1):0]" } else { '' }
        $clock = if ($Plan['multiclock']) { $Plan.multiclock.clocks | Where-Object signal -CEQ $p.name }
        $initial = if ($clock) { "=1'b$($clock.initialLevel)" } else { '' }
        $lines.Add("    reg$range $($p.local)$initial;")
        $pin = $p.local
        if ($p.direction -ceq 'output') {
            # ModelSim can emit one VCD declaration per bit of a driven net.
            # The procedural mirror retains a single four-state vector in the viewer.
            $pin = 'native_'+$p.local
            $lines.Add("    wire$range $pin;")
            $lines.Add("    always_comb $($p.local)=$pin;")
        }
        $lines.Add("    reg$range sampled_$($p.local);")
        $signals.Add("$top.$($p.local)")
        $signals.Add("$top.sampled_$($p.local)")
        ".\$($p.name) ($pin)"
    })
    $signals.Add("$top.sample_number")
    $signals.Add("$top.sampled_flags")
    $lines.Add("    wire [$($flags-1):0] flags;")
    $lines.Add("    reg [$($flags-1):0] sampled_flags;")
    if ($Plan['multiclock'] -and $Plan.multiclock.clocks.Count) { $lines.Add("    reg [$($flags-1):0] flags_before_clock;") }
    $lines.Add('    integer frame, sample_number; reg initial_frame;')
    $links += ".$($Plan.statusPort)(flags)"
    $links += @(foreach ($port in $Plan.initPorts) { ".$port(initial_frame)" })
    if ($Plan['globalClockPort']) {
        $lines.Add("    reg global_step_clock=1'b0;")
        $links += ".$($Plan.globalClockPort)(global_step_clock)"
        $signals.Add("$top.global_step_clock")
    }
    $lines.Add("    $($Plan.observer) bound_harness ($($links -join ', '));")
    $width = [Math]::Max(1, [int](($driven | ForEach-Object { $_.width } | Measure-Object -Sum).Sum))
    $memory = "$($Plan.tag).mem"
    $Target.stimulusPath = Join-Path $Work $memory
    [IO.File]::WriteAllText($Target.stimulusPath, $Stimulus)
    $lines.Add("    reg [$($width-1):0] drives[1:$($Target.step)];")
    $lines.Add('    initial begin')
    $lines.Add(('        $readmemb("{0}", drives);' -f $memory))
    $lines.Add('        $timeformat(-12,0,"",0); sample_number=0;')
    if ($Engine -ceq 'icarus') { $lines.Add(('        $dumpfile("{0}.vcd"); $dumpvars(1,{1});' -f $Plan.tag,$top)) }
    $clk = $Plan.ports | Where-Object { $_.name -ceq $Plan.clock }
    if ($clk) { $lines.Add("        $($clk.local)=0;") }
    $lines.Add("        for(frame=1;frame<=$($Target.step);frame=frame+1) begin")
    if ($Plan['multiclock']) {
        Add-RtlMulticlockReplayFrame $Plan $driven $width $lines
    } else {
        $lines.Add('            initial_frame=(frame==1);')
        if ($driven.Count) { $lines.Add('            {' + (@($driven | ForEach-Object { $_.local }) -join ', ') + '}=drives[frame];') }
        $lines.Add('            #5; sample_number=frame; sampled_flags=flags;')
    }
    foreach ($p in $Plan.ports) {
        $source = if ($p.direction -ceq 'output') { 'native_'+$p.local } else { $p.local }
        $lines.Add("            sampled_$($p.local)=$source;")
    }
    $values = @('sampled_flags') + @($Plan.ports | ForEach-Object { 'sampled_'+$_.local })
    $lines.Add(('            $display("{0} %0d %0t{1}",frame,$realtime,{2});' -f $marker,(' %b' * $values.Count),($values -join ',')))
    if ($clk) { $lines.Add("            $($clk.local)=1; #5; $($clk.local)=0;") } else { $lines.Add('            #5;') }
    $lines.Add('        end')
    $lines.Add(('        $display("{0}_DONE"); $finish;' -f $marker))
    $lines.Add('    end')
    $lines.Add('endmodule')
    $Target.testbenchPath = Join-Path $Work "$top.sv"
    [IO.File]::WriteAllLines($Target.testbenchPath, $lines)
    $signals.ToArray()
}

function Get-RtlReplayMaskState($Port, $Rule, $MaskType, [string]$Solver, [string]$Actual, $Target, [int]$Step, [long]$TimePs) {
    $width = $MaskType.width
    if ($Solver.Length -ne $width -or $Actual.Length -ne $width -or
        $Solver -cnotmatch '\A[01xz]+\z' -or $Actual -cnotmatch '\A[01xz]+\z') {
        throw "Incomplete mask value for '$($Rule.mask)' at step $Step."
    }
    $compared = [char[]]::new($width)
    $counts = $Target.outputMaskChecks
    $direction = [Math]::Sign([long]$MaskType.lsbIndex - [long]$MaskType.msbIndex)
    for ($i=0; $i -lt $width; $i++) {
        $compared[$i] = '0'
        $expectedBit = [string]$Solver[$i]
        $actualBit = [string]$Actual[$i]
        if ($expectedBit -cin 'x','z' -or $actualBit -cin 'x','z') {
            $counts.unknownLanes++
            if (!$Target.firstUnknownMask) {
                $Target.firstUnknownMask = [ordered]@{step=$Step; timePs=$TimePs; port=$Port.name; mask=$Rule.mask;
                    lane=$width-1-$i; maskBit=$MaskType.msbIndex+$direction*$i; solver=$expectedBit; actual=$actualBit}
            }
        } elseif ($expectedBit -cne $actualBit) {
            $counts.mismatchLanes++
        } elseif ($actualBit -ceq '0') {
            $counts.inactiveLanes++
            $counts.inactiveBits += $Rule.bitsPerLane
        } else {
            $counts.activeLanes++
            $compared[$i] = '1'
        }
    }
    [ordered]@{mask=$Rule.mask; solver=$Solver; actual=$Actual; comparedLanes=(-join $compared)}
}

function Get-RtlReplayBitPoint($Port, $Rule, $MaskType, [int]$Lane, [int]$Step, [int]$Offset, [string]$Solver, [string]$Actual) {
    $point = [ordered]@{step=$Step; port=$Port.name; offsetFromMsb=$Offset; solver=$Solver; actual=$Actual}
    if ($Rule) {
        $point.mask = $Rule.mask
        $point.lane = $Lane
        $point.maskBit = $MaskType.lsbIndex + [Math]::Sign([long]$MaskType.msbIndex - [long]$MaskType.lsbIndex) * $Lane
        $point.declaredBit = $Port.msbIndex + [Math]::Sign([long]$Port.lsbIndex - [long]$Port.msbIndex) * $Offset
    }
    $point
}

function Read-RtlFormalReplayObservations($Plan, $Target, $Site, [array]$Frames, [string]$Log) {
    $marker = $Plan.tag.ToUpperInvariant()+' '
    $rows = [Collections.Generic.List[object]]::new()
    $assumptions = @($Plan.sites | Where-Object kind -CEQ 'assume')
    $Target.firstHitStep=$null; $Target.knownDifferenceBits=0; $Target.unknownBits=0
    $Target.firstDifference=$null; $Target.firstUnknown=$null; $Target.firstUnknownTarget=$null
    $Target.firstAssumptionViolation=$null; $Target.firstUnknownAssumption=$null
    $guards = $Plan['outputGuards']
    $masks = $Plan['outputMasks']
    if ($Plan['symbolicInputs']) { $Target.symbolicValueChecks=0 }
    if ($guards) {
        $guardFields = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        for ($i=0; $i -lt $Plan.ports.Count; $i++) {
            $name = $Plan.ports[$i].name
            if ($name -cin $guards.psbase.Values) { $guardFields.Add($name, $i+4) }
        }
        $guardChecks = [ordered]@{active=0; inactive=0; mismatch=0; unknown=0; inactiveBits=0; activeUnknownBits=0}
        $Target.outputGuardChecks = $guardChecks
        $Target.firstUnknownGuard = $null
        $Target.firstUnknownGuardedPayload = $null
    }
    if ($masks) {
        $portFields = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        for ($i=0; $i -lt $Plan.ports.Count; $i++) { $portFields.Add($Plan.ports[$i].name, $i+4) }
        $Target.outputMaskChecks = [ordered]@{activeLanes=0; inactiveLanes=0; mismatchLanes=0; unknownLanes=0; inactiveBits=0; activeUnknownBits=0}
        $Target.firstUnknownMask = $null
        $Target.firstUnknownMaskedPayload = $null
    }
    foreach ($raw in [IO.File]::ReadLines($Log)) {
        $line = $raw -creplace '^#\s?', ''
        if (!$line.StartsWith($marker,[StringComparison]::Ordinal)) { continue }
        $fields = $line.Split(' ',[StringSplitOptions]::RemoveEmptyEntries)
        $step = $rows.Count + 1
        if ($step -gt $Frames.Count -or $fields.Count -ne 4+$Plan.ports.Count -or $fields[1] -cne [string]$step -or
            $fields[2] -cne [string](10000L*$step-5000)) { throw 'Native simulator returned inconsistent sample order or time.' }
        $bits = $fields[3].ToLowerInvariant()
        if ($bits.Length -ne 2*$Plan.sites.Count -or $bits -cnotmatch '\A[01xz]+\z') { throw 'Incomplete native property samples.' }
        $offset = $bits.Length-2-2*$Site.index
        $condition = [string]$bits[$offset]; $enable = [string]$bits[$offset+1]
        $wanted = if ($Target.kind -ceq 'assert') { '0' } else { '1' }
        $event = if ($enable -ceq '1' -and $condition -ceq $wanted) { 'hit' }
            elseif ($enable -ceq '0' -or ($condition -cin '0','1' -and $condition -cne $wanted)) { 'miss' } else { 'unknown' }
        if ($event -ceq 'hit' -and !$Target.firstHitStep) { $Target.firstHitStep=$step }
        if ($event -ceq 'unknown' -and !$Target.firstUnknownTarget) {
            $Target.firstUnknownTarget=@{step=$step;timePs=[long]$fields[2];enable=$enable;condition=$condition}
        }
        foreach ($assume in $assumptions) {
            $index = $bits.Length-2-2*$assume.index
            $a=[string]$bits[$index]; $en=[string]$bits[$index+1]
            if ($en -ceq '0' -or $a -ceq '1') { continue }
            $key = if ($en -ceq '1' -and $a -ceq '0') { 'firstAssumptionViolation' } else { 'firstUnknownAssumption' }
            if (!$Target[$key]) { $Target[$key]=@{id=$assume.id;step=$step;enable=$en;condition=$a} }
        }
        $pins = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $symbolic=if ($Plan['symbolicInputs']) { [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal) }
        $frame = $Frames[$step-1]
        if ($masks) { $maskStates = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal) }
        if ($guards) {
            # Guard and payload values are sampled together. A gate can appear
            # after its payload in the port list.
            $guardStates = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            foreach ($guard in $guardFields.psbase.Keys) {
                $solver = [string]$frame.outputs[$guard]
                $native = $fields[$guardFields[$guard]].ToLowerInvariant()
                $status = if ($solver -cin 'x','z' -or $native -cin 'x','z') { 'unknown' }
                    elseif ($solver -cne $native) { 'mismatch' }
                    elseif ($native -ceq '0') { 'inactive' } else { 'active' }
                $guardStates[$guard] = [ordered]@{solver=$solver; actual=$native; status=$status}
                if ($status -ceq 'unknown' -and !$Target.firstUnknownGuard) {
                    $Target.firstUnknownGuard = [ordered]@{step=$step;timePs=[long]$fields[2];guard=$guard;solver=$solver;actual=$native}
                }
            }
        }
        for ($i=0; $i -lt $Plan.ports.Count; $i++) {
            $p=$Plan.ports[$i]
            $actual=$fields[$i+4].ToLowerInvariant()
            $group=if ($p['symbolic']) { 'symbolicInputs' } else { "$($p.direction)s" }
            $expected=if ($p.name -ceq $Plan.clock) { '0' } else { [string]$frame[$group][$p.name] }
            if ($actual.Length -ne $p.width -or $expected.Length -ne $p.width -or
                $actual -cnotmatch '\A[01xz]+\z' -or $expected -cnotmatch '\A[01xz]+\z') { throw "Incomplete port value for '$($p.name)' at step $step." }
            if ($p['symbolic']) {
                $symbolic[$p.name]=$actual
                if ($actual -ceq $expected) { $Target.symbolicValueChecks++ }
                elseif ($actual -cmatch '[xz]' -and !$Target['firstUnknownSymbolicInput']) {
                    $Target.firstUnknownSymbolicInput=[ordered]@{step=$step;timePs=[long]$fields[2];name=$p.symbolic.name;
                        witnessSignal=$p.name;solver=$expected;actual=$actual}
                }
            } else { $pins[$p.name]=$actual }
            $guarded = $guards -and $guards.Contains($p.name)
            if ($guarded) {
                $state = $guardStates[$guards[$p.name]].status
                $guardChecks[$state]++
                if ($state -ceq 'inactive') { $guardChecks.inactiveBits += $p.width }
                if ($state -cne 'active') { continue }
            }
            $rule = if ($masks) { $masks[$p.name] }
            $laneWidth = $p.width
            $compared = '1'
            $maskType = $null
            if ($rule) {
                $maskName = $rule.mask
                $maskType = $Plan.portTypes[$maskName]
                $maskState = Get-RtlReplayMaskState $p $rule $maskType $frame.outputs[$maskName] $fields[$portFields[$maskName]].ToLowerInvariant() $Target $step ([long]$fields[2])
                $maskStates.Add($p.name, $maskState)
                $laneWidth = $rule.bitsPerLane
                $compared = $maskState.comparedLanes
            }
            for ($lane=0; $lane -lt $compared.Length; $lane++) {
                if ($compared[$lane] -cne '1') { continue }
                $laneFromLsb = $compared.Length-1-$lane
                $end = ($lane+1)*$laneWidth
                for ($bit=$end-$laneWidth; $bit -lt $end; $bit++) {
                    if ($actual[$bit] -cin 'x','z' -or $expected[$bit] -cin 'x','z') {
                        $Target.unknownBits++
                        if (!$Target.firstUnknown -or ($guarded -and !$Target.firstUnknownGuardedPayload) -or ($rule -and !$Target.firstUnknownMaskedPayload)) {
                            $unknown = Get-RtlReplayBitPoint $p $rule $maskType $laneFromLsb $step $bit $expected $actual
                            if (!$Target.firstUnknown) { $Target.firstUnknown = $unknown }
                            if ($guarded -and !$Target.firstUnknownGuardedPayload) { $Target.firstUnknownGuardedPayload = $unknown }
                            if ($rule -and !$Target.firstUnknownMaskedPayload) { $Target.firstUnknownMaskedPayload = $unknown }
                        }
                        if ($guarded) { $guardChecks.activeUnknownBits++ }
                        if ($rule) { $Target.outputMaskChecks.activeUnknownBits++ }
                    } elseif ($actual[$bit] -cne $expected[$bit]) {
                        $Target.knownDifferenceBits++
                        if (!$Target.firstDifference) {
                            $Target.firstDifference = Get-RtlReplayBitPoint $p $rule $maskType $laneFromLsb $step $bit $expected $actual
                        }
                    }
                }
            }
        }
        $row=[ordered]@{step=$step;timePs=[long]$fields[2];pins=$pins;flags=$bits;target=@{enable=$enable;condition=$condition;event=$event}}
        if ($Plan['multiclock']) {
            foreach ($clock in $Plan.multiclock.clocks) {
                if ($pins[$clock.signal] -cnotin '0','1') { throw "Native clock '$($clock.signal)' is unknown at step $step." }
            }
            $row.clockEdges = @(if ($step -gt 1) {
                foreach ($clock in $Plan.multiclock.clocks) {
                    $name=$clock.signal
                    $levels=$rows[$step-2].pins[$name]+$pins[$name]
                    if ($levels -cin '01','10') {
                        [ordered]@{signal=$name;edge=$(if ($levels -ceq '01') {'posedge'} else {'negedge'});timePs=10000L*($step-1)}
                    }
                }
            })
            if ($Plan['globalClockPort'] -and $step -gt 1) { $row.globalClockTimePs = 10000L*($step-1) }
            if ($Site['triggers']) {
                $hitEdges = @(foreach ($edge in $row.clockEdges) {
                    if ($Site.triggers | Where-Object { $_.signal -ceq $edge.signal -and $_.edge -ceq $edge.edge }) { $edge }
                })
                $row.target.samplePhase = 'before_edge'
                if ($hitEdges.Count) { $row.target.clockEdges = $hitEdges; $row.target.inputStep = $step-1 }
                elseif ($enable -cne '0') { throw "Property '$($Site.id)' is enabled without a native clock edge at step $step." }
            }
        }
        if ($guards) { $row.guardStates = $guardStates }
        if ($masks) { $row.maskStates = $maskStates }
        if ($symbolic) {
            $row.symbolicInputs=$symbolic
            $symbolicDecimals=Get-RtlFormalDecimals $symbolic $Plan.symbolicTypes
            if ($symbolicDecimals.psbase.Count) { $row.decimalSymbolicInputs=$symbolicDecimals }
        }
        $decimals=Get-RtlFormalDecimals $pins $Plan.portTypes
        if ($decimals.psbase.Count) { $row.decimalPins=$decimals }
        $rows.Add($row)
    }
    if ($rows.Count -ne $Frames.Count) { throw "Native simulator produced $($rows.Count) of $($Frames.Count) requested samples." }
    $rows.ToArray()
}

function Read-RtlFormalReplayFrames($Formal, $Plan, $Target) {
    $digest=(Get-FileHash -LiteralPath $Target.witnessPath).Hash
    if ($Target['witnessSha256'] -and $Target.witnessSha256 -cne $digest) { throw 'The verified formal witness changed before replay.' }
    $Target.witnessSha256=$digest
    $Target.stepsSha256=(Get-FileHash -LiteralPath $Target.stepsPath).Hash
    $directions=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($p in $Plan.ports) {
        if ($p.name -cne $Plan.clock) {
            $directions[$p.name]=if ($p['symbolic']) { $p.symbolic } elseif ($Plan.portTypes) { $p } else { $p.direction }
        }
    }
    $nativeTrace=Read-RtlFormalWitness $Target.witnessPath ($Target['witnessDepth'] ?? $Formal.depth)
    $frames=@(ConvertTo-RtlFormalWitnessSteps $nativeTrace $directions $Target.step -PortNames $Formal['witnessPortNames'])
    $stored=@(Get-Content -Raw -LiteralPath $Target.stepsPath | ConvertFrom-Json -AsHashtable | ForEach-Object { $_ })
    if ($stored.Count -ne $frames.Count -or $frames.Count -ne $Target.step) { throw 'Witness and saved port records have different lengths.' }
    if ($Plan['multiclock']) {
        foreach ($clock in $Plan.multiclock.clocks) {
            if ($frames[0].inputs[$clock.signal] -cne [string]$clock.initialLevel) { throw "Witness starts '$($clock.signal)' at the wrong level." }
        }
    }
    for ($i=0; $i -lt $frames.Count; $i++) {
        if ($stored[$i].step -ne $frames[$i].step) { throw 'Saved sampling steps differ from native WaveJSON.' }
        foreach ($p in $Plan.ports) {
            if ($p.name -ceq $Plan.clock) { continue }
            $group=if ($p['symbolic']) { 'symbolicInputs' } else { "$($p.direction)s" }
            $saved=($stored[$i][$group] ?? @{})[$p.name]
            $value=($frames[$i][$group] ?? @{})[$p.name]
            if ($saved -cne $value) {
                if ($p['symbolic']) { throw "Saved symbolic input '$($p.symbolic.name)' differs from native WaveJSON." }
                throw 'Saved port values differ from native WaveJSON.'
            }
            if ($Plan.portTypes -and ($p.signed -or $p.width -gt 1) -and (!$p['symbolic'] -or $null -ne $value)) {
                $field='decimal'+[char]::ToUpperInvariant($group[0])+$group.Substring(1)
                $map=$stored[$i][$field]
                $wanted=$frames[$i][$field][$p.name]
                if (!$map -or !$map.Contains($p.name) -or ($null -eq $wanted -and $null -ne $map[$p.name]) -or
                    ($null -ne $wanted -and ($map[$p.name] -isnot [string] -or $wanted -cne $map[$p.name]))) {
                    throw "Saved decimal value for '$($p.name)' differs from its declared type and native WaveJSON."
                }
            }
        }
    }
    $frames
}

function Invoke-RtlFormalTrace($Project, $Formal, $Plan, $Target, $Site, [string]$PublicWork, [string]$Directory, [string]$Compiler, [string]$Simulator, [int]$TimeoutSeconds, $Executions) {
    $frames = @(Read-RtlFormalReplayFrames $Formal $Plan $Target)
    if ($Plan['symbolicInputs'] -and !(Confirm-RtlFormalSymbolicWitness $Plan.symbolicInputs $frames $Target)) { return }
    $driven = @($Plan.ports | Where-Object { $_.direction -ceq 'input' -and $_.name -cne $Plan.clock })
    $stimulus = Get-RtlFormalReplayStimulus $driven $frames
    $Target.stimulusSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($stimulus)))
    $proofWork = [IO.Path]::GetDirectoryName($Formal.preparedModel)
    $rtl = @($Project.Sources + $Project.SupportFiles | Sort-Object -Unique)
    $models = @($Project.SimulationSources | Where-Object { $_ -cnotin $rtl })
    $Target.rtlAndSupportSha256 = Get-RtlInputDigest $proofWork $rtl
    if ($models.Count) { $Target.simulationSourceSha256 = Get-RtlInputDigest $PublicWork $models }
    # All entries belong to this one observer, simulator, argument list and clock schedule.
    $key = "$($Target.rtlAndSupportSha256)/$($Target['simulationSourceSha256'])/$($Target.stimulusSha256)"
    $owner = if ($null -ne $Executions) { $Executions[$key] }
    $Target.reused = $null -ne $owner
    $top="$($Plan.tag)_tb"
    $obs="$($Plan.tag)_observer.v"
    $vcdName="$($Plan.tag).vcd"
    if ($owner) {
        $null=[IO.Directory]::CreateDirectory($Directory)
        foreach ($field in 'executionId','testbenchPath','testbenchSha256','stimulusPath','compile','simulate','nativeLogSha256',
            'vcdPath','vcdSha256','vcdTimescale','vcdValueChecks','gtkwPath','gtkwSha256','openCommand') { $Target[$field]=$owner[$field] }
        if ($Plan['multiclock']) { $Target.vcdClockEdgeChecks=$owner.vcdClockEdgeChecks }
        if ($Plan['globalClockPort']) { $Target.vcdGlobalClockEdgeChecks=$owner.vcdGlobalClockEdgeChecks }
        $work=[IO.Path]::GetDirectoryName($Target.testbenchPath)
        if ((Get-FileHash -LiteralPath $Target.simulate.stdout).Hash -cne $Target.nativeLogSha256 -or
            (Get-FileHash -LiteralPath $Target.vcdPath).Hash -cne $Target.vcdSha256 -or
            (Get-FileHash -LiteralPath $Target.gtkwPath).Hash -cne $Target.gtkwSha256) { throw 'Shared native replay evidence changed.' }
    } else {
        $work=Join-Path $Directory 'w'
        Copy-RtlInputs $Project $proofWork $work -Files $rtl
        if ($models.Count) { Copy-RtlInputs $Project $PublicWork $work -Files $models }
        [IO.File]::Copy($Plan.monitor,(Join-Path $work $obs))
        $engine=$Project.Simulator.engine
        $signals=@(Write-RtlFormalReplayBench $Plan $Target $driven $stimulus $work $engine)
        $Target.testbenchSha256=(Get-FileHash -LiteralPath $Target.testbenchPath).Hash
        $traceProject=$Project.Clone()
        $traceProject.Top=$top
        $traceProject.Testbenches=@($obs,"$top.sv")
        $traceProject.Parameters=@{}
        $traceProject.PassMarker=$Plan.tag.ToUpperInvariant()+'_DONE'
        $traceProject.Waveform=$null
        $Target.executionId=[IO.Path]::GetFileName($Directory)
        $result=if ($engine -ceq 'modelsim') {
            $traceProject.Waveform=@{signals=$signals}
            Invoke-RtlModelSimCheck $traceProject $work $Directory $TimeoutSeconds $vcdName
        } else {
            if (!$Simulator) { $Simulator=Find-RtlExecutable 'vvp' }
            Invoke-RtlIcarusCheck $traceProject $work $Directory $Compiler $Simulator $TimeoutSeconds
        }
        if ($result.simulate) { Add-RtlMemoryLoadFailure $traceProject $result $work -CheckSupportFiles }
        $Target.compile=$result.compile; $Target.simulate=$result.simulate
        if ($result.status -cne 'passed') { throw "Native replay $($result.stage) failed. $($result.diagnostic)" }
        $Target.nativeLogSha256=(Get-FileHash -LiteralPath $Target.simulate.stdout).Hash
    }
    if ((Get-RtlInputDigest $work $rtl) -cne $Target.rtlAndSupportSha256 -or
        ($models.Count -and (Get-RtlInputDigest $work $models) -cne $Target.simulationSourceSha256) -or
        (Get-FileHash -LiteralPath (Join-Path $work $obs)).Hash -cne $Plan.monitorSha256 -or
        (Get-FileHash -LiteralPath $Target.stimulusPath).Hash -cne $Target.stimulusSha256 -or
        (Get-FileHash -LiteralPath $Target.testbenchPath).Hash -cne $Target.testbenchSha256 -or
        (Get-FileHash -LiteralPath $Target.witnessPath).Hash -cne $Target.witnessSha256 -or
        (Get-FileHash -LiteralPath $Target.stepsPath).Hash -cne $Target.stepsSha256) { throw 'Replay inputs changed during native execution.' }
    $rows=@(Read-RtlFormalReplayObservations $Plan $Target $Site $frames $Target.simulate.stdout)
    $Target.observationsPath=Join-Path $Directory 'observations.json'
    [IO.File]::WriteAllText($Target.observationsPath,(ConvertTo-Json -InputObject $rows -Depth 10))
    $Target.sampleCount=$rows.Count
    $Target.endpoint=$rows[-1].target
    $signed=Get-RtlSignedFeedback $Plan.portTypes @($rows[-1]['decimalPins'])
    if ($signed.Count) { $Target.signedSample=[ordered]@{step=$rows[-1].step;timePs=$rows[-1].timePs}+$signed }
    $Target.observerId=$Site.id
    if (!$owner) {
        Set-RtlFormalReplayWave $Plan $Target $rows $signals $top (Join-Path $work $vcdName) $Directory
        if ($null -ne $Executions) { $Executions[$key]=$Target }
    }
    if ($Target.kind -ceq 'assert') {
        # Keep a small, complete excerpt for the repair prompt. The evidence on
        # disk retains all pins even when a wide port exceeds the prompt budget.
        $Target.failureObservations = @(foreach ($row in $rows | Select-Object -Last 2) {
            $sample = [ordered]@{step=$row.step;timePs=$row.timePs;target=$row.target}
            if ($row['clockEdges']) { $sample.clockEdges = $row.clockEdges }
            if ($row['globalClockTimePs']) { $sample.globalClockTimePs = $row.globalClockTimePs }
            if ($row['guardStates']) { $sample.guardStates = $row.guardStates }
            if ($row['maskStates']) {
                if ((ConvertTo-Json -InputObject $row.maskStates -Depth 4 -Compress).Length -le 2000) { $sample.maskStates = $row.maskStates }
                else { $sample.maskStatesOmittedCount = $row.maskStates.psbase.Count }
            }
            $symbolic=if ($row['symbolicInputs']) { Get-RtlFeedbackPorts 'symbolicInputs' $row.symbolicInputs 1000 } else { @{} }
            $sample+$symbolic+(Get-RtlFeedbackPorts 'pins' $row.pins 2000)+(Get-RtlSignedFeedback $Plan.portTypes @($row['decimalPins']))
        })
    }
    $Target.status='reproduced'; $Target.reason=$null
    if ($Target.knownDifferenceBits -or $Target.firstAssumptionViolation -or $Target.endpoint.event -ceq 'miss' -or
        ($Target.firstHitStep -and $Target.firstHitStep -ne $Target.step)) {
        $Target.status='diverged'; $Target.reason='native_trace_differs'
    } elseif ($Target.endpoint.event -ceq 'unknown' -or $Target.firstUnknownAssumption) {
        $Target.status='inconclusive'; $Target.reason='unknown_property_or_assumption'
    } elseif ($Target['firstUnknownSymbolicInput']) {
        $Target.status='inconclusive'; $Target.reason='unknown_symbolic_input'
    } elseif ($Target['firstUnknownGuard']) {
        $Target.status='inconclusive'; $Target.reason='unknown_output_guard'
    } elseif ($Target['firstUnknownMask']) {
        $Target.status='inconclusive'; $Target.reason='unknown_output_mask'
    } elseif ($Target['firstUnknownMaskedPayload']) {
        $Target.status='inconclusive'; $Target.reason='unknown_masked_payload'
    } elseif ($Target['firstUnknownGuardedPayload']) {
        $Target.status='inconclusive'; $Target.reason='unknown_guarded_payload'
    }
}

function Set-RtlFormalReplayWave($Plan, $Target, $Rows, $Signals, [string]$Top, [string]$Vcd, [string]$Directory) {
    $header=Read-RtlWaveformAcceptanceVcd $vcd $signals
    $local = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    if ($Plan['multiclock']) { foreach ($p in $Plan.ports) { $local.Add($p.name,$p.local) } }
    $edgeCount=0
    $globalClockEdgeCount=0
    $records=@(foreach ($row in $rows) {
        $values=@{"$Top.sample_number"=[Convert]::ToString($row.step,2).PadLeft(32,'0');"$Top.sampled_flags"=$row.flags.ToUpperInvariant()}
        foreach ($p in $Plan.ports) {
            $samples=if ($p['symbolic']) { $row.symbolicInputs } else { $row.pins }
            $values["$Top.sampled_$($p.local)"]=$samples[$p.name].ToUpperInvariant()
        }
        if ($Plan['globalClockPort']) { $values["$Top.global_step_clock"]='0' }
        @{tick=(ConvertTo-RtlVcdTick $row.timePs 'ps' $header.timescale);kind='Capture';values=$values}
        if ($row['clockEdges'] -or $row['globalClockTimePs']) {
            $before=@{}
            $prior=$Rows[$row.step-2]
            foreach ($p in $Plan.ports) {
                if ($p.direction -cne 'input') { continue }
                $samples=if ($p['symbolic']) { $prior.symbolicInputs } else { $prior.pins }
                $before["$Top.$($p.local)"]=$samples[$p.name].ToUpperInvariant()
            }
            if ($row['globalClockTimePs']) {
                $globalClockEdgeCount+=2
                @{tick=(ConvertTo-RtlVcdTick $row.globalClockTimePs 'ps' $header.timescale);kind='Replay global clock edge';values=$before;
                    edge=@{signal="$Top.global_step_clock";edge='posedge'}}
                @{tick=(ConvertTo-RtlVcdTick ($row.globalClockTimePs+2000) 'ps' $header.timescale);kind='Replay global clock edge';values=@{};
                    edge=@{signal="$Top.global_step_clock";edge='negedge'}}
                $before=@{}
            }
            foreach ($edge in $row.clockEdges) {
                $edgeCount++
                @{tick=(ConvertTo-RtlVcdTick $edge.timePs 'ps' $header.timescale);kind='Replay clock edge';values=$before;
                    edge=@{signal="$Top.$($local[$edge.signal])";edge=$edge.edge}}
                # One shared pre-edge sample is enough for simultaneous clocks.
                $before=@{}
            }
        }
    })
    $Target.vcdValueChecks=Confirm-RtlVcdRecords $vcd $header $records -TrackEdges:([bool]$Plan['multiclock'])
    if ($Plan['multiclock']) { $Target.vcdClockEdgeChecks=$edgeCount }
    if ($Plan['globalClockPort']) { $Target.vcdGlobalClockEdgeChecks=$globalClockEdgeCount }
    $Target.vcdPath=$vcd
    $Target.vcdTimescale=$header.timescale
    $Target.gtkwPath=Join-Path $Directory 'replay.gtkw'
    $view=@('[*] GTKWave save file',('[dumpfile] "'+$vcd.Replace('\','/')+'"'),'@28') + @($signals|ForEach-Object { $header.variables[$_].viewName })
    [IO.File]::WriteAllLines($Target.gtkwPath,[string[]]$view)
    $Target.openCommand=Get-RtlGtkWaveOpenCommand $Target.vcdPath $Target.gtkwPath
    $Target.vcdSha256=(Get-FileHash -LiteralPath $vcd).Hash
    $Target.gtkwSha256=(Get-FileHash -LiteralPath $Target.gtkwPath).Hash
}
