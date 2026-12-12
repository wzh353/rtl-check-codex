. (Join-Path $PSScriptRoot 'FormalReplaySimulation.ps1')
. (Join-Path $PSScriptRoot 'FormalReplayMemory.ps1')

function Get-RtlReplaySites($Module) {
    foreach ($entry in $Module.cells.GetEnumerator()) {
        $cell = $entry.Value
        $kind = if ($cell.type -ceq '$check') { $cell.parameters.FLAVOR }
            elseif ($cell.type -cin '$assert','$assume','$cover') { $cell.type.Substring(1) }
        if ($kind -cin 'assert','assume','cover') {
            [ordered]@{id=$entry.Key; kind=$kind; src=[string]$cell.attributes.src}
        }
    }
}

function Find-RtlReplaySite($Site, [array]$Original, [array]$Observed) {
    $exact = @($Observed | Where-Object { $_.id -ceq $Site.id -and $_.kind -ceq $Site.kind -and $_.src -ceq $Site.src })
    if ($exact.Count -eq 1) { return $exact[0] }
    # Flattening with an opaque DUT can renumber anonymous properties. A
    # source span is sufficient only when it denotes one instance in both models.
    $same = { $_.kind -ceq $Site.kind -and $_.src -ceq $Site.src }
    $matches = @($Observed | Where-Object $same)
    if ($Site.src -and $matches.Count -eq 1 -and @($Original | Where-Object $same).Count -eq 1) { return $matches[0] }
}

function Get-RtlReplayNativeLeaves($Project, [string]$Work, $Hierarchy) {
    foreach ($entry in $hierarchy.GetEnumerator()) {
        $name=$entry.Key; $module=$entry.Value
        if ($module.attributes['top'] -cmatch '^0*1$' -or $name -cin $Project.Formal.top,$Project.Formal.replay.dut -or
            $name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z' -or !$module.attributes['src'] -or
            $module.attributes['blackbox'] -cmatch '^0*1$') { continue }
        $location=@{file=$null;line=$null}
        Set-RtlFormalSourceLocation $location $module $Work
        if ($location.file -cnotin $Project.Sources) { continue }
        # A leaf with a formal property or an unconstrained formal source must
        # stay inside the observer. Ordinary project leaves can execute the
        # original HDL, including the first activation of event-sensitive logic.
        if ($module.cells.Values | Where-Object {
            $hierarchy.Contains($_.type) -or $_.type -cin '$check','$assert','$assume','$cover',
                '$anyseq','$anyconst','$allseq','$allconst','$anyinit','$initstate'
        }) { continue }
        [ordered]@{module=$name;file=$location.file;line=$location.line}
    }
}

function Get-RtlReplayBoundaryInterfaces($Reference, $Hierarchy, [string]$Dut, [string[]]$Types) {
    $result = @(foreach ($module in $Reference.GetEnumerator()) {
        foreach ($instance in $module.Value.cells.GetEnumerator()) {
            $expected = $instance.Value
            if ($expected.type -cnotin $Types) { continue }
            $parent = $Hierarchy[$module.Key]
            $observed = if ($parent) { $parent.cells[$instance.Key] }
            $context = "$($module.Key).$($instance.Key)"
            if (!$observed -or $observed.type -cne $Dut -or
                $observed.connections.psbase.Count -ne $expected.connections.psbase.Count) {
                throw [NotSupportedException]::new("The native interface at '$context' differs from the configured design.")
            }
            $ports = [ordered]@{}
            foreach ($entry in $Reference[$expected.type].ports.GetEnumerator()) {
                $name = $entry.Key
                $port = $entry.Value
                $referenceBits = $expected.connections[$name]
                $nativeBits = $observed.connections[$name]
                if ($null -ne $referenceBits) {
                    if ($null -eq $nativeBits -or $referenceBits.Count -ne $nativeBits.Count -or
                        $expected.port_directions[$name] -cne $observed.port_directions[$name]) {
                        throw [NotSupportedException]::new("The native connection '$context.$name' differs from the configured design.")
                    }
                    for ($bit = 0; $bit -lt $referenceBits.Count; $bit++) {
                        if ($referenceBits[$bit] -is [string] -and $nativeBits[$bit] -is [string] -and $referenceBits[$bit] -cne $nativeBits[$bit]) {
                            throw [NotSupportedException]::new("The native constant on '$context.$name' differs from the configured design.")
                        }
                    }
                }
                $ports[$name] = [ordered]@{direction=$port.direction; width=$port.bits.Count; signed=[bool][int]$port['signed'];
                    offset=[int]$port['offset']; ascending=[bool]$port['upto']; connectedWidth=($nativeBits ?? @()).Count}
            }
            [ordered]@{parentModule=$module.Key; instance=$instance.Key; specializedModule=$expected.type; ports=$ports}
        }
    })
    $retained = 0
    foreach ($module in $Hierarchy.Values) { $retained += @($module.cells.Values.Where({$_.type -ceq $Dut})).Count }
    if (!$result.Count -or $result.Count -ne $retained) {
        throw [NotSupportedException]::new("The native '$Dut' instances differ from the configured design.")
    }
    $result
}

