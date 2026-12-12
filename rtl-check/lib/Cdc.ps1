function Read-RtlCdcChains($Settings, [string]$Field, $Ids) {
    if (!$Settings.Contains($Field)) { return }
    if ($Settings[$Field] -isnot [array] -or !$Settings[$Field].Count) { throw "cdc.$Field requires a nonempty array." }
    $reset=$Field -ceq 'resetChains'
    $allowed=@('id','source','destination','destinationClock','destinationEdge','stages')
    if ($reset) { $allowed+=@('activeLevel','sinks') } else { $allowed+=@('sourceClock','sourceEdge') }
    $id = '[A-Za-z_][A-Za-z0-9_$]*'
    $subscript = '\[-?[0-9]+\]'
    $signal = "\A(?:$id(?:$subscript)*\.)*$id(?:$subscript)?\z"
    foreach ($chain in $Settings[$Field]) {
        if ($chain -isnot [System.Collections.IDictionary] -or ($chain.Keys | Where-Object { $_ -cnotin $allowed }) -or
            $chain['id'] -isnot [string] -or $chain.id -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z' -or !$Ids.Add($chain.id)) { throw "cdc.$Field requires distinct IDs and supported chain fields." }
        foreach ($key in 'source','destination','destinationClock') {
            if ($chain[$key] -isnot [string] -or $chain[$key] -cnotmatch $signal) { throw "cdc chain '$($chain.id)' requires a valid $key signal." }
        }
        if (($chain.Contains('sourceClock') -and ($chain.sourceClock -isnot [string] -or $chain.sourceClock -cnotmatch $signal)) -or
            ($chain.Contains('sourceEdge') -and (!$chain['sourceClock'] -or $chain.sourceEdge -isnot [string] -or $chain.sourceEdge -cnotin @('posedge','negedge'))) -or
            ($chain.Contains('destinationEdge') -and ($chain.destinationEdge -isnot [string] -or $chain.destinationEdge -cnotin @('posedge','negedge')))) { throw "Invalid CDC clock or polarity for '$($chain.id)'." }
        if (($chain['stages'] -isnot [long] -and $chain['stages'] -isnot [int]) -or $chain.stages -lt 2 -or $chain.stages -gt [int]::MaxValue) {
            throw "cdc chain '$($chain.id)' requires at least two receiver stages."
        }
        $contract=[ordered]@{id=$chain.id; source=$chain.source; destination=$chain.destination; sourceClock=$chain['sourceClock']
            sourceEdge=if ($chain['sourceClock']) { $chain['sourceEdge'] ?? 'posedge' }; destinationClock=$chain.destinationClock
            destinationEdge=$chain['destinationEdge'] ?? 'posedge'; stages=[int]$chain.stages}
        if ($reset) {
            if (($chain['activeLevel'] -isnot [int] -and $chain['activeLevel'] -isnot [long]) -or $chain.activeLevel -notin 0,1) {
                throw "cdc.resetChains '$($chain.id)' requires activeLevel 0 or 1."
            }
            $contract.activeLevel=[int]$chain.activeLevel
            $contract.sinks=@()
            if ($chain.Contains('sinks')) {
                $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                if ($chain.sinks -isnot [array] -or !$chain.sinks.Count) { throw 'cdc.resetChains sinks must be a nonempty array when specified.' }
                foreach ($sink in $chain.sinks) {
                    if ($sink -isnot [string] -or $sink -cnotmatch $signal -or !$seen.Add($sink)) {
                        throw "cdc.resetChains '$($chain.id)' requires distinct sink Q signals."
                    }
                }
                $contract.sinks=$chain.sinks
            }
        }
        $contract
    }
}

function Read-RtlCdcSettings($Project, $Settings) {
    if ($Settings -isnot [System.Collections.IDictionary] -or ($Settings.Keys | Where-Object { $_ -cnotin @('top','chains','resetChains','executable','parameters','defines') }) -or
        $Settings['top'] -isnot [string] -or $Settings.top -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z' -or
        (!$Settings.Contains('chains') -and !$Settings.Contains('resetChains'))) {
        throw 'cdc requires a synthesis top and a nonempty array of chains or resetChains.'
    }
    $ids=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $chains=@(Read-RtlCdcChains $Settings 'chains' $ids)
    $resetChains=@(Read-RtlCdcChains $Settings 'resetChains' $ids)
    $exe = if ($Settings.Contains('executable')) {
        if ($Settings.executable -isnot [string] -or [string]::IsNullOrWhiteSpace($Settings.executable)) { throw 'cdc.executable must name a Yosys executable.' }
        [IO.Path]::GetFullPath($Settings.executable,$Project.Root)
    }
    $defines = if ($Settings.Contains('defines')) { Read-RtlMacroDefinitions $Settings 'cdc.defines' }
        elseif ($Project.Synthesis -and $Project.Synthesis.top -ceq $Settings.top) { $Project.Synthesis.defines }
        else { $Project.Defines }
    $parameters = if (!$Settings.Contains('parameters') -and $Project.Top -ceq $Settings.top) { $Project.Parameters } else { Read-RtlParameters $Settings 'cdc.parameters' }
    return @{top=$Settings.top; chains=$chains; resetChains=$resetChains; executable=$exe; parameters=$parameters; defines=@($defines | Where-Object { $_ }) }
}

function Resolve-RtlCdcBit($Module, [string]$Signal) {
    $name = $Signal
    $index = $null
    if ($Signal -cmatch '^(.*)\[(-?\d+)\]$') { $name=$Matches[1]; $index=[long]::Parse($Matches[2]) }
    $net = $Module.netnames[$name]
    if (!$net) { throw "Signal '$Signal' is missing from the flattened design." }
    $width = $net.bits.Count
    if ($null -eq $index -and $width -ne 1) { throw "Signal '$Signal' has $width bits. Select the intended HDL bit." }
    $position = 0
    if ($null -ne $index) {
        $position = $index - [long]$net['offset']
        if ($position -lt 0 -or $position -ge $width) { throw "HDL bit '$Signal' is outside its declared range." }
        if ($net['upto']) { $position = $width-1-$position }
    }
    return $net.bits[$position]
}

function Get-RtlCdcLocation($Attributes, $Files) {
    if (!$Attributes) { return }
    $locations = [string]$Attributes['src'] -split '\|'
    for ($i=$locations.Count-1; $i -ge 0; $i--) {
        if ($locations[$i] -cmatch '^(.*):([1-9]\d*)\.\d+') {
            $path=$Matches[1].Replace('\','/') -creplace '^\./',''
            if ($path -cin $Files) { return [ordered]@{file=$path; line=[int]$Matches[2]; span=$locations[$i]} }
        }
    }
}

function New-RtlCdcGraph($Module, $Files) {
    $drivers=@{}; $loads=@{}; $unknown=@{}; $inputs=@{}
    foreach ($entry in $Module.cells.GetEnumerator()) {
        $cell=$entry.Value
        $where=Get-RtlCdcLocation $cell['attributes'] $Files
        foreach ($pin in $cell.connections.Keys) {
            $direction=if($cell['port_directions']){$cell.port_directions[$pin]}
            $links=switch -CaseSensitive ($direction) { 'input' {$loads} 'output' {$drivers} default {$unknown} }
            $bits=$cell.connections[$pin]
            for ($i=0; $i -lt $bits.Count; $i++) {
                if ($bits[$i] -is [string]) {continue}
                $bit=[long]$bits[$i]
                if (!$links.ContainsKey($bit)) { $links[$bit]=[Collections.Generic.List[object]]::new() }
                $links[$bit].Add([ordered]@{kind='cell'; cell=$entry.Key; type=$cell.type; pin=$pin; index=$i; location=$where})
            }
        }
    }
    foreach ($entry in $Module.ports.GetEnumerator()) {
        $port=$entry.Value
        for ($i=0; $i -lt $port.bits.Count; $i++) {
            if ($port.bits[$i] -is [string]) { continue }
            $bit=[long]$port.bits[$i]
            if ($port.direction -ceq 'input') { $inputs[$bit]=1+[int]$inputs[$bit]; continue }
            $links=if($port.direction -ceq 'output'){$loads}else{$unknown}
            if (!$links.ContainsKey($bit)) { $links[$bit]=[Collections.Generic.List[object]]::new() }
            $links[$bit].Add([ordered]@{kind='port'; cell=$null; type='port'; pin=$entry.Key; index=$i; location=Get-RtlCdcLocation $Module.netnames[$entry.Key]['attributes'] $Files})
        }
    }
    return @{module=$Module; drivers=$drivers; loads=$loads; unknown=$unknown; inputs=$inputs}
}

function Get-RtlCdcRegister($Graph, $Bit) {
    if ($Bit -is [string]) { return @{kind='logic'; message="constant '$Bit'"} }
    $key=[long]$Bit
    if ($Graph.unknown.ContainsKey($key)) { return @{kind='unknown'; message="unclassified port directions on bit $key"} }
    if ($Graph.inputs[$key] -gt 1) { return @{kind='unknown'; message="multiple primary input drivers on bit $key"} }
    $drivers=$Graph.drivers[$key]
    if (!$drivers) {
        if ($Graph.inputs.ContainsKey($key)) { return @{kind='logic'; message="primary input on bit $key"} }
        return @{kind='unknown'; message="no resolved driver for bit $key"}
    }
    if ($drivers.Count -ne 1 -or $Graph.inputs.ContainsKey($key)) { return @{kind='unknown'; message="multiple drivers for bit $key"} }
    $q=$drivers[0]; $cell=$Graph.module.cells[$q.cell]
    if ($q.pin -cne 'Q' -or $cell.type -cnotin @('$dff','$adff','$sdff','$dffe','$adffe','$sdffe','$sdffce')) {
        if (!$cell.type.StartsWith('$',[StringComparison]::Ordinal) -or $Graph.module['opaqueTypes'] -ccontains $cell.type) {
            return @{kind='unknown'; message="uncharacterized cell $($q.cell) ($($cell.type))"; output=$q}
        }
        return @{kind='logic'; message="$($q.cell) ($($cell.type)).$($q.pin)"; output=$q}
    }
    $c=$cell.connections
    if ($c.CLK.Count -ne 1 -or $c.Q.Count -ne $c.D.Count -or $q.index -ge $c.D.Count -or
        $cell.parameters['CLK_POLARITY'] -cnotmatch '^0*[01]$') { return @{kind='unknown'; message="unresolved register connections for $($q.cell)"; output=$q} }
    return @{kind='register'; output=$q; data=$c.D[$q.index]; clock=$c.CLK[0]
        edge=if($cell.parameters.CLK_POLARITY.EndsWith('1')){'posedge'}else{'negedge'}
        enabled=$c.Contains('EN')}
}

function Add-RtlCdcFinding($Chain, [string]$Code, [string]$Message, $Pin) {
    $Chain.findings.Add([ordered]@{code=$Code; message=$Message; pin=$Pin; location=if($Pin){$Pin['location']}})
}

function Test-RtlCdcInputBit($Graph, $Bit) {
    return $Bit -isnot [string] -and $Graph.inputs[[long]$Bit] -eq 1 -and
        !$Graph.drivers.ContainsKey([long]$Bit) -and !$Graph.unknown.ContainsKey([long]$Bit)
}

function Get-RtlCdcAsyncPins($Graph, $Register) {
    $q=$Register.output
    $pins=[ordered]@{resetBit=$null; resetLevel=$null; resetValue=$null}
    if ($q.type -cnotin @('$adff','$adffe')) { return $pins }
    $cell=$Graph.module.cells[$q.cell]
    $value=$cell.parameters['ARST_VALUE']
    $polarity=$cell.parameters['ARST_POLARITY']
    if ($cell.connections['ARST'].Count -ne 1 -or $polarity -cnotmatch '^0*[01]$' -or
        $value -cnotmatch '^[01xz]+$' -or $value.Length -ne $cell.connections.Q.Count) {
        throw "Cannot resolve the asynchronous reset pins of $($q.cell)."
    }
    $pins.resetBit=$cell.connections.ARST[0]
    $pins.resetLevel=[int]$polarity.EndsWith('1')
    # Yosys prints parameters MSB first, but numbers cell pins from the LSB.
    $lane=[string]$value[$value.Length-1-$q.index]
    $pins.resetValue=if ($lane -cin '0','1') { [int]$lane } else { $lane }
    return $pins
}

function Test-RtlCdcResetSinks($Graph, $Row) {
    $contract=$Row.contract
    $visited=[Collections.Generic.HashSet[long]]::new()
    foreach ($signal in $contract.sinks) {
        $bit=Resolve-RtlCdcBit $Graph.module $signal
        $reg=Get-RtlCdcRegister $Graph $bit
        if ($reg.kind -ceq 'unknown') { throw $reg.message }
        if ($reg.kind -cne 'register') {
            Add-RtlCdcFinding $Row 'sink_register' "Sink '$signal' must name a register Q bit. Found $($reg.message)." $reg['output']
            continue
        }
        if (!$visited.Add([long]$bit)) { throw "Sink '$signal' duplicates an already checked register bit $bit." }
        $q=$reg.output
        $sink=[ordered]@{signal=$signal; bit=$bit; cell=$q.cell; type=$q.type; index=$q.index; clockBit=$reg.clock
            edge=$reg.edge; enabled=$reg.enabled; location=$q.location} + (Get-RtlCdcAsyncPins $Graph $reg)
        $Row.sinks.Add($sink)
        if ($sink.clockBit -cne $Row.destinationClockBit -or $sink.edge -cne $contract.destinationEdge) {
            Add-RtlCdcFinding $Row 'sink_clock' "Sink '$signal' must use $($contract.destinationEdge) $($contract.destinationClock)." $q
        }
        if ($null -eq $sink.resetBit -or $sink.resetBit -cne $Row.destinationBit -or $sink.resetLevel -ne $contract.activeLevel) {
            Add-RtlCdcFinding $Row 'sink_reset' "Sink '$signal' must use '$($contract.destination)' (bit $($Row.destinationBit), active $($contract.activeLevel)) directly on its asynchronous reset pin. Found $($q.type) reset bit '$($sink.resetBit)' level '$($sink.resetLevel)'." $q
        }
    }
}

function Test-RtlCdcChain($Graph, $Contract) {
    $row=[ordered]@{id=$Contract.id; contract=$Contract; status='passed'; diagnostic=$null; sourceBit=$null; destinationBit=$null
        stages=[Collections.Generic.List[object]]::new(); findings=[Collections.Generic.List[object]]::new()}
    $reset=$Contract.Contains('activeLevel')
    if ($reset) { $row.sinks=[Collections.Generic.List[object]]::new() }
    try {
        $src=Resolve-RtlCdcBit $Graph.module $Contract.source
        $bit=Resolve-RtlCdcBit $Graph.module $Contract.destination
        $dstClk=Resolve-RtlCdcBit $Graph.module $Contract.destinationClock
        $row.sourceBit=$src; $row.destinationBit=$bit
        $row.destinationClockBit=$dstClk
        if (!(Test-RtlCdcInputBit $Graph $dstClk)) { throw "Destination clock '$($Contract.destinationClock)' must resolve to a uniquely driven top-level input clock." }
        if ($src -ceq $dstClk -or $bit -ceq $dstClk) { throw 'A clock and a data endpoint resolve to the same bit.' }
        if ($Contract.sourceClock) {
            $srcClk=Resolve-RtlCdcBit $Graph.module $Contract.sourceClock
            $row.sourceClockBit=$srcClk
            if (!(Test-RtlCdcInputBit $Graph $srcClk) -or $srcClk -eq $dstClk) { throw 'Source and destination clocks must resolve to distinct, uniquely driven input clock bits.' }
            if ($src -ceq $srcClk -or $bit -ceq $srcClk) { throw 'A clock and a data endpoint resolve to the same bit.' }
            $launch=Get-RtlCdcRegister $Graph $src
            if ($launch.kind -ceq 'unknown') { throw $launch.message }
            $row.launch=$launch['output']
            if ($launch.kind -ceq 'register') {
                $row.launch=[ordered]@{} + $launch.output
                $row.launch.clockBit=$launch.clock; $row.launch.edge=$launch.edge; $row.launch.enabled=$launch.enabled
            }
            if ($launch.kind -cne 'register' -or $launch.clock -cne $srcClk -or $launch.edge -cne $Contract.sourceEdge) {
                Add-RtlCdcFinding $row 'launch' "Source '$($Contract.source)' is not launched on $($Contract.sourceEdge) $($Contract.sourceClock)." $launch['output']
            }
        } elseif (!(Test-RtlCdcInputBit $Graph $src)) { throw "Without sourceClock, '$($Contract.source)' must resolve to a uniquely driven primary input bit." }
        $next=$null
        $visited=[Collections.Generic.HashSet[long]]::new()
        for ($stage=$Contract.stages; $stage -ge 1; $stage--) {
            $reg=Get-RtlCdcRegister $Graph $bit
            if ($reg.kind -ceq 'unknown') { throw $reg.message }
            if ($reg.kind -cne 'register' -or $bit -ceq $src -or !$visited.Add([long]$bit)) {
                Add-RtlCdcFinding $row 'receiver' "Stage $stage requires a directly connected receiver register. Found $($reg['message']) on bit $bit." $reg['output']
                break
            }
            $q=$reg.output
            $loads=$Graph.loads[[long]$bit]
            $pins=if($loads){$loads.ToArray()}
            $entry=[ordered]@{stage=$stage; bit=$bit; dataBit=$reg.data; cell=$q.cell; type=$q.type; index=$q.index
                clockBit=$reg.clock; edge=$reg.edge; enabled=$reg.enabled; location=$q.location; loads=@($pins|Where-Object {$_})}
            if ($reset) {
                $entry+=Get-RtlCdcAsyncPins $Graph $reg
                if ($null -eq $entry.resetBit -or $entry.resetBit -cne $src -or $entry.resetLevel -ne $Contract.activeLevel) {
                    Add-RtlCdcFinding $row 'reset_pin' "Stage $stage needs a direct asynchronous '$($Contract.source)' reset, active $($Contract.activeLevel)." $q
                } elseif ($entry.resetValue -ne $Contract.activeLevel) {
                    Add-RtlCdcFinding $row 'reset_value' "Stage $stage resets to $($entry.resetValue), expected $($Contract.activeLevel)." $q
                }
            }
            $row.stages.Insert(0,$entry)
            if ($reg.clock -cne $dstClk -or $reg.edge -cne $Contract.destinationEdge -or $reg.enabled) {
                Add-RtlCdcFinding $row 'receiver_clock' "Stage $stage must sample continuously on $($Contract.destinationEdge) $($Contract.destinationClock)." $q
            }
            if ($next) {
                foreach ($load in $pins) {
                    if ($load.kind -ceq 'cell' -and $load.cell -ceq $next.cell -and $load.pin -ceq 'D' -and $load.index -eq $next.index) { continue }
                    $label=if($load.kind -ceq 'port'){"top port $($load.pin)"}else{"$($load.cell) ($($load.type)).$($load.pin)"}
                    Add-RtlCdcFinding $row 'extra_load' "Stage $stage has an extra load at $label lane $($load.index)." $load
                }
            }
            $next=$q; $bit=$reg.data
            if ($stage -eq 1 -and $reset) {
                $released=1-$Contract.activeLevel
                if ($bit -isnot [string] -or $bit -cne [string]$released) {
                    Add-RtlCdcFinding $row 'release_value' "First reset stage D must be constant $released. Found '$bit'." $q
                }
            } elseif ($stage -eq 1 -and ($bit -is [string] -or $bit -cne $src)) {
                Add-RtlCdcFinding $row 'source_connection' "First receiver D is on bit $bit. Declared source '$($Contract.source)' is on bit $src." $q
            }
        }
        if ($reset) { Test-RtlCdcResetSinks $Graph $row }
        if ($row.findings.Count) { $row.status='failed'; $row.diagnostic=$row.findings[0].message }
    } catch {
        $row.status='inconclusive'; $row.diagnostic=$_.Exception.Message
    }
    return $row
}

function Get-RtlCdcIncludeOptions($Project, [string]$Work, $Inputs) {
    $number=0
    foreach ($dir in $Project.IncludeDirs) {
        if ($dir -cnotmatch '[\s";#]') { "-I./$dir"; continue }
        # Yosys retains quotes on -I arguments. Forward includes to their original
        # frozen files through a safe directory, preserving relative ../ lookups.
        $subtree=('.rtlcdc-'+[guid]::NewGuid().ToString('N'))+"/inc$number"
        $parts=@($dir -split '/' | Where-Object {$_ -and $_ -ne '.'})
        $alias=($subtree + '/d'*$parts.Count)
        $base=[IO.Directory]::CreateDirectory((Join-Path $Work $alias)).FullName
        $origin=[IO.Path]::GetFullPath($dir,$Work)
        foreach ($file in $Inputs) {
            $quoted=ConvertTo-RtlYosysPath $file
            $relative=[IO.Path]::GetRelativePath($origin,[IO.Path]::GetFullPath($file,$Work))
            $wrapper=[IO.Path]::GetFullPath($relative,$base)
            $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($wrapper))
            [IO.File]::WriteAllText($wrapper,([char]96+'include '+$quoted+[Environment]::NewLine))
        }
        "-I./$alias"
        $number++
    }
}

function Read-RtlCdcGraph([string]$Path, [string]$Top, $Inputs) {
    $design=Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable
    $module=$design.modules[$Top]
    if (!$module -or !$module.Contains('ports') -or !$module.Contains('netnames') -or !$module.Contains('cells')) { throw 'The prepared top has no complete Yosys connectivity model.' }
    $module['opaqueTypes']=@($design.modules.Keys)
    $graph=New-RtlCdcGraph $module $Inputs
    $graph.creator=$design['creator']
    return $graph
}

function Invoke-RtlCdcCheck($Project, [string]$ReferenceRoot, [System.Collections.IDictionary]$Overrides, [string]$LogDirectory, [int]$TimeoutSeconds) {
    $settings=$Project.Cdc
    $logs=Join-Path $LogDirectory 'cdc'
    $work=Join-Path $logs 'input'
    $inputs=@($Project.Sources+$Project.SupportFiles | Sort-Object -Unique)
    Copy-RtlInputs $Project $ReferenceRoot $work -Files $inputs
    if ($Overrides) { Write-RtlFiles $work $Overrides }
    $digest=Get-RtlInputDigest $work $inputs
    $options=@(Get-RtlCdcIncludeOptions $Project $work $inputs)
    $files=@($Project.Sources | ForEach-Object {ConvertTo-RtlYosysPath $_})
    if ($settings.defines.Count) {
        # The driver's -D path reparses whitespace inside a macro value. A
        # Verilog preamble keeps the original HDL tokens in one frontend run.
        $preamble='.rtlcdc-'+[guid]::NewGuid().ToString('N')+'-defines.vh'
        $definitions=@(foreach ($definition in $settings.defines) {
            $parts=$definition -split '=',2
            ([string][char]96+'define '+($parts -join ' '))
        })
        [IO.File]::WriteAllLines((Join-Path $work $preamble),[string[]]$definitions)
        $files=@((ConvertTo-RtlYosysPath $preamble))+$files
    }
    $specialization=New-RtlYosysTop $settings.top $settings.parameters $work
    $read=(@('read_verilog','-sv','-defer')+$options+$files) -join ' '
    $hierarchy=if ($specialization.commands.Count) { $specialization.commands } else { "hierarchy -check -top $($settings.top)" }
    $commands=@($read) + @($hierarchy) + @('proc','flatten')
    $resetNetlist=Join-Path $work 'reset-topology.json'
    if ($settings.resetChains.Count) {
        # Two distinct release flops with the same D may merge in opt. Check
        # their actual fanout and consumer reset pins before that can happen.
        $commands+=@('design -push-copy','opt_clean','check','write_json reset-topology.json','design -pop')
    }
    $commands+=@('opt','check','write_json topology.json')
    [IO.File]::WriteAllLines((Join-Path $work 'prepare.ys'),$commands)
    Write-RtlProgress 'Checking declared clock-domain synchronizer chains with Yosys...' 'cdc'
    $process=Invoke-RtlYosysProcess $settings.executable @('-Q','-s','prepare.ys') $work (Join-Path $logs 'prepare') $TimeoutSeconds
    $netlist=Join-Path $work 'topology.json'
    $result=[ordered]@{status='passed'; reason=$null; diagnostic=$null; firstError=$null; process=$process
        top=$settings.top; modelTop=$specialization.top; executable=$settings.executable; inputFiles=$inputs; inputSha256=$digest; defines=$settings.defines; parameters=$settings.parameters
        netlistPath=$null; netlistSha256=$null; creator=$null; evidencePath=$null; chains=@()}
    if ($process.timedOut -or $process.exitCode -ne 0 -or ![IO.File]::Exists($netlist) -or
        ($settings.resetChains.Count -and ![IO.File]::Exists($resetNetlist)) -or !$digest -or (Get-RtlInputDigest $work $inputs) -cne $digest) {
        Set-RtlHardwareGateFailure $result 'error' 'cdc_preparation_error' 'Yosys could not produce a checked CDC netlist from the frozen RTL.' $null
        return $result
    }
    try {
        $graph=Read-RtlCdcGraph $netlist $specialization.top $inputs
        $result.netlistPath=$netlist
        $result.netlistSha256=(Get-FileHash -LiteralPath $netlist).Hash
        $result.creator=$graph.creator
        $result.chains=@(foreach ($chain in $settings.chains) {Test-RtlCdcChain $graph $chain})
        $all=$result.chains
        if ($settings.resetChains.Count) {
            $result.resetNetlistPath=$resetNetlist
            $result.resetNetlistSha256=(Get-FileHash -LiteralPath $resetNetlist).Hash
            $graph=Read-RtlCdcGraph $resetNetlist $specialization.top $inputs
            $result.resetChains=@(foreach ($chain in $settings.resetChains) {Test-RtlCdcChain $graph $chain})
            $all+=$result.resetChains
        }
        $unknown=@($all | Where-Object {$_.status -ceq 'inconclusive'})
        $failed=@($all | Where-Object {$_.status -ceq 'failed'})
        if ($unknown.Count) {
            $why=$unknown[0]
            Set-RtlHardwareGateFailure $result 'error' 'cdc_inconclusive' "CDC chain '$($why.id)' could not be resolved. $($why.diagnostic)" $null
        } elseif ($failed.Count) {
            $why=$failed[0]; $finding=$why.findings[0]
            $message="CDC chain '$($why.id)' $($finding.message)"
            $at=$finding.location
            $result.firstError=@{file=if($at){$at.file}; inputFile=if($at){$at.file}; line=if($at){$at.line}
                message=$message; text=$message; log=$process.stdout}
            Set-RtlHardwareGateFailure $result 'failed' 'chain_violation' $message $result.firstError
        }
        $result.evidencePath=Join-Path $logs 'chains.json'
        $evidence=[ordered]@{top=$result.top; status=$result.status; inputSha256=$digest; netlistSha256=$result.netlistSha256
            creator=$result.creator; defines=$result.defines; parameters=$result.parameters; chains=$result.chains}
        if ($settings.resetChains.Count) {
            $evidence.resetNetlistSha256=$result.resetNetlistSha256
            $evidence.resetChains=$result.resetChains
        }
        [IO.File]::WriteAllText($result.evidencePath,(ConvertTo-Json -InputObject $evidence -Depth 14))
    } catch {
        Set-RtlHardwareGateFailure $result 'error' 'cdc_inconclusive' "Unable to read CDC connectivity. $($_.Exception.Message)" $null
    }
    return $result
}
