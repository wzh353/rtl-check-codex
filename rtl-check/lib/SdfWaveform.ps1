function Add-RtlSdfWavePins($Pins, [string]$Dut, [string[]]$Parts, [string[]]$Events) {
    $nativeParts = @(foreach ($part in $Parts) {
        if ($part -cmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z') { $part } else { '\' + $part + ' ' }
    })
    $model = '/' + ((@($Dut -csplit '\.') + $nativeParts) -join '/')
    $vcd = (@($Dut) + $Parts) -join '.'
    foreach ($event in $Events) {
        $port = ($event -creplace '^(?:posedge|negedge) ', '') -creplace '(?:\[-?\d+\])+$', ''
        $name = "$vcd.$port"
        $path = "$model/$port"
        # A VCD path alone cannot distinguish a literal dot from a hierarchy separator.
        if ($Pins.Contains($name) -and $Pins[$name] -cne $path) { $Pins[$name] = $null }
        else { $Pins[$name] = $path }
    }
}

function Get-RtlSdfWavePins($Policy, $Sdf, [string]$Dut) {
    $pins = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($rule in $Policy['requiredHold']) {
        $parts = @(Get-RtlSdfInstanceParts $rule.instance '.')
        if ($parts.Count) { Add-RtlSdfWavePins $pins $Dut $parts @($rule.clock, $rule.data) }
    }
    $rules = $Policy['requiredSetupHold']
    if (-not $rules) { return $pins }
    $types = @($rules.cellType | Sort-Object -CaseSensitive -Unique)
    $divider = $null
    $cells = @(Read-RtlSdfTimingChecks $Sdf.path $types $Sdf.selection -InstancesOnly -InstanceDivider ([ref]$divider))
    if ($divider -cnotin '/', '.') { return $pins }
    foreach ($cell in $cells) {
        if (-not $cell.instance) { continue }
        $parts = @(Get-RtlSdfInstanceParts $cell.instance $divider)
        if ((-not $parts.Count -and $cell.instance -cne '.') -or @($parts | Where-Object { $_ -cmatch '\s' }).Count) { continue }
        foreach ($rule in $rules) {
            if ($rule.cellType -ceq $cell.cellType) { Add-RtlSdfWavePins $pins $Dut $parts @($rule.clock, $rule.data) }
        }
    }
    return $pins
}
function Get-RtlVcdNativeBitOffset($Variable, [long]$Bit) {
    if ($Variable.viewName -isnot [string]) {
        for ($index = 0; $index -lt $Variable.viewName.Count; $index++) {
            if ($Variable.viewName[$index].EndsWith("[$Bit]", [StringComparison]::Ordinal)) { return $index }
        }
        return
    }
    if ($Variable.viewName -cmatch '\[(-?\d+):(-?\d+)\]$') {
        $left = [long]$Matches[1]
        $right = [long]$Matches[2]
        if ($Bit -ge [Math]::Min($left, $right) -and $Bit -le [Math]::Max($left, $right)) { return [Math]::Abs($Bit - $left) }
    } elseif ($Variable.viewName.EndsWith("[$Bit]", [StringComparison]::Ordinal) -or
        ($Variable.viewName -cnotmatch '\[-?\d+\]$' -and $Variable.width -eq 1 -and $Bit -eq 0)) { return 0 }
}

function New-RtlNativeTimingEdges($Point, $Header, [string[]]$Pins, $Samples) {
    $instance = @(Get-RtlModelSimInstanceParts $Point.instance)
    foreach ($event in $Point.edges) {
        $item = [ordered]@{ event=$event.event; time=$event.time; unit=$event.unit; signal=$null; tick=$null;
            before=$null; after=$null; transition=$null; direction=$null; offset=$null }
        $match = [regex]::Match($event.event, '^(?:(?<direction>posedge|negedge)\s+)?(?<pin>[A-Za-z_][A-Za-z0-9_$]*)(?:\[(?<bit>-?\d+)\])?(?:\s+&&&\s+.+)?$')
        if ($match.Success -and $instance.Count) {
            $pathParts = $instance + $match.Groups['pin'].Value
            $item.signal = $pathParts -join '.'
            $item.direction = $match.Groups['direction'].Value
            $variable = if ($Header.variables.ContainsKey($item.signal)) { $Header.variables[$item.signal] }
            if ($item.signal -cin $Pins -and $variable -and $variable.width -le 128 -and
                $variable.nativeKey -ceq ($pathParts -join [char]0)) {
                $bit = $match.Groups['bit']
                if ($bit.Success) { $item.offset = Get-RtlVcdNativeBitOffset $variable ([long]$bit.Value) }
                if (($bit.Success -and $null -ne $item.offset) -or (-not $bit.Success -and (-not $item.direction -or $variable.width -eq 1))) {
                    $item.tick = ConvertTo-RtlVcdTick $event.time $event.unit $Header.timescale
                    if (-not $Samples.ContainsKey($item.tick)) { $Samples[$item.tick] = [Collections.Generic.List[object]]::new() }
                    $Samples[$item.tick].Add($item)
                }
            }
        }
        $item
    }
}

function Complete-RtlNativeTimingTrace($Point, $Edges) {
    $matched = $true
    foreach ($edge in $Edges) {
        if ($edge.before -and $edge.after) {
            if ($null -ne $edge.offset) {
                $edge.before = [string]$edge.before[$edge.offset]
                $edge.after = [string]$edge.after[$edge.offset]
            }
            $values = $edge.before + $edge.after
            if ($values -cin '01','0x','0z','x1','z1') { $edge.transition = 'posedge' }
            elseif ($values -cin '10','1x','1z','x0','z0') { $edge.transition = 'negedge' }
            elseif ($edge.before -cne $edge.after) { $edge.transition = 'change' }
        }
        if (-not $edge.transition -or ($edge.direction -and $edge.transition -cne $edge.direction)) { $matched = $false }
        $edge.Remove('direction')
        $edge.Remove('offset')
    }
    $clock = if ($Point.check -ceq 'setup') { $Edges[1] } else { $Edges[0] }
    $data = if ($Point.check -ceq 'setup') { $Edges[0] } else { $Edges[1] }
    return [ordered]@{ status=if ($matched) { 'matched' } else { 'unavailable' }; instance=$Point.instance;
        log=$Point.log; logLine=$Point.logLine; intervalFs=$Point.intervalFs; limitFs=$Point.limitFs; clock=$clock; data=$data }
}

function Add-RtlSdfWaveform($Result, $Check, $Settings, [string]$Logs, $NativePins, [switch]$IncludeNativePins) {
    $path = Join-Path $Logs 'timing.vcd'
    $wave = [ordered]@{ status='unavailable'; path=$null; gtkwPath=$null; openCommand=$null; timescale=$null; trace=$null; diagnostic=$null }
    $Result.waveform = $wave
    $Check.waveform = $wave
    if (-not [IO.File]::Exists($path)) { $wave.diagnostic = 'ModelSim produced no VCD for the SDF run.'; return }
    if ([IO.FileInfo]::new($path).Length -ge 32MB) { $wave.status = 'capture_limit'; $wave.diagnostic = 'SDF VCD reached the 32 MiB limit.'; return }
    try {
        $signals = $Settings.signals
        $optional = @(if ($NativePins) { $NativePins.Keys | Where-Object { $NativePins[$_] } })
        $header = Read-RtlWaveformAcceptanceVcd $path $signals -OptionalSignals $optional
        $present = @()
        if ($NativePins) {
            $present = @(foreach ($name in $optional) {
                if ($header.variables.ContainsKey($name) -and
                    $header.variables[$name].nativeKey -ceq ((Get-RtlModelSimInstanceParts $NativePins[$name]) -join [char]0)) { $name }
            })
            $wave.nativeSignals = [ordered]@{ captured=$present; missing=@($optional | Where-Object { $_ -cnotin $present }) }
            $ambiguous = @($NativePins.Keys | Where-Object { -not $NativePins[$_] })
            if ($ambiguous) { $wave.nativeSignals.ambiguous = $ambiguous }
        }
        $runtime = $Result.sdf['runtime']
        $point = if ($runtime -and ($runtime.primaryError -or -not $Check.firstError)) {
            $runtime.primaryError ?? $runtime.firstViolation
        } else { $Check.firstError }
        $samples = @{}
        $edges = if ($wave['nativeSignals'] -and $point -and $point['check'] -cin 'setup','hold' -and @($point['edges']).Count -eq 2) {
            @(New-RtlNativeTimingEdges $point $header $present $samples)
        }
        $nativeView = if ($IncludeNativePins) { $present } elseif ($edges) {
            $matchedPins = @($edges | Where-Object { $null -ne $_.tick } | ForEach-Object { $_.signal })
            $present | Where-Object { $_ -cin $matchedPins }
        } elseif ($point -and $point['fromTestbench']) {
            $present | Select-Object -First 12
        }
        $signals += @($nativeView | Where-Object { $_ -and $_ -cnotin $signals })
        $view = Join-Path $Logs 'timing.gtkw'
        $lines = @(('[dumpfile] "' + $path.Replace('\', '/') + '"'), '[timestart] 0', '@28')
        $lines += @(foreach ($signal in $signals) { $header.variables[$signal].viewName })
        [IO.File]::WriteAllLines($view, [string[]]$lines)
        $wave.path = $path
        $wave.gtkwPath = $view
        $wave.openCommand = Get-RtlGtkWaveOpenCommand $path $view
        $wave.timescale = $header.timescale
        if ($point -and $null -ne $point.simulationTime) {
            $wave.traceBasis = if ($point['check']) { 'timingCheck' } else { 'simulationError' }
            $wave.trace = Read-RtlVcdTrace $path $signals $Settings.maxEvents $point.simulationTime $point.simulationTimeUnit $samples
            if ($edges) { $wave[$point.check + 'Edges'] = Complete-RtlNativeTimingTrace $point $edges }
        }
        $wave.status = 'captured'
    } catch [OperationCanceledException] { throw }
    catch { $wave.diagnostic = $_.Exception.Message }
}

