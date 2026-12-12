function Test-RtlReplayInitializerCone($Modules, [Collections.Generic.HashSet[string]]$Selection) {
    # These combinational operators produce binary outputs for all binary inputs.
    # Division additionally requires a known nonzero divisor.
    $total = @('$pos','$neg','$add','$sub','$mul','$and','$or','$xor','$xnor','$not',
        '$shl','$shr','$sshl','$sshr','$mux','$eq','$ne','$eqx','$nex','$lt','$le','$gt','$ge',
        '$reduce_and','$reduce_or','$reduce_xor','$reduce_xnor','$reduce_bool','$logic_not','$logic_and','$logic_or')
    $matched = 0
    $initializers = 0
    foreach ($module in $Modules.GetEnumerator()) {
        $drivers = [Collections.Generic.HashSet[long]]::new()
        $inputs = [Collections.Generic.HashSet[long]]::new()
        foreach ($entry in $module.Value.cells.GetEnumerator()) {
            if (!$Selection.Contains($module.Key + '/' + $entry.Key)) { continue }
            $matched++
            $cell = $entry.Value
            $init = $cell.type -cin '$meminit','$meminit_v2'
            if ($init) { $initializers++ }
            elseif ($cell.type -cin '$div','$mod') {
                $divisor = $cell.connections.B
                if ($divisor -cnotcontains '1') { return $false }
                foreach ($bit in $divisor) {
                    if ($bit -isnot [string] -or $bit -cnotin '0','1') { return $false }
                }
            }
            elseif ($cell.type -cnotin $total) { return $false }
            foreach ($port in $cell.connections.GetEnumerator()) {
                $direction = $cell.port_directions[$port.Key]
                if ($direction -cnotin 'input','output') { return $false }
                foreach ($bit in $port.Value) {
                    if ($bit -is [string]) {
                        if ($bit -cin '0','1') { continue }
                        if ($init -and $port.Key -ceq 'DATA' -and $bit -cin 'x','z') { continue }
                        return $false
                    }
                    if ($direction -ceq 'input') { $null = $inputs.Add($bit) }
                    elseif (!$drivers.Add($bit)) { return $false }
                }
            }
        }
        if (!$drivers.IsSupersetOf($inputs)) { return $false }
        foreach ($port in $module.Value.ports.psbase.Values) {
            if ($port.direction -ceq 'output') { continue }
            foreach ($bit in $port.bits) {
                if ($bit -isnot [string] -and $drivers.Contains($bit)) { return $false }
            }
        }
    }
    # The JSON signal map can resolve constant aliases even when memory_collect
    # needs opt_expr to propagate those aliases into the initializer ports.
    return $matched -eq $Selection.Count -and $initializers -gt 0
}

function Invoke-RtlReplayPreparation($Executable, [string]$Label, [string]$Work, [int]$TimeoutSeconds, $Replay) {
    $prefix = Join-Path $Work $Label
    $attempt = Invoke-RtlFormalScript $Executable "$Label.ys" $Work $prefix $TimeoutSeconds
    if ($attempt.exitCode -eq 0 -or $attempt.timedOut -or
        !(Select-String -LiteralPath $attempt.stderr -Quiet -Pattern 'ERROR: Non-constant .* in memory initialization')) { return $attempt }

    $lines = [IO.File]::ReadAllLines("$prefix.ys")
    $index = [Array]::IndexOf($lines,'memory_collect')
    if ($index -lt 1) { return $attempt }
    $before = $lines[0..($index-1)]
    $fanIn = 't:$meminit t:$meminit_v2 %u %ci*'
    $cells = "$fanIn t:* %i"
    $list = "$Label-init-cells.txt"
    $model = "$Label-init.json"
    $record = [ordered]@{status='unresolved'; reason='initializer_analysis_failed'; original=$attempt;
        selectionPath=Join-Path $Work $list; modelPath=Join-Path $Work $model}
    $Replay.initializerPreparation = $record
    [IO.File]::WriteAllLines("$prefix-init-analysis.ys", [string[]]($before + @("select -write $list $cells","write_json $model")))
    $record.analysis = Invoke-RtlFormalScript $Executable "$Label-init-analysis.ys" $Work "$prefix-init-analysis" $TimeoutSeconds
    if ($record.analysis.exitCode -ne 0 -or $record.analysis.timedOut) { return $attempt }
    $selected = [Collections.Generic.HashSet[string]]::new([IO.File]::ReadAllLines($record.selectionPath),[StringComparer]::Ordinal)
    $graph = [IO.File]::ReadAllText($record.modelPath) | ConvertFrom-Json -AsHashtable
    $record.selectedCells = $selected.Count
    if (!(Test-RtlReplayInitializerCone $graph.modules $selected)) {
        $record.reason = 'initializer_not_proven_constant'
        return $attempt
    }
    # Keep the original RTLIL and its typed parameters. Only binary constant
    # initializer drivers can be folded, after Yosys also excludes feedback.
    # SCC needs the connecting wires to see feedback between selected cells.
    $fold = @("scc -all_cell_types -expect 0 $fanIn","opt_expr -keepdc -noclkinv $cells")
    [IO.File]::WriteAllLines("$prefix-init.ys", [string[]]($before + $fold + $lines[$index..($lines.Length-1)]))
    $result = Invoke-RtlFormalScript $Executable "$Label-init.ys" $Work "$prefix-init" $TimeoutSeconds
    $record.reason = 'initializer_preparation_failed'
    if ($result.exitCode -eq 0 -and !$result.timedOut) { $record.status='prepared'; $record.reason=$null }
    elseif (!$result.timedOut -and (Select-String -LiteralPath $result.stderr -Quiet -Pattern 'ERROR: Found \d+ SCCs? but expected 0')) {
        $record.reason = 'initializer_feedback'
    }
    return $result
}
