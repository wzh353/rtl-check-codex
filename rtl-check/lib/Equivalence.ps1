. (Join-Path $PSScriptRoot 'BoundedEquivalence.ps1')
. (Join-Path $PSScriptRoot 'InductiveEquivalence.ps1')
. (Join-Path $PSScriptRoot 'EquivalenceReplay.ps1')
. (Join-Path $PSScriptRoot 'EquivalenceInputHold.ps1')
. (Join-Path $PSScriptRoot 'ShortestEquivalenceWitness.ps1')
. (Join-Path $PSScriptRoot 'EquivalenceCoverage.ps1')

function Read-RtlEquivalenceSettings($Settings, [string]$ProjectRoot) {
    if ($Settings -isnot [System.Collections.IDictionary]) { throw 'equivalence must be an object.' }
    foreach ($key in $Settings.Keys) {
        if ($key -cnotin @('top', 'parameters', 'executable', 'bounded', 'induction', 'outputGuards', 'inputHolds', 'requiredCoverage', 'shortestWitness', 'replay', 'replaySimulators')) {
            throw "Unknown equivalence field '$key'."
        }
    }
    if ($Settings['top'] -isnot [string] -or $Settings['top'] -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z') {
        throw 'equivalence.top must name the RTL module to compare.'
    }
    $executable = if ($Settings.Contains('executable')) {
        if ($Settings['executable'] -isnot [string] -or [string]::IsNullOrWhiteSpace($Settings['executable'])) {
            throw 'equivalence.executable must be the path to Yosys.'
        }
        [IO.Path]::GetFullPath($Settings['executable'], $ProjectRoot)
    }
    $result = [ordered]@{
        top = $Settings['top']; parameters = Read-RtlParameters $Settings 'equivalence.parameters'; executable = $executable
        outcome = 'skipped'; reason = 'not_a_survivor'; diagnostic = $null
        ports = @(); inputBits = $null; control = $null; fault = $null; process = $null
        undefinedOutputs = @(); counterexamplePath = $null; witnessPath = $null; vector = $null
    }
    if ($Settings.Contains('bounded')) {
        $result.bounded = Read-RtlBoundedEquivalenceSettings $Settings['bounded']
        $result.inputsFeasible = $null
        $result.firstDifferenceStep = $null
        $result.stepsPath = $null
    }
    if ($Settings.Contains('outputGuards')) {
        $guards = Read-RtlOutputGuards $Settings['outputGuards'] 'equivalence.outputGuards'
        if ($guards.psbase.Count) {
            $result.outputGuards = $guards
            $result.guardReachability = @()
        }
    }
    if ($Settings.Contains('inputHolds')) {
        $result.inputHolds = @(Read-RtlInputHolds $Settings['inputHolds'] $result['bounded'] $result['outputGuards'])
        $result.inputHoldReachability = @()
        $result.inputHoldChecks = @()
    }
    if ($Settings.Contains('requiredCoverage')) {
        $coverage = Read-RtlRequiredEquivalenceCoverage $Settings['requiredCoverage'] $result
        if ($coverage) { $result.requiredCoverage = $coverage }
    }
    if ($result['bounded'] -or $result['outputGuards']) {
        $result.outputsDefined = $null
        $result.undefinedWitnessPath = $null
    }
    if ($Settings.Contains('induction')) {
        if (-not $result['bounded']) { throw 'equivalence.induction requires equivalence.bounded.' }
        $baseSteps = $result.bounded.depth - $result.bounded.firstComparedStep + 1
        $result.induction = Read-RtlInductionSettings $Settings['induction'] $baseSteps
    }
    if ($Settings.Contains('replay')) {
        if ($Settings['replay'] -isnot [bool]) { throw 'equivalence.replay must be true or false.' }
        if ($Settings['replay']) { $result.replay = New-RtlEquivalenceReplayReport }
    }
    if ($Settings.Contains('replaySimulators')) {
        $coverageReplay = $result['requiredCoverage'] -and $result.requiredCoverage['replay']
        if (!$result['replay'] -and !$coverageReplay) {
            throw 'equivalence.replaySimulators requires counterexample or coverage replay.'
        }
        $result.replaySimulators = @(Read-RtlEquivalenceReplaySimulators $Settings['replaySimulators'] $ProjectRoot)
        $reports = @(if ($result['replay']) { $result.replay }; if ($coverageReplay) { $result.requiredCoverage.targets.replay })
        foreach ($report in $reports) {
            $report.engine = if ($result.replaySimulators.Count -eq 1) { $result.replaySimulators[0].engine }
            $report.simulations = @()
        }
    }
    if ($Settings.Contains('shortestWitness')) {
        if ($Settings['shortestWitness'] -isnot [bool]) { throw 'equivalence.shortestWitness must be true or false.' }
        if ($Settings['shortestWitness']) {
            if (-not $result['bounded']) { throw 'equivalence.shortestWitness requires equivalence.bounded.' }
            $result.shortestWitness = New-RtlShortestWitnessReport
        }
    }
    return $result
}

