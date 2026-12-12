function Read-RtlBoundedStartup($Frames, $InitialResets, [string]$Clock, [int]$Depth) {
    if ($Frames -isnot [array]) { throw 'equivalence.bounded.startup must be an array of input objects.' }
    if ($Frames.Count -ge $Depth) { throw 'equivalence.bounded.depth must include at least one frame after startup.' }
    for ($index = 0; $index -lt [Math]::Max(1, $Frames.Count); $index++) {
        $step = $index + 1
        $configured = if ($Frames.Count) { $Frames[$index] } else { @{} }
        if ($configured -isnot [System.Collections.IDictionary]) {
            throw "equivalence.bounded.startup step $step must be an input object."
        }
        $drives = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        if ($step -eq 1) {
            foreach ($name in $InitialResets.psbase.Keys) { $drives.Add($name, [string]$InitialResets[$name]) }
        }
        foreach ($name in $configured.psbase.Keys) {
            $value = $configured[$name]
            if ($name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z' -or $name -ceq $Clock) {
                throw "equivalence.bounded.startup step $step key '$name' must name an input other than the clock."
            }
            $scalar = ($value -is [int] -or $value -is [long]) -and $value -in @(0, 1)
            if (!$scalar -and ($value -isnot [string] -or $value -cnotmatch '\A[01]+\z')) {
                throw "equivalence.bounded.startup step $step value for '$name' must be a binary string or the integer 0 or 1."
            }
            $bits = [string]$value
            if ($drives.Contains($name) -and $drives[$name] -cne $bits) {
                throw "equivalence.bounded.startup step $step conflicts with the initial reset value for '$name'."
            }
            $drives[$name] = $bits
        }
        $drives
    }
}

function Read-RtlBoundedEquivalenceSettings($Bound) {
    if ($Bound -isnot [System.Collections.IDictionary]) { throw 'equivalence.bounded must be an object.' }
    foreach ($key in $Bound.Keys) {
        if ($key -cnotin @('clock', 'reset', 'resetValue', 'initialResets', 'startup', 'depth')) { throw "Unknown equivalence.bounded field '$key'." }
    }
    foreach ($key in @('clock', 'reset')) {
        if ($Bound[$key] -isnot [string] -or $Bound[$key] -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z') {
            throw "equivalence.bounded.$key must name a scalar input port."
        }
    }
    if ($Bound.clock -ceq $Bound.reset) { throw 'The bounded clock and reset must name distinct ports.' }
    $resetValue = $Bound['resetValue']
    if (($resetValue -isnot [int] -and $resetValue -isnot [long]) -or $resetValue -notin @(0, 1)) {
        throw 'equivalence.bounded.resetValue must be the integer 0 or 1.'
    }
    $initialResets = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $initialResets.Add($Bound.reset, [int]$resetValue)
    if ($Bound.Contains('initialResets')) {
        $additional = $Bound['initialResets']
        if ($additional -isnot [System.Collections.IDictionary]) { throw 'equivalence.bounded.initialResets must be an object.' }
        foreach ($name in $additional.psbase.Keys) {
            $value = $additional[$name]
            if ($name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z' -or $name -ceq $Bound.clock) {
                throw "equivalence.bounded.initialResets key '$name' must name a scalar input other than the clock."
            }
            if (($value -isnot [int] -and $value -isnot [long]) -or $value -notin @(0, 1)) {
                throw "equivalence.bounded.initialResets value for '$name' must be the integer 0 or 1."
            }
            if ($name -ceq $Bound.reset -and $value -ne $resetValue) {
                throw "equivalence.bounded.initialResets conflicts with resetValue for '$name'."
            }
            $initialResets[$name] = [int]$value
        }
    }
    $depth = $Bound['depth']
    if (($depth -isnot [int] -and $depth -isnot [long]) -or $depth -lt 2 -or $depth -gt [int]::MaxValue) {
        throw 'equivalence.bounded.depth must include the reset step and at least one post-reset step.'
    }
    $result = [ordered]@{
        clock = $Bound.clock; reset = $Bound.reset; resetValue = [int]$resetValue; initialResets = $initialResets
        depth = [int]$depth; firstComparedStep = 2
    }
    if ($Bound.Contains('startup')) {
        $result.startup = @(Read-RtlBoundedStartup $Bound['startup'] $initialResets $Bound.clock $result.depth)
        $result.firstComparedStep = $result.startup.Count + 1
    }
    return $result
}

