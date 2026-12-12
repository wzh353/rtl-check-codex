#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Formal induction requires Yosys'; return } }
$parent=if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\') }
$root=[IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-ind-'+[guid]::NewGuid().ToString('N')))).FullName
$fixture=Join-Path $root 'credit-pool'
$source=Join-Path $kit 'examples/evaluation/credit-pool'
$configPath=Join-Path $fixture 'rtlcheck.json'
function Read-Data($Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
function Save-Data($File,$Data) { [IO.File]::WriteAllText($File,($Data | ConvertTo-Json -Depth 16)) }
function Run-Gate($Name,[int]$Exit,[string]$Mode='check',[int]$Seconds=45) {
    Save-Data $configPath $config
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') $Mode -Config $configPath -OutDir (Join-Path $root $Name) -TimeoutSeconds $Seconds -Json
    $code=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if ($code -ne $Exit) { throw "$Name expected exit $Exit, got $code. $($r.error) $($r.runDirectory)" }
    $r
}
function Set-HarnessBody([string]$Body) {
    [IO.File]::WriteAllText($formalPath,$harness.Substring(0,$harness.IndexOf('    reg started'))+$Body+[Environment]::NewLine+'endmodule')
}
try {
    Copy-Item -LiteralPath $source -Destination $fixture -Recurse
    $rtlPath=Join-Path $fixture 'credit_pool.sv'
    $formalPath=Join-Path $fixture 'credit_formal.sv'
    $rtl=[IO.File]::ReadAllText($rtlPath)
    $harness=[IO.File]::ReadAllText($formalPath)
    $config=Read-Data $configPath
    $config.formal.executable=$Yosys
    $ok=Run-Gate 'healthy' 0
    $proof=$ok.initial.formal
    $i=$proof.induction
    if ($i.outcome -cne 'proved' -or $i.provedDepth -ne 1 -or $i.boundedThroughStep -ne 2 -or $i.baseThroughStep -ne 2 -or
        $i.feasibleThroughStep -ne 2 -or $i.modelSha256 -cne (Get-FileHash -LiteralPath $proof.proofModel).Hash -or
        $proof.reachedCount -ne 4 -or $proof.reachedCoverCount -ne 2 -or $proof.replay.status -cne 'reproduced' -or
        !(Select-String -LiteralPath $ok.validation.simulate.stdout -Pattern '^CREDIT_HISTORY balances=4 request_pairs=4 transitions=16$' -Quiet)) { throw 'Missing induction, coverage or independent transitions.' }
    Write-Host 'PASS Proves conservation and credit decisions at order one with feasible reset bases, two reached covers and all sixteen simulation transitions'

    $config.defines=@('CREDIT_WEAK')
    $config.formal.induction.maxDepth=2
    $open=Run-Gate 'weak' 2 'repair'
    $w=$open.initial.formal
    $steps=@(Read-Data $w.induction.stepSamplesPath)
    $start=$steps[0].outputs
    $sum=[Convert]::ToInt32($start.free_slots,2)+[Convert]::ToInt32($start.used_slots,2)
    if ($w.reason -cne 'formal_induction_not_proven' -or $w.induction.baseThroughStep -ne 3 -or $w.induction.provedDepth -or
        $sum -eq 3 -or $steps[-1].outputs.free_slots -cne '00' -or $steps[-1].outputs.used_slots -cne '00' -or
        $w.induction.stepViolations[0].id -cne 'at_least_one_credit' -or $w.violations.Count -or $w.stepsPath -or
        $open.attempts.Count -or @($w.replay.traces|Where-Object kind -eq 'assert').Count) { throw 'An arbitrary-state witness escaped into repair, or was misidentified as reachable.' }
    Write-Host 'PASS Keeps the open arbitrary-state induction step out of reachable counterexamples, native assertion replay and Codex repair'
    $config.Remove('defines')
    $config.formal.induction.maxDepth=6
    $faults=@(@{name='last-credit';from='take_ok && !give_ok';to='take_ok && free_slots != 1 && !give_ok';step=5},
              @{name='exchange';from='give_ok && !take_ok';to='give_ok';step=4})
    $engines=@('icarus')
    if ($ModelSimBin) { $engines+='modelsim' }
    foreach ($engine in $engines) {
        if ($engine -eq 'modelsim') { $config.simulator=@{engine='modelsim';binDirectory=$ModelSimBin} }
        foreach ($fault in $faults) {
            [IO.File]::WriteAllText($rtlPath,$rtl.Replace($fault.from,$fault.to))
            $r=Run-Gate "$engine-$($fault.name)" 1
            $f=$r.initial.formal
            $native=@($f.replay.traces|Where-Object kind -eq 'assert')[0]
            if ($f.reason -cne 'assertion_failed' -or $f.induction.outcome -cne 'base_refuted' -or $f.depth -ne 2 -or
                $f.induction.baseThroughStep -ne $fault.step-1 -or $f.counterexampleDepth -ne $fault.step -or
                $f.firstError.file -cne 'credit_formal.sv' -or $f.violations[0].step -ne $fault.step -or
                $native.status -cne 'reproduced' -or $native.witnessSource -cne 'induction_base' -or
                $native.step -ne $fault.step -or $f.replay.engine -cne $engine -or $f.induction.stepWitnessPath) { throw "Wrong $engine base/replay witness for $($fault.name)." }
        }
        Write-Host "PASS $engine reproduces two reachable induction bases at frames five and four beyond the two-frame bounded search"
    }
    [IO.File]::WriteAllText($rtlPath,$rtl)
    $config.Remove('simulator')
    $config.formal.Remove('requiredCovers')
    $config.formal.depth=1
    Set-HarnessBody '    always @* init_only: assert ($initstate);'
    $init=(Run-Gate 'initstate' 1).initial.formal
    if ($init.counterexampleDepth -ne 2 -or $init.induction.baseThroughStep -ne 1 -or $init.replay.traces[0].status -cne 'reproduced') { throw 'Initial-only truth leaked into induction.' }
    Set-HarnessBody '    always @* begin assume ($initstate); tautology: assert (take == take); end'
    $dead=(Run-Gate 'deadend' 2).initial.formal
    if ($dead.reason -cne 'formal_induction_no_extension' -or $dead.induction.feasibleThroughStep -ne 1 -or $dead.induction.provedDepth -or $dead.violations.Count) { throw 'The assumptions admit no second frame.' }
    Set-HarnessBody '    always @* always_true: assert (take == take);'
    $live=(Run-Gate 'extension' 0).initial.formal.induction
    if ($live.provedDepth -ne 1 -or $live.feasibleThroughStep -ne 2 -or $live.extensionProcess.exitCode -ne 0) { throw 'A feasible longer base was not checked.' }
    Write-Host 'PASS Separates the special initial frame, independently checks feasibility at the required horizon and withholds a vacuous proof'

    $config.formal.depth=3
    Set-HarnessBody '    reg previous=0; always @(posedge clk) previous<=take; always @* begin assume(!previous); first_safe: assert(!($initstate && take)); end'
    $prefix=(Run-Gate 'prefix' 1).initial.formal
    if ($prefix.induction.boundedThroughStep -ne 3 -or $prefix.counterexampleDepth -ne 1 -or $prefix.induction.baseThroughStep -or
        $prefix.violations[0].id -cne 'first_safe' -or $prefix.replay.traces[0].status -cne 'reproduced') { throw 'A future assumption hid the failing one-frame legal prefix.' }
    Write-Host 'PASS Finds a legal first-frame bug that a fixed three-frame assumption horizon excludes'

    $log=Join-Path $root 'prefix.log'
    $lines=@('TAG assumptions','SAT solving finished - model found:','TAG enable-0','SAT proof finished - model found: FAIL!','TAG proof')
    [IO.File]::WriteAllLines($log,$lines)
    $ids=@('assumptions','enable-0','proof')
    $partial=Read-RtlFormalQueries $log 'TAG' $ids -IncludeProgress
    if ($partial.active -cne 'proof' -or $partial.outcomes.psbase.Count -ne 2 -or (Read-RtlFormalQueries $log 'TAG' $ids)) { throw 'Unexpected partial query acceptance.' }
    foreach ($bad in @('TAG proof','TAG assumptions','SAT proof finished - no model found: SUCCESS!')) {
        [IO.File]::WriteAllLines($log,@('TAG assumptions',$bad))
        if (Read-RtlFormalQueries $log 'TAG' $ids -IncludeProgress) { throw 'Malformed query sequence was accepted.' }
    }
    [IO.File]::WriteAllLines($log,@('** Trying induction with length 1 **','Induction step proven: SUCCESS!'))
    if (Read-RtlInductionLog $log 1 -WithBase) { throw 'Missing native base marker was treated as a proof.' }
    Write-Host 'PASS Accepts only ordered complete SAT verdicts and requires a matching native base before each closed induction step'
} finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root) -ceq $parent -and (Split-Path -Leaf $root) -cmatch '^rtl-ind-[0-9a-f]{32}$') { Remove-Item -LiteralPath $root -Recurse -Force }
}
