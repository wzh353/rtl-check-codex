function Read-RtlNetlistSimulationSettings($Project, $Settings) {
    if ($Project.Synthesis.engine -notin @('quartus', 'gowin', 'pango')) { throw 'synthesis.netlistSimulation requires Quartus, Gowin or Pango.' }
    if ($Settings -isnot [System.Collections.IDictionary]) { throw 'synthesis.netlistSimulation must be an object.' }
    foreach ($key in $Settings.Keys) {
        if ($key -cnotin @('regression', 'instance', 'libraries', 'timingAnnotation', 'sdfCorners', 'sdfSelections', 'sdfCases', 'parallelism', 'sdfCoverage', 'sdfRuntime', 'replayOnTimingFailure')) { throw "Unknown netlistSimulation field '$key'." }
    }
    $annotation = if ($Settings.Contains('timingAnnotation')) { $Settings['timingAnnotation'] } else { 'none' }
    if ($annotation -isnot [string] -or $annotation -cnotin 'none', 'sdf') {
        throw 'netlistSimulation.timingAnnotation must be "none" or "sdf".'
    }
    $replayOnTimingFailure = $Settings['replayOnTimingFailure']
    if ($Settings.Contains('replayOnTimingFailure') -and ($replayOnTimingFailure -isnot [bool] -or
        $annotation -cne 'sdf' -or -not $Project.Synthesis.timing)) {
        throw 'netlistSimulation.replayOnTimingFailure must be a boolean and requires SDF timing annotation and synthesis.timing.'
    }
    $parallelism = 1
    if ($Settings.Contains('parallelism')) {
        $value = $Settings['parallelism']
        if ($annotation -cne 'sdf' -or ($value -isnot [int] -and $value -isnot [long]) -or $value -lt 1 -or $value -gt 3) {
            throw 'netlistSimulation.parallelism must be an integer from 1 to 3 with SDF timing annotation.'
        }
        $parallelism = [int]$value
    }
    $selections = $Settings['sdfSelections']
    if ($Settings.Contains('sdfSelections')) {
        if ($annotation -cne 'sdf' -or $Project.Synthesis.engine -cne 'gowin') {
            throw 'netlistSimulation.sdfSelections requires Gowin SDF timing annotation.'
        }
        if ($selections -isnot [array] -or -not $selections.Count -or
            @($selections | Where-Object { $_ -isnot [string] -or $_ -cnotin 'minimum', 'typical', 'maximum' }).Count -or
            @($selections | Sort-Object -Unique).Count -ne $selections.Count) {
            throw 'netlistSimulation.sdfSelections must list minimum, typical or maximum without duplicates.'
        }
    }
    $corners = $Settings['sdfCorners']
    if ($Settings.Contains('sdfCorners')) {
        if ($annotation -cne 'sdf' -or $Project.Synthesis.engine -cnotin 'pango', 'quartus') {
            throw 'netlistSimulation.sdfCorners requires Pango or Quartus SDF timing annotation.'
        }
        if ($corners -isnot [array] -or -not $corners.Count -or
            @($corners | Where-Object { $_ -isnot [string] -or [string]::IsNullOrWhiteSpace($_) -or $_ -match '[\r\n]' }).Count -or
            @($corners | Sort-Object -Unique).Count -ne $corners.Count) {
            throw 'netlistSimulation.sdfCorners must list distinct timing corner names.'
        }
        if ($Project.Synthesis.engine -ceq 'pango' -and @($corners | Where-Object { $_ -cnotin 'slow', 'fast' }).Count) {
            throw 'Pango netlistSimulation.sdfCorners must list "slow", "fast" or both.'
        }
    }
    $coverage = if ($Settings.Contains('sdfCoverage')) {
        if ($annotation -cne 'sdf') { throw 'netlistSimulation.sdfCoverage requires Pango SDF, Gowin SDF, or Quartus SDF timing annotation.' }
        $policy = Read-RtlPangoSdfCoverageSettings $Settings['sdfCoverage']
        if ($policy['requiredHold'] -and $Project.Synthesis.engine -cne 'quartus') {
            throw 'netlistSimulation.sdfCoverage.requiredHold requires Quartus SDF timing annotation.'
        }
        $policy
    }
    $runtime = if ($Settings.Contains('sdfRuntime')) {
        if ($annotation -cne 'sdf') { throw 'netlistSimulation.sdfRuntime requires Pango SDF, Gowin SDF, or Quartus SDF timing annotation.' }
        Read-RtlPangoSdfRuntimeSettings $Settings['sdfRuntime']
    }
    $regression = $Settings['regression']
    if ($Settings.Contains('regression') -and ($regression -isnot [string] -or [string]::IsNullOrWhiteSpace($regression))) {
        throw 'netlistSimulation.regression must name a public regression.'
    }
    $instance = $Settings['instance']
    $sdfCases = $Settings['sdfCases']
    if ($Settings.Contains('sdfCases') -and ($annotation -cne 'sdf' -or $Settings.Contains('instance') -or
        $Settings.Contains('regression') -or $sdfCases -isnot [System.Collections.IDictionary] -or -not $sdfCases.Count -or
        @($sdfCases.Keys | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count)) {
        throw 'netlistSimulation.sdfCases requires SDF and a nonempty mapping from public regression ids to DUT instances. Use the mapping on its own.'
    }
    $bindings = if ($sdfCases) {
        foreach ($id in $sdfCases.Keys) { @{regression=$id; instance=$sdfCases[$id]} }
    } else { @{regression=$regression; instance=$instance} }
    $identifier = '[A-Za-z_][A-Za-z0-9_$]*(?:\[[0-9]+\])*'
    foreach ($binding in $bindings) {
        $suite = Get-RtlPublicSuite $Project $binding.regression
        if (-not $suite -or -not $suite.Testbenches.Count) {
            throw 'netlistSimulation requires a public self-checking testbench.'
        }
        if ($Project.Synthesis.engine -eq 'pango' -and $suite.Simulator.engine -ne 'modelsim') {
            throw 'Pango netlistSimulation requires the modelsim simulator for the chosen public case and the installed PDS primitive models.'
        }
        if ($annotation -ceq 'sdf' -and $suite.Simulator.engine -ne 'modelsim') {
            throw "$($Project.Synthesis.engine) SDF timing annotation requires the ModelSim simulator for the chosen public case."
        }
        $root = [regex]::Escape($suite.Top)
        if ($binding.instance -isnot [string] -or $binding.instance -cnotmatch ('\A' + $root + "(?:\.$identifier)+\z")) {
            $field = if ($sdfCases) { "netlistSimulation.sdfCases.$($binding.regression)" } else { 'netlistSimulation.instance' }
            throw "$field must give a DUT hierarchy under '$($suite.Top)'."
        }
        if ($suite.SupportFiles | Where-Object { $_ -in $Project.Sources }) {
            throw 'Design RTL files belong in sources for netlist simulation. Remove them from supportFiles.'
        }
    }
    if ($Settings.Contains('libraries') -and $Settings['libraries'] -isnot [array]) {
        throw 'netlistSimulation.libraries must be an array of simulation model filenames.'
    }
    $libraries = @(foreach ($file in $Settings['libraries']) {
        if ($file -isnot [string] -or $file -cnotmatch '\A[A-Za-z0-9_][A-Za-z0-9_.-]*\.(?:v|sv)\z') {
            throw "Expected a Verilog filename from the vendor simulation library. Received '$file'."
        }
        $file
    })
    if (@($libraries | Sort-Object -Unique).Count -ne $libraries.Count) {
        throw 'List each simulation model once.'
    }
    if ($Project.Synthesis.engine -eq 'gowin') {
        $model = if ($annotation -ceq 'sdf') { 'prim_tsim.v' } else { 'prim_sim.v' }
        if ($libraries.Count -and ($libraries.Count -ne 1 -or $libraries[0] -cne $model)) {
            $mode = if ($annotation -ceq 'sdf') { 'timing' } else { 'functional' }
            throw "Gowin $mode netlist simulation uses the device family model $model."
        }
        $libraries = @($model)
    }
    return @{ regression = $regression; instance = $instance; libraries = $libraries; timingAnnotation = $annotation
        sdfCorners = $corners; sdfSelections = $selections; sdfCases = $sdfCases; parallelism = $parallelism; sdfCoverage = $coverage; sdfRuntime = $runtime
        replayOnTimingFailure = $replayOnTimingFailure }
}

function Initialize-RtlQuartusNetlistSimulation($Synthesis) {
    $settings = $Synthesis.netlistSimulation
    $settings.writer = Find-RtlQuartusStage $Synthesis.executable 'quartus_eda'
    $installation = Split-Path -Parent (Split-Path -Parent $Synthesis.executable)
    $settings.models = @(foreach ($file in $settings.libraries) {
        $path = Join-Path $installation "eda/sim_lib/$file"
        if (-not [IO.File]::Exists($path)) { throw "Quartus simulation model was not found: $path" }
        $path
    })
}

function Test-RtlReplayAfterTimingFailure($Settings, $Check) {
    return ($Settings -and $Settings['replayOnTimingFailure'] -and $Check.stage -ceq 'timing' -and
        $Check.status -ceq 'failed' -and $Check.timing.reason -cin 'slack_violation', 'clock_to_output_violation',
        'input_setup_hold_violation', 'output_bus_skew_violation', 'io_slack_violation',
        'reset_path_recovery_violation', 'reset_path_removal_violation')
}

function Initialize-RtlGowinNetlistSimulation($Synthesis) {
    if ($Synthesis.deviceVariant -notmatch '^(GW1N|GW2A|GW5A)') {
        throw "No Gowin simulation model family is configured for '$($Synthesis.deviceVariant)'."
    }
    $family = $Matches[1].ToLowerInvariant()
    if (-not $Synthesis.device.StartsWith($family, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Gowin device '$($Synthesis.device)' and variant '$($Synthesis.deviceVariant)' disagree on the simulation model family."
    }
    $ide = Split-Path -Parent (Split-Path -Parent $Synthesis.executable)
    $file = if ($Synthesis.netlistSimulation.timingAnnotation -ceq 'sdf') { 'prim_tsim.v' } else { 'prim_sim.v' }
    $model = Join-Path $ide "simlib/$family/$file"
    if (-not [IO.File]::Exists($model)) { throw "Gowin simulation model was not found: $model" }
    $Synthesis.netlistSimulation.libraryFamily = $family
    $Synthesis.netlistSimulation.models = @($model)
}

function Find-RtlVvpInstanceSource([string]$Program, [string]$Instance, [string]$Module) {
    if (-not [IO.File]::Exists($Program)) { return }
    $names = $Instance.Split('.')
    $scopes = [Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
    $format = [regex]::new('^(?<id>\S+) \.scope (?<kind>module|generate), "(?<name>[^"]+)" "(?<type>[^"]+)" \d+ \d+(?:,\s+(?<source>\d+) \d+ \d+, (?<parent>\S+))?;$')
    $source = $null
    $index = 0
    $inFiles = $false
    $reader = [IO.File]::OpenText($Program)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($inFiles) {
                if ($index -eq $source) { return $line.Trim().TrimEnd(';').Trim('"') }
                $index++
                continue
            }
            if ($null -ne $source) {
                if ($line -cmatch '^:file_names \d+;$') { $inFiles = $true }
                continue
            }
            $match = $format.Match($line)
            if (-not $match.Success) { continue }
            $parent = $match.Groups['parent']
            $depth = 0
            if ($parent.Success -and -not $scopes.TryGetValue($parent.Value, [ref]$depth)) { continue }
            if ($match.Groups['name'].Value -cne $names[$depth]) { continue }
            if ($depth -lt $names.Count - 1) {
                $scopes.Add($match.Groups['id'].Value, $depth + 1)
            } elseif ($match.Groups['kind'].Value -ceq 'module' -and $match.Groups['type'].Value -ceq $Module) {
                $source = [int]$match.Groups['source'].Value
            }
        }
    }
    finally { $reader.Dispose() }
}

function Find-RtlModelSimInstanceSource($Check, [string]$Module) {
    $process = $Check['simulate'] ?? $Check['elaborate']
    if (-not $process) { return }
    $marker = $Check.instanceInspection
    $moduleLine = '^#\s+Module:\s+' + [regex]::Escape($Module) + '(?:\([^)]*\))?\s*$'
    $inside = $false
    $moduleMatched = $false
    $inSources = $false
    $source = $null
    $reader = [IO.File]::OpenText($process.stdout)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line -ceq "$marker begin") { $inside = $true; continue }
            if (-not $inside) { continue }
            if ($line -ceq "$marker end") {
                if ($moduleMatched) { return $source }
                return
            }
            if ($line -cmatch $moduleLine) { $moduleMatched = $true }
            if ($inSources -and $line -cmatch '^# {5}(\S.*)$') {
                $source = $Matches[1].Trim()
                $inSources = $false
            }
            if ($line -cmatch '^#\s+Source files:\s*$') { $inSources = $true }
        }
    }
    finally { $reader.Dispose() }
}

