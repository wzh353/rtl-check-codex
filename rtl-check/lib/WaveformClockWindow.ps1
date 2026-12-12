function New-RtlClockSampleWindow($Settings, $Edge, $Trace, $Vcd, [string]$Kind) {
    $samples = [Collections.Generic.Dictionary[decimal,object]]::new()
    foreach ($sample in $Trace.samples) {
        if ($sample.site -cne $Settings.location) { continue }
        if (!$samples.Count) { $first = [decimal]$sample.sampleTick }
        $last = [decimal]$sample.sampleTick
        if (!$samples.TryAdd($last, $sample)) { throw "Duplicate $Kind sample at tick $last." }
    }
    if (!$samples.Count) { throw "No $Kind samples for '$($Settings.location)'." }
    return @{
        kind=$Kind; settings=$Settings; samples=$samples; edge=$Edge; clock=$Vcd.variables[$Edge.signal].id
        first=$first; last=$last; variables=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    }
}

function Get-RtlClockSamplePins($Window, [decimal]$Tick, $Values, $Before, $Multiple) {
    if ($Tick -lt $Window.first -or $Tick -gt $Window.last -or !$Before.ContainsKey($Window.clock)) { return }
    $levels = $Before[$Window.clock] + $Values[$Window.clock]
    if ($Multiple.Contains($Window.clock) -or $levels -cnotin '01','10') { throw "Ambiguous $($Window.kind) clock transition at tick $Tick." }
    if (($levels -ceq '01') -ne ($Window.edge.edge -ceq 'posedge')) { return }
    if (!$Window.samples.ContainsKey($Tick)) { throw "Missing $($Window.kind) sample for $($Window.edge.edge) at tick $Tick." }
    $pins = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($pin in $Window.variables.Keys) {
        $variable = $Window.variables[$pin]
        if ($variable['bitIds']) {
            $bits = Join-RtlSplitVcdBits $variable.bitIds $Values $Before $Multiple "'$pin' at $($Window.kind) tick $Tick"
        } else {
            if ($Multiple.Contains($variable.id)) { throw "Multiple VCD changes on '$pin' at $($Window.kind) tick $Tick." }
            $bits = if ($Before.ContainsKey($variable.id)) { $Before[$variable.id] } else { $Values[$variable.id] }
        }
        if (!$bits -or $bits.Length -gt $variable.width) { throw "Missing pre-edge VCD bits for '$pin' at tick $Tick." }
        $fill = if ($bits[0] -cin 'X','Z') { $bits[0] } else { [char]'0' }
        $pins[$pin] = $bits.PadLeft($variable.width,$fill)
    }
    return $pins
}
