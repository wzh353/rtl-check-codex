function Read-RtlRequiredEquivalenceCoverage($Settings, $Result) {
    if ($Settings -isnot [Collections.IDictionary] -or
        ($Settings.psbase.Keys | Where-Object { $_ -cnotin @('outputGuards', 'inputHolds', 'replay') })) {
        throw 'equivalence.requiredCoverage accepts outputGuards, inputHolds, and replay.'
    }
    if ($Settings.Contains('replay') -and $Settings['replay'] -isnot [bool]) {
        throw 'equivalence.requiredCoverage.replay must be true or false.'
    }

    $guardNames = @(if ($Result['outputGuards']) { $Result.outputGuards.psbase.Values })
    $validNames = @(if ($Result['inputHolds']) { $Result.inputHolds.valid })
    $targets = @(foreach ($kind in 'outputGuards', 'inputHolds') {
        if (!$Settings.Contains($kind)) { continue }
        $names = $Settings[$kind]
        if ($names -isnot [array]) { throw "equivalence.requiredCoverage.$kind must be an array." }
        $allowed = if ($kind -ceq 'outputGuards') { $guardNames } else { $validNames }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($name in $names) {
            if ($name -isnot [string] -or $name -cnotin $allowed -or !$seen.Add($name)) {
                throw "equivalence.requiredCoverage.$kind must name distinct configured guard outputs or input valid ports. Invalid name: '$name'."
            }
            $probe = if ($kind -ceq 'outputGuards') { "guard_$name" } else { "hold_active_$([array]::IndexOf($validNames, $name))" }
            [ordered]@{kind=$kind; name=$name; probe=$probe; status='not_evaluated'; step=$null; witnessPath=$null; witnessSha256=$null; stepsPath=$null}
        }
    })
    if ($Settings['replay'] -and !$targets.Count) {
        throw 'equivalence.requiredCoverage.replay needs at least one configured coverage target.'
    }
    if ($targets.Count) {
        $coverage = [ordered]@{status='not_evaluated'; targets=$targets}
        if ($Settings['replay']) {
            $coverage.replay = [ordered]@{status='skipped'}
            foreach ($target in $targets) {
                $target.replay = New-RtlEquivalenceReplayReport 'coverage_not_reached'
                $target.replay.coverageEvent = $null
            }
        }
        return $coverage
    }
}

function Get-RtlEquivalenceCoverageStep($Result, $Target, [array]$Rows, [switch]$AtWitnessStep) {
    $compared = @($Rows | Where-Object { $_.compared -and (!$AtWitnessStep -or $_.step -eq $Target.step) })
    $holds = @(if ($Result['inputHolds']) { Get-RtlInputHoldChecks $Result $Rows 'controlOutputs' })
    if ($holds | Where-Object { $_.changedInputs.Count }) { throw 'A coverage witness violates the declared input holds.' }
    $hit = if ($Target.kind -ceq 'outputGuards') {
        $compared | Where-Object {
            $_.controlOutputs[$Target.name] -ceq '1' -and $_.faultOutputs[$Target.name] -ceq '1'
        } | Select-Object -First 1
    } else {
        $steps = @($compared | ForEach-Object { $_.step })
        $holds | Where-Object {
            $_.valid -ceq $Target.name -and $_.step -in $steps
        } | Select-Object -First 1
    }
    if ($hit) { return $hit.step }
}

function Set-RtlEquivalenceCoverageResults($Result, $Queries, [string]$Directory) {
    $coverage = $Result.requiredCoverage
    foreach ($target in $coverage.targets) {
        $verdict = $Queries[$target.probe]
        if ($verdict -ceq 'proved') { $target.status = 'unreachable'; continue }
        if ($verdict -cne 'refuted') { throw "Yosys did not complete required coverage for '$($target.name)'." }

        $witness = Join-Path $Directory "coverage-$($target.probe).json"
        $hash = (Get-FileHash -LiteralPath $witness).Hash
        $rows = @(Read-RtlEquivalenceMiterFrames $witness $Result)
        $step = Get-RtlEquivalenceCoverageStep $Result $target $rows
        if ($null -eq $step -or (Get-FileHash -LiteralPath $witness).Hash -cne $hash) {
            throw "Yosys did not provide a stable witness of required coverage for '$($target.name)' in the compared frames."
        }
        $steps = Join-Path $Directory "coverage-$($target.probe)-steps.json"
        [IO.File]::WriteAllText($steps, (ConvertTo-Json -InputObject $rows -Depth 8))
        $target.step = $step
        $target.witnessPath = $witness
        $target.witnessSha256 = $hash
        $target.stepsPath = $steps
        $target.status = 'reached'
    }
    $coverage.status = if ($coverage.targets.status -ccontains 'unreachable') { 'unreachable' } else { 'reached' }
}

function Invoke-RtlRequiredCoverageReplay($Case, [string]$Directory, [int]$TimeoutSeconds) {
    $comparison = $Case.equivalence
    $coverage = $comparison.requiredCoverage
    foreach ($target in $coverage.targets | Where-Object status -CEQ 'reached') {
        $replay = New-RtlEquivalenceReplayReport 'coverage_replay_failed'
        $replay.status = 'error'
        $replay.coverageEvent = $null
        $replay.witnessPath = $target.witnessPath
        $replay.witnessSha256 = $target.witnessSha256
        $target.replay = $replay
        try {
            if ((Get-FileHash -LiteralPath $replay.witnessPath).Hash -cne $replay.witnessSha256) {
                throw 'The verified coverage witness changed before replay.'
            }
            $frames = @(Read-RtlEquivalenceMiterFrames $replay.witnessPath $comparison)
            if ($null -eq (Get-RtlEquivalenceCoverageStep $comparison $target $frames -AtWitnessStep)) {
                throw 'The verified coverage witness does not contain its declared event.'
            }
            Invoke-RtlEquivalenceReplayTrace $Case $frames $replay (Join-Path $Directory "coverage-replay/$($target.probe)") $TimeoutSeconds $target
        }
        catch [OperationCanceledException] { throw }
        catch {
            $replay.status = 'error'; $replay.reason = 'coverage_replay_failed'; $replay.diagnostic = $_.Exception.Message
        }
    }
    foreach ($status in 'error', 'diverged', 'reproduced', 'skipped') {
        if ($coverage.targets.replay.status -ccontains $status) { $coverage.replay.status = $status; break }
    }
}
