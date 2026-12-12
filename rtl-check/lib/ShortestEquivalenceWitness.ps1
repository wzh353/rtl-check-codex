function New-RtlShortestWitnessReport {
    return [ordered]@{
        status = 'skipped'; reason = 'no_reachable_difference'; diagnostic = $null
        step = $null; provedThroughStep = $null; modelPath = $null; modelSha256 = $null
        searchProcess = $null; prefixProof = $null; stepsPath = $null
        witnessPath = $null; witnessSha256 = $null; counterexamplePath = $null
    }
}

function Invoke-RtlShortestEquivalenceWitness($Result, [string]$Top, [string]$ModelFile, [string]$Directory, [int]$TimeoutSeconds) {
    $shortest = New-RtlShortestWitnessReport
    $Result.shortestWitness = $shortest
    $shortest.status = 'error'
    $shortest.reason = 'search_failed'
    try {
        $folder = [IO.Directory]::CreateDirectory((Join-Path $Directory 'shortest')).FullName
        $shortest.modelPath = Join-Path $Directory $ModelFile
        $shortest.modelSha256 = (Get-FileHash -LiteralPath $shortest.modelPath).Hash
        $load = @("read_rtlil $ModelFile", "select -module $Top")
        $domain = Get-RtlResetSatDomain $Result
        $skip = $Result.bounded.firstComparedStep - 1
        $limit = $Result.firstDifferenceStep - $skip

        # In base-only mode, -seq supplies the reset prefix and -maxsteps counts the following frames.
        $search = "$domain -seq $skip -tempinduct-baseonly -maxsteps $limit -prove outputs_equal 1"
        $search += ' -show-ports -dump_json shortest/witness.json -dump_vcd shortest/difference.vcd -verify'
        [IO.File]::WriteAllLines((Join-Path $folder 'search.ys'), ($load + $search))
        $shortest.searchProcess = Invoke-RtlYosysProcess $Result.executable @('-Q', '-s', 'shortest/search.ys') $Directory (Join-Path $folder 'search') $TimeoutSeconds
        if ($shortest.searchProcess.timedOut) { throw 'Yosys timed out looking for an earlier reachable difference.' }
        $failure = '^SAT temporal induction proof finished - model found for base case: FAIL!$'
        if ($shortest.searchProcess.exitCode -ne 1 -or
            -not (Select-String -LiteralPath $shortest.searchProcess.stdout -Pattern $failure -CaseSensitive -Quiet)) {
            throw 'Yosys did not report a reset-reachable base-case counterexample.'
        }

        $shortest.reason = 'invalid_witness'
        $witness = Join-Path $folder 'witness.json'
        $vcd = Join-Path $folder 'difference.vcd'
        $hash = (Get-FileHash -LiteralPath $witness).Hash
        $rows = @(Read-RtlEquivalenceMiterFrames $witness $Result -UseWitnessDepth)
        $difference = $rows | Where-Object { $_.differentOutputs.Count } | Select-Object -First 1
        if (-not $difference -or $difference.step -ne $rows.Count -or $difference.step -gt $Result.firstDifferenceStep -or
            ($rows | Where-Object { $_.compared -and $_.undefinedOutputs.Count }) -or
            -not [IO.File]::Exists($vcd) -or -not [IO.FileInfo]::new($vcd).Length) {
            throw 'The shorter witness must end at its first defined output difference and include its VCD.'
        }
        if ($Result['inputHolds']) {
            $shortest.inputHoldChecks = @(Get-RtlInputHoldChecks $Result $rows 'controlOutputs')
            if ($shortest.inputHoldChecks | Where-Object { $_.changedInputs.Count }) {
                throw 'The shorter witness violates the declared input holds.'
            }
        }

        $prefix = $difference.step - 1
        if ($prefix -ge $Result.bounded.firstComparedStep) {
            $shortest.reason = 'earlier_frames_unverified'
            $marker = "$($Top)_shortest"
            $prove = "$domain -seq $prefix -prove-skip $skip -prove outputs_defined 1 -prove outputs_equal 1 -verify"
            [IO.File]::WriteAllLines((Join-Path $folder 'prefix.ys'), ($load + @("log $marker prefix", $prove)))
            $shortest.prefixProof = Invoke-RtlYosysProcess $Result.executable @('-Q', '-s', 'shortest/prefix.ys') $Directory (Join-Path $folder 'prefix') $TimeoutSeconds
            if ($shortest.prefixProof.timedOut) { throw 'Yosys timed out proving all earlier compared frames.' }
            $queries = Read-RtlFormalQueries $shortest.prefixProof.stdout $marker @('prefix')
            if ($shortest.prefixProof.exitCode -ne 0 -or -not $queries -or $queries['prefix'] -cne 'proved') {
                throw 'The independent bounded query did not prove defined and equal outputs on all earlier frames.'
            }
        }
        if ((Get-FileHash -LiteralPath $shortest.modelPath).Hash -cne $shortest.modelSha256 -or
            (Get-FileHash -LiteralPath $witness).Hash -cne $hash) {
            $shortest.reason = 'artifacts_changed'
            throw 'The model or shorter witness changed during verification.'
        }
        $steps = Join-Path $folder 'steps.json'
        [IO.File]::WriteAllText($steps, (ConvertTo-Json -InputObject $rows -Depth 8))
        $shortest.step = $difference.step
        if ($shortest.prefixProof) { $shortest.provedThroughStep = $prefix }
        $shortest.stepsPath = $steps
        $shortest.witnessPath = $witness
        $shortest.witnessSha256 = $hash
        $shortest.counterexamplePath = $vcd
        $shortest.status = 'verified'
        $shortest.reason = $null
    }
    catch [OperationCanceledException] { throw }
    catch { $shortest.diagnostic = $_.Exception.Message }
}
