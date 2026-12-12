. (Join-Path $PSScriptRoot 'TemporalInduction.ps1')

function Invoke-RtlInductiveEquivalence($Result, [string]$Top, [string]$Directory, [int]$TimeoutSeconds) {
    $induction = $Result.induction
    $induction.baseThroughStep = $Result.bounded.depth
    $induction.outcome = 'error'
    $induction.reason = 'solver_error'
    $Result.reason = 'induction_error'
    $induction.modelPath = Join-Path $Directory 'induction-model.il'
    if (-not [IO.File]::Exists($induction.modelPath)) { throw 'Yosys did not export the model checked by the base proof.' }
    $induction.modelSha256 = (Get-FileHash -LiteralPath $induction.modelPath).Hash

    # The inductive step begins at an arbitrary state. Only the base drives reset
    # and applies the RTL initial values. Both queries use the same predicates and input holds.
    $sat = "$(Get-RtlMiterSatDomain $Result) -tempinduct-inductonly -maxsteps $($induction.maxDepth)"
    $script = @('read_rtlil induction-model.il', "select -module $Top",
        "$sat -prove outputs_defined 1 -prove outputs_equal 1 -show-ports -dump_json induction-step.json -dump_vcd induction-step.vcd -verify")
    [IO.File]::WriteAllLines((Join-Path $Directory 'induction.ys'), $script)
    $induction.process = Invoke-RtlYosysProcess $Result.executable @('-Q', '-s', 'induction.ys') $Directory (Join-Path $Directory 'induction') $TimeoutSeconds
    if ($induction.process.timedOut) {
        $induction.reason = 'timeout'
        throw 'Yosys timed out while checking temporal induction.'
    }
    if ((Get-FileHash -LiteralPath $induction.modelPath).Hash -cne $induction.modelSha256) {
        $induction.reason = 'model_changed'
        throw 'The exported comparison model changed during temporal induction.'
    }
    $native = Read-RtlInductionLog $induction.process.stdout $induction.maxDepth
    if ($native -and $native.outcome -ceq 'proved' -and $induction.process.exitCode -eq 0) {
        $induction.attemptedDepths = $native.attemptedDepths
        $induction.provedDepth = $native.attemptedDepths[-1]
        $induction.outcome = 'proved'; $induction.reason = $null
        $Result.outcome = 'inductive_equivalent'; $Result.reason = $null
        return
    }
    $witness = Join-Path $Directory 'induction-step.json'
    $vcd = Join-Path $Directory 'induction-step.vcd'
    if ($native -and $native.outcome -ceq 'not_proven' -and $induction.process.exitCode -eq 1 -and
        [IO.File]::Exists($witness) -and [IO.FileInfo]::new($witness).Length -gt 0 -and
        [IO.File]::Exists($vcd) -and [IO.FileInfo]::new($vcd).Length -gt 0) {
        $induction.attemptedDepths = $native.attemptedDepths
        $induction.stepWitnessPath = $witness
        $induction.stepVcdPath = $vcd
        $induction.outcome = 'not_proven'; $induction.reason = 'step_not_closed'
        $Result.outcome = 'bounded_equivalent'; $Result.reason = $null
        return
    }
    throw 'Yosys did not report a verified induction result or a usable step witness.'
}