function New-RtlEquivalenceModel($Side, $Settings, [string]$Name, [string]$LogDirectory,
                                 [string]$ConfigName, [string[]]$SnapshotFiles, [int]$TimeoutSeconds) {
    $folder = Join-Path $LogDirectory $Name
    $work = Join-Path $folder 'input'
    $project = Read-RtlProject (Join-Path $Side.snapshotDirectory $ConfigName)
    $Side.inputFiles = @($project.Sources + $project.SupportFiles | Sort-Object -Unique)
    $Side.inputSha256 = Get-RtlInputDigest $Side.snapshotDirectory $Side.inputFiles
    Copy-RtlInputs $project $Side.snapshotDirectory $work -Files $Side.inputFiles
    if (-not $Side.inputSha256 -or (Get-RtlInputDigest $work $Side.inputFiles) -cne $Side.inputSha256 -or
        (Get-RtlInputDigest $Side.snapshotDirectory $SnapshotFiles) -cne $Side.snapshotSha256) {
        throw "The calibrated $Name snapshot changed during equivalence preparation."
    }

    $options = @(foreach ($define in $project.Defines) { "-D$define" }
        foreach ($path in $project.IncludeDirs) { "-I./$path" })
    if ($options -match '[\s";#\x00]') {
        throw 'Yosys comparison requires macro and include options that fit in unquoted script arguments.'
    }
    $files = @($project.Sources | ForEach-Object { ConvertTo-RtlYosysPath $_ })
    $read = (@('read_verilog', '-sv', '-nosynthesis', '-defer') + $options + $files) -join ' '
    $specialization = New-RtlYosysTop $Settings.top $Settings.parameters $work
    $Side.modelTop = $specialization.top
    $hierarchy = if ($specialization.commands.Count) { $specialization.commands } else { "hierarchy -check -top $($Settings.top)" }
    $script = @($read) + @($hierarchy) + @("prep -top $($Side.modelTop) -flatten -ifx", 'memory_map -keepdc',
        'opt_clean', 'check -assert', 'write_json ../prepared.json', 'write_rtlil ../prepared.il')
    [IO.File]::WriteAllLines((Join-Path $folder 'prepare.ys'), $script)
    $Side.process = Invoke-RtlYosysProcess $Settings.executable @('-Q', '-s', '../prepare.ys') $work (Join-Path $folder 'prepare') $TimeoutSeconds
    $Side.modelPath = Join-Path $folder 'prepared.json'
    if ($Side.process.timedOut -or $Side.process.exitCode -ne 0 -or -not [IO.File]::Exists($Side.modelPath)) {
        throw "Yosys could not prepare the $Name model. See $($Side.process.stderr)."
    }
    $model = [IO.File]::ReadAllText($Side.modelPath) | ConvertFrom-Json -AsHashtable
    if (-not $model['modules'][$Side.modelTop]) { throw "No prepared top '$($Settings.top)' in the $Name model." }
    return $model['modules'][$Side.modelTop]
}

function Get-RtlEquivalencePorts($Control, $Fault) {
    if ($Control.ports.psbase.Count -ne $Fault.ports.psbase.Count) { return }
    $ports = @(foreach ($name in $Control.ports.psbase.Keys) {
        $port = $Control.ports[$name]
        $other = $Fault.ports[$name]
        if ($name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z' -or -not $other -or
            $port.direction -cnotin @('input', 'output') -or $port.direction -cne $other.direction -or
            -not $port.bits.Count -or $port.bits.Count -ne $other.bits.Count -or
            [int]$port['offset'] -ne [int]$other['offset'] -or [int]$port['upto'] -ne [int]$other['upto'] -or
            [int]$port['signed'] -ne [int]$other['signed']) { return }
        [ordered]@{ name = $name; direction = $port.direction; width = $port.bits.Count
            offset = [int]$port['offset']; ascending = [bool]$port['upto']; signed = [bool]$port['signed'] }
    })
    if ($ports | Where-Object direction -CEQ 'output') { return $ports }
}