function New-RtlReplayMonitor($Project, $Formal, $Replay, [string]$Work, [string]$Tag, [int]$TimeoutSeconds) {
    $settings = $Project.Formal
    $dut = $settings.replay.dut
    $originalWork = [IO.Path]::GetDirectoryName($Formal.preparedModel)
    Copy-RtlInputs $Project $originalWork $Work -Files $Formal.inputFiles
    $inputSha = Get-RtlInputDigest $Work $Formal.inputFiles
    if ($inputSha -cne $Formal.inputSha256) { throw 'The formal snapshot changed before replay.' }
    $binding = Get-RtlFormalElaboration $Project $inputSha
    if ($binding.sha256 -cne $Formal.elaboration.sha256) { throw 'The HDL elaboration inputs changed after the proof.' }
    $variants = @()
    $modelTop = Write-RtlFormalPreparation $Project $Work $dut
    $Replay.prepare = Invoke-RtlReplayPreparation $settings.executable 'prepare-configured' $Work $TimeoutSeconds $Replay
    if ($Replay.prepare.exitCode -ne 0 -and !$Replay.prepare.timedOut) {
        $type = [regex]::Escape($dut)
        $selection = Select-String -LiteralPath $Replay.prepare.stderr -List -Pattern (
            "^ERROR: Assertion failed: selection contains ([0-9]+) modules? instead of the asserted 1: $type A:hdlname=$type$")
        if ($selection) {
            if ($selection.Matches[0].Groups[1].Value -ceq '0') {
                throw [NotSupportedException]::new("The formal harness contains no retained instance of '$dut'.")
            }
            $variants = @(Get-Content -LiteralPath (Join-Path $Work 'boundary-types.txt') |
                Where-Object { $_ -and $_ -cnotlike 'Warning: *' })
            if ($variants.Count -ne [int]$selection.Matches[0].Groups[1].Value -or
                $variants -cnotmatch '\A[A-Za-z_$][A-Za-z0-9_$\\=''?.:+-]*\z') {
                throw [NotSupportedException]::new("Yosys did not return a usable list of configured interfaces for '$dut'.")
            }
            $Replay.deferredPrepare = $Replay.prepare
            $modelTop = Write-RtlFormalPreparation $Project $Work $dut -BoundaryTypes $variants
            $Replay.prepare = Invoke-RtlReplayPreparation $settings.executable 'prepare-instances' $Work $TimeoutSeconds $Replay
        }
    }
    if ($Replay.prepare.exitCode -ne 0 -or $Replay.prepare.timedOut) {
        if ($Replay['initializerPreparation'] -and
            $Replay.initializerPreparation.reason -in 'initializer_not_proven_constant','initializer_feedback') {
            throw [NotSupportedException]::new('The memory initializer could not be reduced using verified binary constants. See initializerPreparation for its input cells and the Yosys diagnostic.')
        }
        throw 'Yosys could not elaborate the harness with the selected DUT as an external module.'
    }
    if ((Get-RtlInputDigest $Work $Formal.inputFiles) -cne $inputSha) { throw 'The formal inputs changed during replay preparation.' }
    $Replay.elaborationSha256 = $binding.sha256
    $hierarchy=(Get-Content -Raw -LiteralPath (Join-Path $Work 'hierarchy.json') | ConvertFrom-Json -AsHashtable).modules
    if ($variants.Count -gt 1) {
        $Replay.boundaryReferencePath = Join-Path $Work 'boundary-reference.json'
        $Replay.boundaryReferenceSha256 = (Get-FileHash -LiteralPath $Replay.boundaryReferencePath).Hash
        $reference = (Get-Content -Raw -LiteralPath $Replay.boundaryReferencePath | ConvertFrom-Json -AsHashtable).modules
        $Replay.boundaryInterfaces = @(Get-RtlReplayBoundaryInterfaces $reference $hierarchy $dut $variants)
    }
    $Replay.nativeLeaves=@(Get-RtlReplayNativeLeaves $Project $Work $hierarchy)
    $nativeTypes=@($dut) + @($Replay.nativeLeaves | ForEach-Object {$_.module})
    $parameterized=@(foreach ($mod in $hierarchy.Values) {
        foreach ($cell in $mod.cells.Values) {
            if ($cell.type -cin $nativeTypes -and $cell.parameters.psbase.Count) { $cell.type }
        }
    })
    $link=@('read_rtlil hierarchy.il') + @(foreach ($leaf in $Replay.nativeLeaves) { "blackbox $($leaf.module)" }) + @('script lower.ys')
    if ($parameterized.Count) { $link+='write_rtlil native-model.il' }
    [IO.File]::WriteAllLines((Join-Path $Work 'link.ys'),$link)
    $Replay.link=Invoke-RtlFormalScript $settings.executable 'link.ys' $Work (Join-Path $Work 'link') $TimeoutSeconds
    if ($Replay.link.exitCode -ne 0 -or $Replay.link.timedOut) { throw 'Yosys could not lower the replay harness or preserve its native HDL bindings.' }
    $model = Get-Content -Raw -LiteralPath (Join-Path $Work 'prepared.json') | ConvertFrom-Json -AsHashtable
    $module = $model.modules[$modelTop]
    $bindings = @(foreach ($entry in $module.cells.GetEnumerator()) {
        if ($entry.Value.type -ceq $dut) { [ordered]@{instance=$entry.Key; parameters=$entry.Value.parameters} }
    })
    if (!$bindings.Count -or !$model.modules.Contains($dut) -or $model.modules[$dut].attributes['blackbox'] -cnotmatch '^0*1$') {
        throw [NotSupportedException]::new("The formal harness contains no retained instance of '$dut'.")
    }
    $Replay.instances = $bindings
    $retained=@($module.cells.Values | Where-Object { $_.type -cin $parameterized -and $_.parameters.psbase.Count })
    if ($retained.Count) {
        # Yosys JSON stores parameter bits but loses their signedness. Keep the
        # physical HDL instances in a parameterless shell emitted from RTLIL.
        $shell = $Tag + '_native'
        $selection=@($retained | ForEach-Object type | Sort-Object -CaseSensitive -Unique | ForEach-Object { "$modelTop/t:$_" }) -join ' '
        $nativePath=Join-Path $Work 'native-bindings.v'
        [IO.File]::WriteAllLines((Join-Path $Work 'bindings.ys'), @('read_rtlil native-model.il', "submod -name $shell $selection",
            'write_json wrapped.json', "select $shell", 'write_verilog -noattr -selected native-bindings.v'))
        $Replay.bindingProcess=Invoke-RtlFormalScript $settings.executable 'bindings.ys' $Work (Join-Path $Work 'bindings') $TimeoutSeconds
        if ($Replay.bindingProcess.exitCode -ne 0 -or $Replay.bindingProcess.timedOut -or ![IO.File]::Exists($nativePath)) {
            throw 'Yosys could not preserve the native HDL instance parameters.'
        }
        $model = Get-Content -Raw -LiteralPath (Join-Path $Work 'wrapped.json') | ConvertFrom-Json -AsHashtable
        $module = $model.modules[$modelTop]
        if (!$model.modules.Contains($shell) -or !($module.cells.Values | Where-Object type -CEQ $shell)) { throw 'Native HDL binding shell missing.' }
        $Replay.nativeBindingsPath=$nativePath
        $Replay.nativeBindingsSha256=(Get-FileHash -LiteralPath $nativePath).Hash
    }
    $original = (Get-Content -Raw -LiteralPath $Formal.preparedModel | ConvertFrom-Json -AsHashtable).modules[($Formal['modelTop'] ?? $settings.top)]
    $originalSites = @(Get-RtlReplaySites $original)
    $sites = @(Get-RtlReplaySites $module)
    foreach ($assumption in $originalSites | Where-Object kind -CEQ 'assume') {
        if (!(Find-RtlReplaySite $assumption $originalSites $sites)) {
            throw [NotSupportedException]::new("Original assumption '$($assumption.id)' is unavailable in the replay harness.")
        }
    }
    $portIndex = 0
    $ports = @(foreach ($name in $original.ports.psbase.Keys) {
        $port = $original.ports[$name]
        $other = $module.ports[$name]
        if ($name -cmatch '\s' -or $port.direction -cnotin 'input','output' -or !$other -or
            $port.direction -cne $other.direction -or $port.bits.Count -ne $other.bits.Count -or
            [int]$port['offset'] -ne [int]$other['offset'] -or [bool]$port['upto'] -ne [bool]$other['upto'] -or
            [int]$port['signed'] -ne [int]$other['signed']) {
            throw [NotSupportedException]::new("Unsupported or changed replay port '$name'.")
        }
        $type=$Formal.portTypes[$name]
        if ($type.signed -ne [bool][int]$port['signed'] -or $type.width -ne $port.bits.Count) {
            throw "Recorded type for '$name' differs from the prepared formal model."
        }
        [ordered]@{name=$name;local=('pin_' + $port.direction + '_' + ($name -creplace '[^a-zA-Z0-9_]','_') + '_' + $portIndex)} + $type
        $portIndex++
    })
    if ($module.ports.psbase.Count -ne $ports.Count) { throw [NotSupportedException]::new('Formal and replay wrapper port counts differ.') }
    $symbolic=@(Add-RtlReplaySymbolicPorts $module $Formal['symbolicInputs'] $Tag)
    if ($module.cells.Values | Where-Object { $_.type -cin '$anyseq','$anyconst','$allseq','$allconst','$anyinit' }) {
        throw [NotSupportedException]::new('The replay harness contains an unbound internal formal source.')
    }
    if (!$sites.Count) { throw [NotSupportedException]::new('The selected DUT boundary leaves no observable formal property in the harness.') }
    $clockPorts = if ($Formal['multiclock']) { Get-RtlFormalClockPorts $module $settings.clocks }
    $flags = [Collections.Generic.List[object]]::new()
    for ($i=0; $i -lt $sites.Count; $i++) {
        $site = $sites[$i]
        $cell = $module.cells[$site.id]
        if ($cell.type -ceq '$check') {
            if ($clockPorts) {
                try { $site.triggers = @(Get-RtlFormalClockTriggers $cell $clockPorts) }
                catch { throw [NotSupportedException]::new("Unexpected sampling edge for '$($site.id)' in the replay harness. $($_.Exception.Message)") }
            } elseif (!(Test-RtlFormalClock @{ports=$module.ports;cells=@{site=$cell}} $settings.clock)) {
                throw [NotSupportedException]::new("Unexpected sampling edge for '$($site.id)' in the replay harness.")
            }
        }
        $site.index = $i
        $flags.Add($cell.connections.EN[0])
        $flags.Add($cell.connections.A[0])
        $module.cells.Remove($site.id)
    }
    if ($clockPorts -and $Formal['clockedChecks']) {
        foreach ($proof in $Formal.clockedChecks.sites) {
            $originalSite = $originalSites | Where-Object id -CEQ $proof.id
            $observed = if ($originalSite) { Find-RtlReplaySite $originalSite $originalSites $sites }
            if (!$observed) { continue }
            $before = @($proof.triggers | ForEach-Object { "$($_.signal)/$($_.edge)" } | Sort-Object -CaseSensitive)
            $after = @($observed['triggers'] | ForEach-Object { "$($_.signal)/$($_.edge)" } | Sort-Object -CaseSensitive)
            if (($before -join ',') -cne ($after -join ',')) {
                throw [NotSupportedException]::new("The native observation of '$($proof.id)' has different clock triggers from the proof.")
            }
        }
    }
    $statusPort = "${Tag}_properties"
    $module.ports[$statusPort] = @{direction='output';bits=$flags.ToArray()}
    $module.netnames[$statusPort] = @{hide_name=0;bits=$flags.ToArray();attributes=@{}}
    $initPorts = @(foreach ($name in @($module.cells.Keys)) {
        $cell = $module.cells[$name]
        if ($cell.type -ceq '$initstate') {
            $init = "${Tag}_initial_$($module.ports.psbase.Count)"
            $module.ports[$init] = @{direction='input';bits=$cell.connections.Y}
            $module.netnames[$init] = @{hide_name=0;bits=$cell.connections.Y;attributes=@{}}
            $module.cells.Remove($name)
            $init
        }
    })
    $globalClockPort = $null
    if ($Formal['multiclock']) {
        $state = @($module.cells.Values | Where-Object type -CEQ '$ff')
        if ($state.Count) {
            $globalClockPort = "${Tag}_global_step"
            $bits = @((Get-RtlFormalLastBit $module)+1)
            $module.ports[$globalClockPort] = @{direction='input';bits=$bits}
            $module.netnames[$globalClockPort] = @{hide_name=0;bits=$bits;attributes=@{}}
            foreach ($cell in $state) {
                $cell.type = '$dff'
                $cell.parameters.CLK_POLARITY = '1'
                $cell.connections.CLK = $bits
                $cell.port_directions.CLK = 'input'
            }
            $Replay.globalClock = [ordered]@{stateCells=$state.Count;samplePhase='before_physical_edges';signal="${Tag}_tb.global_step_clock"}
        }
    }
    $Replay.monitor = Join-Path $Work 'observer.v'
    [IO.File]::WriteAllText((Join-Path $Work 'observer.json'), ($model | ConvertTo-Json -Depth 80))
    $observer = "${Tag}_observer"
    [IO.File]::WriteAllLines((Join-Path $Work 'emit.ys'), @('read_json observer.json',"rename $modelTop $observer",
        "select $observer",'write_verilog -noattr -selected observer.v'))
    $Replay.emit = Invoke-RtlFormalScript $settings.executable 'emit.ys' $Work (Join-Path $Work 'emit') $TimeoutSeconds
    if ($Replay.emit.exitCode -ne 0 -or $Replay.emit.timedOut -or ![IO.File]::Exists($Replay.monitor)) { throw 'Yosys could not emit the replay observer.' }
    if ($retained.Count) { [IO.File]::AppendAllText($Replay.monitor, [Environment]::NewLine + [IO.File]::ReadAllText($nativePath)) }
    $Replay.monitorSha256 = (Get-FileHash -LiteralPath $Replay.monitor).Hash
    $Replay.sites = $sites
    $Replay.ports = $ports
    $symbolicTypes=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    if ($symbolic.Count) {
        $Replay.symbolicInputs=@($symbolic.symbolic)
        foreach ($port in $symbolic) { $symbolicTypes[$port.name]=$port.symbolic }
    }
    @{ports=$ports+$symbolic; portTypes=$Formal.portTypes; sites=$sites; original=$originalSites; observer=$observer; statusPort=$statusPort;
        initPorts=$initPorts; clock=$settings.clock; multiclock=$Formal['multiclock']; globalClockPort=$globalClockPort; tag=$Tag;
        symbolicInputs=$Replay['symbolicInputs']; symbolicTypes=$symbolicTypes;
        outputGuards=$settings.replay['outputGuards']; outputMasks=$settings.replay['outputMasks']}
}

