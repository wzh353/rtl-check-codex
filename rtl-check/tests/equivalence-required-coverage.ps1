#requires -Version 7.2
param([string]$Yosys, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Equivalence.ps1')
if (!$Yosys) { try { $Yosys = Find-RtlYosys '' } catch { Write-Host 'SKIP Required equivalence coverage requires Yosys'; return } }
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-required-coverage-' + [guid]::NewGuid().ToString('N').Substring(0,12)))).FullName
function Read-TestJson([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Invoke-CoverageAudit([string]$Name, [array]$Cases) {
    $manifest = Join-Path $root "$Name.json"
    foreach ($case in $Cases) { $case.equivalence.executable = $Yosys }
    [IO.File]::WriteAllText($manifest, (@{cases=$Cases} | ConvertTo-Json -Depth 15))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $manifest `
        -Mode testbench -ReuseControls -Parallelism 2 -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($report.error) { throw $report.error }
    return @{code=$code; report=$report}
}
try {
    $examples = Join-Path $kit 'examples/evaluation'
    Copy-Item -LiteralPath (Join-Path $examples 'coverage-slot') -Destination $root -Recurse
    $cases = (Read-TestJson (Join-Path $examples 'required-coverage.json')).cases
    $legacy = ($cases[0] | ConvertTo-Json -Depth 15 | ConvertFrom-Json -AsHashtable)
    $legacy.id = 'optional-probes'
    $null = $legacy.equivalence.Remove('requiredCoverage')
    $before = Invoke-CoverageAudit 'optional' @($legacy)
    $plain = $before.report.cases[0].equivalence
    if ($before.code -ne 0 -or $plain.outcome -cne 'bounded_equivalent' -or $plain.guardReachability[0].jointlyActive -or
        $plain.inputHoldReachability[0].exercised -or $plain['requiredCoverage']) { throw 'Existing optional probes must remain informational.' }
    Write-Host 'PASS Preserves optional coverage diagnostics for existing equivalence manifests'

    $audit = Invoke-CoverageAudit 'comparison' $cases
    $empty, $partial, $supported, $fault, $startup = $audit.report.cases.equivalence
    if ($audit.code -ne 1 -or $audit.report.detectionCounts.survived -ne 5 -or $empty.outcome -cne 'inconclusive' -or
        $empty.reason -cne 'unreached_required_coverage' -or !$empty.outputsDefined -or
        ($empty.requiredCoverage.targets.status -join ',') -cne 'unreachable,unreachable' -or $empty.witnessPath -or
        $partial.outcome -cne 'inconclusive' -or ($partial.requiredCoverage.targets.status -join ',') -cne 'reached,unreachable') {
        throw "Required validity and backpressure must gate shallow comparisons. $($audit.report.runDirectory)"
    }
    Write-Host 'PASS Refuses equality certification when the required payload or holding event is absent'

    $guard, $hold = $supported.requiredCoverage.targets
    if ($supported.outcome -cne 'inductive_equivalent' -or $supported.requiredCoverage.status -cne 'reached' -or
        $guard.name -cne 'out_valid' -or $hold.name -cne 'in_valid' -or $hold.step -ne 4 -or $guard.step -lt 3) {
        throw 'The deeper run must reach both required events and close induction.'
    }
    foreach ($target in $guard,$hold) {
        if ($target.status -cne 'reached' -or (Get-FileHash -LiteralPath $target.witnessPath).Hash -cne $target.witnessSha256) {
            throw 'Expected matching coverage witness artifacts.'
        }
        $rows = @(Read-TestJson $target.stepsPath)
        if ($rows.Count -ne 4 -or !$rows[$target.step - 1].compared) { throw 'The cover must occur in the compared window.' }
    }
    $gRows = @(Read-TestJson $guard.stepsPath)
    $gStep = $gRows[$guard.step - 1]
    $hRows = @(Read-TestJson $hold.stepsPath)
    if ($gStep.controlOutputs.out_valid -cne '1' -or $gStep.faultOutputs.out_valid -cne '1' -or
        $hRows[2].inputs.in_valid -cne '1' -or $hRows[2].controlOutputs.in_ready -cne '0' -or
        $hRows[3].inputs.in_valid -cne '1' -or $hRows[3].inputs.in_data -cne $hRows[2].inputs.in_data) {
        throw 'Witnesses must contain the jointly valid payload and a real pair of adjacent held frames.'
    }
    Write-Host 'PASS Saves same-model witnesses of valid data and the held value across backpressure'

    if ($fault.outcome -cne 'different' -or $fault.requiredCoverage.status -cne 'unreachable' -or
        $fault.shortestWitness.step -ne 3 -or $fault.replay.status -cne 'reproduced' -or $fault.replay.firstDifference.timePs -ne 21000 -or
        $fault.replay.firstDifference.outputs[0].control -cne '1101' -or $fault.replay.firstDifference.outputs[0].fault -cne '1100') {
        throw 'Required coverage must preserve a definite payload fault and its native counterexample.'
    }
    Write-Host 'PASS Preserves definite mismatches and native replay when a coverage obligation is missing'

    if ($startup.bounded.firstComparedStep -ne 4 -or $startup.outcome -cne 'inconclusive' -or
        $startup.requiredCoverage.targets[0].status -cne 'unreachable') { throw 'Activity before the first compared frame must not discharge a coverage target.' }
    Write-Host 'PASS Excludes valid transfers confined to the staged startup prefix'

    $combo = [IO.Directory]::CreateDirectory((Join-Path $root 'combo')).FullName
    [IO.File]::WriteAllText((Join-Path $combo 'probe.sv'), @'
module probe(input req, input [1:0] data, output valid, quiet, output [1:0] payload, idle);
    assign valid = req;
    assign quiet = 1'b0;
    assign payload = data;
    assign idle = 2'bxx;
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $combo 'probe_tb.sv'), @'
module probe_tb;
    wire valid, quiet;
    wire [1:0] payload, idle;
    probe dut(1'b1, 2'b11, valid, quiet, payload, idle);
    initial begin
        #1;
        if ({valid,quiet,payload} !== 4'b1011) $fatal(1,"Incorrect probe");
        $display("PROBE_PASS");
        $finish;
    end
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $combo 'rtlcheck.json'), '{"top":"probe_tb","sources":["probe.sv"],"testbenches":["probe_tb.sv"],"passMarker":"PROBE_PASS"}')
    $combinational = @(foreach ($name in 'valid','quiet') {
        @{id="combo-$name"; config='combo/rtlcheck.json'; mutations=@(@{path='probe.sv';before='assign payload = data;';after="assign payload = data | 2'b00;"});
            equivalence=@{top='probe';outputGuards=@{payload='valid';idle='quiet'};requiredCoverage=@{outputGuards=@($name)}}}
    })
    $comb = Invoke-CoverageAudit 'combinational' $combinational
    $live, $quiet = $comb.report.cases.equivalence
    if ($comb.code -ne 1 -or $live.outcome -cne 'equivalent' -or $live.requiredCoverage.targets[0].step -ne 0 -or
        $quiet.outcome -cne 'inconclusive' -or $quiet.requiredCoverage.targets[0].status -cne 'unreachable') {
        throw 'Expected both combinational reachability results.'
    }
    Write-Host 'PASS Handles reachable and silent combinational guards with the same coverage contract'

    $extra = (Read-TestJson (Join-Path $examples 'required-coverage.json')).cases
    $unknown = $extra[3]
    $unknown.id = 'undefined-while-valid'
    $unknown.mutations[0].after = "out_data <= (in_data == 4'hd) ? 4'bxxxx : in_data;"
    $conflicting = $extra[2]
    $conflicting.id = 'infeasible-startup'
    $conflicting.equivalence.bounded.depth = 6
    $conflicting.equivalence.bounded.startup = @(
        @{in_valid=0; out_ready=1}
        @{rst_n=1; in_valid=1; out_ready=0; in_data='0111'}
        @{rst_n=1; in_valid=1; out_ready=0; in_data='0111'}
        @{rst_n=1; in_valid=0; out_ready=1; in_data='1000'}
    )
    $alternates = Invoke-CoverageAudit 'preserve-diagnostics' @($unknown, $conflicting)
    $undef, $infeasible = $alternates.report.cases.equivalence
    if ($alternates.code -ne 1 -or $undef.reason -cne 'undefined_output' -or !$undef.undefinedWitnessPath -or
        $undef.requiredCoverage.status -cne 'unreachable' -or $infeasible.reason -cne 'inconsistent_startup' -or
        $infeasible.requiredCoverage.status -cne 'not_evaluated' -or $infeasible.inputsFeasible -ne $false) {
        throw 'Coverage must preserve undefined outputs and infeasible startup diagnostics.'
    }
    Write-Host 'PASS Keeps undefined outputs and inconsistent assumptions distinct from unmet coverage'

    $settings = $cases[0].equivalence
    foreach ($invalid in @(@{outputGuards=@('out_data')}, @{outputGuards=@('out_valid','out_valid')}, @{inputHolds=@('in_ready')}, @{outputGuards='out_valid'}, @{unknown=@()})) {
        $settings.requiredCoverage = $invalid
        $failure = try { $null = Read-RtlEquivalenceSettings $settings $root } catch { $_.Exception.Message }
        if ($failure -cnotmatch 'requiredCoverage') { throw 'An invalid coverage selector must fail before comparison.' }
    }
    Write-Host 'PASS Rejects ambiguous, unknown and malformed coverage selectors'
} finally {
    if (!$EvidenceDir -and [IO.Path]::GetDirectoryName($root).TrimEnd('\','/') -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-required-coverage-[a-f0-9]{12}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
