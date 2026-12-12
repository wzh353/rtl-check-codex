#requires -Version 7.2

$ErrorActionPreference = 'Stop'
$toolRoot = Split-Path -Parent $PSScriptRoot
$cli = Join-Path $toolRoot 'rtl-check.ps1'
. (Join-Path $toolRoot 'lib/Check.ps1')
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
$root = Join-Path $temp "rtl-acceptance-tests-$([guid]::NewGuid().ToString('N'))"
$null = [IO.Directory]::CreateDirectory($root)
$fixture = Join-Path $toolRoot 'examples/evaluation/counter'
foreach ($name in @('counter.sv', 'counter_tb.sv', 'counter_validation_tb.sv', 'spec.txt', 'counter_wave_observer.sv', 'waveform-acceptance.json')) {
    Copy-Item -LiteralPath (Join-Path $fixture $name) -Destination $root
}
$config = Join-Path $root 'waveform-acceptance.json'
$settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
$observer = Join-Path $root 'counter_wave_observer.sv'
$holdout = Join-Path $root 'counter_validation_tb.sv'
$observerBytes = [IO.File]::ReadAllBytes($observer)
$holdoutBytes = [IO.File]::ReadAllBytes($holdout)
$officialPaths = @('counter.sv', 'counter_tb.sv', 'counter_validation_tb.sv')
$originalInputs = Get-RtlInputDigest $root $officialPaths

function Invoke-AcceptanceCheck([int]$ExpectedExit, [string]$OutputDirectory) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 10))
    $options = if ($OutputDirectory) { '-OutDir', $OutputDirectory }
    $output = & ([Environment]::ProcessPath) -NoProfile -File $cli check -Config $config -TimeoutSeconds 20 -Json @options
    $actualExit = $LASTEXITCODE
    $report = $output -join [Environment]::NewLine | ConvertFrom-Json -AsHashtable
    if ($actualExit -ne $ExpectedExit) { throw "Expected exit $ExpectedExit, got $actualExit. $($report.error)" }
    return $report
}

