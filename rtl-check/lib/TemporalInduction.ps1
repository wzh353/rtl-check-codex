function Read-RtlInductionSettings($Settings, [int]$BaseSteps, [string]$Field = 'equivalence.induction') {
    if ($Settings -isnot [System.Collections.IDictionary]) { throw "$Field must be an object." }
    foreach ($key in $Settings.Keys) {
        if ($key -cne 'maxDepth') { throw "Unknown $Field field '$key'." }
    }
    $depth = $Settings['maxDepth']
    if (($depth -isnot [int] -and $depth -isnot [long]) -or $depth -lt 1 -or $depth -gt $BaseSteps) {
        if ($Field -ceq 'equivalence.induction') { throw 'equivalence.induction.maxDepth must be a positive integer covered by the number of compared base steps.' }
        throw "$Field.maxDepth must be a positive integer that leaves room for the initial frame."
    }
    return [ordered]@{
        maxDepth = [int]$depth; outcome = 'skipped'; reason = 'base_not_proven'
        baseThroughStep = $null; attemptedDepths = @(); provedDepth = $null
        modelPath = $null; modelSha256 = $null; process = $null; stepWitnessPath = $null; stepVcdPath = $null
    }
}

function Read-RtlInductionLog([string]$Path, [int]$MaxDepth, [switch]$WithBase, [switch]$AllowPartial) {
    $depths = [Collections.Generic.List[int]]::new()
    $failed = 0
    $bases = 0
    $outcome = $null
    $reader = [IO.File]::OpenText($Path)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($line -cmatch '^\*\* Trying induction with length ([1-9][0-9]*) \*\*$') {
                $depth = 0
                if (![int]::TryParse($Matches[1], [ref]$depth) -or $outcome -or $failed -ne $depths.Count -or $depth -ne $depths.Count + 1 -or $depth -gt $MaxDepth) { return }
                $depths.Add($depth)
                continue
            }
            if ($WithBase -and $line -cmatch '^Base case for induction length ([1-9][0-9]*) proven\.$') {
                if ($outcome -or $depths.Count -ne $bases+1 -or $Matches[1] -cne [string]$depths.Count) { return }
                $bases++
                continue
            }
            switch -CaseSensitive ($line) {
                'Induction step failed. Incrementing induction length.' {
                    if ($outcome -or $depths.Count -ne $failed + 1 -or ($WithBase -and $bases -ne $depths.Count)) { return }
                    $failed++
                }
                'Induction step proven: SUCCESS!' {
                    if ($outcome -or $depths.Count -ne $failed + 1 -or ($WithBase -and $bases -ne $depths.Count)) { return }
                    $outcome = 'proved'
                }
                'SAT temporal induction proof finished - model found for base case: FAIL!' {
                    if (!$WithBase -or $outcome -or $depths.Count -ne $bases+1 -or $failed -ne $bases) { return }
                    $outcome = 'base_refuted'
                }
                'Reached maximum number of time steps -> proof failed.' {
                    if ($outcome -or $depths.Count -ne $MaxDepth -or $failed -ne $MaxDepth) { return }
                    $outcome = 'not_proven'
                }
            }
        }
    } finally { $reader.Dispose() }
    if ($outcome -or $AllowPartial) { return @{ outcome = $outcome; attemptedDepths = $depths.ToArray(); bases = $bases } }
}
