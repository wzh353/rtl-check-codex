#requires -Version 7.2
param([string]$Yosys)

$ErrorActionPreference = 'Stop'
$toolkit = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolkit 'lib/Check.ps1')
. (Join-Path $toolkit 'lib/Equivalence.ps1')
if (-not $Yosys) {
    try { $Yosys = Find-RtlYosys '' }
    catch {
        Write-Host 'SKIP shortest witness tests. Provide -Yosys or add Yosys to PATH.'
        exit 0
    }
}
$examples = Join-Path $toolkit 'examples/evaluation'
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$token = [guid]::NewGuid().ToString('N')
$root = [IO.Directory]::CreateDirectory((Join-Path $temp "rtl-shortest-$token")).FullName
$manifest = Join-Path $root 'cases.json'

function Read-ShortestJson([string]$Path) {
    [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
}

function Invoke-ShortestFixture([array]$Cases, [int]$ExpectedExit) {
    foreach ($case in $Cases) { $case.equivalence.executable = $Yosys }
    [IO.File]::WriteAllText($manifest, (ConvertTo-Json -InputObject @{cases = $Cases} -Depth 16))
    $arguments = @('-Manifest', $manifest, '-Mode', 'testbench', '-ReuseControls', '-Parallelism', '2',
        '-OutDir', (Join-Path $root 'runs'), '-TimeoutSeconds', '45', '-Json')
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $toolkit 'rtl-evaluate.ps1') @arguments
    $exitCode = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($exitCode -ne $ExpectedExit) {
        $details = @($report.cases | ForEach-Object { $_.equivalence.diagnostic; $_.equivalence.shortestWitness.diagnostic })
        throw "Expected exit $ExpectedExit, got $exitCode. $($report.error) $($details -join ' ')"
    }
    return $report
}

