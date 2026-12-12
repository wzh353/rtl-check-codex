#requires -Version 7.2

param([string]$Yosys)

$ErrorActionPreference = 'Stop'
$toolkit = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolkit 'lib/Check.ps1')
if (-not $Yosys) {
    try { $Yosys = Find-RtlYosys '' }
    catch {
        Write-Host 'SKIP Yosys equivalence tests. Provide -Yosys or add a supported Yosys to PATH.'
        exit 0
    }
}
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
$root = [IO.Directory]::CreateDirectory((Join-Path $tempRoot "rtl-equivalence-tests-$([guid]::NewGuid().ToString('N'))")).FullName
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$examples = Join-Path $toolkit 'examples/evaluation'
$manifest = Join-Path $root 'audit.json'
$out = Join-Path $root 'runs'

function Invoke-EquivalenceFixture([array]$Cases, [int]$ExpectedExit, [string]$Mode = 'testbench') {
    [IO.File]::WriteAllText($manifest, (ConvertTo-Json -InputObject @{ cases = $Cases } -Depth 12))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $evaluate -Manifest $manifest -Mode $Mode `
        -ReuseControls -Parallelism 3 -OutDir $out -TimeoutSeconds 45 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "Expected equivalence exit $ExpectedExit, got $code. $($report.error)" }
    return $report
}

try {
    foreach ($fixture in @('add-carry', 'counter', 'watchdog', 'delay-pipe')) {
        Copy-Item -LiteralPath (Join-Path $examples $fixture) -Destination (Join-Path $root $fixture) -Recurse
    }
    $recipes = ([IO.File]::ReadAllText((Join-Path $examples 'equivalence.json')) | ConvertFrom-Json -AsHashtable).cases
    foreach ($recipe in $recipes) { $recipe.equivalence.executable = $Yosys }
    $report = Invoke-EquivalenceFixture $recipes 0
    $equivalent, $different = $report.cases
    if ($report.status -cne 'completed' -or $report.detectionCounts.survived -ne 2 -or
        $report.equivalenceCounts.equivalent -ne 1 -or $report.equivalenceCounts.different -ne 1 -or
        $equivalent.equivalence.outcome -cne 'equivalent' -or $equivalent.equivalence.inputBits -ne 9 -or
        $equivalent.equivalence.parameters.WIDTH -ne 4 -or $equivalent.equivalence.counterexamplePath -or
        $report.metrics.controlReuses -ne 1 -or $report.metrics.modelCalls -ne 0) {
        throw 'Expected two measured survivors and one exhaustive combinational equivalence proof with a reused control.'
    }
    Write-Host 'PASS Proves identical combinational behavior for swapped operands at the declared width'

    $comparison = $different.equivalence
    $vector = $comparison.vector
    $left = [Convert]::ToInt32($vector.inputs.left, 2)
    $right = [Convert]::ToInt32($vector.inputs.right, 2)
    if ($comparison.outcome -cne 'different' -or $left + $right -ne 16 -or
        $vector.controlOutputs.carry -cne '1' -or $vector.faultOutputs.carry -cne '0' -or
        $comparison.control.snapshotSha256 -cne $different.controlInputSha256 -or
        $comparison.fault.snapshotSha256 -cne $different.faultInputSha256 -or
        -not $comparison.control.inputSha256 -or -not $comparison.fault.inputSha256 -or
        -not [IO.File]::Exists($comparison.counterexamplePath) -or -not [IO.File]::Exists($comparison.witnessPath)) {
        throw 'Expected a real first-carry witness bound to both calibrated RTL snapshots.'
    }
    Write-Host 'PASS Captures a native distinguishing input for the missed first carry'

    $undefined = $recipes[1] | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
    $undefined.id = 'undefined-first-carry'
    $undefined.mutations[0].after = "assign carry = full_sum == {1'b1, {WIDTH{1'b0}}} ? 1'bx : full_sum[WIDTH];"
    $stateful = @{
        id = 'stateful-survivor'; config = 'counter/rtlcheck.json'; equivalence = @{ top = 'counter'; executable = $Yosys }
        mutations = @(@{ path = 'counter.sv'; before = 'else if (en)'; after = "else if (en || count == 8'd127)" })
    }
    $interface = @{
        id = 'changed-port-type'; config = 'add-carry/rtlcheck.json'; equivalence = $recipes[0].equivalence
        mutations = @(@{ path = 'carry_add.sv'; before = 'input  wire [WIDTH-1:0]'; after = 'input  wire signed [WIDTH-1:0]' })
    }
    $unavailable = Join-Path $root 'missing-yosys'
    $caught = @{
        id = 'detected-carry-inversion'; config = 'add-carry/rtlcheck.json'; failure = @{ stage = 'simulate' }
        equivalence = @{ top = 'carry_add'; parameters = @{ WIDTH = 4 }; executable = $unavailable }
        mutations = @(@{ path = 'carry_add.sv'; before = 'assign carry = full_sum[WIDTH];'; after = 'assign carry = ~full_sum[WIDTH];' })
    }
    $guarded = Invoke-EquivalenceFixture @($undefined, $stateful, $interface, $caught) 1
    if ($guarded.status -cne 'inconclusive' -or $guarded.detectionCounts.survived -ne 3 -or
        $guarded.detectionCounts.public_detected -ne 1 -or $guarded.equivalenceCounts.inconclusive -ne 3) {
        throw 'An inconclusive proof must preserve the measured outcomes of all simulations.'
    }
    $undefResult, $stateResult, $interfaceResult, $caughtResult = $guarded.cases.equivalence
    if ($undefResult.reason -cne 'undefined_output' -or $undefResult.undefinedOutputs -cnotcontains 'gate_carry' -or $undefResult.vector) {
        throw 'Undefined outputs must prevent certification and identify the affected output.'
    }
    Write-Host 'PASS Refuses to certify a survivor that can produce X on a binary input'
    if ($stateResult.reason -cne 'stateful_model' -or $stateResult.process) { throw 'Expected the stateful DUT to stop before SAT.' }
    Write-Host 'PASS Rejects a sequential sample from combinational comparison'
    if ($interfaceResult.reason -cne 'port_interface_mismatch' -or $interfaceResult.process) { throw 'Expected a matching top-level interface.' }
    Write-Host 'PASS Declines a proof when a port changes signedness'
    if ($caughtResult.outcome -cne 'skipped' -or $caughtResult.process -or $guarded.equivalenceCounts.skipped -ne 1) {
        throw 'The optional proof must not run for a mutation the testbench already detected.'
    }
    $check = Invoke-EquivalenceFixture @($caught) 0 'check'
    if ($check.cases[0].Contains('equivalence') -or $check.Contains('equivalenceCounts')) { throw 'Proof declarations must apply only in testbench mode.' }
    Write-Host 'PASS Skips detected mutations and leaves calibration mode independent of Yosys'

    $recipes[0].equivalence.executable = $unavailable
    $failed = Invoke-EquivalenceFixture @($recipes[0]) 2
    if ($failed.status -cne 'error' -or $failed.detectionCounts.survived -ne 1 -or
        $failed.equivalenceCounts.error -ne 1 -or $failed.cases[0].equivalence.reason -cne 'yosys_not_found') {
        throw 'A missing requested tool must preserve the testbench outcome and report an audit error.'
    }
    Write-Host 'PASS Reports an unavailable proof tool without losing simulation evidence'

    $sequential = ([IO.File]::ReadAllText((Join-Path $examples 'sequential-equivalence.json')) | ConvertFrom-Json -AsHashtable).cases
    foreach ($recipe in $sequential) { $recipe.equivalence.executable = $Yosys }
    $bounded = Invoke-EquivalenceFixture $sequential 0
    $shallow, $failure, $rewrite = $bounded.cases.equivalence
    if ($bounded.detectionCounts.survived -ne 3 -or $bounded.equivalenceCounts.bounded_equivalent -ne 2 -or
        $bounded.equivalenceCounts.equivalent -ne 0 -or $shallow.outcome -cne 'bounded_equivalent' -or
        $shallow.bounded.depth -ne 4 -or $shallow.bounded.firstComparedStep -ne 2 -or
        $rewrite.outcome -cne 'bounded_equivalent' -or $rewrite.bounded.depth -ne 8 -or
        -not $rewrite.inputsFeasible -or -not $rewrite.outputsDefined -or $rewrite.counterexamplePath) {
        throw 'A successful comparison must state the exact post-reset bound.'
    }
    Write-Host 'PASS Reports only bounded equality for reachable synchronous behavior'

    $steps = Get-Content -LiteralPath $failure.stepsPath -Raw | ConvertFrom-Json -AsHashtable
    if ($failure.outcome -cne 'different' -or $failure.firstDifferenceStep -ne 5 -or
        $steps.Count -ne 5 -or $steps[0].compared -or $steps[0].inputs.rst_n -cne '0' -or
        $steps[0].inputs.Contains('clk') -or $steps[0].controlOutputs.silence -cne 'xxx' -or
        -not $steps[1].compared -or $steps[1].controlOutputs.silence -cne '000' -or
        $steps[4].controlOutputs.expired -cne '1' -or $steps[4].faultOutputs.expired -cne '0' -or
        $steps[4].controlOutputs.silence -cne '011' -or $steps[4].faultOutputs.silence -cne '011' -or
        $steps[4].differentOutputs -cnotcontains 'expired' -or
        -not [IO.File]::Exists($failure.counterexamplePath) -or -not [IO.File]::Exists($failure.witnessPath)) {
        throw 'Missing native multi-cycle witness for expiry after three enabled edges.'
    }
    foreach ($step in $steps[1..3]) {
        if ($step.inputs.rst_n -cne '1' -or $step.inputs.tick -cne '1' -or $step.inputs.kick -cne '0') {
            throw 'Witness drive does not match a reachable expiry after reset.'
        }
    }
    Write-Host 'PASS Exports ordered drives and a defined mismatch at the fifth SAT frame'

    $repair = ([IO.File]::ReadAllText((Join-Path $examples 'watchdog-repair.json')) | ConvertFrom-Json -AsHashtable).cases
    $practiceConfig = Join-Path $root $repair[0].config
    $practice = [IO.File]::ReadAllText($practiceConfig) | ConvertFrom-Json -AsHashtable
    $drives = @($steps | ForEach-Object { "$($_.inputs.rst_n)$($_.inputs.tick)$($_.inputs.kick)" }) -join ''
    $practice.regressions[0].plusArgs = @("+DRIVES=$drives")
    [IO.File]::WriteAllText($practiceConfig, ($practice | ConvertTo-Json -Depth 8))
    $calibration = Invoke-EquivalenceFixture $repair 0 'check'
    $healthyReplay = [IO.File]::ReadAllText($calibration.cases[0].control.reportPath) | ConvertFrom-Json -AsHashtable
    $faultReplay = [IO.File]::ReadAllText($calibration.cases[0].fault.reportPath) | ConvertFrom-Json -AsHashtable
    if ($calibration.metrics.faultsAtExpectedStage -ne 1 -or $healthyReplay.validation.status -cne 'passed' -or
        -not (Select-String -LiteralPath $healthyReplay.validation.simulate.stdout -Pattern '^CHECKED_HISTORIES 4096$' -Quiet) -or
        $faultReplay.initial.simulate.exitCode -ne 0 -or $faultReplay.initial.failedRegression -cne 'expiry') {
        throw 'Expected the solver sequence to reproduce the missed threshold and the healthy copy to pass independent validation.'
    }
    foreach ($side in @(@{ run = $healthyReplay; outputs = 'controlOutputs' }, @{ run = $faultReplay; outputs = 'faultOutputs' })) {
        $replayLog = $side.run.initial.regressions[0].check.simulate.stdout
        foreach ($step in $steps) {
            $outputs = $step[$side.outputs]
            $line = "WATCHDOG_REPLAY step=$($step.step) rst_n=$($step.inputs.rst_n) tick=$($step.inputs.tick) kick=$($step.inputs.kick) expired=$($outputs.expired) silence=$($outputs.silence)"
            if (-not (Select-String -LiteralPath $replayLog -SimpleMatch -Pattern $line -Quiet)) {
                throw "Icarus did not reproduce the SAT values at step $($step.step)."
            }
        }
    }
    Write-Host 'PASS Replays all solver steps in Icarus and independently validates 4096 post-reset histories'

    $undefinedReset = $sequential[1] | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable
    $undefinedReset.id = 'unknown-after-reset'
    $undefinedReset.mutations[0].before = "silence <= 3'd0;"
    $undefinedReset.mutations[0].after = "silence <= (rst_n || !tick) ? 3'd0 : 3'bxxx;"
    $async = $sequential[1] | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable
    $async.id = 'asynchronous-reset-difference'
    $async.mutations[0].before = 'always @(posedge clk)'
    $async.mutations[0].after = 'always @(posedge clk or negedge rst_n)'
    $async.mutations += @(@{
        path = 'tick_watchdog.sv'; before = 'if (!rst_n || kick)'
        after = "if (!rst_n)`n            silence <= 3'd0;`n        else if (kick)"
    })
    $wrongReset = $sequential[1] | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable
    $wrongReset.id = 'missing-reset-port'
    $wrongReset.equivalence.bounded.reset = 'unconnected_reset'
    $guards = Invoke-EquivalenceFixture @($undefinedReset, $async, $wrongReset) 1
    $undefGuard, $asyncDifference, $resetGuard = $guards.cases.equivalence
    if ($guards.detectionCounts.survived -ne 3 -or $guards.equivalenceCounts.inconclusive -ne 2 -or $guards.equivalenceCounts.different -ne 1 -or
        $undefGuard.reason -cne 'undefined_output' -or $undefGuard.outputsDefined -ne $false -or
        $undefGuard.undefinedOutputs -cnotcontains 'gate_silence' -or $undefGuard.counterexamplePath -or
        -not [IO.File]::Exists($undefGuard.undefinedWitnessPath)) {
        throw 'An unknown value after a legal reset must prevent certification.'
    }
    Write-Host 'PASS Reports a native X-producing sequence after reset as inconclusive'
    $resetFrames = @([IO.File]::ReadAllText($asyncDifference.stepsPath) | ConvertFrom-Json -AsHashtable)
    $resetFrame = $resetFrames[$asyncDifference.firstDifferenceStep - 1]
    if ($asyncDifference.outcome -cne 'different' -or $asyncDifference.fault.asyncReset.status -cne 'modeled' -or
        $resetFrame.inputs.rst_n -cne '0' -or $resetFrame.faultOutputs.silence -cne '000' -or
        $resetFrame.controlOutputs.silence -ceq '000' -or
        $resetGuard.reason -cne 'invalid_reset' -or $resetGuard.process) {
        throw 'The comparison must locate a sampled reset difference and reject a missing reset input.'
    }
    Write-Host 'PASS Compares asynchronous clear with synchronous clear and rejects a missing reset port'

    $sequential[0].equivalence.bounded.depth = 1
    $vacuous = Invoke-EquivalenceFixture @($sequential[0]) 2
    if ($vacuous.runDirectory -or $vacuous.error -notmatch 'bounded.depth') {
        throw 'A bound containing only the reset drive cannot produce a proof.'
    }
    Write-Host 'PASS Rejects a bound with no post-reset observation'

    $inductiveRecipes = ([IO.File]::ReadAllText((Join-Path $examples 'induction.json')) | ConvertFrom-Json -AsHashtable).cases
    foreach ($recipe in $inductiveRecipes) { $recipe.equivalence.executable = $Yosys }
    $proofs = Invoke-EquivalenceFixture $inductiveRecipes 0
    $one, $two, $delayed, $reachable = $proofs.cases.equivalence
    if ($proofs.detectionCounts.survived -ne 4 -or $proofs.equivalenceCounts.bounded_equivalent -ne 2 -or
        $proofs.equivalenceCounts.inductive_equivalent -ne 1 -or $proofs.equivalenceCounts.different -ne 1 -or
        $one.outcome -cne 'bounded_equivalent' -or $one.induction.outcome -cne 'not_proven' -or
        $one.induction.baseThroughStep -ne 3 -or ($one.induction.attemptedDepths -join ',') -cne '1' -or
        -not [IO.File]::Exists($one.induction.stepWitnessPath) -or $one.stepsPath -or $one.counterexamplePath) {
        throw 'An open induction step must preserve the proved finite result and separate its arbitrary-state witness.'
    }
    Write-Host 'PASS Keeps one-step nonclosure distinct from a reachable counterexample'
    if ($two.outcome -cne 'inductive_equivalent' -or $two.induction.outcome -cne 'proved' -or
        $two.induction.provedDepth -ne 2 -or ($two.induction.attemptedDepths -join ',') -cne '1,2' -or
        $two.induction.baseThroughStep -ne 3 -or
        (Get-FileHash -LiteralPath $two.induction.modelPath).Hash -cne $two.induction.modelSha256 -or
        -not $two.inputsFeasible -or -not $two.outputsDefined -or $two.induction.stepWitnessPath) {
        throw 'Expected a two-step induction proof using the exact model checked by the reset base.'
    }
    Write-Host 'PASS Proves unbounded post-reset equality for inverse storage with two-step induction'

    $lateSteps = [IO.File]::ReadAllText($reachable.stepsPath) | ConvertFrom-Json -AsHashtable
    if ($delayed.outcome -cne 'bounded_equivalent' -or $delayed.induction.outcome -cne 'not_proven' -or
        $delayed.counterexamplePath -or $reachable.outcome -cne 'different' -or
        $reachable.induction.outcome -cne 'skipped' -or $reachable.induction.process -or
        $reachable.firstDifferenceStep -ne 4 -or $lateSteps[1].inputs.in_valid -cne '1' -or
        $lateSteps[1].inputs.in_data -cne '1101' -or $lateSteps[3].controlOutputs.out_valid -cne '1' -or
        $lateSteps[3].faultOutputs.out_valid -cne '0') {
        throw 'A delayed mutation must fail its induction step and have a distinct reachable witness at the larger bound.'
    }
    Write-Host 'PASS Skips induction when a reachable pipeline failure is already present in the base'

    $pipeRepair = ([IO.File]::ReadAllText((Join-Path $examples 'delay-pipe-repair.json')) | ConvertFrom-Json -AsHashtable).cases
    $pipeReplayConfig = Join-Path $root $pipeRepair[0].config
    $pipeReplay = [IO.File]::ReadAllText($pipeReplayConfig) | ConvertFrom-Json -AsHashtable
    $pipeDrives = @($lateSteps | ForEach-Object { "$($_.inputs.rst_n)$($_.inputs.in_valid)$($_.inputs.in_data)" }) -join ''
    $pipeReplay.regressions[0].plusArgs = @("+DRIVES=$pipeDrives")
    [IO.File]::WriteAllText($pipeReplayConfig, ($pipeReplay | ConvertTo-Json -Depth 10))
    $pipeCalibration = Invoke-EquivalenceFixture $pipeRepair 0 'check'
    $pipelineControl = [IO.File]::ReadAllText($pipeCalibration.cases[0].control.reportPath) | ConvertFrom-Json -AsHashtable
    $pipelineFault = [IO.File]::ReadAllText($pipeCalibration.cases[0].fault.reportPath) | ConvertFrom-Json -AsHashtable
    $failureCheck = $pipelineFault.initial.regressions[0].check
    if ($pipelineFault.initial.simulate.exitCode -ne 0 -or $failureCheck.firstError.simulationTime -ne 31000 -or
        $failureCheck.waveform.status -cne 'captured' -or $failureCheck.waveform.trace.timescale -cne '1ps' -or
        $pipelineControl.validation.status -cne 'passed' -or
        -not (Select-String -LiteralPath $pipelineControl.validation.simulate.stdout -Pattern '^CHECKED_PAIRS 4096$' -Quiet)) {
        throw 'Expected a 31 ns simulation mismatch and an independent full input-pair check on the control.'
    }
    foreach ($side in @(@{ run = $pipelineControl; outputs = 'controlOutputs' }, @{ run = $pipelineFault; outputs = 'faultOutputs' })) {
        $actual = $side.run.initial.regressions[0].check.simulate
        if ($actual.arguments -cnotcontains "+DRIVES=$pipeDrives") { throw 'Icarus did not receive the reachable witness.' }
        foreach ($step in $lateSteps) {
            $drive = $step.inputs
            $value = $step[$side.outputs]
            $entry = "PIPE_REPLAY step=$($step.step) rst_n=$($drive.rst_n) in_valid=$($drive.in_valid) in_data=$($drive.in_data) out_valid=$($value.out_valid) out_data=$($value.out_data)"
            if (-not (Select-String -LiteralPath $actual.stdout -SimpleMatch -Pattern $entry -Quiet)) {
                throw "Icarus disagreed with the reachable solver witness at step $($step.step)."
            }
        }
    }
    Write-Host 'PASS Replays the reachable pipeline witness and independently validates 4096 input pairs'

    $pipeSource = Join-Path $root 'delay-pipe/delay_pipe.sv'
    $pipe = [IO.File]::ReadAllText($pipeSource)
    [IO.File]::WriteAllText($pipeSource, $pipe.Replace('first <= {in_valid, in_data}',
        "first <= ((in_valid && in_data == 4'he) ? 5'bxxxxx : {in_valid, in_data})"))
    $unknownLate = $inductiveRecipes[1] | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable
    $unknownLate.id = 'same-unknown-after-base'
    $unknownBase = $unknownLate | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable
    $unknownBase.id = 'same-unknown-in-base'
    $unknownBase.equivalence.bounded.depth = 4
    $unknown = Invoke-EquivalenceFixture @($unknownLate, $unknownBase) 1
    $openStep, $openBase = $unknown.cases.equivalence
    if ($openStep.outcome -cne 'bounded_equivalent' -or $openStep.induction.outcome -cne 'not_proven' -or
        $openBase.outcome -cne 'inconclusive' -or $openBase.reason -cne 'undefined_output' -or
        $openBase.undefinedOutputs -cnotcontains 'gold_out_valid' -or $openBase.undefinedOutputs -cnotcontains 'gate_out_valid' -or
        $openBase.induction.outcome -cne 'skipped' -or $openBase.induction.process) {
        throw 'Matching X values must not close either the reset base or the unbounded inductive proof.'
    }
    Write-Host 'PASS Requires defined outputs even when both sides produce the same X later'

    $inductiveRecipes[1].equivalence.induction.maxDepth = 3
    $shortBase = Invoke-EquivalenceFixture @($inductiveRecipes[1]) 2
    if ($shortBase.runDirectory -or $shortBase.error -notmatch 'maxDepth') { throw 'The verified base must cover every induction hypothesis frame.' }
    $inductiveRecipes[1].equivalence.Remove('bounded')
    $noBase = Invoke-EquivalenceFixture @($inductiveRecipes[1]) 2
    if ($noBase.runDirectory -or $noBase.error -notmatch 'requires equivalence.bounded') {
        throw 'An induction order cannot be requested without a declared reset domain.'
    }
    Write-Host 'PASS Rejects an induction order that has no sufficient reset base'
}
finally {
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempRoot -and [IO.Path]::GetFileName($resolved) -match '^rtl-equivalence-tests-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
Write-Host '19 equivalence tests passed.'
