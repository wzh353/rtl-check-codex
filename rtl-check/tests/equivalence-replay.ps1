#requires -Version 7.2
param([string]$Yosys)

$ErrorActionPreference = 'Stop'
$toolkit = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolkit 'lib/Check.ps1')
if (-not $Yosys) {
    try { $Yosys = Find-RtlYosys '' }
    catch {
        Write-Host 'SKIP equivalence replay tests. Provide -Yosys or add Yosys to PATH.'
        exit 0
    }
}
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
$root = [IO.Directory]::CreateDirectory((Join-Path $tempRoot "rtl-equivalence-replay-tests-$([guid]::NewGuid().ToString('N'))")).FullName
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$examples = Join-Path $toolkit 'examples/evaluation'
$manifest = Join-Path $root 'cases.json'
$out = Join-Path $root 'runs'

function Read-ReplayReport([string]$Path) {
    [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
}

function Invoke-ReplayFixture([array]$Cases, [int]$ExpectedExit) {
    foreach ($case in $Cases) { $case.equivalence.executable = $Yosys }
    [IO.File]::WriteAllText($manifest, (ConvertTo-Json -InputObject @{ cases = $Cases } -Depth 14))
    $options = @('-Manifest', $manifest, '-Mode', 'testbench', '-ReuseControls', '-Parallelism', '2', '-OutDir', $out, '-TimeoutSeconds', '45', '-Json')
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $evaluate @options
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) {
        $diagnostics = @($result.cases | ForEach-Object {
            $_.equivalence.diagnostic
            $_.equivalence.replay.diagnostic
            $_.equivalence.replay.control.diagnostic
            $_.equivalence.replay.fault.diagnostic
        }) -join ' '
        throw "Expected exit $ExpectedExit, got $code. $($result.error) $diagnostics"
    }
    return $result
}

