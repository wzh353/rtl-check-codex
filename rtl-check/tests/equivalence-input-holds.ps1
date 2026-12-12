#requires -Version 7.2
param([string]$Yosys)

$ErrorActionPreference = 'Stop'
$toolkit = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolkit 'lib/Check.ps1')
. (Join-Path $toolkit 'lib/Equivalence.ps1')
if (-not $Yosys) {
    try { $Yosys = Find-RtlYosys '' }
    catch {
        Write-Host 'SKIP input hold tests. Provide -Yosys or add Yosys to PATH.'
        exit 0
    }
}
$token = [guid]::NewGuid().ToString('N')
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root = [IO.Directory]::CreateDirectory((Join-Path $temp "rtl-input-holds-$token")).FullName
$examples = Join-Path $toolkit 'examples/evaluation'
$manifest = Join-Path $root 'cases.json'

function Read-InputHoldJson([string]$File) {
    [IO.File]::ReadAllText($File) | ConvertFrom-Json -AsHashtable
}

function Invoke-InputHoldFixture([array]$Cases, [int]$ExpectedExit) {
    foreach ($case in $Cases) { $case.equivalence.executable = $Yosys }
    [IO.File]::WriteAllText($manifest, (ConvertTo-Json -InputObject @{ cases = $Cases } -Depth 15))
    $options = @('-Manifest', $manifest, '-Mode', 'testbench', '-ReuseControls', '-Parallelism', '2',
        '-OutDir', (Join-Path $root 'runs'), '-Json')
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $toolkit 'rtl-evaluate.ps1') @options
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) {
        $diagnostic = @($result.cases | ForEach-Object { $_.equivalence.diagnostic; $_.equivalence.replay.diagnostic }) -join ' '
        throw "Expected exit $ExpectedExit, got $code. $($result.error) $diagnostic"
    }
    return $result
}