function Get-RtlBoundedInitialResets($Bound) {
    if ($Bound['initialResets']) { return $Bound['initialResets'] }
    return [ordered]@{ ($Bound.reset) = [int]$Bound.resetValue }
}

function Get-RtlBoundedStartupFrames($Bound) {
    if ($Bound['startup']) { return $Bound['startup'] }
    return Get-RtlBoundedInitialResets $Bound
}

function Get-RtlStartupPortDiagnostic($Bound, $Ports, [string]$Side) {
    $frames = $Bound['startup']
    for ($index = 0; $index -lt $frames.Count; $index++) {
        $step = $index + 1
        $drives = $frames[$index]
        foreach ($name in $drives.psbase.Keys) {
            $port = $Ports[$name]
            if (!$port -or $port.direction -cne 'input' -or ($port.bits | Where-Object { $_ -is [string] })) {
                return "The $Side startup at step $step must drive a top-level input: '$name'."
            }
            if ($drives[$name].Length -ne $port.bits.Count) {
                return "The $Side startup at step $step has the wrong width for '$name', a $($port.bits.Count)-bit input."
            }
        }
    }
}

function Write-RtlEquivalenceMiter([string]$Path, $Result, [string[]]$GuardNames, [string]$Top, [string]$Gold, [string]$Gate) {
    $ports = $Result.ports
    $guards = $Result['outputGuards']
    $declarations = @(foreach ($port in $Ports) {
        $range = if ($port.width -gt 1) { "[$($port.width - 1):0] " }
        if ($port.direction -ceq 'input') {
            "input wire $($range)in_$($port.name)"
        } else {
            "output wire $($range)gold_$($port.name)"
            "output wire $($range)gate_$($port.name)"
        }
    }) + @('output wire outputs_defined', 'output wire outputs_equal')
    $declarations += @(foreach ($name in $GuardNames) { "output wire guard_active_$name" })
    $inputHolds = $Result['inputHolds']
    if ($inputHolds) {
        $declarations += 'output wire inputs_legal'
        $declarations += @(for ($index = 0; $index -lt $inputHolds.Count; $index++) {
            "output wire hold_active_$index"
        })
    }
    $instances = @(foreach ($side in @(@{ prefix = 'gold'; module = $Gold }, @{ prefix = 'gate'; module = $Gate })) {
        $pins = @(foreach ($port in $Ports) {
            $prefix = if ($port.direction -ceq 'input') { 'in' } else { $side.prefix }
            ".\$($port.name) ($($prefix)_$($port.name))"
        })
        "$($side.module) $($side.prefix)_dut ($($pins -join ', '));"
    })
    $outputs = @($Ports | Where-Object direction -CEQ 'output')
    $signals = @{}
    foreach ($side in @('gold', 'gate')) {
        $signals[$side] = @(foreach ($port in $outputs) {
            $raw = "$($side)_$($port.name)"
            if ($guards -and $guards.Contains($port.name)) {
                $enable = "$($side)_$($guards[$port.name])"
                "($enable ? $raw : $($port.width)'b0)"
            } else { $raw }
        }) -join ', '
    }
    $goldSignals = $signals.gold
    $gateSignals = $signals.gate
    $checks = @(foreach ($name in $GuardNames) {
        "assign guard_active_$name = (gold_$name === 1'b1) && (gate_$name === 1'b1);"
    })
    if ($inputHolds) { $checks += @(Get-RtlInputHoldMonitor $Result) }
    # A reduction XOR contains X whenever any observed output bit is undefined.
    $lines = @("module $Top (", ($declarations -join ",`n"), ');') + $instances + $checks + @(
        "assign outputs_defined = ((^{$goldSignals, $gateSignals}) !== 1'bx);",
        "assign outputs_equal = ({$goldSignals} === {$gateSignals});", 'endmodule'
    )
    [IO.File]::WriteAllLines($Path, $lines)
}