try {
    foreach ($fixture in @('serial-match','input-hold','delay-pipe')) {
        Copy-Item -LiteralPath (Join-Path $examples $fixture) -Destination $root -Recurse
    }
    $list = Join-Path $examples 'shortest-witness.json'
    $cases = (Read-ShortestJson $list).cases
    $raw = (Read-ShortestJson $list).cases[0]
    $raw.id = 'raw'
    $raw.equivalence.shortestWitness = $false
    $ready = (Read-ShortestJson (Join-Path $examples 'input-holds.json')).cases[3]
    $ready.equivalence.shortestWitness = $true
    $shortBound = (Read-ShortestJson $list).cases[0]
    $shortBound.id = 'too-early'
    $shortBound.equivalence.bounded.depth = 5
    $open = (Read-ShortestJson (Join-Path $examples 'induction.json')).cases[0]
    $open.equivalence.shortestWitness = $true
    $unknown = (Read-ShortestJson $list).cases[0]
    $unknown.id = 'undefined'
    $unknown.mutations[0].after = "assign matched = rst_n && (sample_en ? 1'b1 : 1'bx) && filled"
    $cases[1].equivalence.induction = @{ maxDepth = 2 }
    $run = Invoke-ShortestFixture ($cases + @($raw, $ready, $shortBound, $open, $unknown)) 1
    $serial, $held, $full, $immediate, $bounded, $induction, $undefined = $run.cases.equivalence

    $least = $serial.shortestWitness
    $steps = @(Read-ShortestJson $least.stepsPath)
    $bits = ($steps[1..4] | ForEach-Object { $_.inputs.serial_in }) -join ''
    if ($run.metrics.errors -or $run.detectionCounts.survived -ne 7 -or $serial.outcome -cne 'different' -or
        $least.status -cne 'verified' -or $least.step -ne 6 -or $least.provedThroughStep -ne 5 -or
        $least.prefixProof.exitCode -ne 0 -or $steps.Count -ne 6 -or $bits -cne '1011' -or
        ($steps[1..4] | Where-Object { $_.inputs.sample_en -cne '1' }) -or $steps[-1].inputs.sample_en -cne '0' -or
        $steps[-1].controlOutputs.matched -cne '1' -or $steps[-1].faultOutputs.matched -cne '0' -or
        (Get-FileHash -LiteralPath $least.modelPath).Hash -cne $least.modelSha256) {
        throw 'Expected four collected bits, a pause in frame 6, and a proof excluding differences through frame 5.'
    }
    Write-Host 'PASS proves the earliest paused 1011 mismatch from reset'

    $observations = @(Read-ShortestJson $serial.replay.observationsPath)
    if (@(Read-ShortestJson $serial.stepsPath).Count -ne 16 -or $serial.firstDifferenceStep -lt 6 -or
        $serial.replay.status -cne 'reproduced' -or $serial.replay.witnessSource -cne 'shortest' -or
        $serial.replay.witnessPath -cne $least.witnessPath -or $serial.replay.witnessPath -ceq $serial.witnessPath -or
        $serial.replay.witnessSha256 -cne $least.witnessSha256 -or $serial.replay.sampleCount -ne 6 -or
        $serial.replay.firstDifference.timePs -ne 51000 -or $observations.Count -ne 6 -or
        $observations[-1].control.icarusOutputs.matched -cne '1' -or $observations[-1].fault.icarusOutputs.matched -cne '0' -or
        $serial.replay.control.vcdValueChecks -ne 30 -or $serial.replay.fault.vcdValueChecks -ne 30 -or
        -not [IO.File]::Exists($least.counterexamplePath) -or -not [IO.File]::Exists($serial.counterexamplePath)) {
        throw 'Expected separate full and certified traces plus a same-witness, six-frame Icarus replay.'
    }
    Write-Host 'PASS preserves the full bound and replays only the certified witness'

    $hold = $held.shortestWitness
    if ($hold.step -ne 3 -or $hold.provedThroughStep -ne 2 -or $hold.inputHoldChecks.Count -ne 1 -or
        $hold.inputHoldChecks[0].changedInputs.Count -or $held.replay.inputHoldChecks.Count -ne 1 -or
        $held.replay.inputHoldChecks[0].changedInputs.Count -or $held.replay.firstDifference.timePs -ne 21000 -or
        $held.replay.firstDifference.outputs[0].control -cne '1101' -or $held.replay.firstDifference.outputs[0].fault -cne '1100' -or
        [IO.Path]::GetFileName($hold.modelPath) -cne 'induction-model.il' -or $held.induction.outcome -cne 'skipped') {
        throw 'Expected the same guarded/held model and legal drive in the shorter search, earlier proof and native replay.'
    }
    Write-Host 'PASS minimizes a guarded, held input on the shared sequential model'

    if ($full.Contains('shortestWitness') -or $full.replay.sampleCount -ne 16 -or $full.replay.witnessPath -cne $full.witnessPath -or
        $immediate.shortestWitness.step -ne 2 -or $null -ne $immediate.shortestWitness.provedThroughStep -or
        $null -ne $immediate.shortestWitness.prefixProof -or $immediate.replay.sampleCount -ne 2) {
        throw 'Disabling minimization must retain the full trace. A first-compared-frame mismatch has no earlier target.'
    }
    Write-Host 'PASS handles an immediate difference and preserves disabled behavior'

    if ($bounded.outcome -cne 'bounded_equivalent' -or $induction.induction.outcome -cne 'not_proven' -or
        $undefined.reason -cne 'undefined_output' -or
        (@($bounded, $induction, $undefined) | Where-Object {
            $_.shortestWitness.status -cne 'skipped' -or $_.shortestWitness.searchProcess -or $_.shortestWitness.witnessPath
        })) {
        throw 'A missing reachable defined difference must never launch or certify a shortest search.'
    }
    Write-Host 'PASS skips finite equality, open induction and undefined outputs'

    $invalid = (Read-ShortestJson $list).cases[0]
    $invalid.equivalence.shortestWitness = 'yes'
    $badType = Invoke-ShortestFixture @($invalid) 2
    $invalid.equivalence.shortestWitness = $true
    $invalid.equivalence.Remove('bounded')
    $badDomain = Invoke-ShortestFixture @($invalid) 2
    if ($badType.runDirectory -or $badDomain.runDirectory -or $badType.error -notlike '*must be true or false*' -or
        $badDomain.error -notlike '*requires equivalence.bounded*') { throw 'Expected manifest diagnostics before calibration.' }
    Write-Host 'PASS validates the option type and sequential domain'

    $broken = Read-ShortestJson $least.witnessPath
    ($broken.signal | Where-Object name -CEQ 'gold_matched').wave += '.'
    $brokenPath = Join-Path $root 'invalid-length.json'
    [IO.File]::WriteAllText($brokenPath, (ConvertTo-Json -InputObject $broken -Depth 8))
    $rejected = $false
    try { $null = @(Read-RtlEquivalenceMiterFrames $brokenPath $serial -UseWitnessDepth) }
    catch { $rejected = $_.Exception.Message -like '*inconsistent frames*' }
    if (-not $rejected) { throw 'A changed port trace length must invalidate the shorter witness.' }
    Write-Host 'PASS rejects inconsistent port trace lengths'

    $replica = (Read-ShortestJson (Join-Path $run.runDirectory 'summary.json')).cases[0]
    $replica.equivalence.shortestWitness.witnessPath = $brokenPath
    $replica.equivalence.replay = New-RtlEquivalenceReplayReport
    Invoke-RtlEquivalenceReplay $replica (Join-Path $root 'changed-replay') 30
    if ($replica.equivalence.outcome -cne 'different' -or $replica.equivalence.replay.status -cne 'error' -or
        $replica.equivalence.replay.diagnostic -notlike '*changed before replay*' -or $replica.equivalence.replay.control) {
        throw 'Replay must verify the selected witness hash before running either testbench.'
    }
    Write-Host 'PASS binds the shorter Icarus replay to its solver evidence'

    # Require a leading zero bit in the discovery query alone. The next four accepted bits
    # can still be 1011. The unrestricted prefix proof must find the real frame-6 fault.
    $negative = [IO.Directory]::CreateDirectory((Join-Path $root 'delayed-search')).FullName
    $parent = Split-Path -Parent $least.modelPath
    $model = [IO.Path]::GetFileName($least.modelPath)
    Copy-Item -LiteralPath $least.modelPath -Destination $negative
    $select = [IO.File]::ReadAllLines((Join-Path $parent 'shortest/search.ys')) | Where-Object { $_ -clike 'select -module *' }
    $top = $select.Substring('select -module '.Length)
    $candidate = $replica.equivalence
    $candidate.firstDifferenceStep = 7
    $native = (Get-Command Invoke-RtlProcess).ScriptBlock
    & {
        function Invoke-RtlProcess($Executable, $Arguments, $WorkingDirectory, $LogPrefix, $TimeoutSeconds) {
            if ($Arguments -ccontains 'shortest/search.ys') {
                $file = Join-Path $WorkingDirectory 'shortest/search.ys'
                $script = [IO.File]::ReadAllText($file).Replace(' -tempinduct-baseonly',
                    ' -set-at 2 in_sample_en 1 -set-at 2 in_serial_in 0 -tempinduct-baseonly')
                [IO.File]::WriteAllText($file, $script)
            }
            & $native $Executable $Arguments $WorkingDirectory $LogPrefix $TimeoutSeconds
        }
        Invoke-RtlShortestEquivalenceWitness $candidate $top $model $negative 30
    }
    $failed = $candidate.shortestWitness
    if ($failed.status -cne 'error' -or $failed.reason -cne 'earlier_frames_unverified' -or $failed.step -or
        $failed.witnessPath -or $failed.prefixProof.exitCode -ne 1 -or $candidate.outcome -cne 'different') {
        throw "Expected an earlier-frame refutation, got $($failed.status)/$($failed.reason). $($failed.diagnostic)"
    }
    Write-Host 'PASS a real earlier counterexample prevents false shortest certification'
    $candidate.firstDifferenceStep = $serial.firstDifferenceStep
    $candidate.replay = New-RtlEquivalenceReplayReport
    Invoke-RtlEquivalenceReplay $replica $negative 30
    if ($candidate.replay.status -cne 'reproduced' -or $candidate.replay.witnessSource -cne 'full' -or
        $candidate.replay.sampleCount -ne 16 -or $candidate.replay.witnessPath -cne $serial.witnessPath) {
        throw 'When the optional search fails, replay must retain the original verified full witness.'
    }
    Write-Host 'PASS retains a replayable full witness after optional search failure'
}
finally {
    $expected = [IO.Path]::GetFullPath((Join-Path $temp "rtl-shortest-$token"))
    if ($root -ceq $expected -and (Test-Path -LiteralPath $root -PathType Container)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