function Read-RtlEquivalenceVector([string]$Path, [array]$Ports) {
    $witness = [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
    $signals = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($signal in $witness['signal']) { $signals.Add($signal.name, $signal) }
    $vector = [ordered]@{}
    foreach ($group in @('inputs', 'controlOutputs', 'faultOutputs')) {
        $vector[$group] = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $prefix, $direction = switch ($group) {
            'inputs' { 'in_'; 'input' }
            'controlOutputs' { 'gold_'; 'output' }
            'faultOutputs' { 'gate_'; 'output' }
        }
        foreach ($port in $Ports | Where-Object direction -CEQ $direction) {
            $signal = $signals[$prefix + $port.name]
            $wave = [string]$signal['wave']
            # In a combinational WaveJSON trace the first frame is the only SAT assignment.
            $value = if ($wave.StartsWith('=')) { @($signal['data'])[0] }
            elseif ($wave -cmatch '^[01]') { $wave.Substring(0, 1) }
            if ($value -isnot [string] -or $value.Length -ne $port.width -or $value -cnotmatch '\A[01]+\z') {
                throw "Yosys did not provide a complete binary value for $prefix$($port.name)."
            }
            $vector[$group][$port.name] = $value
        }
    }
    foreach ($port in $vector.controlOutputs.Keys) {
        if ($vector.controlOutputs[$port] -cne $vector.faultOutputs[$port]) { return $vector }
    }
    throw 'Yosys returned a witness without a differing output.'
}

function Invoke-RtlEquivalenceAudit($Case, $ControlReport, $FaultReport, [string]$Directory, [int]$TimeoutSeconds) {
    $result = $Case.equivalence
    $result.outcome = 'error'
    $result.reason = 'yosys_not_found'
    try {
        $result.executable = Find-RtlYosys $result.executable
        $result.reason = 'preparation_error'
        foreach ($side in @('control', 'fault')) {
            $report, $digest = if ($side -ceq 'control') { $ControlReport; $Case.controlInputSha256 }
                else { $FaultReport; $Case.faultInputSha256 }
            $result[$side] = [ordered]@{
                snapshotDirectory = Join-Path $report.runDirectory 'baseline'; snapshotSha256 = $digest
                inputFiles = @(); inputSha256 = $null; modelPath = $null; process = $null
            }
        }
        $configName = [IO.Path]::GetFileName($Case.controlConfig)
        $control = New-RtlEquivalenceModel $result.control $result 'control' $Directory $configName $Case.inputFiles $TimeoutSeconds
        $fault = New-RtlEquivalenceModel $result.fault $result 'fault' $Directory $configName $Case.inputFiles $TimeoutSeconds
        $bound = $result['bounded']
        $clock = if ($bound) { $bound.clock } else { '' }
        $models = [ordered]@{control=$control;fault=$fault}
        foreach ($side in $models.Keys) {
            $model = $models[$side]
            if (-not (Test-RtlFormalClock $model $clock -AllowAsyncReset:([bool]$bound))) {
                $result.outcome = 'inconclusive'
                $result.reason = if ($bound) { 'unsupported_clock' } else { 'stateful_model' }
                return
            }
            if ($bound) {
                $clockBit = $model.ports[$clock].bits[0]
                if ($model.ports.psbase.Keys | Where-Object { $_ -cne $clock -and $model.ports[$_].bits -ccontains $clockBit }) {
                    $result.outcome = 'inconclusive'; $result.reason = 'unsupported_clock'
                    return
                }
                foreach ($name in (Get-RtlBoundedInitialResets $bound).psbase.Keys) {
                    $reset = $model.ports[$name]
                    if (-not $reset -or $reset.direction -cne 'input' -or $reset.bits.Count -ne 1 -or $reset.bits[0] -is [string]) {
                        $result.outcome = 'inconclusive'; $result.reason = 'invalid_reset'
                        $result.diagnostic = "The $side initial reset port '$name' must be a one-bit top-level input."
                        return
                    }
                }
                if ($bound['startup']) {
                    $invalidStartup = Get-RtlStartupPortDiagnostic $bound $model.ports $side
                    if ($invalidStartup) {
                        $result.outcome = 'inconclusive'; $result.reason = 'invalid_startup_input'
                        $result.diagnostic = $invalidStartup
                        return
                    }
                }
                $asyncReset = Get-RtlFormalAsyncReset $model $result[$side].process.workingDirectory
                if ($asyncReset) {
                    $result[$side].asyncReset = $asyncReset
                    if ($asyncReset.status -ceq 'unsupported') {
                        $result.outcome = 'inconclusive'
                        $result.reason = 'unsupported_async_reset'
                        $result.diagnostic = "The $side async reset needs a one-bit top-level input and a defined binary reset value."
                        return
                    }
                }
            }
            if ($model.cells.Values | Where-Object type -CIn @('$anyconst', '$anyseq', '$allconst', '$allseq', '$initstate',
                    '$check', '$assert', '$assume', '$cover', '$live', '$fair', '$equiv', '$mem', '$mem_v2')) {
                $result.outcome = 'inconclusive'; $result.reason = 'unsupported_model'
                return
            }
        }
        $result.ports = @(Get-RtlEquivalencePorts $control $fault)
        if (-not $result.ports.Count) {
            $result.outcome = 'inconclusive'; $result.reason = 'port_interface_mismatch'
            return
        }
        if ($result['outputGuards']) {
            foreach ($name in $result.outputGuards.psbase.Keys) {
                $payload = $control.ports[$name]
                $guardName = $result.outputGuards[$name]
                $guardPort = $control.ports[$guardName]
                if (-not $payload -or $payload.direction -cne 'output' -or -not $guardPort -or
                    $guardPort.direction -cne 'output' -or $guardPort.bits.Count -ne 1) {
                    $result.reason = 'invalid_output_guard'
                    throw "Guarded port '$name' must be an output and its guard '$guardName' a scalar output."
                }
            }
        }
        if ($result['inputHolds']) {
            $result.reason = 'invalid_input_hold'
            Assert-RtlInputHoldPorts $result.inputHolds $control.ports
        }
        $result.reason = 'solver_error'
        $result.inputBits = 0
        $outputs = @(foreach ($port in $result.ports) {
            if ($port.direction -ceq 'input') {
                if ($port.name -cne $clock) { $result.inputBits += $port.width }
                continue
            }
            "gold_$($port.name)"
            "gate_$($port.name)"
        })
        $tag = 'rtlcheck_equivalence_' + [guid]::NewGuid().ToString('N').Substring(0, 10)
        $gold = "${tag}_gold"
        $gate = "${tag}_gate"
        $miter = "${tag}_miter"
        $loadModels = @('read_rtlil control/prepared.il')
        if ($result.control['asyncReset']) { $loadModels += @(Get-RtlSampledResetPasses) }
        $loadModels += @("rename $($result.control.modelTop) $gold", 'design -stash rtl_control', 'read_rtlil fault/prepared.il')
        if ($result.fault['asyncReset']) { $loadModels += @(Get-RtlSampledResetPasses) }
        $loadModels += @("rename $($result.fault.modelTop) $gate", "design -copy-from rtl_control $gold")
        if ($bound -or $result['outputGuards']) {
            Invoke-RtlMiterEquivalence $result $loadModels $tag $gold $gate $miter $Directory $TimeoutSeconds
            return
        }
        $script = $loadModels + @("miter -equiv -flatten -make_outputs -make_assert $gold $gate $miter", "select -module $miter")
        $sat = 'sat -enable_undef -set-def-inputs'
        $script += @(foreach ($output in $outputs) { "log $tag $output"; "$sat -set-any-undef $output -show $output" })
        $script += @("log $tag proof", "$sat -prove-asserts -show-ports -dump_vcd difference.vcd -dump_json witness.json -verify")
        [IO.File]::WriteAllLines((Join-Path $Directory 'compare.ys'), $script)
        $result.process = Invoke-RtlYosysProcess $result.executable @('-Q', '-s', 'compare.ys') $Directory (Join-Path $Directory 'compare') $TimeoutSeconds
        if ($result.process.timedOut) { throw 'Yosys timed out while checking combinational equivalence.' }
        $queries = Read-RtlFormalQueries $result.process.stdout $tag ($outputs + @('proof'))
        $proved = $queries -and $queries['proof'] -ceq 'proved' -and $result.process.exitCode -eq 0
        $refuted = $queries -and $queries['proof'] -ceq 'refuted' -and $result.process.exitCode -eq 1
        if (-not ($proved -or $refuted) -or ($outputs | Where-Object { $queries[$_] -cnotin @('feasible', 'infeasible') })) {
            throw 'Yosys did not complete all defined-output queries and the equivalence proof.'
        }
        $result.undefinedOutputs = @($outputs | Where-Object { $queries[$_] -ceq 'feasible' })
        if ($result.undefinedOutputs.Count) {
            $result.outcome = 'inconclusive'; $result.reason = 'undefined_output'
            return
        }
        if ($proved) { $result.outcome = 'equivalent'; $result.reason = $null; return }

        $result.reason = 'invalid_counterexample'
        $vcd = Join-Path $Directory 'difference.vcd'
        $witness = Join-Path $Directory 'witness.json'
        if (-not [IO.File]::Exists($vcd) -or -not [IO.FileInfo]::new($vcd).Length) { throw 'Yosys did not write a counterexample VCD.' }
        $result.vector = Read-RtlEquivalenceVector $witness $result.ports
        $result.counterexamplePath = $vcd
        $result.witnessPath = $witness
        $result.outcome = 'different'; $result.reason = $null
    }
    catch [OperationCanceledException] { throw }
    catch { $result.diagnostic = $_.Exception.Message }
}