try {
    Copy-Item -LiteralPath (Join-Path $examples 'input-hold') -Destination $root -Recurse
    $cases = (Read-InputHoldJson (Join-Path $examples 'input-holds.json')).cases
    $suite = Invoke-InputHoldFixture $cases 0
    $raw, $legal, $corrupt, $ready = $suite.cases.equivalence
    $rawSteps = Read-InputHoldJson $raw.stepsPath
    if ($suite.detectionCounts.survived -ne 4 -or $suite.metrics.modelCalls -ne 0 -or
        $raw.outcome -cne 'different' -or $raw.replay.status -cne 'reproduced' -or
        $raw.replay.firstDifference.timePs -ne 21000 -or
        $rawSteps[1].inputs.in_valid -cne '1' -or $rawSteps[1].controlOutputs.in_ready -cne '0' -or
        ($rawSteps[1].inputs.in_data -ceq $rawSteps[2].inputs.in_data -and
            $rawSteps[1].inputs.in_last -ceq $rawSteps[2].inputs.in_last)) {
        throw 'Expected a reproduced unrestricted difference caused by changing a stalled word.'
    }
    Write-Host 'PASS unrestricted input produces a counterexample that changes a stalled word'

    if ($legal.outcome -cne 'inductive_equivalent' -or -not $legal.inputsFeasible -or
        $legal.induction.provedDepth -ne 1 -or $legal.induction.baseThroughStep -ne 3 -or
        $legal.replay.status -cne 'skipped' -or -not $legal.inputHoldReachability[0].exercised -or
        -not $legal.guardReachability[0].jointlyActive) {
        throw 'Expected a nonvacuous base and inductive proof under the declared input hold.'
    }
    Write-Host 'PASS input hold is exercised and closes the inductive proof'

    $checks = $corrupt.replay.inputHoldChecks
    $difference = $corrupt.replay.firstDifference
    $values = Read-InputHoldJson $corrupt.replay.observationsPath
    if ($corrupt.outcome -cne 'different' -or $corrupt.replay.status -cne 'reproduced' -or
        $corrupt.inputHoldChecks.Count -ne 1 -or $corrupt.inputHoldChecks[0].changedInputs.Count -or
        $checks.Count -ne 1 -or $checks[0].previousStep -ne 2 -or $checks[0].step -ne 3 -or $checks[0].changedInputs.Count -or
        $values[1].control.inputs.in_data -cne '1101' -or $values[2].control.inputs.in_data -cne '1101' -or
        $difference.timePs -ne 21000 -or $difference.outputs.Count -ne 1 -or $difference.outputs[0].port -cne 'out_data' -or
        $difference.outputs[0].control -cne '1101' -or $difference.outputs[0].fault -cne '1100') {
        throw 'Expected the legal stalled word D to reproduce the payload corruption at step 3.'
    }
    Write-Host 'PASS a real stalled data fault is legal and reproduced under the same hold'

    if ($ready.outcome -cne 'different' -or $ready.replay.status -cne 'reproduced' -or
        $ready.replay.firstDifference.outputs[0].port -cne 'in_ready' -or
        $ready.replay.firstDifference.outputs[0].control -cne '0' -or $ready.replay.firstDifference.outputs[0].fault -cne '1' -or
        $suite.replayCounts.reproduced -ne 3) {
        throw 'Expected a falsely asserted ready output to remain observable.'
    }
    Write-Host 'PASS falsely asserted ready remains directly compared'

    $resetDifference = $cases[3]
    $resetDifference.mutations[0].after = "assign in_ready = out_ready || (!rst_n && (stalled === 1'b1) && !in_valid && held_data == 4'hd);"
    $reset = (Invoke-InputHoldFixture @($resetDifference) 0).cases[0].equivalence
    if ($reset.outcome -cne 'different' -or $reset.replay.status -cne 'reproduced') {
        throw "Expected a replayable ready mismatch at the second reset. Observed $($reset.outcome): $($reset.reason)."
    }
    $resetRows = Read-InputHoldJson $reset.stepsPath
    if ($reset.firstDifferenceStep -ne 3 -or $resetRows[1].inputs.rst_n -cne '1' -or
        $resetRows[1].inputs.in_valid -cne '1' -or $resetRows[1].controlOutputs.in_ready -cne '0' -or
        $resetRows[2].inputs.rst_n -cne '0' -or $resetRows[2].inputs.in_valid -cne '0' -or
        $reset.inputHoldChecks.Count -or $reset.replay.inputHoldChecks.Count) {
        throw 'The proof and the replay must permit dropping valid when reset cancels a pending hold.'
    }
    Write-Host 'PASS native solving and replay allow a new reset to cancel the pending hold'

    Copy-Item -LiteralPath (Join-Path $root 'input-hold') -Destination (Join-Path $root 'active-high') -Recurse
    $highSource = Join-Path $root 'active-high/stream_pass.sv'
    $highBench = Join-Path $root 'active-high/stream_pass_tb.sv'
    $highRtl = [IO.File]::ReadAllText($highSource).Replace('if (!rst_n)', 'if (rst_n)').Replace('rst_n && in_valid','!rst_n && in_valid')
    $highRtl = $highRtl.Replace('    input  wire       in_valid,', "    input  wire       ctrl_valid,$([Environment]::NewLine)    input  wire       in_valid,")
    $highRtl = $highRtl.Replace('    output wire       in_ready,', "    output wire       ctrl_ready,$([Environment]::NewLine)    output wire       in_ready,")
    [IO.File]::WriteAllText($highSource, $highRtl.Replace('assign in_ready = out_ready;', "assign ctrl_ready = out_ready;$([Environment]::NewLine)    assign in_ready = out_ready;"))
    $highTest = [IO.File]::ReadAllText($highBench).Replace('= {reset_n, valid, ready, word};', '= {!reset_n, valid, ready, word};')
    [IO.File]::WriteAllText($highBench, $highTest.Replace('    stream_pass dut', "    reg ctrl_valid = 0;$([Environment]::NewLine)    wire ctrl_ready;$([Environment]::NewLine)    stream_pass dut"))
    $two = $cases[1]
    $two.config = 'active-high/rtlcheck.json'
    $two.equivalence.bounded.resetValue = 1
    $two.equivalence.inputHolds += @{ valid = 'ctrl_valid'; ready = 'ctrl_ready'; payload = @() }
    $high = (Invoke-InputHoldFixture @($two) 0).cases[0].equivalence
    if ($high.outcome -cne 'inductive_equivalent' -or $high.inputHoldReachability.Count -ne 2 -or
        ($high.inputHoldReachability | Where-Object { -not $_.exercised })) {
        throw 'Expected exercised data and control-only input holds under an active-high reset.'
    }
    Write-Host 'PASS two input channels including a control-only channel with active-high reset'

    $short = (Read-InputHoldJson (Join-Path $examples 'input-holds.json')).cases[3]
    $short.equivalence.bounded.depth = 2
    $beforeHold = (Invoke-InputHoldFixture @($short) 0).cases[0].equivalence
    if ($beforeHold.outcome -cne 'different' -or $beforeHold.inputHoldReachability[0].exercised -or
        $beforeHold.inputHoldChecks.Count -or $beforeHold.replay.inputHoldChecks.Count) {
        throw 'A reset plus one sampled cycle has no elapsed stall to check.'
    }
    Write-Host 'PASS an insufficient bound reports that the hold was unexercised'

    Copy-Item -LiteralPath (Join-Path $root 'input-hold') -Destination (Join-Path $root 'undefined-ready') -Recurse
    $unknownSource = Join-Path $root 'undefined-ready/stream_pass.sv'
    $unknownReady = "assign in_ready = (rst_n && in_valid && in_data == 4'hd) ? 1'bx : out_ready;"
    [IO.File]::WriteAllText($unknownSource, [IO.File]::ReadAllText($unknownSource).Replace('assign in_ready = out_ready;', $unknownReady))
    $unknown = $cases[2]
    $unknown.config = 'undefined-ready/rtlcheck.json'
    $undefined = (Invoke-InputHoldFixture @($unknown) 1).cases[0].equivalence
    if ($undefined.outcome -cne 'inconclusive' -or $undefined.reason -cne 'undefined_output' -or
        $undefined.undefinedOutputs -cnotcontains 'gold_in_ready' -or -not [IO.File]::Exists($undefined.undefinedWitnessPath)) {
        throw 'An unknown reference ready must remain observable in the defined-output query.'
    }
    Write-Host 'PASS X on reference ready remains visible under the input hold'

    $invalid = $short
    $invalid.equivalence.inputHolds[0].ready = 'out_ready'
    $badReady = (Invoke-InputHoldFixture @($invalid) 2).cases[0].equivalence
    if ($badReady.reason -cne 'invalid_input_hold' -or $badReady.diagnostic -notlike '*scalar ready output*') {
        throw 'Expected a diagnostic for a ready input used as the reference ready output.'
    }
    Write-Host 'PASS ready must be a scalar DUT output'

    $bounded = $cases[3].equivalence.bounded
    $rejected = @(
        @{ top = 'stream_pass'; inputHolds = @(@{valid = 'in_valid'; ready = 'in_ready'; payload = @()}) }
        @{ top = 'stream_pass'; bounded = $bounded; inputHolds = @() }
        @{ top = 'stream_pass'; bounded = $bounded; inputHolds = @(@{valid = 'clk'; ready = 'in_ready'; payload = @()}) }
        @{ top = 'stream_pass'; bounded = $bounded; inputHolds = @(@{valid = 'in_valid'; ready = 'in_ready'; payload = @('in_data', 'in_data')}) }
        @{ top = 'stream_pass'; bounded = $bounded; outputGuards = @{in_ready = 'out_valid'}
            inputHolds = @(@{valid = 'in_valid'; ready = 'in_ready'; payload = @('in_data')}) }
    )
    foreach ($configuration in $rejected) {
        try { $null = Read-RtlEquivalenceSettings $configuration $root }
        catch {
            if ($_.Exception.Message -like '*equivalence.inputHolds*') { continue }
            throw
        }
        throw 'Accepted an invalid input hold configuration.'
    }
    Write-Host 'PASS malformed and self-masking hold constraints are rejected'

    $frames = @(
        @{ step = 1; inputs = @{rst_n = '0'; in_valid = '0'; in_data = '0000'; in_last = '0'}; outputs = @{in_ready = '0'} }
        @{ step = 2; inputs = @{rst_n = '1'; in_valid = '1'; in_data = '0101'; in_last = '0'}; outputs = @{in_ready = '0'} }
        @{ step = 3; inputs = @{rst_n = '0'; in_valid = '0'; in_data = '1111'; in_last = '1'}; outputs = @{in_ready = '0'} }
        @{ step = 4; inputs = @{rst_n = '1'; in_valid = '1'; in_data = '0001'; in_last = '1'}; outputs = @{in_ready = '0'} }
        @{ step = 5; inputs = @{rst_n = '1'; in_valid = '0'; in_data = '0001'; in_last = '0'}; outputs = @{in_ready = '1'} }
    )
    $observed = @(Get-RtlInputHoldChecks $corrupt $frames 'outputs')
    if ($observed.Count -ne 1 -or $observed[0].step -ne 5 -or
        ($observed[0].changedInputs -join ',') -cne 'in_valid,in_last') {
        throw 'Reset must cancel the previous hold, but an accepting edge still checks valid and sideband.'
    }
    Write-Host 'PASS witness validation handles reset cancellation and the accepting cycle'
}
finally {
    $expected = [IO.Path]::GetFullPath((Join-Path $temp "rtl-input-holds-$token"))
    if ($root -ceq $expected -and (Test-Path -LiteralPath $root -PathType Container)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
