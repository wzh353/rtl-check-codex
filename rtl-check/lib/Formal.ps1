. (Join-Path $PSScriptRoot 'Elaboration.ps1')
. (Join-Path $PSScriptRoot 'FormalCovers.ps1')
. (Join-Path $PSScriptRoot 'FormalFeedback.ps1')
. (Join-Path $PSScriptRoot 'EarliestFormalCovers.ps1')
. (Join-Path $PSScriptRoot 'FormalReachability.ps1')
. (Join-Path $PSScriptRoot 'FormalSymbolicInputs.ps1')
. (Join-Path $PSScriptRoot 'FormalReplay.ps1')
. (Join-Path $PSScriptRoot 'FormalInduction.ps1')
. (Join-Path $PSScriptRoot 'FormalReset.ps1')
. (Join-Path $PSScriptRoot 'FormalMulticlock.ps1')

function Read-RtlFormalSettings($Project, $Settings) {
    if ($Settings -isnot [System.Collections.IDictionary]) { throw 'formal must be an object.' }
    foreach ($key in $Settings.Keys) {
        if ($key -cnotin @('top','parameters','sources','clock','clocks','depth','executable','requiredCovers','earliestCovers','reachabilityExemptions','replay','induction')) { throw "Unknown formal field '$key'." }
    }
    $identifier = '\A[A-Za-z_][A-Za-z0-9_$]*\z'
    if ($Settings['top'] -isnot [string] -or $Settings['top'] -cnotmatch $identifier) {
        throw 'formal.top must name the formal harness or design module.'
    }
    if ($Settings.Contains('clock') -and ($Settings['clock'] -isnot [string] -or $Settings['clock'] -cnotmatch $identifier)) {
        throw 'formal.clock must name the single rising-edge clock port.'
    }
    if ($Settings.Contains('clock') -and $Settings.Contains('clocks')) { throw 'Choose either formal.clock or formal.clocks.' }
    $clocks = @(if ($Settings.Contains('clocks')) { Read-RtlFormalClocks $Settings.clocks })
    $depth = $Settings['depth']
    if (($depth -isnot [int] -and $depth -isnot [long]) -or $depth -lt 1 -or $depth -gt [int]::MaxValue) {
        throw 'formal.depth must be a positive integer.'
    }
    if ($Settings.Contains('sources') -and $Settings['sources'] -isnot [array]) {
        throw 'formal.sources must be an array of Verilog harness files.'
    }
    $sources = @(foreach ($file in $Settings['sources']) {
        $path = Resolve-RtlProjectItem $Project.Root $file
        if ([IO.Path]::GetExtension($path) -notin @('.sv', '.v') -or $path -in $Project.Sources) {
            throw "Expected a separate formal Verilog harness file: $file"
        }
        $path
    })
    if (@($sources | Sort-Object -Unique).Count -ne $sources.Count) { throw 'List each formal harness file once.' }
    $unsupportedInclude = $Project.IncludeDirs | Where-Object { $_ -match '[\s";#]' } | Select-Object -First 1
    if ($unsupportedInclude) {
        throw "Yosys requires an unquoted include directory argument. The configured include directory cannot be passed: $unsupportedInclude"
    }
    $executable = if ($Settings.Contains('executable')) {
        if ($Settings['executable'] -isnot [string] -or [string]::IsNullOrWhiteSpace($Settings['executable'])) {
            throw 'formal.executable must be the path to Yosys.'
        }
        [IO.Path]::GetFullPath($Settings['executable'], $Project.Root)
    }
    $required = @(Read-RtlFormalCoverLabels $Settings 'requiredCovers')
    $earliest = @(Read-RtlFormalCoverLabels $Settings 'earliestCovers')
    $exemptions = @(if ($Settings.Contains('reachabilityExemptions')) { Read-RtlFormalReachabilityExemptions $Settings.reachabilityExemptions })
    $induction = if ($Settings.Contains('induction')) { Read-RtlInductionSettings $Settings.induction ([int]::MaxValue-1) 'formal.induction' }
    $replay = if ($Settings.Contains('replay')) {
        $binding = $Settings['replay']
        if ($binding -isnot [System.Collections.IDictionary] -or
            $binding['dut'] -isnot [string] -or $binding.dut -cnotmatch $identifier -or $binding.dut -ceq $Settings.top) {
            throw 'formal.replay needs a dut module instantiated below the formal top.'
        }
        foreach ($key in $binding.Keys) {
            if ($key -cnotin 'dut','reuseStimuli','outputGuards','outputMasks') { throw "Unknown formal.replay field '$key'." }
        }
        if ($binding.Contains('reuseStimuli') -and $binding.reuseStimuli -isnot [bool]) {
            throw 'formal.replay.reuseStimuli must be a boolean.'
        }
        $replaySettings = @{dut=$binding.dut;reuseStimuli=[bool]$binding['reuseStimuli']}
        if ($binding.Contains('outputGuards')) {
            $guards = Read-RtlOutputGuards $binding['outputGuards'] 'formal.replay.outputGuards'
            if ($guards.psbase.Count) { $replaySettings.outputGuards = $guards }
        }
        if ($binding.Contains('outputMasks')) {
            $masks = Read-RtlReplayOutputMasks $binding['outputMasks'] $replaySettings['outputGuards']
            if ($masks.psbase.Count) { $replaySettings.outputMasks = $masks }
        }
        $replaySettings
    }
    $parameters = if ($Settings.top -ceq $Project.Top -and !$Settings.Contains('parameters')) { $Project.Parameters }
        else { Read-RtlParameters $Settings 'formal.parameters' }
    return @{ top = $Settings['top']; parameters = $parameters; depth = [int]$depth; clock = $Settings['clock']; clocks=$clocks; sources = $sources
        executable = $executable; requiredCovers = $required; earliestCovers = $earliest; reachabilityExemptions = $exemptions; replay = $replay; induction = $induction }
}