function Read-RtlEquivalenceMiterFrames([string]$Path, $Result, [switch]$UseWitnessDepth) {
    $bound = $Result['bounded']
    $guards = $Result['outputGuards']
    $clock = if ($bound) { $bound.clock }
    $startup = @(if ($bound) { Get-RtlBoundedStartupFrames $bound })
    $first, $last = if ($bound) { 1; $bound.depth } else { 0; 0 }
    $driven = @($Result.ports | Where-Object { $_.direction -ceq 'input' -and $_.name -cne $clock })
    $observed = @($Result.ports | Where-Object direction -CEQ 'output')
    $aliases = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $outputs = @(foreach ($port in $observed) {
        @{ alias = "gold_$($port.name)"; port = $port; group = 'controlOutputs' }
        @{ alias = "gate_$($port.name)"; port = $port; group = 'faultOutputs' }
    })
    foreach ($port in $driven) { $aliases["in_$($port.name)"] = 'input' }
    foreach ($signal in $outputs) { $aliases[$signal.alias] = 'output' }
    $trace = [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
    if ($UseWitnessDepth) {
        $reset = @($trace.signal | Where-Object name -CEQ "in_$($bound.reset)")
        if ($reset.Count -ne 1) { throw 'The shorter witness must contain exactly one reset drive.' }
        $last = ([string]$reset[0].wave).Length - 1
        if ($last -lt $bound.firstComparedStep -or $last -gt $bound.depth) {
            throw 'The shorter witness extends outside the configured comparison range.'
        }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($signal in $trace.signal) {
            if (-not $aliases.Contains($signal.name)) { continue }
            if (([string]$signal.wave).Length -ne $last + 1 -or -not $seen.Add($signal.name)) {
                throw "The shorter witness has inconsistent frames for '$($signal.name)'."
            }
        }
        if ($seen.Count -ne $aliases.Count) { throw 'The shorter witness is missing a compared port.' }
    }
    foreach ($frame in ConvertTo-RtlFormalWitnessSteps $trace $aliases $last $first) {
        $row = [ordered]@{ step = $frame.step; compared = -not $bound -or $frame.step -ge $bound.firstComparedStep }
        foreach ($group in @('inputs', 'controlOutputs', 'faultOutputs')) {
            $row[$group] = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        }
        foreach ($port in $driven) {
            $value = [string]$frame.inputs["in_$($port.name)"]
            if ($value.Length -ne $port.width -or $value -cnotmatch '\A[01]+\z') {
                throw "Yosys did not provide a binary drive for $($port.name) at step $($frame.step)."
            }
            $row.inputs[$port.name] = $value
        }
        if ($frame.step -ge 1 -and $frame.step -le $startup.Count) {
            $drives = $startup[$frame.step - 1]
            foreach ($name in $drives.psbase.Keys) {
                if ($row.inputs[$name] -cne [string]$drives[$name]) {
                    throw "Yosys returned an initial drive for '$name' that disagrees with the declared startup at step $($frame.step)."
                }
            }
        }
        foreach ($signal in $outputs) {
            $value = [string]$frame.outputs[$signal.alias]
            if ($value.Length -ne $signal.port.width -or $value -cnotmatch '\A[01xz]+\z') {
                throw "Yosys did not provide a complete value for $($signal.alias) at step $($frame.step)."
            }
            $row[$signal.group][$signal.port.name] = $value
        }
        $ignored = [ordered]@{ controlOutputs = @(); faultOutputs = @() }
        if ($guards) {
            foreach ($group in @('controlOutputs', 'faultOutputs')) {
                $ignored[$group] = @(foreach ($name in $guards.psbase.Keys) {
                    if ($row[$group][$guards[$name]] -ceq '0') { $name }
                })
            }
            $row.ignoredOutputs = $ignored
        }
        $row.undefinedOutputs = @(foreach ($signal in $outputs) {
            $name = $signal.port.name
            if ($name -cnotin $ignored[$signal.group] -and $row[$signal.group][$name] -cmatch '[xz]') { $signal.alias }
        })
        $row.differentOutputs = @(foreach ($port in $observed) {
            $name = $port.name
            $left = $row.controlOutputs[$name]
            $right = $row.faultOutputs[$name]
            if ($row.compared -and $left -cne $right -and "$left$right" -cnotmatch '[xz]' -and
                $name -cnotin $ignored.controlOutputs -and $name -cnotin $ignored.faultOutputs) { $name }
        })
        $row
    }
}

function Get-RtlMiterSatDomain($Result) {
    $sat = 'sat -enable_undef -set-def-inputs'
    if ($Result['inputHolds']) { $sat += ' -set inputs_legal 1' }
    return $sat
}

function Get-RtlResetSatDomain($Result) {
    $startup = @(Get-RtlBoundedStartupFrames $Result.bounded)
    $drives = @(for ($index = 0; $index -lt $startup.Count; $index++) {
        $step = $index + 1
        foreach ($name in $startup[$index].psbase.Keys) {
            $bits = [string]$startup[$index][$name]
            $literal = if ($bits.Length -eq 1) { $bits } else { "$($bits.Length)'b$bits" }
            "-set-at $step in_$name $literal"
        }
    })
    return "$(Get-RtlMiterSatDomain $Result) -set-init-undef $($drives -join ' ')"
}

function Initialize-RtlBoundedMiter($Result, [string[]]$Build, [string]$Top, [string]$Tag, [string]$Directory, [int]$TimeoutSeconds) {
    $miter = [ordered]@{
        preparedModel = Join-Path $Directory 'prepared-miter.json'
        solverInput = Join-Path $Directory 'prepared-miter.il'
        renamedSignals = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    }
    $Result.miter = $miter
    $Result.reason = 'miter_preparation_error'
    [IO.File]::WriteAllLines((Join-Path $Directory 'prepare-miter.ys'),
        ($Build + @('write_json prepared-miter.json','write_rtlil prepared-miter.il')))
    $miter.process = Invoke-RtlFormalScript $Result.executable 'prepare-miter.ys' $Directory (Join-Path $Directory 'prepare-miter') $TimeoutSeconds
    if ($miter.process.exitCode -ne 0 -or $miter.process.timedOut) {
        throw "Yosys could not build the sampled miter. See $($miter.process.stderr)."
    }
    $model = [IO.File]::ReadAllText($miter.preparedModel) | ConvertFrom-Json -AsHashtable
    $module = $model.modules[$Top]
    if (!$module) { throw 'The bounded miter top is missing.' }
    $ports = Set-RtlFormalWitnessNames $module $Tag $miter.renamedSignals
    if ($ports.Count) { throw 'The miter has a comparison port that cannot be recorded in WaveJSON.' }
    $load = 'read_rtlil prepared-miter.il'
    if ($miter.renamedSignals.Count) {
        $miter.solverInput = Join-Path $Directory 'solver-miter.json'
        [IO.File]::WriteAllText($miter.solverInput, ($model | ConvertTo-Json -Depth 80))
        $load = 'read_json solver-miter.json'
    }
    $miter.solverInputSha256 = (Get-FileHash -LiteralPath $miter.solverInput).Hash
    foreach ($side in 'control','fault') {
        if ($Result[$side]['asyncReset']) { $Result[$side].asyncReset.status = 'modeled' }
    }
    $Result.reason = 'solver_error'
    return @($load, "select -module $Top")
}

function Invoke-RtlMiterEquivalence($Result, [string[]]$LoadModels, [string]$Tag, [string]$Gold, [string]$Gate,
                                   [string]$Top, [string]$Directory, [int]$TimeoutSeconds) {
    $bound = $Result['bounded']
    $guardNames = @(if ($Result['outputGuards']) { $Result.outputGuards.psbase.Values | Sort-Object -CaseSensitive -Unique })
    Write-RtlEquivalenceMiter (Join-Path $Directory 'comparison-miter.sv') $Result $guardNames $Top $Gold $Gate
    $script = $LoadModels + @('read_verilog -sv -nosynthesis comparison-miter.sv',
        "prep -top $Top -flatten -ifx", "select -module $Top")
    if ($bound) { $script = @(Initialize-RtlBoundedMiter $Result $script $Top $Tag $Directory $TimeoutSeconds) }
    $modelFile = if ($Result['induction']) { 'induction-model.il' } elseif ($Result['shortestWitness']) { 'comparison-model.il' }
    if ($modelFile) { $script += "write_rtlil $modelFile" }

    $domain = if ($bound) { "$(Get-RtlResetSatDomain $Result) -seq $($bound.depth)" } else { Get-RtlMiterSatDomain $Result }
    $prove = $domain
    $holdNames = @(if ($Result['inputHolds']) {
        for ($index = 0; $index -lt $Result.inputHolds.Count; $index++) { "hold_active_$index" }
    })
    if ($bound) {
        $prove = "$domain -prove-skip $($bound.firstComparedStep - 1)"
        $script += @("log $Tag inputs", "$domain -show in_$($bound.reset)")
    }
    $probes = @(foreach ($name in $guardNames) { @{label="guard_$name"; signal="guard_active_$name"} }
        foreach ($name in $holdNames) { @{label=$name; signal=$name} })
    $requiredProbes = @(if ($Result['requiredCoverage']) { $Result.requiredCoverage.targets.probe })
    $script += @(foreach ($probe in $probes) {
        "log $Tag $($probe.label)"
        $dump = if ($probe.label -cin $requiredProbes) { " -show-ports -dump_json coverage-$($probe.label).json" }
        "$prove -prove $($probe.signal) 0 -show $($probe.signal)$dump"
    })
    $script += @(
        "log $Tag defined", "$prove -prove outputs_defined 1 -show-ports -dump_json undefined.json",
        "log $Tag proof", "$prove -prove outputs_equal 1 -show-ports -dump_json witness.json -dump_vcd difference.vcd -verify")
    [IO.File]::WriteAllLines((Join-Path $Directory 'compare.ys'), $script)
    $Result.process = Invoke-RtlYosysProcess $Result.executable @('-Q', '-s', 'compare.ys') $Directory (Join-Path $Directory 'compare') $TimeoutSeconds
    if ($Result.process.timedOut) { throw 'Yosys timed out while checking output equivalence.' }
    if ($bound -and (Get-FileHash -LiteralPath $Result.miter.solverInput).Hash -cne $Result.miter.solverInputSha256) {
        $Result.reason = 'miter_input_changed'
        throw 'The sampled miter changed during the equivalence check.'
    }
    $queryNames = @(if ($bound) { 'inputs' }; foreach ($name in $guardNames) { "guard_$name" }; $holdNames; 'defined'; 'proof')
    $queries = Read-RtlFormalQueries $Result.process.stdout $Tag $queryNames
    $proved = $queries -and $queries['proof'] -ceq 'proved' -and $Result.process.exitCode -eq 0
    $refuted = $queries -and $queries['proof'] -ceq 'refuted' -and $Result.process.exitCode -eq 1
    if (-not ($proved -or $refuted) -or ($bound -and $queries['inputs'] -cnotin @('feasible', 'infeasible')) -or
        $queries['defined'] -cnotin @('proved', 'refuted')) {
        throw 'Yosys did not complete the required output comparison queries.'
    }
    if ($bound) {
        $Result.inputsFeasible = $queries['inputs'] -ceq 'feasible'
        if (-not $Result.inputsFeasible) {
            $Result.outcome = 'inconclusive'
            $Result.reason = if ($bound['startup']) { 'inconsistent_startup' } else { 'inconsistent_reset' }
            return
        }
    }
    if ($guardNames.Count) {
        $Result.guardReachability = @(foreach ($name in $guardNames) {
            $observed = $queries["guard_$name"]
            if ($observed -cnotin @('proved', 'refuted')) { throw "Yosys did not complete the probe for output guard '$name'." }
            [ordered]@{ guard = $name; jointlyActive = $observed -ceq 'refuted' }
        })
    }
    if ($holdNames.Count) {
        $Result.inputHoldReachability = @(for ($index = 0; $index -lt $holdNames.Count; $index++) {
            $observed = $queries[$holdNames[$index]]
            $channel = $Result.inputHolds[$index]
            if ($observed -cnotin @('proved', 'refuted')) { throw "Yosys did not complete the input hold probe for '$($channel.valid)'." }
            [ordered]@{ valid = $channel.valid; ready = $channel.ready; exercised = $observed -ceq 'refuted' }
        })
    }
    if ($requiredProbes.Count) {
        $Result.reason = 'invalid_coverage_witness'
        Set-RtlEquivalenceCoverageResults $Result $queries $Directory
    }
    $Result.outputsDefined = $queries['defined'] -ceq 'proved'
    if ($Result.outputsDefined -and $proved) {
        if ($requiredProbes.Count -and $Result.requiredCoverage.status -ceq 'unreachable') {
            $Result.outcome = 'inconclusive'; $Result.reason = 'unreached_required_coverage'
            return
        }
        if ($Result['induction']) {
            Invoke-RtlInductiveEquivalence $Result $Top $Directory $TimeoutSeconds
        } else {
            $Result.outcome = if ($bound) { 'bounded_equivalent' } else { 'equivalent' }
            $Result.reason = $null
        }
        return
    }

    $Result.reason = 'invalid_counterexample'
    $name = if ($Result.outputsDefined) { 'witness.json' } else { 'undefined.json' }
    $witness = Join-Path $Directory $name
    $rows = @(Read-RtlEquivalenceMiterFrames $witness $Result)
    if ($holdNames.Count) {
        $Result.inputHoldChecks = @(Get-RtlInputHoldChecks $Result $rows 'controlOutputs')
        if ($Result.inputHoldChecks | Where-Object { $_.changedInputs.Count }) {
            throw 'Yosys returned a witness outside the declared input hold constraints.'
        }
    }
    $checked = @($rows | Where-Object { $_.compared })
    $undefined = @($checked | ForEach-Object { $_.undefinedOutputs } | Sort-Object -CaseSensitive -Unique)
    if ($Result.outputsDefined) {
        $difference = $checked | Where-Object { $_.differentOutputs.Count } | Select-Object -First 1
        $vcd = Join-Path $Directory 'difference.vcd'
        if ($undefined.Count -or -not $difference -or -not [IO.File]::Exists($vcd) -or -not [IO.FileInfo]::new($vcd).Length) {
            throw 'Yosys did not provide a defined difference on compared outputs and a counterexample VCD.'
        }
    } elseif (-not $undefined.Count) {
        throw 'Yosys returned an undefined-output witness with only defined compared values.'
    }
    if ($bound) {
        $steps = Join-Path $Directory 'steps.json'
        [IO.File]::WriteAllText($steps, (ConvertTo-Json -InputObject $rows -Depth 8))
        $Result.stepsPath = $steps
    }
    if (-not $Result.outputsDefined) {
        $Result.undefinedOutputs = $undefined
        $Result.undefinedWitnessPath = $witness
        $Result.outcome = 'inconclusive'; $Result.reason = 'undefined_output'
        return
    }
    if ($bound) {
        $Result.firstDifferenceStep = $difference.step
    } else {
        $difference.Remove('step')
        $difference.Remove('compared')
        $Result.vector = $difference
    }
    $Result.witnessPath = $witness
    $Result.counterexamplePath = $vcd
    $Result.outcome = 'different'; $Result.reason = $null
    if ($Result['shortestWitness']) {
        Invoke-RtlShortestEquivalenceWitness $Result $Top $modelFile $Directory $TimeoutSeconds
    }
}