function Test-RtlNetlistSource([string]$Reported, [string]$Expected, $Process) {
    if (-not $Reported) { return $false }
    $comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $root = $Process.workingDirectory
    $actual = [IO.Path]::GetFullPath($Reported, $root)
    if ([string]::Equals($actual, $Expected, $comparison)) { return $true }
    if (-not $Process['executionDirectory']) { return $false }
    $relative = [IO.Path]::GetRelativePath($root, $Expected)
    $alias = [IO.Path]::GetFullPath($relative, $Process.executionDirectory)
    return [string]::Equals($actual, $alias, $comparison)
}

function Invoke-RtlNetlistSimulation($Project, $Report, [string]$Build, [string]$ReferenceRoot, [string]$LogDirectory,
                                     [int]$TimeoutSeconds, [string]$Compiler, [string]$Simulator, $NativeExport,
                                     [string]$NetlistDirectory = 'netlist', [string]$SdfSelection = 'maximum', $PublicCase) {
    $settings = $Project.Synthesis.netlistSimulation
    if ($PublicCase) {
        $settings = @{} + $settings
        $settings.regression = $PublicCase.id
        $settings.instance = $PublicCase.instance
    }
    $logs = Join-Path $LogDirectory $NetlistDirectory
    $null = [IO.Directory]::CreateDirectory($logs)
    $isPango = $Project.Synthesis.engine -eq 'pango'
    $isGowin = $Project.Synthesis.engine -eq 'gowin'
    $timed = $settings['timingAnnotation'] -ceq 'sdf'
    if ($isPango) {
        $vendor = 'PDS'
        $result = $NativeExport
        $generated = $result.exportedPath
        $result.libraryFamily = $settings.libraryFamily
    }
    elseif ($isGowin) {
        $vendor = 'Gowin'
        $fit = $Report.fit
        $generated = Join-Path $fit.artifactDirectory 'gowin/impl/pnr/rtlcheck.vo'
        $result = [ordered]@{status='passed'; process=$fit.process; diagnostic=$null; firstError=$null}
        $result.sourceStage = 'post_route'
        $result.libraryFamily = $settings.libraryFamily
        if ($timed) {
            $result.exportedSdfPath = Join-Path $fit.artifactDirectory 'gowin/impl/pnr/rtlcheck.sdf'
            $result.requestedSelection = $SdfSelection
        }
    }
    else {
        $vendor = 'Quartus'
        $result = if ($timed) { $NativeExport }
            else { Invoke-RtlQuartusNetlistExport $Project $Report $build $logs $TimeoutSeconds }
        $generated = $result.exportedPath
    }
    $result.engine = $Project.Synthesis.engine
    $result.timingAnnotation = $settings['timingAnnotation'] ?? 'none'
    $result.exportedPath = $generated
    $suite = Get-RtlPublicSuite $Project $settings.regression
    $result.case = if ($settings.regression) { $settings.regression } else { 'primary' }
    $result.check = $null
    $result.binding = $null
    if ($result.status -ne 'passed') {
        if ($result['reason'] -eq 'blocking_warning' -or (-not $isPango -and -not $result.process.timedOut -and $result.process.exitCode -eq 0 -and $result.status -eq 'failed')) {
            $result.reason = 'blocking_warning'
        } else {
            $result.status = 'error'
            $result.reason = 'netlist_export_error'
        }
        return $result
    }
    $result.reason = $null
    if (-not [IO.File]::Exists($generated) -or [IO.FileInfo]::new($generated).Length -eq 0) {
        $mode = if ($timed) { 'routed' } else { 'functional' }
        Set-RtlHardwareGateFailure $result 'error' 'missing_netlist' "$vendor did not produce the $mode Verilog netlist."
        return $result
    }

    $netlist = Join-Path $logs $(if (-not $isPango -and $timed) { 'timing.vo' } else { 'functional.vo' })
    [IO.File]::Copy($generated, $netlist)
    $result.netlistPath = $netlist
    $result.netlistSha256 = (Get-FileHash -LiteralPath $netlist).Hash
    $result.rtlSha256 = Get-RtlInputDigest $build $Project.Sources
    $result.synthesisDefines = $Project.Synthesis.defines
    $result.synthesisInputs = @(Get-RtlHardwareInputFiles $Project $Project.Synthesis.constraintFiles)
    $result.synthesisInputSha256 = Get-RtlInputDigest $build $result.synthesisInputs
    $work = Join-Path $logs 'work'
    $inputs = @($suite.Testbenches + $suite.SimulationSources + $suite.SupportFiles | Sort-Object -Unique)
    Copy-RtlInputs $suite $ReferenceRoot $work -Files $inputs
    $result.testInputSha256 = Get-RtlInputDigest $work $inputs
    $result.testInputs = $inputs
    $result.simulationParameters = [ordered]@{top=$suite.Top; engine=$suite.Simulator.engine; defines=$suite.Defines;
        plusArgs=$suite.PlusArgs; parameters=$suite.Parameters; passMarker=$suite.PassMarker}
    $models = $settings['models']
    if ($isPango -or $timed) { $result.exportedSha256 = $result.netlistSha256 }
    if ($timed) {
        Add-RtlRoutedSdfInput $result $Project.Synthesis.top $settings.instance $logs $vendor $Project.Synthesis.device $SdfSelection
        if ($result.status -ne 'passed') { return $result }
        if ($isGowin -and (Select-String -LiteralPath $netlist -Pattern '\$sdf_annotate\s*\(' -CaseSensitive -Quiet)) {
            $result.sdf.status = 'failed'
            Set-RtlHardwareGateFailure $result 'error' 'netlist_sdf_annotation_error' 'The Gowin timing netlist already contains an embedded SDF annotation.'
            return $result
        }
    }
    if ($isPango) {
        Set-RtlPangoSimulationNetlist $result $suite $Project.Synthesis $Build $work $logs $TimeoutSeconds $Report.synthesis['elaboration'] $settings.instance
        if ($result.status -ne 'passed') { return $result }
        $models = @(Get-RtlPangoNetlistModels $settings $netlist)
        $netlist = $result.netlistPath
    } elseif ($vendor -ceq 'Quartus' -and $timed) {
        Set-RtlQuartusSimulationNetlist $result $logs
        if ($result.status -ne 'passed') { return $result }
        $netlist = $result.netlistPath
    }
    $result.libraries = @(foreach ($source in $models) {
        $file = [IO.Path]::GetFileName($source)
        $path = Join-Path $logs "models/$file"
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        [IO.File]::Copy($source, $path)
        [ordered]@{ name = $file; installedPath = $source; path = $path; sha256 = (Get-FileHash -LiteralPath $path).Hash }
    })
    $replay = @{} + $suite
    $replay.Sources = @('../' + [IO.Path]::GetFileName($netlist))
    $replay.SimulationSources = @(foreach ($model in $result.libraries) { "../models/$($model.name)" }) + $suite.SimulationSources
    $replay.Waveform = $null
    $replay.InspectInstance = $settings.instance
    if ($result['sdf']) {
        $replay.SdfAnnotation = @{ instance=$settings.instance; selection=$result.sdf.selection
            file='../' + [IO.Path]::GetFileName($result.sdf.path); report='../sdf-report.txt' }
        if ($suite.Waveform) {
            $replay.Waveform = $suite.Waveform
            $replay.NativeVcd = '../timing.vcd'
            $policy = $settings['sdfCoverage']
            if ($policy -and ($policy['requiredHold'] -or $policy['requiredSetupHold'])) {
                $replay.NativeVcdPins = Get-RtlSdfWavePins $policy $result.sdf $settings.instance
            }
        }
    }
    if ($result['parameterBinding']) {
        $replay.InspectParameters = @($result.parameterBinding.values.name)
        $replay.ExpectedParameters = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
        foreach ($value in $result.parameterBinding.values) { $replay.ExpectedParameters.Add($value.name, $value.rtl) }
    }

    $mode = if ($result['requestedCorner']) { "$($result.requestedCorner)-corner SDF-annotated" }
        elseif ($result['requestedSelection']) { "$($result.requestedSelection)-delay SDF-annotated" }
        elseif ($result['sdf']) { 'SDF-annotated' } else { 'functional' }
    Write-RtlProgress "Running the public testbench against the $mode netlist..." 'netlist'
    $check = Invoke-RtlSimulationCheck $replay $work $logs $Compiler $Simulator $TimeoutSeconds $ReferenceRoot
    $result.check = $check
    $result.firstError = $check.firstError
    if ($result['sdf'] -and ($check['simulate'] -or $check['elaborate'])) {
        Confirm-RtlSdfAnnotation $result $check $logs
        if ($result.status -ne 'passed') { return $result }
    }
    if ($result['parameterBinding'] -and $check.simulate) {
        Confirm-RtlPangoReplayParameters $result $check
        if ($result.status -ne 'passed') { return $result }
    }
    if ($check.stage -eq 'compile' -or $check.status -eq 'error' -or $check.timedOut) {
        $result.status = 'error'
        $result.reason = 'netlist_simulator_error'
        $result.diagnostic = "Could not simulate the generated $vendor netlist. $($check.diagnostic)"
        return $result
    }

    $source = if ($check.engine -eq 'modelsim') {
        Find-RtlModelSimInstanceSource $check $Project.Synthesis.top
    } else {
        Find-RtlVvpInstanceSource (Join-Path $logs 'simulation.vvp') $settings.instance $Project.Synthesis.top
    }
    if (-not (Test-RtlNetlistSource $source $netlist $check.compile)) {
        $result.status = 'error'
        $result.reason = 'instance_not_elaborated'
        $result.diagnostic = "The simulator did not resolve '$($settings.instance)' to '$($Project.Synthesis.top)' from the generated netlist. $($check.diagnostic)"
        return $result
    }
    $result.binding = [ordered]@{
        instance = $settings.instance
        module = $Project.Synthesis.top
        source = $netlist
        method = if ($check.engine -eq 'modelsim') { 'modelsim_describe' } else { 'vvp_scope' }
    }
    if (-not [IO.File]::Exists($netlist) -or (Get-FileHash -LiteralPath $netlist).Hash -cne $result.netlistSha256 -or
        ($result['exportedSha256'] -and (-not [IO.File]::Exists($generated) -or (Get-FileHash -LiteralPath $generated).Hash -cne $result.exportedSha256))) {
        $result.status = 'error'
        $result.reason = 'netlist_input_changed'
        $result.diagnostic = 'The simulation netlist changed during the public run.'
        return $result
    }
    if ($result['sdf']) {
        $sdf = $result.sdf
        if (-not [IO.File]::Exists($sdf.path) -or -not [IO.File]::Exists($result.exportedSdfPath) -or
            (Get-FileHash -LiteralPath $sdf.path).Hash -cne $sdf.sha256 -or
            (Get-FileHash -LiteralPath $result.exportedSdfPath).Hash -cne $sdf.sha256) {
            $sdf.status = 'input_changed'
            Set-RtlHardwareGateFailure $result 'error' 'netlist_input_changed' 'The routed SDF changed during simulation.'
            return $result
        }
        Add-RtlSdfCoverage $result $settings['sdfCoverage'] $logs
        Add-RtlSdfRuntime $result $check $settings['sdfRuntime'] $logs
        if ($replay['NativeVcd']) {
            Add-RtlSdfWaveform $result $check $replay.Waveform $logs -NativePins $replay['NativeVcdPins'] `
                -IncludeNativePins:($policy -and $policy['requiredHold'])
        }
    }
    if ($check.status -ne 'passed') {
        $nativeError = if ($settings['sdfRuntime']) { $result.sdf.runtime.primaryError }
        if ($nativeError) {
            $message = "ModelSim $($nativeError.check) violation at $($nativeError.simulationTime) $($nativeError.simulationTimeUnit) in '$($nativeError.instance)'. $($nativeError.arguments)"
            Set-RtlHardwareGateFailure $result 'failed' 'netlist_sdf_timing_violation' $message $check.firstError
        } else {
            $result.status = 'failed'
            $result.reason = 'netlist_simulation_failed'
            $result.diagnostic = "$vendor $mode netlist failed the original public testbench '$($result.case)'. $($check.diagnostic)"
        }
    } elseif ($settings['sdfCoverage'] -and $result.sdf.coverage.status -cne 'passed') {
        $coverage = $result.sdf.coverage
        if ($coverage.status -ceq 'unavailable') {
            Set-RtlHardwareGateFailure $result 'error' 'netlist_sdf_coverage_unavailable' $coverage.diagnostic
        } else {
            Set-RtlHardwareGateFailure $result 'failed' 'netlist_sdf_coverage_failed' $coverage.diagnostic
        }
    } elseif ($settings['sdfRuntime'] -and $result.sdf.runtime.status -cne 'passed') {
        $runtime = $result.sdf.runtime
        if ($runtime.status -ceq 'unavailable') {
            Set-RtlHardwareGateFailure $result 'error' 'netlist_sdf_runtime_unavailable' $runtime.diagnostic
        } else {
            Set-RtlHardwareGateFailure $result 'failed' 'netlist_sdf_runtime_failed' $runtime.diagnostic
        }
    }
    return $result
}