function Find-RtlYosys([string]$Executable, [string]$Option = 'formal.executable') {
    if ($Executable) {
        if (-not [IO.File]::Exists($Executable)) { throw "Yosys was not found: $Executable" }
        return $Executable
    }
    foreach ($name in @('yosys', 'yowasp-yosys')) {
        $tool = Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($tool) { return $tool.Source }
    }
    throw "Yosys was not found. Add yosys or yowasp-yosys to PATH or set $Option."
}

function ConvertTo-RtlYosysPath([string]$Path) {
    if ($Path -match '["\r\n\x00]') { throw 'A formal input path must fit in one quoted Yosys argument.' }
    return '"./' + $Path + '"'
}

function Test-RtlFormalClock($Module, [string]$Clock, [switch]$AllowAsyncReset) {
    if ($Clock) {
        $port = $Module.ports[$Clock]
        if (-not $port -or $port.direction -cne 'input' -or $port.bits.Count -ne 1 -or $port.bits[0] -is [string]) {
            return $false
        }
        $clockBit = $port.bits[0]
    }
    foreach ($cell in $Module.cells.Values) {
        if ($cell.type -ceq '$check') {
            if (!$Clock -or $cell.parameters.TRG_ENABLE -cnotmatch '^0*1$' -or
                $cell.parameters.TRG_WIDTH -cnotmatch '^0*1$' -or $cell.parameters.TRG_POLARITY -cnotmatch '^0*1$' -or
                $cell.connections.TRG.Count -ne 1 -or $cell.connections.TRG[0] -is [string] -or
                $cell.connections.TRG[0] -ne $clockBit) { return $false }
        } elseif ($cell.type -ceq '$dff' -or ($AllowAsyncReset -and $cell.type -cin '$adff','$adffe')) {
            if (-not $Clock -or $cell.connections.CLK.Count -ne 1 -or $cell.connections.CLK[0] -is [string] -or
                $cell.connections.CLK[0] -ne $clockBit -or $cell.parameters.CLK_POLARITY -cnotmatch '\A0*1\z') { return $false }
        } elseif ($cell.connections.Contains('CLK') -or $cell.type -match '^\$(?:.*ff.*|.*latch.*|sr)$') {
            return $false
        }
        if ($Clock) {
            foreach ($port in $cell.connections.Keys) {
                if ($cell.type -ceq '$check' -and $port -ceq 'TRG') { continue }
                if ($port -ne 'CLK' -and $cell.connections[$port] -ccontains $clockBit) { return $false }
            }
        }
    }
    return $true
}

function Read-RtlFormalQueries([string]$Log, [string]$Marker, [string[]]$Queries, [switch]$IncludeProgress) {
    $result = [ordered]@{}
    $query = $null
    $reader = [IO.File]::OpenText($Log)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line.StartsWith("$Marker ", [StringComparison]::Ordinal)) {
                if ($query -or $result.psbase.Count -ge $Queries.Count -or
                    $line -cne "$Marker $($Queries[$result.psbase.Count])") { return }
                $query = $Queries[$result.psbase.Count]
                continue
            }
            $outcome = switch -CaseSensitive ($line.Trim()) {
                'SAT solving finished - model found:' { 'feasible' }
                'SAT solving finished - no model found.' { 'infeasible' }
                'SAT proof finished - model found: FAIL!' { 'refuted' }
                'SAT proof finished - no model found: SUCCESS!' { 'proved' }
            }
            if ($outcome) {
                if (-not $query) { return }
                if ($IncludeProgress -and (($query -ceq 'assumptions') -ne ($outcome -cin @('feasible','infeasible')))) { return }
                $result[$query] = $outcome
                $query = $null
            }
        }
    } finally { $reader.Dispose() }
    if ($IncludeProgress) { return [ordered]@{outcomes=$result; active=$query} }
    if ($result.psbase.Count -eq $Queries.Count) { return $result }
}

