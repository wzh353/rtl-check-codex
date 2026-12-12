#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Equivalence.ps1')
if (!$Yosys) { try { $Yosys = Find-RtlYosys '' } catch { Write-Host 'SKIP Simulator comparison requires Yosys'; return } }
if (!$ModelSimBin) {
    try { $ModelSimBin = Split-Path -Parent (Find-RtlExecutable 'vsim') }
    catch { Write-Host 'SKIP Simulator comparison requires ModelSim'; return }
}
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-cross-sim-' + [guid]::NewGuid().ToString('N').Substring(0,12)))).FullName
$settings = @(@{engine='modelsim';binDirectory=$ModelSimBin}, @{engine='icarus'})

function Read-Data([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Write-Data([string]$Path,$Value) { [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $Value -Depth 18)) }
function Digest([string]$Path) { (Get-FileHash -LiteralPath $Path).Hash }
function Invoke-Audit([string]$Name,[array]$Cases,[int]$ExpectedExit) {
    $manifest = Join-Path $root "$Name.json"
    foreach ($case in $Cases) { $case.equivalence.executable = $Yosys }
    Write-Data $manifest @{cases=$Cases}
    $argsForRun = @('-Manifest',$manifest,'-Mode','testbench','-ReuseControls','-Parallelism',2,
        '-OutDir',(Join-Path $root $Name),'-TimeoutSeconds',75,'-Json')
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @argsForRun
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit -or $report.error) { throw "$Name expected exit $ExpectedExit, got $code. $($report.error) $($report.runDirectory)" }
    $report
}

function Confirm-Evidence($Replay,[int]$Values) {
    if (($Replay.simulations.engine -join ',') -cne 'modelsim,icarus' -or
        (Digest $Replay.witnessPath) -cne $Replay.witnessSha256 -or (Digest $Replay.testbenchPath) -cne $Replay.testbenchSha256) {
        throw 'Simulation selection or common witness provenance differs.'
    }
    foreach ($native in $Replay.simulations) {
        if ($native.witnessSha256 -cne $Replay.witnessSha256 -or $native.testbenchSha256 -cne $Replay.testbenchSha256) {
            throw 'An engine did not consume the common witness and generated testbench.'
        }
        foreach ($side in 'control','fault') {
            $trace = $native[$side]
            if ($trace.status -cne 'sampled' -or $trace.vcdValueChecks -ne $Values -or
                $trace.samplePointChecks -ne $native.sampleCount -or
                (Digest $trace.testbenchPath) -cne $Replay.testbenchSha256 -or (Digest $trace.vcdPath) -cne $trace.vcdSha256 -or
                (Digest $trace.gtkwPath) -cne $trace.gtkwSha256 -or $trace.timescale -notin '1ps','1fs') {
                throw "$($native.engine)/$side trace differs. $($trace.diagnostic)"
            }
        }
    }
    if ($Replay.simulations[0].control.inputSha256 -cne $Replay.simulations[1].control.inputSha256 -or
        $Replay.simulations[0].fault.inputSha256 -cne $Replay.simulations[1].fault.inputSha256) {
        throw 'The two engines replayed different frozen HDL inputs.'
    }
}

