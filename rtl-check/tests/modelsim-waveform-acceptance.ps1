#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$ModelSimBin) {
    try { $ModelSimBin = Split-Path -Parent (Find-RtlExecutable 'vsim') }
    catch { Write-Host 'SKIP ModelSim waveform acceptance requires ModelSim'; return }
}
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath().TrimEnd('\','/') }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-ms-wave-' + [guid]::NewGuid().ToString('N').Substring(0,10)))).FullName
$cli = Join-Path $kit 'rtl-check.ps1'
$native = @{engine='modelsim';binDirectory=$ModelSimBin}
function Read-Data([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Write-Data([string]$Path,$Value) { [IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Value -Depth 16)) }
function Run-WaveCheck([string]$Config,[string]$Name,[int]$ExpectedExit) {
    $raw = & pwsh -NoProfile -File $cli check -Config $Config -OutDir (Join-Path $root $Name) -TimeoutSeconds 60 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit -or $report.error) { throw "$Name expected exit $ExpectedExit, got $code. $($report.error) $($report.runDirectory)" }
    $report
}

try {
    $counter = Join-Path $root 'counter'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/counter') -Destination $counter -Recurse
    $config = Join-Path $counter 'waveform-acceptance-modelsim.json'
    $settings = Read-Data $config
    $settings.simulator = $native
    Write-Data $config $settings
    $inputs = @('counter.sv','counter_tb.sv','counter_validation_tb.sv')
    $before = Get-RtlInputDigest $counter $inputs
    $run = Run-WaveCheck $config 'counter-runs' 0
    $wave = $run.waveformAcceptance
    if ($run.validation.status -cne 'passed' -or $wave.status -cne 'ready' -or $wave.engine -cne 'modelsim' -or
        $wave.sampleCount -ne 261 -or $wave.vcdValueChecks -ne 783 -or $wave.timescale -cne '1fs' -or
        $wave.randomSeeds.status -cne 'not_used' -or (Get-RtlInputDigest $counter $inputs) -cne $before -or
        $wave.rtlSha256 -cne (Get-RtlInputDigest (Join-Path $run.runDirectory 'baseline') @('counter.sv'))) {
        throw "Expected native ModelSim counter acceptance. $($wave.status) $($wave.diagnostic) $($run.runDirectory)"
    }
    $table = [IO.File]::ReadAllLines($wave.stimulusPath)
    $increment = '| Increment | 30 ns | 36 ns | rst_n=1, en=1 | count=1 | count=1 | counter_tb.sv:22 |'
    $wrap = '| Wrap 255 to 0 | 2590 ns | 2596 ns | rst_n=1, en=1 | count=0 | count=0 | counter_tb.sv:22 |'
    $index = [Array]::IndexOf($table,$wrap)
    $header = Read-RtlWaveformAcceptanceVcd $wave.vcdPath @('counter_tb.count')
    if ($table -cnotcontains $increment -or $index -lt 1 -or $table[$index-1] -cnotlike '*2586 ns*count=255*count=255*' -or
        $header.lastTick -ne 2616000000L -or ![IO.File]::Exists($wave.gtkwPath)) { throw 'Counter times or native VCD provenance changed.' }
    Write-Host 'PASS Checks 261 ModelSim counter samples at the original assertion times against its same-run VCD'

    $fixture = [IO.Directory]::CreateDirectory((Join-Path $root '具名 回归')).FullName
    [IO.File]::WriteAllText((Join-Path $fixture 'wires.sv'),@'
module wires(input [4:7] drive_value, output [4:7] result_value);
    assign result_value={drive_value[4],drive_value[6],drive_value[5],drive_value[7]};
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $fixture 'quiet_tb.sv'),@'
`timescale 1ns/1ps
module quiet_tb #(parameter int MODE = 0);
    reg [4:7] drive_value=0, expected;
    wire [4:7] result_value;
    integer used_seed, state, word, sampled=0;
    wires dut (.*);
    initial begin
        if (!$value$plusargs("TRACE_SEED=%d",used_seed)) $fatal(1,"seed missing");
        state=used_seed * `SEED_SCALE;
        word=$random(state);
        #1;
        drive_value={1'bx,word[0],word[1]^MODE[0],1'bz};
        expected={1'bx,word[1]^MODE[0],word[0],1'bz};
        #3;
        if (result_value !== expected)
            $fatal(1,"permutation incorrect");
        sampled=1;
        #1;
        $display("QUIET_PASS");
        $finish;
    end
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $fixture 'quiet_observer.sv'),@'
`timescale 1fs/1fs
module quiet_observer;
    time drive_tick;
    always @(quiet_tb.drive_value) begin
        drive_tick=$time;
        $display("RTL_WAVE_DRIVE|%0d|drive_value=%b",drive_tick,quiet_tb.drive_value);
    end
    always @(posedge quiet_tb.sampled) begin
        $display("RTL_WAVE_SEED|TRACE_SEED|%0d",quiet_tb.used_seed);
        $display("RTL_WAVE_SAMPLE|%0d|%0d|Delayed static check|quiet|result_value=%b|result_value=%b",
                 drive_tick,$time,quiet_tb.expected,quiet_tb.result_value);
    end
endmodule
'@)
    $config = Join-Path $fixture 'rtlcheck.json'
    $profile = @{top='quiet_tb';sources=@('wires.sv');testbenches=@('quiet_tb.sv');passMarker='QUIET_PASS';defines=@('SEED_SCALE=1');
        plusArgs=@('+TRACE_SEED=11');regressions=@(@{id='native-word';top='quiet_tb';testbenches=@('quiet_tb.sv');passMarker='QUIET_PASS';
            simulator=$native;parameters=@{MODE=1};defines=@('SEED_SCALE=2');plusArgs=@('+TRACE_SEED=42')});
        waveformAcceptance=@{regression='native-word';observer='quiet_observer.sv';observerTop='quiet_observer';
            signals=@('quiet_tb.drive_value','quiet_tb.result_value');expectedSource='testbench';verifyVcd=$true;
            locations=@{quiet=@{file='quiet_tb.sv';anchor='if (result_value !== expected)'}}}}
    Write-Data $config $profile
    $run = Run-WaveCheck $config 'named-regression' 0
    $wave = $run.waveformAcceptance
    if ($wave.status -cne 'ready') { throw "Expected a native regression export. $($wave.status) $($wave.diagnostic)" }
    $head = Read-RtlWaveformAcceptanceVcd $wave.vcdPath @('quiet_tb.drive_value','quiet_tb.result_value')
    $view = [IO.File]::ReadAllLines($wave.gtkwPath)
    if ($run.initial.engine -cne 'icarus' -or $run.initial.regressions[0].check.engine -cne 'modelsim' -or $wave.case -cne 'native-word' -or
        $wave.status -cne 'ready' -or $wave.sampleCount -ne 1 -or $wave.vcdValueChecks -ne 2 -or $head.lastTick -ne 5000000L -or
        $wave.randomSeeds.values.TRACE_SEED -cne '42' -or $wave.testParameters.compile -cnotcontains 'SEED_SCALE=2' -or
        $wave.testParameters.simulate -cnotcontains '-g/quiet_tb/MODE=1' -or $wave.testParameters.simulate -cnotcontains '+TRACE_SEED=42' -or
        $view -cnotcontains 'quiet_tb.result_value[4]' -or $view -cnotcontains 'quiet_tb.result_value[7]' -or
        !([IO.File]::ReadAllText($wave.stimulusPath) -cmatch '\| 1 ns \| 4 ns \| drive_value=X[01]{2}Z .*result_value=X[01]{2}Z')) {
        throw "The selected ModelSim regression did not retain its actual parameters, seed or ascending four-state bus. $($wave.diagnostic)"
    }
    Write-Host 'PASS Replays the selected seeded regression, assembling a native split bus and checking a stationary sample'

    $observer = Join-Path $fixture 'quiet_observer.sv'
    $wrong = [IO.File]::ReadAllText($observer).Replace('result_value=%b|result_value=%b','-|result_value=%b')
    $wrong = $wrong.Replace('quiet_tb.expected,quiet_tb.result_value',"4'b1111")
    [IO.File]::WriteAllText($observer,$wrong)
    $run = Run-WaveCheck $config 'wrong-vcd-value' 0
    $wave = $run.waveformAcceptance
    if ($wave.status -cne 'invalid_evidence' -or $wave.vcdPath -or $wave.stimulusPath -or $wave.gtkwPath -or
        !$wave.diagnosticVcdPath -or $wave.diagnostic -cnotmatch 'Logged=1111 VCD=X[01]{2}Z') {
        throw "Expected a VCD mismatch with no accepted artifact. $($wave.diagnostic)"
    }
    Write-Host 'PASS Rejects observer evidence that disagrees with the native four-state waveform'

    $config = Join-Path $counter 'waveform-acceptance-modelsim.json'
    [IO.File]::WriteAllText((Join-Path $counter 'counter_validation_tb.sv'),'module counter_validation_tb; initial $fatal(1,"Independent check failed"); endmodule')
    $run = Run-WaveCheck $config 'independent-failed' 1
    if ($run.initial.status -cne 'passed' -or $run.validation.status -cne 'failed' -or
        $run.waveformAcceptance.status -cne 'not_run' -or $run.waveformAcceptance.vcdPath) {
        throw 'The optional export must wait for independent project acceptance.'
    }
    Write-Host 'PASS Keeps waveform export downstream of the independent acceptance gate on ModelSim'

    $bad = Join-Path $root 'missing-bit.vcd'
    [IO.File]::WriteAllText($bad,@'
$timescale 1fs $end
$scope module bench $end
$var wire 1 ! bus [4] $end
$var wire 1 " bus [6] $end
$upscope $end
$enddefinitions $end
#0
0!
0"
'@)
    $diagnostic = try { $null = Read-RtlWaveformAcceptanceVcd $bad @('bench.bus'); '' } catch { $_.Exception.Message }
    if ($diagnostic -cnotmatch 'noncontiguous') { throw "A native split vector with missing bits must fail closed. Got '$diagnostic'." }
    Write-Host 'PASS Rejects noncontiguous native split-vector declarations before sampling'
}
finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root).TrimEnd('\','/') -ceq $parent -and
        (Split-Path -Leaf $root) -cmatch '^rtl-ms-wave-[0-9a-f]{10}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