function Read-RtlFormalWitness([string]$Path, [int]$Depth) {
    $trace = [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
    $lengths = @($trace.signal | ForEach-Object { ([string]$_.wave).Length } | Sort-Object -Unique)
    if ($lengths.Count -ne 1 -or $lengths[0] -notin $Depth, ($Depth + 1)) {
        throw 'Yosys returned a witness with an unexpected number of sampling steps.'
    }
    # Without an initial-state row, WaveJSON starts directly at SAT step 1.
    # Add an unobserved frame zero in memory. It consumes no vector data.
    if ($lengths[0] -eq $Depth) {
        foreach ($signal in $trace.signal) { $signal.wave = 'x' + $signal.wave }
    }
    $trace
}

function Set-RtlFormalWitnessNames($Module, [string]$Tag, $Bindings) {
    # Yosys 0.71 emits signal names verbatim inside WaveJSON strings. Flattened
    # $past registers may contain backslashes even when all RTL ports are simple.
    $ports = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $index = 0
    foreach ($name in @($Module.netnames.Keys)) {
        if ($name -notmatch '[\\"\x00-\x1f]') { continue }
        do {
            $alias = "${Tag}_trace_$index"
            $index++
        } while ($Module.netnames.Contains($alias) -or $Module.ports.Contains($alias) -or $Module.cells.Contains($alias))
        $Module.netnames[$alias] = $Module.netnames[$name]
        $Module.netnames.Remove($name)
        if ($null -ne $Bindings) { $Bindings[$alias] = $name }
        if ($Module.ports.Contains($name)) {
            $Module.ports[$alias] = $Module.ports[$name]
            $Module.ports.Remove($name)
            $ports[$alias] = $name
        }
    }
    $ports
}

function Find-RtlFormalViolations($Witness, $Properties, [int]$Depth) {
    $waves = @{}
    foreach ($signal in $Witness['signal']) { $waves[$signal.name] = [string]$signal.wave }
    foreach ($property in $Properties) {
        $enable = [string]$waves[$property.enable]
        $condition = [string]$waves[$property.condition]
        if ($enable.Length -ne ($Depth + 1) -or $condition.Length -ne ($Depth + 1)) { continue }
        $enabled = $value = '?'
        for ($step = 1; $step -le $Depth; $step++) {
            if ($enable[$step] -ne '.') { $enabled = $enable[$step] }
            if ($condition[$step] -ne '.') { $value = $condition[$step] }
            if ($enabled -eq '1' -and $value -eq '0') {
                [ordered]@{ id = $property.id; file = $property.file; line = $property.line; step = $step }
                break
            }
        }
    }
}

function ConvertTo-RtlFormalWitnessSteps($Witness, $Ports, [int]$LastStep, [int]$FirstStep = 1, $PortNames = $null) {
    $rows = @(for ($step = $FirstStep; $step -le $LastStep; $step++) {
        [ordered]@{
            step = $step
            inputs = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            outputs = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        }
    })
    $symbolicSeen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($signal in $Witness['signal']) {
        $name = $signal.name
        if ($PortNames -and $PortNames.Contains($name)) { $name = $PortNames[$name] }
        $port = $Ports[$name]
        $direction = if ($port -is [System.Collections.IDictionary]) { $port.direction } else { $port }
        if ($direction -cnotin 'input','output','symbolic') { continue }
        $field=if ($direction -ceq 'symbolic') {
            if (!$symbolicSeen.Add($name)) { throw "Duplicate symbolic input '$name' in native WaveJSON." }
            'symbolicInputs'
        } else { "${direction}s" }
        $wave = [string]$signal.wave
        $data = @($signal['data'] | Where-Object { $null -ne $_ })
        $next = 0
        $value = $null
        for ($step = 0; $step -le $LastStep -and $step -lt $wave.Length; $step++) {
            switch -Regex ($wave[$step]) {
                '[=4]' { $value = if ($next -lt $data.Count) { $data[$next++] } }
                '[01xz]' { $value = [string]$wave[$step] }
                '[.]' { }
                default { $value = $null }
            }
            if ($step -ge $FirstStep) {
                $row=$rows[$step-$FirstStep]
                if (!$row.Contains($field)) { $row[$field]=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal) }
                $row[$field][$name]=$value
            }
        }
    }
    foreach ($row in $rows) {
        foreach ($field in @($row.Keys | Where-Object { $_ -cin 'inputs','outputs','symbolicInputs' })) {
            $decimals = Get-RtlFormalDecimals $row[$field] $Ports
            if ($decimals.psbase.Count) {
                $row['decimal'+[char]::ToUpperInvariant($field[0])+$field.Substring(1)] = $decimals
            }
        }
    }
    return $rows
}

