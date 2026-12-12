function Set-RtlFormalSourceLocation($Property, $Cell, [string]$Work) {
    $location = [regex]::Match([string]$Cell.attributes.src, '^(.+?):(\d+)\.')
    if ($location.Success) {
        $Property.file = Get-RtlDiagnosticInputFile $location.Groups[1].Value $Work
        $Property.line = [int]$location.Groups[2].Value
    }
}

function Read-RtlFormalCoverLabels($Settings, [string]$Field) {
    if ($Settings.Contains($Field) -and $Settings[$Field] -isnot [array]) { throw "formal.$Field must be an array of exact cover labels." }
    $labels = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in $Settings[$Field]) {
        if ($name -isnot [string] -or [string]::IsNullOrWhiteSpace($name) -or !$labels.Add($name)) { throw "formal.$Field must contain unique nonempty labels." }
        $name
    }
}

function Get-RtlFormalLastBit($Module) {
    # Allocate distinct bit IDs in the flattened Yosys JSON module. Connections
    # may reference unnamed bits. String IDs denote four-state constants.
    $lastBit = 1L
    $groups = @(foreach ($net in $Module.netnames.Values) { ,$net.bits }
        foreach ($port in $Module.ports.psbase.Values) { ,$port.bits }
        foreach ($cell in $Module.cells.Values) { foreach ($bits in $cell.connections.Values) { ,$bits } })
    foreach ($group in $groups) {
        foreach ($bit in $group) { if ($bit -isnot [string] -and $bit -gt $lastBit) { $lastBit = $bit } }
    }
    $lastBit
}

function Add-RtlFormalAndPort($Module, [string]$CellName, [string]$Signal, [long]$Bit, $Left, $Right, $Attributes) {
    $Module.cells[$CellName] = @{
        hide_name=0; type='$_AND_'; parameters=@{}; attributes=$Attributes
        port_directions=@{A='input'; B='input'; Y='output'}
        connections=@{A=$Left; B=$Right; Y=@($Bit)}
    }
    $Module.netnames[$Signal] = @{hide_name=0;bits=@($Bit);attributes=@{}}
    $Module.ports[$Signal] = @{direction='output';bits=@($Bit)}
}

function Add-RtlFormalCoverQueries($Module, $Cells, [string[]]$Required, [string]$Tag, [string]$Sat, $Ids, $Commands, [string]$Work) {
    if (!$Cells.Count) { return }
    $lastBit = Get-RtlFormalLastBit $Module
    for ($i = 0; $i -lt $Cells.Count; $i++) {
        $entry = $Cells[$i]
        $cell = $entry.Value
        $signal = "${Tag}_hit_$i"
        $bit = ++$lastBit
        # Encode the existential event in the SAT model only. The prepared
        # model retains the original $cover, source location and connections.
        Add-RtlFormalAndPort $Module $entry.Key $signal $bit $cell.connections.EN $cell.connections.A $cell.attributes
        $id = "cover-$i"
        $Ids.Add($id)
        $Commands.Add("log $Tag $id")
        $Commands.Add("$Sat -prove $signal 0 -show-ports -dump_vcd $id.vcd -dump_json $id.json")
        $cover = [ordered]@{id=$entry.Key; file=$null; line=$null; required=($entry.Key -cin $Required); reached=$null
            signal=$signal; query=$id; witnessStep=$null; vcdPath=$null; witnessPath=$null; stepsPath=$null}
        Set-RtlFormalSourceLocation $cover $cell $Work
        $cover
    }
}

function Set-RtlFormalCoverEvidence($Cover, [string]$Outcome, [string]$Work, $Ports, [int]$Depth, $PortNames) {
    if ($Outcome -ceq 'proved') { $Cover.reached = $false; return }
    if ($Outcome -cne 'refuted') { throw "Inconclusive SAT result for cover '$($Cover.id)'." }
    Set-RtlFormalCoverWitness $Cover $Work $Ports $Depth $PortNames
}

function Set-RtlFormalCoverWitness($Cover, [string]$Work, $Ports, [int]$Depth, $PortNames) {
    $vcd = Join-Path $Work "$($Cover.query).vcd"
    $json = Join-Path $Work "$($Cover.query).json"
    if (![IO.File]::Exists($vcd) -or [IO.FileInfo]::new($vcd).Length -eq 0) { throw "Missing VCD for cover '$($Cover.id)'." }
    $trace = Read-RtlFormalWitness $json $Depth
    $hit = @(ConvertTo-RtlFormalWitnessSteps $trace @{$Cover.signal='output'} $Depth |
        Where-Object { $_.outputs[$Cover.signal] -ceq '1' } | Select-Object -First 1)
    if (!$hit.Count) { throw "The witness does not activate cover '$($Cover.id)' at any checked step." }
    $path = Join-Path $Work "$($Cover.query)-steps.json"
    $steps = @(ConvertTo-RtlFormalWitnessSteps $trace $Ports $hit[0].step -PortNames $PortNames)
    [IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $steps -Depth 8))
    $Cover.reached = $true
    $Cover.witnessStep = $hit[0].step
    $Cover.stepsPath = $path
    $Cover.witnessPath = $json
    $Cover.vcdPath = $vcd
}
