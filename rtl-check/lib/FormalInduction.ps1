. (Join-Path $PSScriptRoot 'TemporalInduction.ps1')

function Invoke-RtlFormalInduction($Formal, $Executable, $Work, $Logs, $Ports, $PortNames, [int]$TimeoutSeconds) {
    $i = $Formal.induction
    $i.boundedThroughStep = $Formal.depth
    $i.feasibleThroughStep = $Formal.depth
    $i.modelPath = $Formal.proofModel
    $i.modelSha256 = $Formal.proofModelSha256
    $i.outcome = 'error'
    $i.reason = 'solver_error'
    $Formal.boundedProcess = $Formal.process
    $tag = 'rtlcheck_induction_' + [guid]::NewGuid().ToString('N')
    try {
        if ((Get-FileHash -LiteralPath $i.modelPath).Hash -cne $i.modelSha256) { throw 'The bounded proof model changed before induction.' }
        # An initial-only assumption or $initstate can make the first frame
        # different from every later frame. Prove it separately. Induction bases
        # then cover frames 2..k+1 starting from the true initial state.
        $commands = @('read_json proof-model.json', "log $tag initial",
            'sat -set-assumes -seq 1 -prove-asserts -show-ports -dump_json first-frame.json -dump_vcd first-frame.vcd -verify',
            "sat -set-assumes -seq 1 -tempinduct -maxsteps $($i.maxDepth) -prove-asserts -show-ports -dump_json induction.json -dump_vcd induction.vcd -verify")
        [IO.File]::WriteAllLines((Join-Path $Work 'induction.ys'), $commands)
        $i.process = Invoke-RtlFormalScript $Executable 'induction.ys' $Work (Join-Path $Logs 'induction') $TimeoutSeconds
        $Formal.process = $i.process
        if ((Get-FileHash -LiteralPath $i.modelPath).Hash -cne $i.modelSha256) { throw 'The model changed while Yosys checked temporal induction.' }
        $first = Read-RtlFormalQueries $i.process.stdout $tag @('initial')
        $native = Read-RtlInductionLog $i.process.stdout $i.maxDepth -WithBase -AllowPartial
        if ($first -and $first.initial -ceq 'proved') {
            $i.baseThroughStep = 1
            if ($native) {
                $i.attemptedDepths = $native.attemptedDepths
                $i.baseThroughStep += $native.bases
            }
        }
        if ($i.process.timedOut) {
            $i.reason = 'timeout'
            Set-RtlHardwareGateFailure $Formal 'error' 'formal_induction_timeout' "Yosys temporal induction timed out after $TimeoutSeconds seconds."
            return
        }
        if (!$first) { throw 'Yosys did not report the independent first-frame check.' }
        if (($first.initial -ceq 'refuted' -or $native.outcome -ceq 'base_refuted') -and $i.process.exitCode -eq 1) {
            $initial = $first.initial -ceq 'refuted'
            $name = if ($initial) { 'first-frame' } else { 'induction' }
            $depth = if ($initial) { 1 } else { $i.baseThroughStep + 1 }
            Set-RtlFormalCounterexample $Formal (Join-Path $Work "$name.vcd") (Join-Path $Work "$name.json") $depth $Ports $PortNames $i.process.stdout (Join-Path $Work 'induction-base-steps.json')
            $i.outcome = 'base_refuted'
            $i.reason = 'reachable_assertion_failure'
            $i.failedBaseStep = $depth
            $Formal.counterexampleDepth = $depth
            return
        }
        if ($first.initial -cne 'proved' -or !$native -or !$native.outcome) { throw 'Yosys returned an incomplete temporal induction log.' }
        if ($native.outcome -ceq 'not_proven' -and $i.process.exitCode -eq 1) {
            $witness = Join-Path $Work 'induction.json'
            $vcd = Join-Path $Work 'induction.vcd'
            $depth = $i.maxDepth + 1
            $trace = Read-RtlFormalWitness $witness $depth
            $violations = @(Find-RtlFormalViolations $trace $Formal.properties $depth)
            if (![IO.File]::Exists($vcd) -or [IO.FileInfo]::new($vcd).Length -eq 0 -or !$violations.Count -or
                @($violations | Where-Object step -ne $depth).Count) { throw 'The arbitrary-state witness does not refute the final induction step.' }
            $steps = @(ConvertTo-RtlFormalWitnessSteps $trace $Ports $depth -PortNames $PortNames)
            $i.stepSamplesPath = Join-Path $Work 'induction-step-samples.json'
            [IO.File]::WriteAllText($i.stepSamplesPath, (ConvertTo-Json -InputObject $steps -Depth 8))
            $i.stepViolations = $violations
            $i.stepWitnessPath = $witness
            $i.stepVcdPath = $vcd
            $i.outcome = 'not_proven'
            $i.reason = 'step_not_closed'
            Set-RtlHardwareGateFailure $Formal 'error' 'formal_induction_not_proven' "The induction step remained open at order $($i.maxDepth). Its witness starts in an arbitrary state."
            return
        }
        if ($native.outcome -cne 'proved' -or $i.process.exitCode -ne 0) { throw 'Yosys did not confirm an inductive proof.' }
        # For a requested order beyond the bounded search, confirm that the
        # assumptions actually admit a run through the last proven base frame.
        if ($i.baseThroughStep -gt $i.feasibleThroughStep) {
            $commands = @('read_json proof-model.json', "log $tag extension", "sat -set-assumes -seq $($i.baseThroughStep) -show-ports")
            [IO.File]::WriteAllLines((Join-Path $Work 'induction-domain.ys'), $commands)
            $i.extensionProcess = Invoke-RtlFormalScript $Executable 'induction-domain.ys' $Work (Join-Path $Logs 'induction-domain') $TimeoutSeconds
            $Formal.process = $i.extensionProcess
            if ((Get-FileHash -LiteralPath $i.modelPath).Hash -cne $i.modelSha256) { throw 'The model changed during the induction domain check.' }
            if ($i.extensionProcess.timedOut) {
                $i.reason = 'domain_timeout'
                Set-RtlHardwareGateFailure $Formal 'error' 'formal_induction_timeout' 'Yosys timed out while checking that the induction base has a legal execution.'
                return
            }
            $domain = Read-RtlFormalQueries $i.extensionProcess.stdout $tag @('extension')
            if (!$domain -or $i.extensionProcess.exitCode -ne 0 -or $domain.extension -cnotin 'feasible','infeasible') { throw 'Yosys did not determine induction base feasibility.' }
            if ($domain.extension -ceq 'infeasible') {
                $i.outcome = 'not_proven'
                $i.reason = 'no_legal_extension'
                Set-RtlHardwareGateFailure $Formal 'error' 'formal_induction_no_extension' "The assumptions admit no execution through base frame $($i.baseThroughStep)."
                return
            }
            $i.feasibleThroughStep = $i.baseThroughStep
        }
        $i.provedDepth = $native.attemptedDepths[-1]
        $i.outcome = 'proved'
        $i.reason = $null
    } catch {
        $i.outcome = 'error'
        $i.reason = 'solver_error'
        Set-RtlHardwareGateFailure $Formal 'error' 'formal_induction_error' $_.Exception.Message
    }
}
