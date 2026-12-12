#requires -Version 7.2
param([string]$Yosys, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Equivalence.ps1')
if (!$Yosys) { try { $Yosys = Find-RtlYosys '' } catch { Write-Host 'SKIP Coverage replay requires Yosys'; return } }
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-cover-replay-' + [guid]::NewGuid().ToString('N').Substring(0,12)))).FullName
function Read-TestJson([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Write-TestJson([string]$Path, $Value) { [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $Value -Depth 18)) }
function Invoke-CoverReplayAudit([string]$Name, [array]$Cases) {
    $manifest = Join-Path $root "$Name.json"
    foreach ($case in $Cases) { $case.equivalence.executable = $Yosys }
    Write-TestJson $manifest @{cases=$Cases}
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
    $cases = (Read-TestJson (Join-Path $examples 'coverage-replay.json')).cases
    $suite = Invoke-CoverReplayAudit 'native' $cases
    $confirmed, $partial, $fault = $suite.report.cases.equivalence
    $guard, $hold = $confirmed.requiredCoverage.targets
    if ($suite.code -ne 1 -or $confirmed.outcome -cne 'inductive_equivalent' -or $confirmed.requiredCoverage.replay.status -cne 'reproduced' -or
        $suite.report.coverageReplayCounts.reproduced -ne 4 -or $suite.report.coverageReplayCounts.skipped -ne 1 -or
        $guard.replay.coverageEvent.step -ne $guard.step -or $hold.replay.coverageEvent.step -ne 4 -or
        $hold.replay.coverageEvent.timePs -ne 31000) { throw "Expected full positive replays and per-target counts. $($suite.report.runDirectory)" }
    foreach ($target in $guard,$hold) {
        $r = $target.replay
        if ($r.status -cne 'reproduced' -or $r.witnessSha256 -cne $target.witnessSha256 -or $r.sampleCount -ne 4 -or
            $r.mismatchCount -ne 0 -or $r.control.vcdValueChecks -ne 32 -or $r.fault.vcdValueChecks -ne 32 -or
            (Get-FileHash -LiteralPath $r.control.gtkwPath).Hash -cne $r.control.gtkwSha256 -or
            (Get-FileHash -LiteralPath $r.fault.gtkwPath).Hash -cne $r.fault.gtkwSha256) { throw 'Coverage replay snapshot or saved trace differs.' }
    }
    Write-Host 'PASS Replays both positive coverage events and binds their original RTL snapshots and GTKWave views'

    if ($partial.outcome -cne 'inconclusive' -or $partial.reason -cne 'unreached_required_coverage' -or
        $partial.requiredCoverage.targets[0].replay.status -cne 'reproduced' -or
        $partial.requiredCoverage.targets[1].replay.status -cne 'skipped' -or $partial.requiredCoverage.targets[1].replay.witnessPath) {
        throw 'An unreachable obligation must stay visibly skipped while a reachable sibling is replayed.'
    }
    Write-Host 'PASS Keeps an unreachable hold visible alongside a reproduced valid output'

    if ($fault.outcome -cne 'different' -or $fault.replay.status -cne 'reproduced' -or $fault.replay.firstDifference.timePs -ne 21000 -or
        $fault.requiredCoverage.targets[0].replay.status -cne 'reproduced' -or
        $fault.replay.observationsPath -ceq $fault.requiredCoverage.targets[0].replay.observationsPath) {
        throw 'The counterexample and positive coverage need their own replay evidence.'
    }
    Write-Host 'PASS Replays a definite payload fault and its coverage witness independently'

    $combo = [IO.Directory]::CreateDirectory((Join-Path $root 'combo')).FullName
    [IO.File]::WriteAllText((Join-Path $combo 'probe.sv'), @'
module probe(input req, input [1:0] data, output valid, output [1:0] payload);
`ifdef YOSYS
    assign valid = req;
`elsif NATIVE_BAD
    assign valid = 1'b0;
`else
    assign valid = req;
`endif
    assign payload = data;
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $combo 'probe_tb.sv'), @'
`timescale 1ns/1ps
module probe_tb;
    wire valid;
    wire [1:0] payload;
    probe dut(1'b0, 2'b11, valid, payload);
    initial begin
        #1;
        if ({valid,payload} !== 3'b011) $fatal(1,"Idle output changed");
        $display("COVER_REPLAY_PASS");
        $finish;
    end
endmodule
'@)
    $config = @{top='probe_tb';sources=@('probe.sv');testbenches=@('probe_tb.sv');passMarker='COVER_REPLAY_PASS'}
    Write-TestJson (Join-Path $combo 'good.json') $config
    $config.defines=@('NATIVE_BAD')
    Write-TestJson (Join-Path $combo 'bad.json') $config
    $recipe = @(foreach ($kind in 'good','bad') {
        @{id="combo-$kind";config="combo/$kind.json";mutations=@(@{path='probe.sv';before='assign payload = data;';after="assign payload = data ^ 2'b00;"});
            equivalence=@{top='probe';outputGuards=@{payload='valid'};requiredCoverage=@{outputGuards=@('valid');replay=$true}}}
    })
    $combinational = Invoke-CoverReplayAudit 'combinational' $recipe
    $live, $different = $combinational.report.cases.equivalence
    $nativeMismatch = $different.requiredCoverage.targets[0].replay
    if ($combinational.code -ne 1 -or $combinational.report.stopReason -cne 'coverage_replay_diverged' -or
        $live.requiredCoverage.targets[0].replay.coverageEvent.step -ne 0 -or $different.outcome -cne 'equivalent' -or
        $nativeMismatch.status -cne 'diverged' -or $nativeMismatch.firstMismatch.port -cne 'valid' -or $nativeMismatch.firstMismatch.icarus -cne '0') {
        throw 'A combinational frontend discrepancy must block native coverage certification.'
    }
    Write-Host 'PASS Replays combinational coverage and reports a front-end disagreement without relabeling the solver result'

    $early = [IO.Directory]::CreateDirectory((Join-Path $root 'early')).FullName
    [IO.File]::WriteAllText((Join-Path $early 'early.sv'), @'
module early(input clk, rst_n, in_valid, out_ready, input [3:0] in_data,
             output in_ready, out_valid, output reg [3:0] out_data);
    reg full;
    reg [1:0] age;
    wire writable = !full || out_ready;
`ifdef YOSYS
    assign in_ready = writable;
`else
    assign in_ready = writable || (age == 2'd1);
`endif
    assign out_valid = full;
    always @(posedge clk) begin
        if (!rst_n) begin full <= 0; age <= 0; end
        else begin
            if (age != 2'd3) age <= age + 1'b1;
            if (writable) begin
                full <= in_valid;
                if (in_valid) out_data <= in_data;
            end
        end
    end
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $early 'early_tb.sv'), @'
`timescale 1ns/1ps
module early_tb;
    reg clk=0,rst_n=0,in_valid=0,out_ready=1;
    reg [3:0] in_data=4'h7;
    wire in_ready,out_valid;
    wire [3:0] out_data;
    early dut(.*);
    always #5 clk=~clk;
    initial begin
        #10; rst_n=1; in_valid=1; out_ready=0;
        #21;
        if ({in_ready,out_valid,out_data} !== {2'b01,4'h7}) $fatal(1,"Stable payload changed");
        $display("EARLY_PASS"); $finish;
    end
endmodule
'@)
    Write-TestJson (Join-Path $early 'rtlcheck.json') @{top='early_tb';sources=@('early.sv');testbenches=@('early_tb.sv');passMarker='EARLY_PASS'}
    $boundary = @{id='hold-from-startup';config='early/rtlcheck.json';mutations=@(@{path='early.sv';before='out_data <= in_data;';after="out_data <= in_data | 4'h0;"});
        equivalence=@{top='early';outputGuards=@{out_data='out_valid'};inputHolds=@(@{valid='in_valid';ready='in_ready';payload=@('in_data')});
            requiredCoverage=@{inputHolds=@('in_valid');replay=$true};bounded=@{clock='clk';reset='rst_n';resetValue=0;depth=4;startup=@(
                @{in_valid=0;out_ready=1},@{rst_n=1;in_valid=1;out_ready=0;in_data='0111'},@{rst_n=1;in_valid=1;out_ready=0;in_data='0111'})}}}
    $trial = Invoke-CoverReplayAudit 'startup-boundary' @($boundary)
    $edge = $trial.report.cases[0].equivalence.requiredCoverage.targets[0]
    if ($trial.code -ne 1 -or $edge.status -cne 'reached' -or $edge.step -ne 4 -or $edge.replay.status -cne 'diverged' -or
        $edge.replay.reason -cne 'coverage_event_missing_in_simulation' -or $edge.replay.mismatchCount -ne 0 -or
        $edge.replay.coverageEvent -or !$edge.replay.observationsPath) { throw 'A missing native hold must be detected even when compared outputs match.' }
    Write-Host 'PASS Verifies the actual previous ready at the startup boundary and reports a missing native hold'

    $changedCase = $suite.report.cases[0]
    $changedCase.equivalence.requiredCoverage.targets = @($guard)
    $changedPath = Join-Path $root 'modified-coverage.json'
    [IO.File]::WriteAllText($changedPath, ([IO.File]::ReadAllText($guard.witnessPath) + [Environment]::NewLine))
    $guard.witnessPath = $changedPath
    Invoke-RtlRequiredCoverageReplay $changedCase (Join-Path $root 'changed-evidence') 75
    if ($guard.replay.status -cne 'error' -or $guard.replay.control -or $guard.replay.diagnostic -cnotmatch 'witness changed') {
        throw 'Changed coverage evidence must stop before native compilation.'
    }
    Write-Host 'PASS Rejects modified coverage evidence before compiling the native replay'

    $settings = $cases[0].equivalence
    foreach ($option in @(@{outputGuards=@('out_valid');replay='true'}, @{replay=$true})) {
        $settings.requiredCoverage = $option
        $message = try { $null = Read-RtlEquivalenceSettings $settings $root } catch { $_.Exception.Message }
        if ($message -cnotmatch 'requiredCoverage.replay') { throw 'Invalid native coverage replay configuration must be rejected.' }
    }
    Write-Host 'PASS Validates the native coverage replay opt-in and requires a selected coverage event'
} finally {
    if (!$EvidenceDir -and [IO.Path]::GetDirectoryName($root).TrimEnd('\','/') -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-cover-replay-[a-f0-9]{12}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