try {
    foreach ($fixture in @('add-carry', 'elastic', 'delay-pipe')) {
        Copy-Item -LiteralPath (Join-Path $examples $fixture) -Destination $root -Recurse
    }
    $cases = (Read-ReplayReport (Join-Path $examples 'replay.json')).cases
    $suite = Invoke-ReplayFixture $cases 1
    $carry, $stall, $open, $frontEnd = $suite.cases.equivalence
    $sample = (Read-ReplayReport $carry.replay.observationsPath)
    if ($suite.detectionCounts.survived -ne 4 -or $suite.metrics.modelCalls -ne 0 -or
        $suite.replayCounts.reproduced -ne 2 -or $suite.replayCounts.diverged -ne 1 -or $suite.replayCounts.skipped -ne 1 -or
        $carry.replay.status -cne 'reproduced' -or $carry.replay.sampleCount -ne 1 -or $sample.timePs -ne 1000 -or
        [Convert]::ToInt32($sample.drives.left, 2) + [Convert]::ToInt32($sample.drives.right, 2) -ne 16 -or
        $sample.control.icarusOutputs.carry -cne '1' -or $sample.fault.icarusOutputs.carry -cne '0' -or
        (Get-FileHash -LiteralPath $carry.witnessPath).Hash -cne $carry.replay.witnessSha256 -or
        (Get-FileHash -LiteralPath $carry.replay.testbenchPath).Hash -cne $carry.replay.testbenchSha256) {
        throw 'Expected a native combinational first-carry replay bound to the solver artifact and generated bench.'
    }
    foreach ($side in @('control','fault')) {
        $actual = $carry.replay[$side]
        if ($actual.inputSha256 -cne $carry[$side].inputSha256 -or $actual.vcdValueChecks -ne $carry.ports.Count -or
            (Get-FileHash -LiteralPath $actual.testbenchPath).Hash -cne $carry.replay.testbenchSha256 -or
            $actual.compile.arguments -ccontains './carry_add_tb.sv' -or
            -not [IO.File]::Exists($actual.vcdPath) -or -not [IO.File]::Exists($actual.simulate.stdout)) {
            throw 'Each replay must verify the same HDL inputs and produce same-run Icarus evidence.'
        }
    }
    Write-Host 'PASS Replays the parameterized first-carry witness and checks both VCDs against actual samples'

    $frames = @(Read-ReplayReport $stall.replay.observationsPath)
    if ($stall.replay.status -cne 'reproduced' -or $stall.replay.sampleCount -ne 3 -or $stall.replay.mismatchCount -ne 0 -or
        $frames[0].compared -or $frames[0].control.icarusOutputs.out_valid -cne 'x' -or
        $frames[1].fault.icarusOutputs.out_data -cne 'xxxxxxxx' -or $frames[1].fault.ignoredOutputs -cnotcontains 'out_data' -or
        $frames[2].timePs -ne 21000 -or $frames[2].fault.inputs.clk -cne '0' -or $frames[2].drives.out_ready -cne '0' -or
        $frames[2].control.icarusOutputs.out_valid -cne '1' -or $frames[2].fault.icarusOutputs.out_data -cne '11111110' -or
        $stall.replay.firstDifference.outputs[0].port -cne 'out_data' -or
        $stall.replay.fault.vcdValueChecks -ne 3 * $stall.ports.Count) {
        throw 'Expected a sampled stall mismatch before the edge, with raw ignored X and reset values retained.'
    }
    Write-Host 'PASS Replays single-clock frames with output guards and retains raw inactive X'

    $disagreement = Read-ReplayReport $frontEnd.replay.observationsPath
    if ($suite.status -cne 'inconclusive' -or $suite.stopReason -cne 'replay_diverged' -or
        $frontEnd.outcome -cne 'different' -or $frontEnd.replay.status -cne 'diverged' -or $frontEnd.replay.firstDifference -or
        $disagreement.fault.solverOutputs.carry -cne '0' -or $disagreement.fault.icarusOutputs.carry -cne '1' -or
        $disagreement.control.icarusOutputs.carry -cne '1' -or $frontEnd.replay.mismatchCount -lt 1) {
        throw 'A Yosys-only RTL branch must remain a solver difference without simulation confirmation.'
    }
    Write-Host 'PASS Reports native Icarus disagreement separately from confirmed RTL differences'

    if ($open.induction.outcome -cne 'not_proven' -or -not [IO.File]::Exists($open.induction.stepWitnessPath) -or
        $open.replay.status -cne 'skipped' -or $open.replay.reason -cne 'no_reachable_counterexample' -or $open.replay.testbenchPath) {
        throw 'An arbitrary induction state is outside the replay domain.'
    }
    Write-Host 'PASS Skips diagnoses that lack a reachable reset-based or combinational counterexample'

    $fixtureRoot = Join-Path $root 'oriented'
    $null = [IO.Directory]::CreateDirectory((Join-Path $fixtureRoot 'inc'))
    [IO.File]::WriteAllText((Join-Path $fixtureRoot 'inc/route_defs.vh'), ('`define MASK `ROUTE_XOR' + [Environment]::NewLine))
    [IO.File]::WriteAllText((Join-Path $fixtureRoot 'route core.sv'), @'
`include "route_defs.vh"
module oriented #(parameter WIDTH = 3) (
    input wire signed [2:WIDTH+1] selector,
    output wire signed [7:WIDTH+6] payload
);
    assign payload = selector ^ `MASK;
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $fixtureRoot 'oriented_tb.sv'), @'
`timescale 1ns/1ps
module oriented_tb;
    reg signed [2:5] selector = 4'h7;
    wire signed [7:10] payload;
    oriented #(.WIDTH(4)) dut (.*);
    initial begin
        #1;
        if (payload !== 4'h6) $fatal(1, "wrong public payload");
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@)
    $cfg = @{
        top = 'oriented_tb'; sources = @('route core.sv'); testbenches = @('oriented_tb.sv'); repairFiles = @('route core.sv')
        includeDirs = @('inc'); supportFiles = @('inc/route_defs.vh'); defines = @("ROUTE_XOR=4'h1"); plusArgs = @('+SCENARIO=range')
    }
    [IO.File]::WriteAllText((Join-Path $fixtureRoot 'rtlcheck.json'), ($cfg | ConvertTo-Json -Depth 8))
    $oriented = @{
        id = 'oriented-range'; config = 'oriented/rtlcheck.json'; equivalence = @{ top = 'oriented'; parameters = @{ WIDTH = 4 }; replay = $true }
        mutations = @(@{
            path = 'route core.sv'; before = 'assign payload = selector ^ `MASK;'
            after = 'assign payload = selector == 4''hd ? 4''d0 : selector ^ `MASK;'
        })
    }
    $result = Invoke-ReplayFixture @($oriented) 0
    $replay = $result.cases[0].equivalence.replay
    $raw = Read-ReplayReport $replay.observationsPath
    if ($replay.status -cne 'reproduced' -or $raw.drives.selector -cne '1101' -or
        $raw.control.icarusOutputs.payload -cne '1100' -or $raw.fault.icarusOutputs.payload -cne '0000' -or
        $replay.control.compile.arguments -cnotcontains './route core.sv' -or
        $replay.control.compile.arguments -cnotcontains "-DROUTE_XOR=4'h1" -or
        $replay.control.simulate.arguments -cnotcontains '+SCENARIO=range') {
        throw 'Replay must honor parameter, range orientation, declared include files, macros and runtime arguments.'
    }
    Write-Host 'PASS Preserves actual ports and project inputs across a spaced filename and ascending signed ranges'

    $wide = $oriented | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable
    $wide.id = 'incompatible-port-shape'
    $wide.mutations += @(@{
        path = 'route core.sv'; before = 'output wire signed [7:WIDTH+6] payload'
        after = @'
`ifdef YOSYS
    output wire signed [7:WIDTH+6] payload
`else
    output wire signed [7:WIDTH+7] payload
`endif
'@
    })
    $errorRun = Invoke-ReplayFixture @($wide) 2
    $errorResult = $errorRun.cases[0].equivalence
    if ($errorRun.detectionCounts.survived -ne 1 -or $errorResult.outcome -cne 'different' -or
        $errorResult.replay.status -cne 'error' -or $errorResult.replay.control.status -cne 'sampled' -or
        $errorResult.replay.fault.status -cne 'error' -or $errorResult.replay.observationsPath -or
        -not (Select-String -LiteralPath $errorResult.replay.fault.simulate.stdout -SimpleMatch 'different shape' -Quiet)) {
        throw 'Icarus elaboration with a wider port must never certify the witness.'
    }
    Write-Host 'PASS Treats incompatible Icarus port shapes as replay errors without discarding the solver result'

    $oriented.equivalence.replay = 'yes'
    $invalid = Invoke-ReplayFixture @($oriented) 2
    if ($invalid.runDirectory -or $invalid.error -notmatch 'replay must be true or false') {
        throw 'The replay option must be an explicit boolean.'
    }
    Write-Host 'PASS Validates the manifest option before starting calibration'
}
finally {
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempRoot -and [IO.Path]::GetFileName($resolved) -match '^rtl-equivalence-replay-tests-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
Write-Host '7 equivalence replay tests passed.'