function Add-RtlFormalReplay($Project, $Formal, [string]$PublicWork, [string]$LogDirectory, [string]$Compiler, [string]$Simulator, [int]$TimeoutSeconds) {
    $replay = [ordered]@{status='skipped';reason='no_witness';engine=$Project.Simulator.engine;dut=$Project.Formal.replay.dut;
        inputSha256=$Formal.inputSha256;clock=$Project.Formal.clock;samplePhase=$(if($Project.Formal.clock){'before_edge'}else{'settled'});
        timeUnit='ps';plusArgs=@($Project.PlusArgs);reuseStimuli=[bool]$Project.Formal.replay['reuseStimuli'];
        nativeRuns=0;reusedTraces=0;traces=@();diagnostic=$null}
    if ($Formal['multiclock']) {
        $replay.clocks = $Formal.multiclock.clocks
        $replay.samplePhase = $Formal.multiclock.samplePhase
    }
    $Formal.replay = $replay
    $guards = $Project.Formal.replay['outputGuards']
    $masks = $Project.Formal.replay['outputMasks']
    if ($masks) { $replay.outputMasks = $masks }
    if ($guards) {
        $replay.outputGuards = $guards
        if ($Formal['portTypes']) {
            foreach ($entry in $guards.GetEnumerator()) {
                $payload = $Formal.portTypes[$entry.Key]
                $guard = $Formal.portTypes[$entry.Value]
                if (!$payload -or $payload.direction -cne 'output' -or !$guard -or $guard.direction -cne 'output' -or $guard.width -ne 1) {
                    $replay.status = 'error'
                    $replay.reason = 'invalid_output_guard'
                    $replay.diagnostic = "Guarded port '$($entry.Key)' must be an output and its guard '$($entry.Value)' a scalar output of the formal top."
                    return
                }
            }
        }
    }
    if ($masks -and $Formal['portTypes']) {
        foreach ($entry in $masks.GetEnumerator()) {
            $payload = $Formal.portTypes[$entry.Key]
            $mask = $Formal.portTypes[$entry.Value.mask]
            if (!$payload -or $payload.direction -cne 'output' -or !$mask -or $mask.direction -cne 'output' -or
                $payload.width -ne [long]$mask.width * $entry.Value.bitsPerLane) {
                $replay.status = 'error'
                $replay.reason = 'invalid_output_mask'
                $replay.diagnostic = "'$($entry.Key)' and '$($entry.Value.mask)' must be formal top outputs. Payload width must equal mask width times bitsPerLane ($($entry.Value.bitsPerLane))."
                return
            }
        }
    }
    $targets = @(if ($Formal.stepsPath -and $Formal.violations.Count) {
        $first = $Formal.violations[0]
        $origin = if ($Formal['counterexampleDepth']) { 'induction_base' } else { 'original' }
        [ordered]@{id=$first.id;kind='assert';step=$first.step;stepsPath=$Formal.stepsPath;witnessPath=$Formal.witnessPath;
            witnessSource=$origin;witnessDepth=$Formal['counterexampleDepth']}
    }
    foreach ($cover in $Formal['covers']) {
        if ($cover.reached -and $cover.stepsPath) {
            $minimum=$cover['earliest']
            if ($minimum -and $minimum.status -ceq 'verified') {
                [ordered]@{id=$cover.id;kind='cover';step=$minimum.step;stepsPath=$minimum.stepsPath;witnessPath=$minimum.witnessPath;
                    witnessSource='earliest';witnessSha256=$minimum.witnessSha256}
            } else {
                [ordered]@{id=$cover.id;kind='cover';step=$cover.witnessStep;stepsPath=$cover.stepsPath;witnessPath=$cover.witnessPath;witnessSource='original'}
            }
        }
    })
    if (!$targets.Count) { return }
    $root = Join-Path $LogDirectory 'formal/replay'
    $tag = 'rtlcheck_' + [guid]::NewGuid().ToString('N').Substring(0,12)
    $work = Join-Path $root 'model'
    try {
        $plan = New-RtlReplayMonitor $Project $Formal $replay $work $tag $TimeoutSeconds
        $plan.monitor = $replay.monitor
        $plan.monitorSha256 = $replay.monitorSha256
        $outcomes = [Collections.Generic.List[object]]::new()
        $executions = if ($replay.reuseStimuli) { @{} }
        foreach ($target in $targets) {
            Assert-RtlCheckActive
            $target.status='inconclusive'; $target.reason='property_unavailable'
            $outcomes.Add($target)
            $site = $plan.original | Where-Object { $_.id -ceq $target.id -and $_.kind -ceq $target.kind }
            $observed = if ($site) { Find-RtlReplaySite $site $plan.original $plan.sites }
            if (!$observed) { continue }
            try {
                Invoke-RtlFormalTrace $Project $Formal $plan $target $observed $PublicWork (Join-Path $root "t$($outcomes.Count)") $Compiler $Simulator $TimeoutSeconds $executions
            } catch {
                Assert-RtlCheckActive
                $target.status='error'; $target.reason='simulation_error'; $target.diagnostic=$_.Exception.Message
            }
            if ($target['reused']) { $replay.reusedTraces++ }
            elseif ($target['executionId']) { $replay.nativeRuns++ }
        }
        $replay.traces = $outcomes.ToArray()
        $replay.status = 'reproduced'
        $replay.reason = $null
        foreach ($status in 'error','diverged','inconclusive') {
            if ($outcomes | Where-Object { $_.status -ceq $status }) { $replay.status=$status; $replay.reason='trace_evidence'; break }
        }
    } catch [NotSupportedException] {
        $replay.status='inconclusive'; $replay.reason='observer_unavailable'; $replay.diagnostic=$_.Exception.Message
    } catch {
        Assert-RtlCheckActive
        $replay.status='error'; $replay.reason='observer_error'; $replay.diagnostic=$_.Exception.Message
    }
}
