function Read-RtlEquivalenceReplaySimulators($Settings, [string]$ProjectRoot) {
    if ($Settings -isnot [array] -or $Settings.Count -notin 1,2) {
        throw 'equivalence.replaySimulators must contain one or two simulator settings objects.'
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($setting in $Settings) {
        $simulator = Read-RtlSimulatorSettings $ProjectRoot @{simulator=$setting}
        if (!$seen.Add($simulator.engine)) { throw 'equivalence.replaySimulators must list each engine at most once.' }
        $simulator
    }
}

function New-RtlEquivalenceReplayReport([string]$Reason = 'no_reachable_counterexample') {
    return [ordered]@{
        status = 'skipped'; reason = $Reason; diagnostic = $null; engine = 'icarus'
        witnessPath = $null; witnessSha256 = $null; testbenchPath = $null; testbenchSha256 = $null
        observationsPath = $null; sampleCount = 0; mismatchCount = 0; firstMismatch = $null; firstDifference = $null
        control = $null; fault = $null
    }
}

function Write-RtlEquivalenceReplayBench([string]$Path, $Comparison, [array]$Frames, [string]$Top, [string]$Marker) {
    $bound = $Comparison['bounded']
    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('`timescale 1ns/1ps')
    $lines.Add("module $Top;")
    $instance = "$($Top)_dut"
    $sampleIndex = "$($Top)_sample"
    $lines.Add("    integer $sampleIndex;")
    $shapeChecks = [Collections.Generic.List[string]]::new()
    $connections = @(foreach ($port in $Comparison.ports) {
        $low = $port.offset
        $high = $low + $port.width - 1
        $left, $right = if ($port.ascending) { $low; $high } else { $high; $low }
        $signed = if ($port.signed) { ' signed' } else { '' }
        $vector = $port.width -gt 1 -or $port.offset
        $range = if ($vector) { " [$($left):$($right)]" } else { '' }
        $pin = "$instance.\$($port.name) "
        $check = '$bits(' + $pin + ") != $($port.width)"
        if ($vector) { $check += ' || $left(' + $pin + ") != $left" + ' || $right(' + $pin + ") != $right" }
        $shapeChecks.Add(('        if ({0}) $fatal(1, "Replay port {1} has a different shape.");' -f $check, $port.name))
        $signal = "\$($port.name) "
        $lines.Add("    reg$signed$range $signal;")
        $connection = $signal
        if ($port.direction -ceq 'output') {
            # A procedural mirror keeps ModelSim from exporting a driven vector bit by bit.
            $connection = "$($Top)_out_$($shapeChecks.Count)"
            $lines.Add("    wire$signed$range $connection;")
            $lines.Add("    always_comb $signal= $connection;")
        }
        ".\$($port.name) ($connection)"
    })
    $override = Get-RtlVerilogParameterOverride $Comparison.parameters
    $lines.Add("    \$($Comparison.top) $override $instance ($($connections -join ', '));")
    $lines.Add('    initial begin')
    $lines.Add("        $sampleIndex = 0;")
    $lines.AddRange($shapeChecks)
    $lines.Add('`ifdef __ICARUS__')
    $lines.Add('        $dumpfile("replay.vcd");')
    $lines.Add(('        $dumpvars(1, {0});' -f $Top))
    $lines.Add('`endif')
    if ($bound) { $lines.Add("        \$($bound.clock) = 1'b0;") }
    $driven = @($Comparison.ports | Where-Object { $_.direction -ceq 'input' -and (-not $bound -or $_.name -cne $bound.clock) })
    $signals = @($Comparison.ports | ForEach-Object { "\$($_.name) " }) -join ', '
    $ordinal = 0
    foreach ($frame in $Frames) {
        foreach ($port in $driven) {
            $value = [string]$frame.inputs[$port.name]
            if ($value.Length -ne $port.width -or $value -cnotmatch '\A[01]+\z') {
                throw "Missing binary drive for '$($port.name)' at replay step $($frame.step)."
            }
            $lines.Add("        \$($port.name) = $($port.width)'b$value;")
        }
        $lines.Add('        #1;')
        $ordinal++
        $lines.Add("        $sampleIndex = $ordinal;")
        $lines.Add('        $timeformat(-12, 0, "", 0);')
        $format = "$Marker $($frame.step) %0t" + (' %b' * $Comparison.ports.Count)
        $lines.Add(('        $display("{0}", $realtime, {1});' -f $format, $signals))
        $lines.Add('`ifdef __ICARUS__')
        $lines.Add('        $dumpall;')
        $lines.Add('`endif')
        if ($bound) {
            $lines.Add("        #4 \$($bound.clock) = 1'b1;")
            $lines.Add("        #5 \$($bound.clock) = 1'b0;")
        }
    }
    if (!$bound) { $lines.Add('        #1;') }
    $lines.Add(('        $display("{0}_DONE");' -f $Marker))
    $lines.Add('        $finish;')
    $lines.Add('    end')
    $lines.Add('endmodule')
    [IO.File]::WriteAllLines($Path, $lines)
}

function Read-RtlEquivalenceReplaySamples([string]$Path, [string]$Marker, [array]$Ports, [array]$Frames, [string]$Engine) {
    $index = 0
    foreach ($raw in [IO.File]::ReadLines($Path)) {
        $line = if ($Engine -ceq 'modelsim') { $raw -creplace '^#\s?', '' } else { $raw }
        if (-not $line.StartsWith("$Marker ", [StringComparison]::Ordinal)) { continue }
        $columns = $line.Split(' ', [StringSplitOptions]::RemoveEmptyEntries)
        if ($index -ge $Frames.Count -or $columns.Count -ne $Ports.Count + 3 -or
            $columns[1] -cne [string]$Frames[$index].step -or $columns[2] -cnotmatch '\A\d+\z') {
            throw "$Engine did not record the requested replay frames in order."
        }
        $time = [ulong]$columns[2]
        if ($time -ne (1000 + 10000L * $index)) { throw "Unexpected $Engine sample time $time ps." }
        $sample = [ordered]@{
            step = $Frames[$index].step; timePs = $time
            inputs = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            outputs = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        }
        for ($portIndex = 0; $portIndex -lt $Ports.Count; $portIndex++) {
            $port = $Ports[$portIndex]
            $bits = $columns[$portIndex + 3].ToLowerInvariant()
            if ($bits.Length -ne $port.width -or $bits -cnotmatch '\A[01xz]+\z') {
                throw "Invalid $Engine bit value for replay port '$($port.name)'."
            }
            $sample["$($port.direction)s"][$port.name] = $bits
        }
        $index++
        $sample
    }
    if ($index -ne $Frames.Count) { throw "$Engine reported $index of $($Frames.Count) replay frames." }
}

function Invoke-RtlEquivalenceReplaySide($Plan, $Side, $Report, [string]$Directory) {
    $work = Join-Path $Directory 'work'
    try {
        if ((Get-RtlInputDigest $Side.snapshotDirectory $Plan.snapshotFiles) -cne $Side.snapshotSha256) {
            throw 'The calibrated project snapshot changed before replay.'
        }
        $project = Read-RtlProject (Join-Path $Side.snapshotDirectory $Plan.configName)
        Copy-RtlInputs $project $Side.process.workingDirectory $work -Files $Side.inputFiles
        $Report.inputSha256 = Get-RtlInputDigest $work $Side.inputFiles
        if ($Report.inputSha256 -cne $Side.inputSha256) { throw 'Replay HDL or support data differs from the proof inputs.' }

        $benchName = [IO.Path]::GetFileName($Plan.benchPath)
        $Report.testbenchPath = Join-Path $Directory $benchName
        [IO.File]::Copy($Plan.benchPath, $Report.testbenchPath)
        $project.Top = $Plan.top
        $project.Testbenches = @("../$benchName")
        $project.SimulationSources = @()
        $project.Parameters = @{}
        $project.PassMarker = "$($Plan.marker)_DONE"
        $engine = $Plan.simulatorSettings.engine
        $names = @($Plan.ports | ForEach-Object { "$($Plan.top).$($_.name)" })
        $sampleIndex = "$($Plan.top).$($Plan.top)_sample"
        $vcdSignals = $names + $sampleIndex
        $native = if ($engine -ceq 'modelsim') {
            $project.Simulator = $Plan.simulatorSettings
            $project.Waveform = @{signals=$vcdSignals}
            Invoke-RtlModelSimCheck $project $work $Directory $Plan.timeoutSeconds 'replay.vcd'
        } else {
            Invoke-RtlIcarusCheck $project $work $Directory $Plan.compiler $Plan.simulator $Plan.timeoutSeconds
        }
        $Report.compile = $native.compile
        $Report.simulate = $native.simulate
        if ($native.simulate) { Add-RtlMemoryLoadFailure $project $native $work -CheckSupportFiles }
        $waveform = Join-Path $Directory 'replay.vcd'
        $nativeWaveform = Join-Path $work 'replay.vcd'
        if ([IO.File]::Exists($nativeWaveform)) { [IO.File]::Move($nativeWaveform, $waveform) }
        if ([IO.File]::Exists($waveform)) { $Report.vcdPath = $waveform }
        if ($native.status -cne 'passed') { throw "$engine replay $($native.stage) failed. $($native.diagnostic)" }
        if ((Get-RtlInputDigest $work $Side.inputFiles) -cne $Report.inputSha256 -or
            (Get-FileHash -LiteralPath $Report.testbenchPath).Hash -cne $Plan.benchSha256) {
            throw "Replay input files changed during $engine execution."
        }

        $samples = @(Read-RtlEquivalenceReplaySamples $native.simulate.stdout $Plan.marker $Plan.ports $Plan.frames $engine)
        $vcd = Read-RtlWaveformAcceptanceVcd $waveform $vcdSignals
        $Report.timescale = $vcd.timescale
        $records = @(for ($index=0; $index -lt $samples.Count; $index++) {
            $sample = $samples[$index]
            $tick = ConvertTo-RtlVcdTick $sample.timePs 'ps' $vcd.timescale
            if ($null -eq $tick -or $tick -gt $vcd.lastTick) { throw 'The waveform does not cover the actual replay sample time.' }
            $values = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            $values[$sampleIndex] = [Convert]::ToString($index + 1,2).PadLeft(32,'0')
            foreach ($group in @('inputs', 'outputs')) {
                foreach ($name in $sample[$group].Keys) { $values["$($Plan.top).$name"] = $sample[$group][$name].ToUpperInvariant() }
            }
            @{ tick = $tick; kind = 'Replay sample'; values = $values }
        })
        $valueChecks = Confirm-RtlVcdRecords $waveform $vcd $records
        $Report.samplePointChecks = $samples.Count
        $Report.vcdValueChecks = $valueChecks - $Report.samplePointChecks
        $Report.gtkwPath = Join-Path $Directory 'replay.gtkw'
        $view = @('[*] GTKWave save file', ('[dumpfile] "' + $waveform.Replace('\','/') + '"'), '@28') +
            @($names | ForEach-Object { $vcd.variables[$_].viewName })
        [IO.File]::WriteAllLines($Report.gtkwPath, [string[]]$view)
        $Report.openCommand = Get-RtlGtkWaveOpenCommand $waveform $Report.gtkwPath
        $Report.vcdSha256 = (Get-FileHash -LiteralPath $waveform).Hash
        $Report.gtkwSha256 = (Get-FileHash -LiteralPath $Report.gtkwPath).Hash
        $Report.status = 'sampled'
        return $samples
    }
    catch [OperationCanceledException] { throw }
    catch { $Report.diagnostic = $_.Exception.Message }
}

function Compare-RtlEquivalenceReplaySamples($Comparison, [array]$Frames, $Samples, [string]$Engine) {
    $bound = $Comparison['bounded']
    $outputs = @($Comparison.ports | Where-Object direction -CEQ 'output')
    for ($index = 0; $index -lt $Frames.Count; $index++) {
        $frame = $Frames[$index]
        $row = [ordered]@{ step = $frame.step; timePs = $Samples.control[$index].timePs; compared = $frame.compared
            drives = $frame.inputs; control = $null; fault = $null; mismatches = @(); differentOutputs = @() }
        $row.mismatches = @(foreach ($name in @('control', 'fault')) {
            $sample = $Samples[$name][$index]
            $outputGroup = "$($name)Outputs"
            $ignored = @(if ($frame['ignoredOutputs']) { $frame.ignoredOutputs[$outputGroup] })
            $row[$name] = [ordered]@{ inputs = $sample.inputs; solverOutputs = $frame[$outputGroup]
                nativeOutputs = $sample.outputs; ignoredOutputs = $ignored }
            if ($Engine -ceq 'icarus') { $row[$name].icarusOutputs = $sample.outputs }
            foreach ($port in $Comparison.ports) {
                if ($port.direction -ceq 'input') {
                    $expected = if ($bound -and $port.name -ceq $bound.clock) { '0' } else { $frame.inputs[$port.name] }
                    $actual = $sample.inputs[$port.name]
                } else {
                    if (-not $frame.compared -or $port.name -cin $ignored) { continue }
                    $expected = $frame[$outputGroup][$port.name]
                    $actual = $sample.outputs[$port.name]
                }
                if ($actual -cne $expected) {
                    $mismatch = [ordered]@{ step = $frame.step; timePs = $sample.timePs; side = $name; port = $port.name
                        direction = $port.direction; solver = $expected; native = $actual }
                    if ($Engine -ceq 'icarus') { $mismatch.icarus = $actual }
                    $mismatch
                }
            }
        })
        if ($frame.compared -and -not $row.mismatches.Count) {
            $row.differentOutputs = @(foreach ($port in $outputs) {
                $name = $port.name
                $control = $row.control.nativeOutputs[$name]
                $fault = $row.fault.nativeOutputs[$name]
                if ($name -cnotin $row.control.ignoredOutputs -and $name -cnotin $row.fault.ignoredOutputs -and
                    $control -cne $fault -and "$control$fault" -cnotmatch '[xz]') {
                    [ordered]@{ port = $name; control = $control; fault = $fault }
                }
            })
        }
        $row
    }
}

function Read-RtlEquivalenceNativeTrace($Comparison, $Plan, $Replay, [string]$Directory) {
    $root = [IO.Directory]::CreateDirectory($Directory).FullName
    $engine = $Plan.simulatorSettings.engine
    $samples = @{}
    foreach ($name in 'control', 'fault') {
        $Replay[$name] = [ordered]@{ status = 'error'; diagnostic = $null; inputSha256 = $null; testbenchPath = $null
            compile = $null; simulate = $null; vcdPath = $null; timescale = $null; vcdValueChecks = 0 }
        $samples[$name] = @(Invoke-RtlEquivalenceReplaySide $Plan $Comparison[$name] $Replay[$name] (Join-Path $root $name))
    }
    if ($Replay.control.status -cne 'sampled' -or $Replay.fault.status -cne 'sampled') {
        throw "$engine did not complete both replay runs. See the per-side diagnostics."
    }

    $observations = @(Compare-RtlEquivalenceReplaySamples $Comparison $Plan.frames $samples $engine)
    $Replay.observationsPath = Join-Path $root 'observations.json'
    [IO.File]::WriteAllText($Replay.observationsPath, (ConvertTo-Json -InputObject $observations -Depth 10))
    $Replay.sampleCount = $observations.Count
    $violation = $null
    if ($Comparison['inputHolds']) {
        $Replay.inputHoldChecks = @(Get-RtlInputHoldChecks $Comparison $samples.control 'outputs')
        $violation = $Replay.inputHoldChecks | Where-Object { $_.changedInputs.Count } | Select-Object -First 1
    }
    $mismatches = @($observations | ForEach-Object { $_.mismatches })
    $Replay.mismatchCount = $mismatches.Count
    if ($mismatches.Count) { $Replay.firstMismatch = $mismatches[0] }
    if ($violation -or $mismatches.Count) {
        $Replay.status = 'diverged'
        $Replay.reason = if ($violation) { 'input_hold_violation_in_simulation' } else { 'simulation_differs_from_solver' }
    }
    return $observations
}

function Invoke-RtlEquivalenceReplayEngine($Comparison, $Plan, $Settings, $Replay, [string]$Directory, $Target, [int]$ExpectedStep) {
    $failureReason = $Replay.reason
    $Replay.engine = $Settings.engine
    $Replay.status = 'error'
    try {
        if ((Get-FileHash -LiteralPath $Replay.witnessPath).Hash -cne $Replay.witnessSha256) {
            throw 'The verified witness changed before native execution.'
        }
        $nativePlan = $Plan.Clone()
        $nativePlan.simulatorSettings = $Settings.Clone()
        if ($Settings.engine -ceq 'modelsim') {
            Initialize-RtlModelSimTools $nativePlan.simulatorSettings
        } else {
            $nativePlan.compiler = Find-RtlExecutable 'iverilog'
            $nativePlan.simulator = Find-RtlExecutable 'vvp'
        }
        $observations = @(Read-RtlEquivalenceNativeTrace $Comparison $nativePlan $Replay $Directory)
        if ($Replay.status -ceq 'diverged') { return $observations }
        if ($Target) {
            $frames = @(foreach ($row in $observations) {
                @{step=$row.step; compared=$row.compared; inputs=$row.control.inputs;
                    controlOutputs=$row.control.nativeOutputs; faultOutputs=$row.fault.nativeOutputs}
            })
            $step = Get-RtlEquivalenceCoverageStep $Comparison $Target $frames -AtWitnessStep
            if ($null -eq $step) {
                $Replay.status = 'diverged'
                $Replay.reason = 'coverage_event_missing_in_simulation'
                return $observations
            }
            $sample = $observations | Where-Object { $_.step -eq $step } | Select-Object -First 1
            $Replay.coverageEvent = [ordered]@{kind=$Target.kind; name=$Target.name; step=$step; timePs=$sample.timePs}
        } else {
            $difference = $observations | Where-Object { $_.differentOutputs.Count } | Select-Object -First 1
            if (!$difference -or $difference.step -ne $ExpectedStep) {
                throw 'The replay did not reproduce the counterexample on the declared compared outputs.'
            }
            $Replay.firstDifference = [ordered]@{step=$difference.step; timePs=$difference.timePs; outputs=$difference.differentOutputs}
        }
        $Replay.status = 'reproduced'
        $Replay.reason = $null
        return $observations
    }
    catch [OperationCanceledException] { throw }
    catch {
        $Replay.status = 'error'; $Replay.reason = $failureReason; $Replay.diagnostic = $_.Exception.Message
    }
}

function Compare-RtlReplaySimulators($Observations, [string]$Directory) {
    $icarus = $Observations.icarus
    $modelsim = $Observations.modelsim
    $result = [ordered]@{status='unavailable'; differenceCount=$null; comparedDifferenceCount=$null; firstDifference=$null; differencesPath=$null}
    if (!$icarus.Count -or !$modelsim.Count) { return $result }
    $differences = @(for ($index=0; $index -lt $icarus.Count; $index++) {
        $icarusRow = $icarus[$index]
        $modelSimRow = $modelsim[$index]
        foreach ($side in 'control','fault') {
            foreach ($port in $icarusRow[$side].nativeOutputs.Keys) {
                $icarusValue = $icarusRow[$side].nativeOutputs[$port]
                $modelSimValue = $modelSimRow[$side].nativeOutputs[$port]
                if ($icarusValue -cne $modelSimValue) {
                    [ordered]@{step=$icarusRow.step; timePs=$icarusRow.timePs; side=$side; port=$port; icarus=$icarusValue; modelsim=$modelSimValue;
                        compared=($icarusRow.compared -and $port -cnotin $icarusRow[$side].ignoredOutputs)}
                }
            }
        }
    })
    $result.status = 'same'
    $result.differenceCount = $differences.Count
    $result.comparedDifferenceCount = @($differences | Where-Object compared).Count
    if ($differences.Count) {
        $result.status = 'different'
        $result.firstDifference = $differences[0]
        $result.differencesPath = Join-Path $Directory 'simulator-differences.json'
        [IO.File]::WriteAllText($result.differencesPath, (ConvertTo-Json -InputObject $differences -Depth 5))
    }
    return $result
}

function Invoke-RtlEquivalenceReplayTrace($Case, [array]$Frames, $Replay, [string]$Directory, [int]$TimeoutSeconds, $Target, [int]$ExpectedStep) {
    $comparison = $Case.equivalence
    $root = [IO.Directory]::CreateDirectory($Directory).FullName
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 12)
    $top = "rtlcheck_replay_$tag"
    $Replay.testbenchPath = Join-Path $root "$top.sv"
    Write-RtlEquivalenceReplayBench $Replay.testbenchPath $comparison $Frames $top "RTL_REPLAY_$tag"
    $Replay.testbenchSha256 = (Get-FileHash -LiteralPath $Replay.testbenchPath).Hash
    $plan = @{
        top=$top; marker="RTL_REPLAY_$tag"; frames=$Frames; ports=$comparison.ports; timeoutSeconds=$TimeoutSeconds
        benchPath=$Replay.testbenchPath; benchSha256=$Replay.testbenchSha256
        configName=[IO.Path]::GetFileName($Case.controlConfig); snapshotFiles=$Case.inputFiles
    }
    $settings = $comparison['replaySimulators']
    if (!$settings) {
        $null = Invoke-RtlEquivalenceReplayEngine $comparison $plan @{engine='icarus'} $Replay $root $Target $ExpectedStep
    } else {
        $Replay.engine = if ($settings.Count -eq 1) { $settings[0].engine }
        $observed = @{}
        $Replay.simulations = @(foreach ($simulator in $settings) {
            $result = New-RtlEquivalenceReplayReport $Replay.reason
            $result.witnessPath = $Replay.witnessPath
            $result.witnessSha256 = $Replay.witnessSha256
            $result.testbenchPath = $Replay.testbenchPath
            $result.testbenchSha256 = $Replay.testbenchSha256
            $observed[$simulator.engine] = @(Invoke-RtlEquivalenceReplayEngine $comparison $plan $simulator $result (Join-Path $root $simulator.engine) $Target $ExpectedStep)
            $result
        })
        if ($settings.Count -eq 2) { $Replay.simulatorComparison = Compare-RtlReplaySimulators $observed $root }
        foreach ($status in 'error', 'diverged', 'reproduced') {
            $result = $Replay.simulations | Where-Object status -CEQ $status | Select-Object -First 1
            if ($result) {
                $Replay.status = $result.status; $Replay.reason = $result.reason; $Replay.diagnostic = $result.diagnostic
                break
            }
        }
    }
    if ((Get-FileHash -LiteralPath $Replay.witnessPath).Hash -cne $Replay.witnessSha256 -or
        (Get-FileHash -LiteralPath $Replay.testbenchPath).Hash -cne $Replay.testbenchSha256) {
        throw 'The verified witness or common testbench changed during replay.'
    }
}

function Invoke-RtlEquivalenceReplay($Case, [string]$Directory, [int]$TimeoutSeconds) {
    $comparison = $Case.equivalence
    $replay = $comparison.replay
    $replay.status = 'error'
    $replay.reason = 'replay_failed'
    try {
        $shortest = $comparison['shortestWitness']
        $useShortest = $shortest -and $shortest.status -ceq 'verified'
        $replay.witnessPath = if ($useShortest) { $shortest.witnessPath } else { $comparison.witnessPath }
        if ($shortest) { $replay.witnessSource = if ($useShortest) { 'shortest' } else { 'full' } }
        $replay.witnessSha256 = (Get-FileHash -LiteralPath $replay.witnessPath).Hash
        if ($useShortest -and $replay.witnessSha256 -cne $shortest.witnessSha256) {
            throw 'The verified shortest witness changed before replay.'
        }
        $frames = @(if ($comparison['bounded'] -or $comparison['outputGuards']) {
            Read-RtlEquivalenceMiterFrames $replay.witnessPath $comparison -UseWitnessDepth:$useShortest
        } else {
            $vector = Read-RtlEquivalenceVector $replay.witnessPath $comparison.ports
            $vector.step = 0; $vector.compared = $true
            $vector
        })
        if (-not $frames.Count -or ($useShortest -and $frames.Count -ne $shortest.step) -or
            (Get-FileHash -LiteralPath $replay.witnessPath).Hash -cne $replay.witnessSha256) {
            throw 'The counterexample changed or did not provide replay frames.'
        }

        $expectedStep = if ($useShortest) { $shortest.step } elseif ($comparison['bounded']) { $comparison.firstDifferenceStep } else { 0 }
        Invoke-RtlEquivalenceReplayTrace $Case $frames $replay (Join-Path $Directory 'replay') $TimeoutSeconds $null $expectedStep
    }
    catch [OperationCanceledException] { throw }
    catch { $replay.status = 'error'; $replay.reason = 'replay_failed'; $replay.diagnostic = $_.Exception.Message }
}
