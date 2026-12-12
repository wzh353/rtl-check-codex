#requires -Version 7.2
param([string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
$toolkit = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolkit 'lib/Check.ps1')
$cli = Join-Path $toolkit 'rtl-check.ps1'
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$token = [guid]::NewGuid().ToString('N')
$root = [IO.Directory]::CreateDirectory((Join-Path $temp "rtl-wave-edge-$token")).FullName
$fixture = Join-Path $root 'ddr-input'
Copy-Item -LiteralPath (Join-Path $toolkit 'examples/evaluation/ddr-input') -Destination $fixture -Recurse
$config = Join-Path $fixture 'rtlcheck.json'
$original = [IO.File]::ReadAllText($config)
$observer = Join-Path $fixture 'ddr_observer.sv'
$originalObserver = [IO.File]::ReadAllText($observer)

function Invoke-EdgeCheck($Settings, [int]$ExitCode = 0) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $Settings -Depth 12))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $cli check -Config $config -OutDir (Join-Path $root 'runs') -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExitCode) { throw "Expected CLI exit $ExitCode, got $code. $($run.error)" }
    return $run
}

function Assert-EdgeRejected($Run, [string]$Pattern) {
    $wave = $Run.waveformAcceptance
    if ($Run.status -cne 'passed' -or $wave.status -cne 'invalid_evidence' -or $wave.vcdPath -or
        $wave.stimulusPath -or $wave.gtkwPath -or -not [IO.File]::Exists($wave.diagnosticVcdPath) -or
        $wave.diagnostic -notmatch $Pattern) {
        throw "Expected the RTL to pass and the export to explain '$Pattern'. Got '$($wave.diagnostic)'."
    }
}