try {
    $fineScale = Join-Path $root 'fine-scale.vcd'
    [IO.File]::WriteAllText($fineScale, @'
$timescale 100fs $end
$scope module bench $end
$var wire 1 ! sample $end
$upscope $end
$enddefinitions $end
#0
0!
#9007199254740993
1!
'@)
    $fineHeader = Read-RtlWaveformAcceptanceVcd $fineScale @('bench.sample')
    if ($fineHeader.tickNs -ne 0.0001d -or
        ($fineHeader.lastTick * $fineHeader.tickNs) -ne 900719925474.0993d) {
        throw 'A 100 fs VCD timestamp must remain exact at large integral ticks.'
    }
    Write-Host 'PASS Preserves exact nanoseconds for a large 100 fs waveform timestamp'

    $result = Invoke-AcceptanceCheck 0
    $wave = $result.waveformAcceptance
    if ($wave.status -ne 'ready' -or $result.validation.status -ne 'passed' -or
        $wave.case -ne 'primary' -or $wave.sampleCount -ne 261 -or -not $wave.verifyVcd -or $wave.vcdValueChecks -ne 783 -or
        $wave.timescale -ne '1ps' -or $wave.timeUnit -ne 'ns' -or
        $wave.randomSeeds.status -ne 'not_used' -or $wave.rtlSha256 -ne (Get-RtlInputDigest $root @('counter.sv')) -or
        $wave.testInputSha256 -notmatch '^[A-F0-9]{64}$' -or $wave.openCommand -notmatch 'gtkwave') {
        throw 'Expected a successful export bound to the accepted original counter and public test.'
    }
    $table = [IO.File]::ReadAllText($wave.stimulusPath)
    if ($table -notmatch '(?m)^\| Increment \| 30 ns \| 36 ns \| rst_n=1, en=1 \| count=1 \| count=1 \| counter_tb\.sv:22 \|\r?$' -or
        $table -notmatch '(?m)^\| Wrap 255 to 0 \| 2590 ns \| 2596 ns \| rst_n=1, en=1 \| count=0 \| count=0 \| counter_tb\.sv:22 \|\r?$') {
        throw 'The drive and assertion times in the counter table are incorrect.'
    }
    if (-not [IO.File]::Exists($wave.vcdPath) -or
        [IO.File]::ReadAllText($wave.gtkwPath) -notmatch '(?m)^counter_tb\.dut\.count\[7:0\]\r?$' -or
        (Get-RtlInputDigest $root $officialPaths) -ne $originalInputs) {
        throw 'Expected a GTKWave trace list and the unchanged official project inputs.'
    }
    Write-Host 'PASS Exports the native counter stimuli at 36 ns and 2596 ns from the accepted snapshot'

    if ($IsWindows) {
        $deep = Join-Path $root ('reports-' + ('x' * 145))
        $nested = (Invoke-AcceptanceCheck 0 $deep).waveformAcceptance
        if ($nested.status -ne 'ready' -or $nested.sampleCount -ne 261 -or
            $nested.simulate.workingDirectory.Length -le 260 -or
            $nested.rtlSha256 -cne $wave.rtlSha256 -or $nested.testInputSha256 -cne $wave.testInputSha256 -or
            -not [IO.File]::Exists($nested.vcdPath) -or (Test-Path -LiteralPath $nested.simulate.executionDirectory)) {
            throw 'Deep Windows output must preserve the bound acceptance evidence after the temporary execution path is removed.'
        }
        Write-Host 'PASS Leaves accepted GTKWave artifacts in a deep Windows output directory'
    }

    [IO.File]::WriteAllText($holdout, 'module counter_validation_tb; initial $fatal(1, "holdout failed"); endmodule')
    $result = Invoke-AcceptanceCheck 1
    [IO.File]::WriteAllBytes($holdout, $holdoutBytes)
    if ($result.waveformAcceptance.status -ne 'not_run' -or $result.waveformAcceptance.vcdPath) {
        throw 'The export must wait for independent acceptance.'
    }
    Write-Host 'PASS Does not export after an independent validation failure'

    [IO.File]::WriteAllText($observer, 'module counter_wave_observer; initial #1 $fatal(1, "failed during replay"); endmodule')
    $result = Invoke-AcceptanceCheck 0
    [IO.File]::WriteAllBytes($observer, $observerBytes)
    if ($result.waveformAcceptance.status -ne 'replay_failed' -or $result.waveformAcceptance.vcdPath -or
        $result.waveformAcceptance.stimulusPath -or $result.status -ne 'passed') {
        throw 'A replay failure must keep the original verdict and expose no accepted files.'
    }
    Write-Host 'PASS Keeps a failed optional replay out of accepted evidence'

    $settings.Remove('waveformAcceptance')
    $result = Invoke-AcceptanceCheck 0
    if ($result.waveformAcceptance -or [IO.Directory]::Exists((Join-Path $result.runDirectory 'waveform-acceptance'))) {
        throw 'Unconfigured projects should not run an acceptance replay.'
    }
    Write-Host 'PASS Leaves unconfigured projects on their original execution path'

    [IO.File]::WriteAllText((Join-Path $root 'xz_tb.sv'), @'
`timescale 1ns/1ps
module xz_tb #(parameter integer SAMPLE_DELAY = 1) ();
    logic [1:0] data_in;
    wire [1:0] result = data_in;
    integer checked = 0;
    integer used_seed;
    integer seed_state, unused;
    initial begin
        if (!$value$plusargs("TRACE_SEED=%d", used_seed) || used_seed == 0)
            $fatal(1, "expected a runtime seed");
        seed_state = used_seed * `SEED_SCALE;
        unused = $random(seed_state);
        #4 data_in = 2'bxz;
        #(SAMPLE_DELAY) checked = 1;
        if (result !== 2'bxz) $fatal(1, "unexpected four-state result");
        $display("XZ_PASS");
        $finish;
    end
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $root 'xz_observer.sv'), @'
module xz_observer;
    time drive_tick;
    always @(xz_tb.data_in) begin
        drive_tick = $simtime();
        $strobe("RTL_WAVE_DRIVE|%0d|data_in=%b", drive_tick, xz_tb.data_in);
    end
    final begin
        $display("RTL_WAVE_SEED|TRACE_SEED|%0d", xz_tb.used_seed);
        $display("RTL_WAVE_SAMPLE|%0d|%0d|Four-state check|xz|-|result=%b", drive_tick, $simtime(), xz_tb.result);
    end
endmodule
'@)
    $settings.plusArgs = @('+TRACE_SEED=11')
    $settings.regressions = @(@{
        id = 'xz-case'; top = 'xz_tb'; testbenches = @('xz_tb.sv'); defines = @('SEED_SCALE=1')
        parameters = @{ SAMPLE_DELAY = 2 }
        plusArgs = @('+TRACE_SEED=42'); passMarker = 'XZ_PASS'
    })
    $settings.waveformAcceptance = @{
        regression = 'xz-case'; observer = 'xz_observer.sv'; observerTop = 'xz_observer'; expectedSource = 'testbench'; verifyVcd = $true
        signals = @('xz_tb.data_in', 'xz_tb.result')
        locations = @{ xz = @{ file = 'xz_tb.sv'; anchor = 'if (result !== 2''bxz) $fatal(1, "unexpected four-state result");' } }
    }
    $result = Invoke-AcceptanceCheck 0
    $wave = $result.waveformAcceptance
    if ($wave.status -ne 'ready' -or $wave.case -ne 'xz-case' -or $wave.sampleCount -ne 1 -or
        -not $wave.verifyVcd -or $wave.vcdValueChecks -ne 2 -or
        $wave.randomSeeds.values.TRACE_SEED -ne 42 -or '-DSEED_SCALE=1' -notin $wave.compile.arguments -or
        '-Pxz_tb.SAMPLE_DELAY=2' -cnotin $wave.testParameters.compile -or '-Pxz_tb.SAMPLE_DELAY=2' -cnotin $wave.compile.arguments -or
        ($wave.testParameters.simulate -join ' ') -cne '-N <program> +TRACE_SEED=42' -or
        '+TRACE_SEED=42' -cnotin $wave.simulate.arguments -or
        [IO.File]::ReadAllText($wave.stimulusPath) -notmatch '(?m)^\| Four-state check \| 4 ns \| 6 ns \| data_in=XZ \| result=未指定 \| result=XZ \| xz_tb\.sv:\d+ \|\r?$') {
        throw 'The selected regression must retain inherited parameters, seed evidence and four-state values.'
    }
    Write-Host 'PASS Replays one public regression with its real seed and preserves X/Z and unspecified values'

    $settings.regressions[0].plusArgs = @('+TRACE_SEED=43')
    $differentSeed = (Invoke-AcceptanceCheck 0).waveformAcceptance
    if ($differentSeed.status -ne 'ready' -or $differentSeed.randomSeeds.values.TRACE_SEED -ne 43 -or
        $differentSeed.rtlSha256 -cne $wave.rtlSha256 -or $differentSeed.testInputSha256 -ceq $wave.testInputSha256) {
        throw 'Changing just the runtime seed must change the bound test digest and observed seed.'
    }
    Write-Host 'PASS Identifies a changed runtime seed in the acceptance evidence digest'

    $settings.regressions[0].parameters.SAMPLE_DELAY = 3
    $differentDelay = (Invoke-AcceptanceCheck 0).waveformAcceptance
    if ($differentDelay.status -ne 'ready' -or $differentDelay.randomSeeds.values.TRACE_SEED -ne 43 -or
        $differentDelay.rtlSha256 -cne $differentSeed.rtlSha256 -or $differentDelay.testInputSha256 -ceq $differentSeed.testInputSha256 -or
        [IO.File]::ReadAllText($differentDelay.stimulusPath) -notmatch '\| Four-state check \| 4 ns \| 7 ns \|') {
        throw 'A parameter-only change must affect the replay, sample timing, and bound test digest.'
    }
    Write-Host 'PASS Binds the acceptance snapshot to its actual elaboration parameters'

    $xzObserver = Join-Path $root 'xz_observer.sv'
    $xzText = [IO.File]::ReadAllText($xzObserver)
    foreach ($pattern in @('X?','?Z','??')) {
        [IO.File]::WriteAllText($xzObserver,$xzText.Replace('|xz|-|result=%b','|xz|result='+$pattern+'|result=%b'))
        $masked=(Invoke-AcceptanceCheck 0).waveformAcceptance
        $shown=if ($pattern -ceq '??') {'未指定'} else {$pattern}
        $bits=if ($pattern -ceq '??') {2} else {1}
        if ($masked.status -cne 'ready' -or $masked.maskedExpectedValues -ne 1 -or $masked.unspecifiedExpectedBits -ne $bits -or
            !(Select-String -LiteralPath $masked.stimulusPath -SimpleMatch "result=$shown | result=XZ" -Quiet) -or $masked.vcdValueChecks -ne 2) {
            throw "Four-state replay did not preserve the native result for expectation $pattern."
        }
    }
    Write-Host 'PASS Preserves native X/Z observations and distinguishes masked bits from explicitly expected four-state values'
    foreach ($pattern in @('Z?','?X')) {
        [IO.File]::WriteAllText($xzObserver,$xzText.Replace('|xz|-|result=%b','|xz|result='+$pattern+'|result=%b'))
        $invalid=(Invoke-AcceptanceCheck 0).waveformAcceptance
        if ($invalid.status -cne 'invalid_evidence' -or $invalid.diagnostic -notmatch 'disagrees with the recorded expectation' -or $invalid.stimulusPath) {
            throw "Literal X or Z was treated as a wildcard in $pattern."
        }
    }
    foreach ($bad in @(
        $xzText.Replace('|xz|-|result=%b", drive_tick, $simtime(), xz_tb.result);','|xz|result=?Z|result=?Z", drive_tick, $simtime());')
        $xzText.Replace('data_in=%b", drive_tick, xz_tb.data_in);','data_in=?Z", drive_tick);')
        $xzText.Replace('|xz|-|result=%b", drive_tick, $simtime(), xz_tb.result);','|xz|result=?Z|result=0Z", drive_tick, $simtime());')
    )) {
        if ($bad -ceq $xzText) {throw 'Missing the intended four-state test record.'}
        [IO.File]::WriteAllText($xzObserver,$bad)
        $invalid=(Invoke-AcceptanceCheck 0).waveformAcceptance
        if ($invalid.status -cne 'invalid_evidence' -or $invalid.stimulusPath -or $invalid.Contains('maskedExpectedValues')) {
            throw 'An unmeasured or falsely reported bit was accepted under an expectation mask.'
        }
    }
    Write-Host 'PASS Rejects wrong constrained bits, wildcards in measurements and drives, and VCD discrepancies in unconstrained bits'
    $badDrive = $xzText.Replace('data_in=%b", drive_tick, xz_tb.data_in);', 'data_in=01", drive_tick);')
    if ($badDrive -ceq $xzText) { throw 'Expected the drive substitution to find its record.' }
    [IO.File]::WriteAllText($xzObserver, $badDrive)
    $wrongDrive = Invoke-AcceptanceCheck 0
    $wave = $wrongDrive.waveformAcceptance
    if ($wrongDrive.status -ne 'passed' -or $wave.status -ne 'invalid_evidence' -or $wave.vcdPath -or
        $wave.diagnostic -notmatch "Drive record at tick 4000.*data_in.*01.*XZ") {
        throw 'A passing assertion replay with a different driven value must withhold acceptance artifacts.'
    }
    Write-Host 'PASS Rejects a drive log that disagrees with the VCD while preserving the RTL verdict'

    $badSample = $xzText.Replace('xz|-|result=%b", drive_tick, $simtime(), xz_tb.result);',
        'xz|result=10|result=10", drive_tick, $simtime());')
    if ($badSample -ceq $xzText) { throw 'Expected the sample substitution to find its record.' }
    [IO.File]::WriteAllText($xzObserver, $badSample)
    $wrongSample = Invoke-AcceptanceCheck 0
    $wave = $wrongSample.waveformAcceptance
    if ($wrongSample.status -ne 'passed' -or $wave.status -ne 'invalid_evidence' -or $wave.stimulusPath -or
        $wave.diagnostic -notmatch "Sample record at tick 7000.*result.*10.*XZ" -or -not [IO.File]::Exists($wave.samplingLogPath)) {
        throw 'Matching log expectation and measurement cannot overcome a different VCD value.'
    }
    Write-Host 'PASS Rejects matching expected and actual log values when the VCD shows a different value'
}
finally {
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ([IO.Path]::GetDirectoryName($resolved) -eq $temp -and [IO.Path]::GetFileName($resolved) -match '^rtl-acceptance-tests-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
if ($IsWindows) { Write-Host '13 waveform acceptance tests passed.' }
else { Write-Host '12 waveform acceptance tests passed.' }