try {
    $examples = Join-Path $kit 'examples/evaluation'
    Copy-Item -LiteralPath (Join-Path $examples 'coverage-slot') -Destination $root -Recurse
    $case1, $case3 = (Read-Data (Join-Path $examples 'coverage-replay.json')).cases | Select-Object -Index 0,2
    $case1.equivalence.replaySimulators = $settings
    $case3.equivalence.replaySimulators = $settings
    $positive = Invoke-Audit 'agreed' @($case1,$case3) 0
    $guard, $hold = $positive.cases[0].equivalence.requiredCoverage.targets
    foreach ($target in $guard,$hold) {
        $replay = $target.replay
        if ($replay.status -cne 'reproduced' -or $replay.simulatorComparison.status -cne 'same' -or
            ($replay.simulations.coverageEvent.step -join ',') -cne "$($target.step),$($target.step)") {
            throw "Both simulators must reproduce coverage. $($replay.reason) $($positive.runDirectory)"
        }
        Confirm-Evidence $replay 32
    }
    Write-Host 'PASS Replays each positive coverage witness on both engines using the same frozen side inputs and monitor'

    $fault = $positive.cases[1].equivalence
    if ($fault.outcome -cne 'different' -or $fault.replay.status -cne 'reproduced' -or
        ($fault.replay.simulations.firstDifference.timePs -join ',') -cne '21000,21000' -or
        $fault.replay.simulatorComparison.status -cne 'same' -or $fault.requiredCoverage.replay.status -cne 'reproduced') {
        throw 'Both native runs must reproduce the first payload difference and independent coverage.'
    }
    Confirm-Evidence $fault.replay 24
    Write-Host 'PASS Reproduces the earliest real counterexample independently of coverage on both engines'

    $probe = [IO.Directory]::CreateDirectory((Join-Path $root 'probe')).FullName
    [IO.File]::WriteAllText((Join-Path $probe 'frontend.sv'), @'
module frontend(input req, input [4:7] data, output valid, output [4:7] payload);
`ifdef YOSYS
    assign valid = req;
`elsif __ICARUS__
    assign valid = req;
`else
    assign valid = 1'b0;
`endif
    assign payload = data;
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $probe 'frontend_tb.sv'), @'
`timescale 1ns/1ps
module frontend_tb;
    reg req = 0;
    reg [4:7] data = 4'b1101;
    wire valid;
    wire [4:7] payload;
    frontend dut (.*);
    initial begin
        #1; req=1;
        #1; if ({valid,payload} !== 5'b11101) $fatal(1,"bad output");
        $display("FRONTEND_PASS"); $finish;
    end
endmodule
'@)
    Write-Data (Join-Path $probe 'rtlcheck.json') @{top='frontend_tb';sources=@('frontend.sv');testbenches=@('frontend_tb.sv');passMarker='FRONTEND_PASS'}
    $different = @{id='frontend-difference';config='probe/rtlcheck.json';
        mutations=@(@{path='frontend.sv';before='assign payload = data;';after="assign payload = data ^ 4'b0;"});
        equivalence=@{top='frontend';outputGuards=@{payload='valid'};
            requiredCoverage=@{outputGuards=@('valid');replay=$true};replaySimulators=$settings}}
    $conflict = Invoke-Audit 'disagreed' @($different) 1
    $model = $conflict.cases[0].equivalence
    $replay = $model.requiredCoverage.targets[0].replay
    $native = $replay.simulations[0]
    $rows = @(Read-Data $native.observationsPath)
    if ($conflict.stopReason -cne 'coverage_replay_diverged' -or $model.outcome -cne 'equivalent' -or $replay.status -cne 'diverged' -or
        $native.status -cne 'diverged' -or $native.firstMismatch.port -cne 'valid' -or $native.firstMismatch.native -cne '0' -or
        $replay.simulations[1].status -cne 'reproduced' -or $rows[0].control.Contains('icarusOutputs') -or
        $rows[0].control.nativeOutputs.valid -cne '0' -or $replay.simulatorComparison.comparedDifferenceCount -ne 2) {
        throw 'A native compiler disagreement must retain the solver conclusion, engine-specific samples and both observations.'
    }
    Confirm-Evidence $replay 4
    Write-Host 'PASS Identifies a ModelSim front-end disagreement while retaining the solver result and Icarus coverage'

    [IO.File]::WriteAllText((Join-Path $probe 'masked.sv'), @'
module masked(input clk,rst_n,req,input [3:0] data,output reg valid,output [3:0] payload);
`ifdef YOSYS
    localparam [3:0] Idle = 4'b0000;
`elsif __ICARUS__
    localparam [3:0] Idle = 4'bxxxx;
`else
    localparam [3:0] Idle = 4'bzzzz;
`endif
    always @(posedge clk) if (!rst_n) valid <= 0; else valid <= req;
    assign payload = valid ? data : Idle;
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $probe 'masked_tb.sv'), @'
`timescale 1ns/1ps
module masked_tb;
    reg clk=0,rst_n=0,req=0;
    reg [3:0] data=4'd9;
    wire valid;
    wire [3:0] payload;
    masked dut(.*);
    always #5 clk=~clk;
    initial begin
        #10; rst_n=1; req=1;
        #6; if ({valid,payload} !== 5'b11001) $fatal(1,"invalid transfer");
        $display("MASKED_PASS"); $finish;
    end
endmodule
'@)
    Write-Data (Join-Path $probe 'masked.json') @{top='masked_tb';sources=@('masked.sv');testbenches=@('masked_tb.sv');passMarker='MASKED_PASS'}
    $masked = @{id='masked-four-state';config='probe/masked.json';
        mutations=@(@{path='masked.sv';before='valid ? data : Idle';after="valid ? (data ^ 4'b0) : Idle"});
        equivalence=@{top='masked';bounded=@{clock='clk';reset='rst_n';resetValue=0;depth=3};
            outputGuards=@{payload='valid'};requiredCoverage=@{outputGuards=@('valid');replay=$true};replaySimulators=$settings}}
    $modelsimOnly = $masked.Clone()
    $modelsimOnly.id = 'modelsim-only'
    $modelsimOnly.equivalence = $masked.equivalence.Clone()
    $modelsimOnly.equivalence.replaySimulators = @($settings[0])
    $fourState = Invoke-Audit 'four-state' @($masked,$modelsimOnly) 0
    $replay = $fourState.cases[0].equivalence.requiredCoverage.targets[0].replay
    $delta = Read-Data $replay.simulatorComparison.differencesPath
    if ($replay.status -cne 'reproduced' -or $replay.simulatorComparison.status -cne 'different' -or
        $replay.simulatorComparison.comparedDifferenceCount -ne 0 -or
        !($delta | Where-Object { $_.port -ceq 'payload' -and $_.modelsim -ceq 'zzzz' -and $_.icarus -ceq 'xxxx' -and !$_.compared })) {
        throw 'Four-state differences outside the comparison must stay observable alongside successful coverage.'
    }
    Confirm-Evidence $replay 18
    $isolated = $fourState.cases[1].equivalence.requiredCoverage.targets[0].replay
    if ($isolated.simulations.Count -ne 1 -or $isolated.engine -cne 'modelsim' -or
        $isolated.simulations[0].status -cne 'reproduced' -or $isolated.Contains('simulatorComparison')) {
        throw 'ModelSim-only replay should produce one engine result.'
    }
    Write-Host 'PASS Preserves X and Z outside the compared outputs while both native coverage checks pass'

    $case1.equivalence.replaySimulators = @(@{engine='modelsim';binDirectory=(Join-Path $root 'missing-tools')},@{engine='icarus'})
    $missing = Invoke-Audit 'missing-engine' @($case1) 2
    $replay = $missing.cases[0].equivalence.requiredCoverage.targets[0].replay
    if ($missing.stopReason -cne 'tool_error' -or $replay.status -cne 'error' -or
        $replay.simulations[0].diagnostic -cnotmatch 'ModelSim vlib was not found' -or
        $replay.simulations[1].status -cne 'reproduced' -or $replay.simulatorComparison.status -cne 'unavailable') {
        throw 'An unavailable engine must be identified while its sibling still runs.'
    }
    Write-Host 'PASS Reports an unavailable simulator without discarding the successful sibling execution'

    $badConfigurations = @(
        @{top='probe';replay=$true;replaySimulators=@()},
        @{top='probe';replay=$true;replaySimulators=@(@{engine='icarus'},@{engine='icarus'})},
        @{top='probe';replay=$true;replaySimulators=@(@{engine='invalid'})},
        @{top='probe';replaySimulators=@(@{engine='icarus'})}
    )
    foreach ($bad in $badConfigurations) {
        $message = try { $null = Read-RtlEquivalenceSettings $bad $root; '' } catch { $_.Exception.Message }
        if ($message -cnotmatch 'replaySimulators|simulator.engine') { throw 'Invalid replay simulator settings must fail before tool execution.' }
    }
    Write-Host 'PASS Validates simulator selection before running Yosys or a native replay'
}
finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root).TrimEnd([IO.Path]::DirectorySeparatorChar) -ceq $base.TrimEnd([IO.Path]::DirectorySeparatorChar) -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-cross-sim-[0-9a-f]{12}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