try {
    $settings = $original | ConvertFrom-Json -AsHashtable
    $checkInputs = @('ddr_input.sv','ddr_input_tb.sv','ddr_pairs_tb.sv')
    $before = Get-RtlInputDigest $fixture $checkInputs
    $run = Invoke-EdgeCheck $settings
    $wave = $run.waveformAcceptance
    $table = [IO.File]::ReadAllLines($wave.stimulusPath)
    if ($run.validation.status -cne 'passed' -or
        @(Get-Content -LiteralPath $run.validation.simulate.stdout) -cnotcontains 'CHECKED_DDR_PAIRS 256' -or
        $wave.status -cne 'ready' -or $wave.sampleCount -ne 12 -or $wave.vcdValueChecks -ne 30 -or $wave.vcdEdgeChecks -ne 6 -or
        $wave.vcdSampleEdges.rise.sampleCount -ne 3 -or $wave.vcdSampleEdges.fall.sampleCount -ne 3 -or
        $wave.vcdSampleEdges.fall.edge -cne 'negedge' -or $wave.vcdSampleEdges.rise.signal -cne 'ddr_input_tb.clk' -or
        (Get-RtlInputDigest $fixture $checkInputs) -cne $before -or -not [IO.File]::Exists($wave.gtkwPath)) {
        throw 'Expected a DDR export bound to the actual public and independent checks.'
    }
    Write-Host 'PASS Verifies six observed clock edges against 256 independently tested DDR word pairs'

    $modelTable = @()
    if ($ModelSimBin) {
        $other = $original | ConvertFrom-Json -AsHashtable
        $other.simulator = @{engine = 'modelsim'; binDirectory = $ModelSimBin}
        $modelRun = Invoke-EdgeCheck $other
        $modelWave = $modelRun.waveformAcceptance
        if ($modelRun.initial.engine -cne 'modelsim' -or $modelRun.validation.status -cne 'passed' -or
            $modelWave.status -cne 'ready' -or $modelWave.engine -cne 'modelsim' -or
            $modelWave.sampleCount -ne 12 -or $modelWave.vcdValueChecks -ne 30 -or $modelWave.vcdEdgeChecks -ne 6 -or
            -not (Select-String -LiteralPath $modelRun.validation.simulate.stdout -Pattern '^# CHECKED_DDR_PAIRS 256$' -Quiet)) {
            throw "Expected native ModelSim DDR acceptance. $($modelWave.diagnostic)"
        }
        $modelTable = [IO.File]::ReadAllLines($modelWave.stimulusPath)
        Write-Host 'PASS Runs the same DDR assertions, edge waveform and all input pairs in ModelSim'
    }

    foreach ($line in @(
        '| Rising edge | 2 ns | 5 ns | pad=10 | rise_q=XXXX, fall_q=XXXX | rise_q=XXXX, fall_q=XXXX | ddr_input_tb.sv:16 | ddr_input_tb.clk posedge 沿前 |',
        '| Updated registers | 2 ns | 5 ns | pad=10 | rise_q=10, fall_q=XXXX | rise_q=10, fall_q=XXXX | ddr_input_tb.sv:28 | 时间步结算后 |',
        '| Rising edge | 14 ns | 17 ns | pad=XZ01 | rise_q=10, fall_q=3 | rise_q=10, fall_q=3 | ddr_input_tb.sv:16 | ddr_input_tb.clk posedge 沿前 |',
        '| Updated registers | 14 ns | 17 ns | pad=XZ01 | rise_q=XZ01, fall_q=3 | rise_q=XZ01, fall_q=3 | ddr_input_tb.sv:28 | 时间步结算后 |',
        '| Falling edge | 20 ns | 23 ns | pad=01ZX | rise_q=XZ01, fall_q=3 | rise_q=XZ01, fall_q=3 | ddr_input_tb.sv:22 | ddr_input_tb.clk negedge 沿前 |',
        '| Updated registers | 20 ns | 23 ns | pad=01ZX | rise_q=XZ01, fall_q=01ZX | rise_q=XZ01, fall_q=01ZX | ddr_input_tb.sv:28 | 时间步结算后 |')) {
        if ($table -cnotcontains $line -or ($ModelSimBin -and $modelTable -cnotcontains $line)) { throw "Missing source-bound edge sample: $line" }
    }
    Write-Host 'PASS Preserves different assertion values at one timestamp including mixed X and Z'

    $settings.waveformAcceptance.locations.rise.Remove('vcdSampleEdge')
    $settings.waveformAcceptance.locations.fall.Remove('vcdSampleEdge')
    Assert-EdgeRejected (Invoke-EdgeCheck $settings) 'tick 5000.*rise_q.*Logged=XXXX VCD=1010'
    $settings.waveformAcceptance.verifyVcd = $false
    $logOnly = (Invoke-EdgeCheck $settings).waveformAcceptance
    if ($logOnly.status -cne 'ready' -or $logOnly.vcdValueChecks -ne 0 -or $logOnly.Contains('vcdSampleEdges') -or
        [IO.File]::ReadAllText($logOnly.stimulusPath).Contains('VCD 核对位置')) { throw 'Unexpected change to the log-only export.' }
    Write-Host 'PASS Keeps explicit settled and log-only checks compatible'

    $settings = $original | ConvertFrom-Json -AsHashtable
    $settings.waveformAcceptance.locations.rise.vcdSampleEdge.edge = 'negedge'
    Assert-EdgeRejected (Invoke-EdgeCheck $settings) "tick 5000 requires an observed negedge on 'ddr_input_tb.clk'.*VCD 0->1"
    $settings.waveformAcceptance.locations.rise.vcdSampleEdge.signal = 'ddr_input_tb.pad'
    Assert-EdgeRejected (Invoke-EdgeCheck $settings) "scalar VCD clock 'ddr_input_tb.pad'"
    Write-Host 'PASS Withholds artifacts for a wrong edge polarity or a vector clock'

    foreach ($bad in @('non-selected','missing-verify','unknown-field','wrong-type','bad-polarity')) {
        $settings = $original | ConvertFrom-Json -AsHashtable
        $site = $settings.waveformAcceptance.locations.rise
        switch ($bad) {
            'non-selected' { $site.vcdSampleEdge.signal = 'ddr_input_tb.other' }
            'missing-verify' { $settings.waveformAcceptance.Remove('verifyVcd') }
            'unknown-field' { $site.vcdSampleEdge.extra = 'unused' }
            'wrong-type' { $site.vcdSampleEdge = $true }
            'bad-polarity' { $site.vcdSampleEdge.edge = 'either' }
        }
        $badRun = Invoke-EdgeCheck $settings 2
        if ($badRun.error -notmatch 'vcdSampleEdge' -or $badRun.waveformAcceptance) { throw "Invalid setting accepted: $bad" }
    }
    Write-Host 'PASS Rejects invalid per-site VCD sample-edge settings before simulation'

    $settings = $original | ConvertFrom-Json -AsHashtable
    $fake = '$display("RTL_WAVE_SAMPLE|%0d|%0d|Rising edge|rise|rise_q=%b|rise_q=%b", drive_tick, $simtime(), ddr_input_tb.pad, ddr_input_tb.pad)'
    [IO.File]::WriteAllText($observer, $originalObserver.Replace('record("Rising edge", "rise")', $fake))
    Assert-EdgeRejected (Invoke-EdgeCheck $settings) 'tick 5000.*rise_q.*before posedge.*Logged=1010 VCD=XXXX'
    [IO.File]::WriteAllText($observer, $originalObserver)
    Write-Host 'PASS Rejects a claimed pre-edge value that only agrees with the settled output'

    $settings.waveformAcceptance.locations.unused = @{
        file = 'ddr_input_tb.sv'; anchor = 'initial #45 $fatal(1, "register did not change on its sampling edge");'
        vcdSampleEdge = @{signal = 'ddr_input_tb.clk'; edge = 'posedge'}
    }
    $unused = (Invoke-EdgeCheck $settings).waveformAcceptance
    if ($unused.status -cne 'ready' -or $unused.vcdEdgeChecks -ne 6 -or $unused.vcdSampleEdges.unused.sampleCount -ne 0) {
        throw 'A configured but unreached edge site must report zero samples.'
    }
    Write-Host 'PASS Reports actual edge counts for reached and unreached testbench sites'

    # Data can change during the same timestamp before the clock rises. The assertion can see
    # an intermediate value that is absent from both VCD boundaries.
    [IO.File]::WriteAllText((Join-Path $fixture 'staged.sv'), @'
module staged(input wire clk, data, live, output wire [1:0] observed);
    reg sampled = 0;
    always @(posedge clk) sampled <= data;
    assign observed = {sampled, live};
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $fixture 'delta_tb.sv'), @'
`timescale 1ns/1ps
module delta_tb;
    reg clk = 0, data = 0, live = 0;
    wire [1:0] observed;
    event check_now;
    staged dut (.*);
    initial begin
        #5 data = 1; live = 1;
        #0 clk = 1;
        -> check_now;
        if (observed !== 2'b01) $fatal(1, "intermediate value");
        #1;
        if (observed !== 2'b11) $fatal(1, "settled value");
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $fixture 'delta_observer.sv'), @'
module delta_observer;
    initial $display("RTL_WAVE_SEED|none");
    always @(delta_tb.check_now) begin
        $display("RTL_WAVE_DRIVE|%0d|data=%b,live=%b", $simtime(), delta_tb.data, delta_tb.live);
        $display("RTL_WAVE_SAMPLE|%0d|%0d|Intermediate|active|observed=01|observed=%b", $simtime(), $simtime(), delta_tb.observed);
    end
endmodule
'@)
    $deltaConfig = @{top='delta_tb'; sources=@('staged.sv'); testbenches=@('delta_tb.sv')
        waveformAcceptance=@{observer='delta_observer.sv'; observerTop='delta_observer'; expectedSource='testbench'; verifyVcd=$true
            signals=@('delta_tb.clk','delta_tb.data','delta_tb.live','delta_tb.observed')
            locations=@{active=@{file='delta_tb.sv'; anchor='if (observed !== 2''b01) $fatal(1, "intermediate value");'
                vcdSampleEdge=@{signal='delta_tb.clk'; edge='posedge'}}}}}
    Assert-EdgeRejected (Invoke-EdgeCheck $deltaConfig) 'tick 5000.*observed.*Logged=01 VCD=00'
    $deltaConfig.waveformAcceptance.locations.active.Remove('vcdSampleEdge')
    Assert-EdgeRejected (Invoke-EdgeCheck $deltaConfig) 'tick 5000.*observed.*Logged=01 VCD=11'
    Write-Host 'PASS A real delta-cycle intermediate value cannot certify either VCD boundary'

    $path = Join-Path $root 'duplicate-tick.vcd'
    $header = @('$timescale 1ps $end','$scope module t $end','$var wire 1 ! clk $end',
        '$var wire 1 " q $end','$upscope $end','$enddefinitions $end')
    $signals = @('t.clk','t.q')
    $edge = @{signal='t.clk'; edge='posedge'}
    $atEdge = @{tick=5; kind='Sample'; edge=$edge; values=@{q='0'}}
    $atEnd = @{tick=5; kind='Sample'; values=@{q='1'}}
    [IO.File]::WriteAllLines($path, ($header + @('#0','0!','0"','#5','1!','#5','1"','#5','1!')))
    $vcd = Read-RtlWaveformAcceptanceVcd $path $signals
    if ((Confirm-RtlVcdRecords $path $vcd @($atEnd,$atEdge) -TrackEdges) -ne 2) { throw 'Lost a same-timestamp record.' }
    foreach ($changes in @(@('#0','0!','0"','#5','1!','#5','0!','1!','1"','#6'),
                           @('#0','x!','0"','#5','1!','1"','#6'),
                           @('#0','0!','0"','#4','1!','1"','#6'))) {
        [IO.File]::WriteAllLines($path, ($header + $changes))
        $vcd = Read-RtlWaveformAcceptanceVcd $path $signals
        $rejected = $false
        try { $null = Confirm-RtlVcdRecords $path $vcd @($atEdge) -TrackEdges }
        catch { $rejected = $_.Exception.Message -like '*requires an observed posedge*' }
        if (-not $rejected) { throw 'An ambiguous, unknown or absent clock transition was counted as a clean posedge.' }
    }
    Write-Host 'PASS Groups repeated timestamps and refuses ambiguous, unknown or absent clock edges'

    [IO.File]::WriteAllLines($path, ($header + @('#0','0!','0"','#5','1!','1"','0"','1"')))
    $vcd = Read-RtlWaveformAcceptanceVcd $path $signals
    $rejected = $false
    try { $null = Confirm-RtlVcdRecords $path $vcd @($atEdge) -TrackEdges }
    catch { $rejected = $_.Exception.Message -like '*multiple changes at the sampled edge*' }
    if (-not $rejected -or (Confirm-RtlVcdRecords $path $vcd @($atEnd)) -ne 1) {
        throw 'A repeatedly changing output must distinguish the ambiguous edge from the final settled value.'
    }
    Write-Host 'PASS Separates an ambiguous sampled output from its settled value at end of file'
}
finally {
    $expected = [IO.Path]::GetFullPath((Join-Path $temp "rtl-wave-edge-$token"))
    if ($root -ceq $expected -and (Test-Path -LiteralPath $root -PathType Container)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