function Set-RtlFormalCounterexample($Result, $Vcd, $Witness, [int]$Depth, $Ports, $PortNames, $Log, $StepsPath) {
    if (![IO.File]::Exists($Vcd) -or [IO.FileInfo]::new($Vcd).Length -eq 0 -or ![IO.File]::Exists($Witness)) {
        throw 'Yosys did not provide a usable VCD and witness for the refuted assertion.'
    }
    $trace = Read-RtlFormalWitness $Witness $Depth
    $violations = @(Find-RtlFormalViolations $trace $Result.properties $Depth | Sort-Object { $_.step })
    if (!$violations.Count) { throw 'The witness contains no enabled assertion with a false condition.' }
    $first = $violations[0]
    $steps = @(ConvertTo-RtlFormalWitnessSteps $trace $Ports $first.step -PortNames $PortNames)
    [IO.File]::WriteAllText($StepsPath, (ConvertTo-Json -InputObject $steps -Depth 8))
    $Result.violations = $violations
    $Result.counterexamplePath = $Vcd
    $Result.witnessPath = $Witness
    $Result.stepsPath = $StepsPath
    $Result.failureSamples = @($steps | Select-Object -Last 2)
    $message = "Formal assertion '$($first.id)' failed at step $($first.step)."
    $firstError = @{file=$first.file; inputFile=$first.file; line=$first.line; message=$message; text=$message; log=$Log}
    $Result.firstError = $firstError
    Set-RtlHardwareGateFailure $Result 'failed' 'assertion_failed' $message $firstError
}

function Invoke-RtlFormalScript($Executable, [string]$Script, [string]$Work, [string]$LogPrefix, [int]$TimeoutSeconds) {
    $path = New-RtlToolPath $Work
    try {
        $process = Invoke-RtlYosysProcess $Executable @('-Q','-s',$Script) $path.execution $LogPrefix $TimeoutSeconds
        Restore-RtlReportedToolPath $process $path
        $process
    } finally { Remove-RtlToolPath $path }
}

