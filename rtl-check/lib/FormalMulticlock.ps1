function Read-RtlFormalClocks($Clocks) {
    if ($Clocks -isnot [array] -or !$Clocks.Count) { throw 'formal.clocks must list the initial level of each top-level clock input.' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($clock in $Clocks) {
        if ($clock -isnot [System.Collections.IDictionary] -or $clock.Count -ne 2 -or
            $clock['signal'] -isnot [string] -or $clock.signal -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z' -or !$seen.Add($clock.signal) -or
            ($clock['initialLevel'] -isnot [int] -and $clock['initialLevel'] -isnot [long]) -or $clock.initialLevel -notin 0,1) {
            throw 'Each formal.clocks entry needs a unique signal and a numeric initialLevel of 0 or 1.'
        }
        [ordered]@{signal=$clock.signal;initialLevel=[int]$clock.initialLevel}
    }
}

function Get-RtlFormalClockPorts($Module, $Clocks) {
    $ports = [Collections.Generic.Dictionary[long,object]]::new()
    foreach ($clock in $Clocks) {
        $name = $clock.signal
        $port = $Module.ports[$name]
        if ($name -cnotin $Module.ports.psbase.Keys -or !$port -or $port.direction -cne 'input' -or $port.bits.Count -ne 1 -or
            $port.bits[0] -is [string] -or !$ports.TryAdd($port.bits[0],$clock)) {
            throw "Clock '$name' must bind to a distinct scalar input of the compiled formal top."
        }
    }
    return $ports
}

function Get-RtlFormalClockTriggers($Cell, $Ports) {
    $bits = @($Cell.connections.TRG)
    $polarity = [string]$Cell.parameters.TRG_POLARITY
    if ($Cell.parameters.TRG_ENABLE -cnotmatch '\A0*1\z' -or !$bits.Count -or $bits.Count -ne $polarity.Length -or
        $polarity -cnotmatch '\A[01]+\z') { throw 'The compiled property lacks concrete clock triggers.' }
    for ($i=0; $i -lt $bits.Count; $i++) {
        if ($bits[$i] -is [string] -or !$Ports.ContainsKey($bits[$i])) { throw 'An original property listens to an undeclared clock or a derived signal.' }
        $edge = if ($polarity[$polarity.Length-1-$i] -ceq '1') { 'posedge' } else { 'negedge' }
        [ordered]@{signal=$Ports[$bits[$i]].signal;edge=$edge}
    }
}

function Assert-RtlFormalClockDataPaths($Module, $ClockPorts, $Storage, $Triggered) {
    $drivers = [Collections.Generic.Dictionary[long,object]]::new()
    foreach ($entry in $Module.cells.GetEnumerator()) {
        $cell = $entry.Value
        if ($Storage.Contains($entry.Key) -or $cell.type -cin '$ff','$check','$assert','$assume','$cover') { continue }
        foreach ($port in $cell.port_directions.Keys) {
            if ($cell.port_directions[$port] -cne 'output') { continue }
            foreach ($bit in $cell.connections[$port]) {
                if ($bit -isnot [string]) { $null = $drivers.TryAdd($bit,$cell) }
            }
        }
    }
    $safe = [Collections.Generic.HashSet[long]]::new()
    foreach ($entry in @($Storage.GetEnumerator()) + @($Triggered.GetEnumerator())) {
        $cell = $entry.Value
        $todo = [Collections.Generic.Stack[long]]::new()
        foreach ($port in $cell.port_directions.Keys) {
            if ($port -cin 'CLK','TRG' -or $cell.port_directions[$port] -cne 'input') { continue }
            foreach ($bit in $cell.connections[$port]) { if ($bit -isnot [string]) { $todo.Push($bit) } }
        }
        while ($todo.Count) {
            $bit = $todo.Pop()
            if ($ClockPorts.ContainsKey($bit)) {
                throw "Clock '$($ClockPorts[$bit].signal)' also drives sampled data or controls for '$($entry.Key)'."
            }
            if (!$safe.Add($bit) -or !$drivers.ContainsKey($bit)) { continue }
            $parent = $drivers[$bit]
            foreach ($port in $parent.port_directions.Keys) {
                if ($parent.port_directions[$port] -cne 'input') { continue }
                foreach ($inputBit in $parent.connections[$port]) { if ($inputBit -isnot [string]) { $todo.Push($inputBit) } }
            }
        }
    }
}

function Convert-RtlFormalMultipleClocks($Settings, $Result, $Module, [string]$Work, [string]$Logs, [int]$TimeoutSeconds) {
    $plan = [ordered]@{clocks=@($Settings.clocks);samplePhase='after_clock_and_inputs';modelPath=$null;modelSha256=$null;process=$null}
    $Result.multiclock = $plan
    try {
        $ports = Get-RtlFormalClockPorts $Module $Settings.clocks
        $storage = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $triggered = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $globalClockCells = 0
        $sites = @(foreach ($entry in $Module.cells.GetEnumerator()) {
            $cell = $entry.Value
            if ($cell.type -ceq '$check') {
                $kind = $cell.parameters.FLAVOR
                if ($kind -cnotin 'assert','assume','cover') { throw "Unsupported clocked formal action '$kind'." }
                $triggered.Add($entry.Key,$cell)
                $site = [ordered]@{id=$entry.Key;kind=$kind;file=$null;line=$null;triggers=@(Get-RtlFormalClockTriggers $cell $ports)}
                Set-RtlFormalSourceLocation $site $cell $Work
                $site
            } elseif ($cell.type -cin '$dff','$dffe','$sdff','$sdffe','$sdffce','$adff','$adffe') {
                $bits = $cell.connections.CLK
                if ($bits.Count -ne 1 -or $bits[0] -is [string] -or !$ports.ContainsKey($bits[0]) -or
                    $cell.parameters.CLK_POLARITY -cnotmatch '\A(?:0+|0*1)\z') {
                    throw "Register '$($entry.Key)' needs a declared, direct input clock and a defined edge."
                }
                $storage.Add($entry.Key,$cell)
            } elseif ($cell.type -ceq '$ff') {
                # Its D input samples the previous solver frame, including old clock levels.
                $globalClockCells++
            } elseif ($cell.connections.Contains('CLK') -or $cell.type -cmatch '^\$(?:.*ff.*|.*latch.*|sr)$') {
                throw "Unsupported clocked or level-sensitive cell '$($entry.Key)' of type '$($cell.type)'."
            }
        })
        Assert-RtlFormalClockDataPaths $Module $ports $storage $triggered
    } catch {
        Set-RtlHardwareGateFailure $Result 'error' 'unsupported_clock' $_.Exception.Message
        return
    }
    if ($globalClockCells) { $plan.globalClockCells = $globalClockCells }
    if ($sites.Count) { $Result.clockedChecks = [ordered]@{samplePhase='before_edge';sites=$sites} }
    $reset = Get-RtlFormalAsyncReset $Module $Work
    if ($reset) {
        $Result.asyncReset = $reset
        $reset.sampling = 'held_through_clock_edges'
        if ($reset.status -ceq 'unsupported') {
            Set-RtlHardwareGateFailure $Result 'error' 'unsupported_async_reset' 'Multiclock proof needs direct reset inputs and defined binary reset values.'
            return
        }
        $reset.status = 'error'
    }
    $plan.modelPath = Join-Path $Work 'global-clock.json'
    [IO.File]::WriteAllLines((Join-Path $Work 'global-clock.ys'),[string[]]@('read_json prepared.json',
        'clk2fflogic -nopeepopt','check -assert','write_json global-clock.json'))
    $plan.process = Invoke-RtlFormalScript $Settings.executable 'global-clock.ys' $Work (Join-Path $Logs 'global-clock') $TimeoutSeconds
    if ($plan.process.timedOut -or $plan.process.exitCode -ne 0 -or ![IO.File]::Exists($plan.modelPath)) {
        $Result.process = $plan.process
        $reason = if ($plan.process.timedOut) { 'formal_multiclock_preparation_timeout' } else { 'formal_multiclock_preparation_error' }
        Set-RtlHardwareGateFailure $Result 'error' $reason 'Yosys could not prepare the common formal step for the declared clocks.'
        return
    }
    try {
        $model = [IO.File]::ReadAllText($plan.modelPath) | ConvertFrom-Json -AsHashtable
        $converted = $model.modules[$Result.modelTop]
        if (!$converted -or ($converted.cells.Values | Where-Object { $_.type -ceq '$check' -or $_.connections.Contains('CLK') })) {
            throw 'The converted model still has unlowered clocked cells.'
        }
        foreach ($site in $sites) {
            $property = $converted.cells[$site.id]
            if (!$property -or $property.type -cne ('$'+$site.kind) -or $property.attributes.src -cne $triggered[$site.id].attributes.src) {
                throw "Yosys changed the identity of the original property '$($site.id)'."
            }
        }
        $plan.modelSha256=(Get-FileHash -LiteralPath $plan.modelPath).Hash
    } catch {
        $Result.process = $plan.process
        Set-RtlHardwareGateFailure $Result 'error' 'formal_multiclock_preparation_error' $_.Exception.Message
        return
    }
    if ($reset) {
        $reset.status = 'modeled'
        $reset.sampledModel = $plan.modelPath
        $reset.process = $plan.process
    }
    return $model
}

function Add-RtlFormalInitialClocks($Module, $Clocks, [string]$Tag) {
    $lastBit = Get-RtlFormalLastBit $Module
    $initial = ++$lastBit
    $Module.cells["${Tag}_start"] = @{type='$initstate';hide_name=0;attributes=@{};parameters=@{};
        connections=@{Y=@($initial)};port_directions=@{Y='output'}}
    for ($i=0; $i -lt $Clocks.Count; $i++) {
        $clock = $Clocks[$i]
        $bit = $Module.ports[$clock.signal].bits[0]
        if ($clock.initialLevel -eq 0) {
            $low = ++$lastBit
            $Module.cells["${Tag}_clock_low_$i"] = @{type='$_NOT_';hide_name=0;attributes=@{};parameters=@{};
                connections=@{A=@($bit);Y=@($low)};port_directions=@{A='input';Y='output'}}
            $bit = $low
        }
        $Module.cells["${Tag}_clock_start_$i"] = @{type='$assume';hide_name=0;attributes=@{};parameters=@{};
            connections=@{A=@($bit);EN=@($initial)};port_directions=@{A='input';EN='input'}}
    }
}