function Write-RtlFormalPreparation($Project, [string]$Work, [string]$BlackBox, [string[]]$BoundaryTypes = @()) {
    $settings = $Project.Formal
    $include = @(foreach ($path in $Project.IncludeDirs) { "-I./$path" })
    $files = @(if ($Project.Defines.Count) {
        # A separate source header preserves spaces, quotes and Verilog literals
        # without passing user macro values through the Yosys command parser.
        $header = 'rtlcheck_defines_' + [guid]::NewGuid().ToString('N') + '.vh'
        $lines = @(foreach ($macro in $Project.Defines) {
            $parts = $macro -split '=', 2
            $value = if ($parts.Count -eq 2) { $parts[1] } else { '1' }
            '`define ' + $parts[0] + ' ' + $value
            ''
        })
        [IO.File]::WriteAllLines((Join-Path $Work $header), [string[]]$lines)
        ConvertTo-RtlYosysPath $header
    })
    $files += @($Project.Sources + $settings.sources | ForEach-Object { ConvertTo-RtlYosysPath $_ })
    # The selected hierarchy can override parameters inside IP even when the
    # formal top itself has no overrides.
    $frontend = @('read_verilog', '-formal', '-sv', '-defer')
    $read = ($frontend + $include + $files) -join ' '
    # Let Yosys preserve initial-only constraints via $initstate. Keep explicit
    # edge triggers intact until their flattened clock and polarity are verified.
    $specialization = New-RtlYosysTop $settings.top $settings.parameters $Work
    $prepare = @($read)
    $lower = @('async2sync t:$check r:TRG_WIDTH=0 %i', 'chformal -lower t:$check r:TRG_ENABLE=0 %i')
    # SAT needs mapped registers. The native observer needs an array read
    # so that an X/Z address yields an unknown word instead of merging lanes.
    if (!$BlackBox) { $lower += 'memory_map' }
    $lower += @('dffunmap', 'opt_clean', 'check -assert', 'write_json prepared.json')
    if ($BlackBox) {
        $hierarchy = @(if ($specialization.commands.Count) { $specialization.commands }
            else { "hierarchy -check -top $($settings.top)" })
        $types = "$BlackBox A:hdlname=$BlackBox"
        # Constant folding can be required even to elaborate a legal IP.
        # Copy only its interface. Re-read the harness without folding away
        # operators the original simulator must evaluate on X/Z.
        $observe = ($frontend + '-noopt' + $include + $files) -join ' '
        $prepare += $hierarchy
        $observerHierarchy = $hierarchy
        if ($BoundaryTypes.Count -gt 1) {
            # Retain Yosys's own specialization names so its blackbox port
            # resolution can use the exact interfaces for the original typed
            # overrides. The base name keeps the overrides on each cell.
            $boxes = "=$BlackBox =A:hdlname=$BlackBox"
            $prepare += @("select -assert-mod-count $($BoundaryTypes.Count) $types", "blackbox $types")
            if ($BlackBox -cnotin $BoundaryTypes) { $prepare += "copy $($BoundaryTypes[0]) $BlackBox" }
            $prepare += @("design -copy-to rtlcheck_boundary $boxes", 'proc -ifx -noopt', 'write_json boundary-reference.json')
            $restore = @("design -copy-from rtlcheck_boundary =$BlackBox", "setattr -mod -set dynports 1 =$BlackBox")
            # A hierarchy pass uses and then removes the cached interfaces.
            # The typed top wrapper also runs hierarchy after uniquifying.
            $variants = "=A:hdlname=$BlackBox =$BlackBox %d"
            $observerHierarchy = @(foreach ($command in $hierarchy) {
                if ($command.StartsWith('hierarchy ')) {
                    "design -copy-from rtlcheck_boundary $variants"
                    $command
                    "select -assert-none $variants"
                } else { $command }
            })
        } else {
            $prepare += @("tee -o boundary-types.txt select -list-mod $types", "select -assert-mod-count 1 $types",
                "design -copy-to rtlcheck_boundary -as $BlackBox $types")
            $restore = @("design -copy-from rtlcheck_boundary $BlackBox", "blackbox $BlackBox")
        }
        $prepare += @('design -reset', 'design -reset-vlog', $observe, ('delete $abstract\' + $BlackBox)) + $restore + $observerHierarchy
        $prepare += @('proc -ifx -noopt', 'memory_collect', 'write_json hierarchy.json', 'write_rtlil hierarchy.il')
        [IO.File]::WriteAllLines((Join-Path $Work 'lower.ys'),(@('flatten','future') + $lower))
    } else { $prepare += $specialization.commands + @("prep -top $($specialization.top) -flatten") + $lower }
    $script = if ($BoundaryTypes.Count -gt 1) { 'prepare-instances.ys' }
        elseif ($BlackBox) { 'prepare-configured.ys' } else { 'prepare.ys' }
    [IO.File]::WriteAllLines((Join-Path $Work $script), $prepare)
    return $specialization.top
}

function Invoke-RtlFormalCheck($Project, [string]$ReferenceRoot, [System.Collections.IDictionary]$Overrides,
                               [string]$LogDirectory, [int]$TimeoutSeconds) {
    $settings = $Project.Formal
    $logs = Join-Path $LogDirectory 'formal'
    $work = Join-Path $logs 'work'
    $inputs = @($Project.Sources + $settings.sources + $Project.SupportFiles | Sort-Object -Unique)
    Copy-RtlInputs $Project $ReferenceRoot $work -Files $inputs
    if ($Overrides) { Write-RtlFiles $work $Overrides }
    $inputSha = Get-RtlInputDigest $work $inputs
    $modelTop = Write-RtlFormalPreparation $Project $work
    Write-RtlProgress 'Preparing the bounded formal model with Yosys...' 'formal'
    $process = Invoke-RtlFormalScript $settings.executable 'prepare.ys' $work (Join-Path $logs 'prepare') $TimeoutSeconds
    $result = [ordered]@{
        status = 'passed'; reason = $null; diagnostic = $null; firstError = $null
        depth = $settings.depth; clock = $settings.clock; top = $settings.top
        inputSha256 = $inputSha; inputFiles = $inputs; modelTop = $modelTop
        elaboration = Get-RtlFormalElaboration $Project $inputSha
        preparedModel = Join-Path $work 'prepared.json'; proofModel = $null; properties = @()
        assumptionCount = $null; assumptionsFeasible = $null; reachedCount = 0
        violations = @(); counterexamplePath = $null; witnessPath = $null; stepsPath = $null; failureSamples = @()
        prepare = $process; process = $process
    }
    if ($Project.Defines.Count) { $result.defines = @($Project.Defines) }
    if ($settings['induction']) { $result.induction = [ordered]@{} + $settings.induction }
    if (!$inputSha -or (Get-RtlInputDigest $work $inputs) -cne $inputSha) {
        Set-RtlHardwareGateFailure $result 'error' 'formal_input_changed' 'The copied HDL or support files changed while Yosys prepared the model.'
        return $result
    }
    if ($process.timedOut) {
        Set-RtlHardwareGateFailure $result 'error' 'formal_preparation_timeout' "Yosys model preparation timed out after $TimeoutSeconds seconds."
        return $result
    }
    if ($process.exitCode -ne 0 -or -not [IO.File]::Exists($result.preparedModel)) {
        Set-RtlHardwareGateFailure $result 'error' 'formal_preparation_error' 'Yosys could not prepare the formal model.'
        return $result
    }
    try {
        $model = [IO.File]::ReadAllText($result.preparedModel) | ConvertFrom-Json -AsHashtable
        $module = $model.modules[$modelTop]
    }
    catch {
        Set-RtlHardwareGateFailure $result 'error' 'invalid_formal_model' 'Yosys did not produce readable formal model metadata.'
        return $result
    }
    $commonStep = [bool]$settings['clocks'] -or ($module -and !$settings.clock -and
        ($module.cells.Values | Where-Object type -CEQ '$ff' | Select-Object -First 1))
    if (-not $module -or (!$commonStep -and -not (Test-RtlFormalClock $module $settings.clock -AllowAsyncReset))) {
        Set-RtlHardwareGateFailure $result 'error' 'unsupported_clock' 'Bounded SAT requires combinational logic or a single rising-edge clock on the configured input.'
        return $result
    }
    $sampledModel = if ($commonStep) { Convert-RtlFormalMultipleClocks $settings $result $module $work $logs $TimeoutSeconds }
        else { Convert-RtlFormalAsyncReset $settings $result $module $work $logs $TimeoutSeconds }
    if ($result.status -ceq 'error') { return $result }
    if ($sampledModel) {
        $model = $sampledModel
        $module = $model.modules[$modelTop]
        if ((Get-RtlInputDigest $work $inputs) -cne $inputSha) {
            Set-RtlHardwareGateFailure $result 'error' 'formal_input_changed' 'The formal input snapshot changed during asynchronous reset preparation.'
            return $result
        }
    }
    $triggered = @($module.cells.GetEnumerator() | Where-Object { $_.Value.type -ceq '$check' })
    if ($triggered.Count) {
        $sites = [Collections.Generic.List[object]]::new()
        foreach ($entry in $triggered) {
            $cell = $entry.Value
            $kind = $cell.parameters.FLAVOR
            if ($kind -cnotin 'assert','assume','cover') {
                Set-RtlHardwareGateFailure $result 'error' 'unsupported_clocked_check' "Unsupported clocked formal action '$kind'."
                return $result
            }
            # Each SAT step samples the inputs and current Q immediately before
            # its active edge. A and EN already describe that same sample.
            $module.cells[$entry.Key] = @{
                type=('$' + $kind); hide_name=$cell.hide_name; attributes=$cell.attributes; parameters=@{}
                port_directions=@{A='input'; EN='input'}; connections=@{A=$cell.connections.A; EN=$cell.connections.EN}
            }
            $site = [ordered]@{id=$entry.Key; kind=$kind; file=$null; line=$null}
            Set-RtlFormalSourceLocation $site $cell $work
            $sites.Add($site)
        }
        $result.clockedChecks = [ordered]@{clock=$settings.clock; edge='posedge'; samplePhase='before_edge'; sites=$sites.ToArray()}
    }
    $result.assumptionCount = @($module.cells.Values | Where-Object type -CEQ '$assume').Count
    $assertions = @($module.cells.GetEnumerator() | Where-Object { $_.Value.type -ceq '$assert' })
    $coverCells = @($module.cells.GetEnumerator() | Where-Object { $_.Value.type -ceq '$cover' })
    $required = @($settings.requiredCovers)
    if ($coverCells.Count -or $required.Count -or $settings['earliestCovers']) {
        $result.covers = @()
        $result.coverOnly = !$assertions.Count
        $result.reachedCoverCount = 0
        $result.missingRequiredCovers = @()
        $names = @($coverCells | ForEach-Object Key)
        $unknown = @($required + $settings.earliestCovers | Where-Object { $_ -and $_ -cnotin $names } | Select-Object -Unique)
        if ($unknown.Count) {
            Set-RtlHardwareGateFailure $result 'error' 'unknown_cover' "Requested cover labels were not found in the prepared model: $($unknown -join ', ')."
            return $result
        }
    }
    if (-not $assertions.Count -and (!$required.Count -or $settings['induction'])) {
        Set-RtlHardwareGateFailure $result 'error' 'no_assertions' 'Yosys prepared no assertions to verify.'
        return $result
    }

    $tag = 'rtlcheck_formal_' + [guid]::NewGuid().ToString('N').Substring(0, 10)
    $ports = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $result.portTypes = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($name in $module.ports.psbase.Keys) {
        $port = $module.ports[$name]
        $type = Get-RtlFormalSignalType $port $port.direction
        $result.portTypes[$name] = $type
        if ($name -cne $settings.clock) { $ports[$name] = $type }
    }
    if ($settings['replay']) {
        $symbolic=@(Add-RtlFormalSymbolicWitnessPorts $module $ports $tag)
        if ($symbolic.Count) { $result.symbolicInputs=$symbolic }
    }
    $activation = [Collections.Generic.List[string]]::new()
    $queryIds = [Collections.Generic.List[string]]::new()
    $queryIds.Add('assumptions')
    $sat = "sat -seq $($settings.depth) -set-assumes"
    $result.properties = @(for ($index = 0; $index -lt $assertions.Count; $index++) {
        $assertion = $assertions[$index]
        $property = [ordered]@{ id = $assertion.Key; file = $null; line = $null; reached = $null; query = $null }
        Set-RtlFormalSourceLocation $property $assertion.Value $work
        foreach ($pair in @(@{port='EN'; key='enable'}, @{port='A'; key='condition'})) {
            $alias = "$tag$($index)_$($pair.key)"
            $bits = @($assertion.Value.connections[$pair.port])
            $module.netnames[$alias] = @{ hide_name = 0; bits = $bits; attributes = @{} }
            $module.ports[$alias] = @{ direction = 'output'; bits = $bits }
            $property[$pair.key] = $alias
        }
        $enable = $assertion.Value.connections.EN[0]
        if ($enable -is [string] -and $enable -cin @('0', '1')) {
            $property.reached = $enable -ceq '1'
        } else {
            $queryId = "enable-$index"
            $queryIds.Add($queryId)
            $activation.Add("log $tag $queryId")
            $activation.Add("$sat -prove $($property.enable) 0")
            $property.query = $queryId
        }
        $property
    })
    if ($coverCells.Count) {
        $result.covers = @(Add-RtlFormalCoverQueries $module $coverCells $required $tag $sat $queryIds $activation $work)
    }
    if ($settings['clocks']) { Add-RtlFormalInitialClocks $module $settings.clocks $tag }
    $portNames = Set-RtlFormalWitnessNames $module $tag
    if ($portNames.Count) { $result.witnessPortNames = $portNames }
    $result.proofModel = Join-Path $work 'proof-model.json'
    [IO.File]::WriteAllText($result.proofModel, ($model | ConvertTo-Json -Depth 80))
    if ($commonStep -or $settings['earliestCovers'] -or $settings['induction']) {
        $result.proofModelSha256=(Get-FileHash -LiteralPath $result.proofModel).Hash
    }
    $proof = @('read_json proof-model.json', "log $tag assumptions", "$sat -show-ports") + $activation.ToArray()
    if ($assertions.Count) {
        $queryIds.Add('proof')
        $proof += @("log $tag proof", "$sat -prove-asserts -show-ports -dump_vcd counterexample.vcd -dump_json witness.json -verify")
    }
    [IO.File]::WriteAllLines((Join-Path $work 'prove.ys'), $proof)

    Write-RtlProgress "Checking formal properties for $($settings.depth) steps..." 'formal'
    $process = Invoke-RtlFormalScript $settings.executable 'prove.ys' $work (Join-Path $logs 'prove') $TimeoutSeconds
    $result.process = $process
    if ($commonStep) {
        $verifiedModel = Get-FileHash -LiteralPath $result.proofModel -ErrorAction SilentlyContinue
        if (!$verifiedModel -or $verifiedModel.Hash -cne $result.proofModelSha256) {
            Set-RtlHardwareGateFailure $result 'error' 'formal_model_changed' 'The multiclock proof model changed during the solver run.'
            return $result
        }
    }
    $parsed = if ([IO.File]::Exists($process.stdout)) { Read-RtlFormalQueries $process.stdout $tag $queryIds.ToArray() -IncludeProgress }
    $queries = if ($parsed) { $parsed.outcomes }
    if ($process.timedOut) {
        $progress = [ordered]@{logStatus='unverified'; total=$queryIds.Count; completed=$null; active=$null; outcomes=$null}
        $message = "Yosys timed out after $TimeoutSeconds seconds at bounded depth $($settings.depth)."
        if ($parsed) {
            $progress.logStatus = 'verified_prefix'
            $progress.completed = $queries.psbase.Count
            $progress.active = $parsed.active
            $progress.outcomes = $queries
            $message += " The log confirms $($progress.completed) of $($progress.total) SAT query results."
            if ($progress.active) { $message += " The last recorded active query was '$($progress.active)'." }
        }
        $result.queryProgress = $progress
        Set-RtlHardwareGateFailure $result 'error' 'formal_solver_timeout' $message
        if (!$parsed -or !$queries.Contains('assumptions')) { return $result }
    } elseif (!$parsed -or $queries.psbase.Count -ne $queryIds.Count) {
        Set-RtlHardwareGateFailure $result 'error' 'formal_solver_error' 'Yosys did not complete the required SAT queries.'
        return $result
    }
    $result.assumptionsFeasible = $queries['assumptions'] -ceq 'feasible'
    if (-not $result.assumptionsFeasible) {
        if (!$process.timedOut) { Set-RtlHardwareGateFailure $result 'error' 'inconsistent_assumptions' 'No input sequence satisfies the formal assumptions within the checked depth.' }
        return $result
    }
    foreach ($property in $result.properties) {
        if ($property.query -and $queries.Contains($property.query)) { $property.reached = $queries[$property.query] -ceq 'refuted' }
        if ($property.reached) { $result.reachedCount++ }
    }
    $coverError = $null
    foreach ($cover in $result['covers']) {
        if (!$queries.Contains($cover.query)) { continue }
        try {
            Set-RtlFormalCoverEvidence $cover $queries[$cover.query] $work $ports $settings.depth $portNames
            if ($cover.reached) { $result.reachedCoverCount++ }
            elseif ($cover.required) { $result.missingRequiredCovers += $cover.id }
        } catch { $coverError = $_.Exception.Message; $result.coverDiagnostic = $coverError }
    }
    if ($process.timedOut) { return $result }
    if ($settings['earliestCovers']) {
        Add-RtlEarliestFormalCovers $settings $result $ports $portNames $TimeoutSeconds
    }
    if ((!$assertions.Count -or $queries['proof'] -ceq 'proved') -and $process.exitCode -eq 0) {
        $unreached = @($result.properties | Where-Object { -not $_.reached } | ForEach-Object id)
        if ($settings['reachabilityExemptions']) {
            try {
                $result.reachabilityExemptions = @(Resolve-RtlFormalReachabilityExemptions $settings.reachabilityExemptions $result.properties $inputs $work)
                $exempt = @($result.reachabilityExemptions | Where-Object applied | ForEach-Object id)
                $unreached = @($unreached | Where-Object { $_ -cnotin $exempt })
            } catch {
                Set-RtlHardwareGateFailure $result 'error' 'invalid_reachability_exemption' $_.Exception.Message
                return $result
            }
        }
        if ($unreached.Count) {
            Set-RtlHardwareGateFailure $result 'error' 'assertion_not_reached' "Assertions never enabled within the checked depth: $($unreached -join ', ')."
        } elseif ($assertions.Count -and !$result.reachedCount) {
            Set-RtlHardwareGateFailure $result 'error' 'assertion_not_reached' 'No assertion enabled within the checked depth.'
        } elseif ($coverError) {
            Set-RtlHardwareGateFailure $result 'error' 'invalid_cover_evidence' $coverError
        } elseif ($coverCells.Count -and $result.missingRequiredCovers.Count) {
            Set-RtlHardwareGateFailure $result 'error' 'required_cover_not_reached' "Required covers not reached in $($settings.depth) steps under the active assumptions: $($result.missingRequiredCovers -join ', ')."
        } elseif ($settings['induction']) {
            Invoke-RtlFormalInduction $result $settings.executable $work $logs $ports $portNames $TimeoutSeconds
        }
        return $result
    }

    $vcd = Join-Path $work 'counterexample.vcd'
    $witness = Join-Path $work 'witness.json'
    if ($queries['proof'] -ceq 'refuted' -and $process.exitCode -eq 1) {
        try { Set-RtlFormalCounterexample $result $vcd $witness $settings.depth $ports $portNames $process.stdout (Join-Path $work 'counterexample-steps.json') }
        catch {
            Set-RtlHardwareGateFailure $result 'error' 'formal_solver_error' $_.Exception.Message
        }
        return $result
    }
    Set-RtlHardwareGateFailure $result 'error' 'formal_solver_error' 'Yosys did not provide a conclusive proof or a usable counterexample.'
    return $result
}
