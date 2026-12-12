#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$ModelSimBin) {
    try { $ModelSimBin = Split-Path -Parent (Find-RtlExecutable 'vsim') }
    catch { Write-Host 'SKIP ModelSim source assertion tests require ModelSim'; return }
}
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-ms-source-' + [guid]::NewGuid().ToString('N')))).FullName
$entry = Join-Path $kit 'rtl-check.ps1'

function Read-Evidence([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }

function Invoke-SourceCheck([string]$Project, [string]$Name, $Settings) {
    $config = Join-Path $Project 'source-assertions.json'
    $Settings.simulator = @{engine='modelsim'; binDirectory=$ModelSimBin}
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $Settings -Depth 20))
    $regressionFiles = @($Settings.regressions | ForEach-Object { $_.testbenches })
    $inputs = @($Settings.sources + $Settings.testbenches + $Settings.validation.testbenches + $regressionFiles |
        Where-Object { $_ })
    $digest = Get-RtlInputDigest $Project $inputs
    $raw = & pwsh -NoProfile -File $entry check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 55 -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or ($Settings.validation -and $run.validation.status -cne 'passed') -or
        (Get-RtlInputDigest $Project $inputs) -cne $digest) {
        throw "$Name must pass the original simulation and keep the input files intact. $($run.error) $($run.initial.diagnostic) $($run.runDirectory)"
    }
    return $run.waveformAcceptance
}

function Assert-Rejected($Wave, [string]$Diagnostic) {
    if ($Wave.status -cne 'invalid_evidence' -or $Wave.diagnostic -cnotmatch $Diagnostic -or $Wave.vcdPath -or $Wave.gtkwPath -or
        $Wave.stimulusPath -or $Wave.eventSamplesPath -or $Wave.driveEventsPath -or $Wave.openCommand) {
        throw "Expected rejection matching '$Diagnostic'. Got '$($Wave.status)' and '$($Wave.diagnostic)'. $($Wave.samplingLogPath)"
    }
}

try {
    $counter = Join-Path $root 'counter'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/counter') -Destination $counter -Recurse
    $settings = Read-Evidence (Join-Path $counter 'modelsim-assertion-waveform.json')
    $wave = Invoke-SourceCheck $counter 'counter-original' $settings
    $nativeArgs = $wave.simulate.arguments
    $validReplayMode = switch -CaseSensitive ($wave.modelsimReplayMode) {
        'batch' { $nativeArgs -ccontains '-batch' -and $nativeArgs -ccontains '-syncio' -and $nativeArgs -cnotcontains '-c' }
        'console' { $nativeArgs -ccontains '-c' -and $nativeArgs -cnotcontains '-batch' -and $nativeArgs -cnotcontains '-syncio' }
    }
    if ($wave.status -cne 'ready' -or $wave.observerSha256 -or $wave.vcdModelSimAssertionChecks -ne 261 -or
        $wave.vcdValueChecks -ne 1044 -or $wave.vcdDriveChecks -ne 261 -or $wave.timescale -cne '1fs' -or
        $wave.sourceAssertion.expectedOperand -cne 'expected_count' -or $wave.sourceAssertion.driveCompletionLocation -cne 'counter_tb.sv:19' -or
        $wave.compile.arguments -cnotcontains '-linedebug' -or $wave.testParameters.compile -ccontains '-linedebug' -or
        !$validReplayMode -or $wave.testParameters.simulate -cnotcontains '-c' -or $wave.testParameters.simulate -ccontains '-batch') {
        throw "The original counter needs 261 verified ModelSim breakpoint samples. $($wave.status) $($wave.diagnostic) $($wave.samplingLogPath)"
    }
    $samples = @(Read-Evidence $wave.eventSamplesPath)
    foreach ($reference in @(@(2, 36000000, '00000001'), @(257, 2586000000, '11111111'), @(258, 2596000000, '00000000'))) {
        $sample = $samples[$reference[0]]
        if ($sample.tick -ne $reference[1] -or $sample.values.'counter_tb.count' -cne $reference[2] -or
            $sample.expectedValues.'counter_tb.count' -cne $reference[2] -or $sample.location -cne 'counter_tb.sv:22' -or
            $sample.sampleSource -cne 'modelsim_source_assertion' -or $sample.drive.method -cne 'modelsim_source') {
            throw 'The counter operands or original assertion time differ.'
        }
    }
    $table = [IO.File]::ReadAllText($wave.stimulusPath)
    foreach ($reference in @(@(30,36,1), @(2590,2596,0))) {
        $row = "| $($reference[0]) ns | $($reference[1]) ns | counter_tb.rst_n=1, counter_tb.en=1 | counter_tb.count=$($reference[2]) | counter_tb.count=$($reference[2]) | counter_tb.sv:22 |"
        if (!$table.Contains($row)) { throw "The waveform table is missing $row" }
    }
    Write-Host 'PASS ModelSim reads 261 original automatic task-local operands and preserves the counter enable and wrap checks'

    $settings.waveformAcceptance.vcdDriveEvent.anchor = 'rst_n = reset_released;'
    Assert-Rejected (Invoke-SourceCheck $counter 'early-drive' $settings) 'final input assignment'
    Write-Host 'PASS ModelSim rejects a drive anchor that precedes another selected input write'

    $credit = Join-Path $root 'credit'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/credit-pool') -Destination $credit -Recurse
    $settings = Read-Evidence (Join-Path $credit 'modelsim-staged-waveform.json')
    $sites = $settings.waveformAcceptance.locations
    $settings.waveformAcceptance.locations = [ordered]@{balance=$sites.balance; handshake=$sites.handshake}
    $creditWave = Invoke-SourceCheck $credit 'pre-post-credit' $settings
    if ($creditWave.status -cne 'ready' -or $creditWave.vcdDriveChecks -ne 59 -or
        $creditWave.vcdModelSimAssertionChecks -ne 118 -or $creditWave.vcdValueChecks -ne 531 -or
        ($creditWave.sourceAssertion.checks.id -join ',') -cne 'handshake,balance') {
        throw "Credit replay lost a source check or the source order. $($creditWave.diagnostic) $($creditWave.samplingLogPath)"
    }
    $creditSamples = @(Read-Evidence $creditWave.eventSamplesPath)
    for ($index = 0; $index -lt 59; $index++) {
        $before = $creditSamples[2*$index]
        $after = $creditSamples[2*$index+1]
        $driveTick = 10000000L * ($index + 1)
        if ($before.site -cne 'handshake' -or $after.site -cne 'balance' -or $before.drive.tick -ne $driveTick -or
            $after.drive.tick -ne $driveTick -or $before.drive.sequence -ne ($index + 1) -or
            $after.drive.sequence -ne ($index + 1) -or $before.tick -ne ($driveTick+1000000) -or
            $after.tick -ne ($driveTick+6000000)) { throw "Wrong pair for source drive $($index + 1)." }
    }
    if ($creditSamples[4].values.'credit_staged_tb.take_ok' -cne '1' -or $creditSamples[4].values.'credit_staged_tb.give_ok' -cne '1' -or
        $creditSamples[5].values.'credit_staged_tb.free_slots' -cne '11' -or $creditSamples[5].values.'credit_staged_tb.used_slots' -cne '00') {
        throw 'The reset-cycle handshake and balance must come from the original assertion times.'
    }
    Write-Host 'PASS ModelSim pairs every credit drive with its original pre-edge and post-edge checks in source order'

    $packed = [IO.Directory]::CreateDirectory((Join-Path $root 'packed')).FullName
    [IO.File]::WriteAllText((Join-Path $packed 'echo.sv'), @'
module echo_word(input wire [3:0] stimulus, output wire [1:0] upper, output wire [1:0] lower);
    assign {upper, lower} = stimulus;
endmodule
'@)
    $testbench = @'
`timescale 1ns/1ps
module packed_tb;
    reg [3:0] stimulus = 0;
    wire [1:0] upper, lower;
    echo_word dut (.*);
    task automatic step(input [3:0] driven, input [3:0] expected);
        stimulus = driven;
        #0;
        if ({upper, lower} !== expected)
            $fatal(1, "packed mismatch");
    endtask
    initial begin
        #10;
        step(4'b0z1x, 4'b0z1x);
        step(4'b10x1, 4'b10x1);
        $display("PACKED_PASS");
        $finish;
    end
endmodule
'@
    $tb = Join-Path $packed 'packed_tb.sv'
    [IO.File]::WriteAllText($tb,$testbench)
    $settings = @{top='packed_tb';sources=@('echo.sv');testbenches=@('packed_tb.sv');passMarker='PACKED_PASS';
        waveformAcceptance=@{signals=@('packed_tb.stimulus','packed_tb.upper','packed_tb.lower');expectedSource='testbench';verifyVcd=$true;
            modelsimAssertion=@{randomSeeds=@{}};vcdDriveEvent=@{file='packed_tb.sv';anchor='stimulus = driven;';signals=@('packed_tb.stimulus');slots=2};
            locations=@{word=@{file='packed_tb.sv';anchor='if ({upper, lower} !== expected)';vcdSampleEvent=@{signals=@('packed_tb.upper','packed_tb.lower');slots=2}}}}}
    $word = Invoke-SourceCheck $packed 'same-tick' $settings
    if ($word.status -cne 'ready' -or $word.vcdModelSimAssertionChecks -ne 2 -or $word.vcdDriveChecks -ne 2) {
        throw "Expected two original samples at one tick. $($word.status) $($word.diagnostic) $($word.samplingLogPath)"
    }
    $samples = @(Read-Evidence $word.eventSamplesPath)
    if (($samples.tick -join ',') -cne '10000000,10000000' -or ($samples.slot -join ',') -cne '1,2' -or
        ($samples.drive.sequence -join ',') -cne '1,2' -or $samples[0].values.'packed_tb.upper' -cne '0Z' -or
        $samples[0].expectedValues.'packed_tb.upper' -cne '0Z' -or $samples[0].expectedValues.'packed_tb.lower' -cne '1X' -or
        $samples[1].expectedValues.'packed_tb.lower' -cne 'X1') { throw 'The packed four-state samples lost their order or bits.' }
    Write-Host 'PASS ModelSim records two same-tick pairs and preserves the concatenated four-state operands in each slot'

    [IO.File]::WriteAllText($tb, $testbench.Replace('#10;', '#0;'))
    $startup = Invoke-SourceCheck $packed 'startup' $settings
    if ($startup.status -cne 'ready' -or $startup.vcdSource -cne 'modelsim_wlf' -or $startup.vcdModelSimAssertionChecks -ne 2 -or
        (@(Read-Evidence $startup.eventSamplesPath).tick -join ',') -cne '0,0') {
        throw "Expected both tick-zero source samples from native WLF. $($startup.diagnostic) $($startup.samplingLogPath)"
    }
    Write-Host 'PASS ModelSim keeps both original checks when the replay finishes at tick zero'

    $combined = @'
        if ({upper, lower} !== expected)
            $fatal(1, "packed mismatch");
'@
    $split = @'
        if (upper !== expected_upper) $fatal(1, "upper mismatch");
        if (lower !== expected_lower)
            $fatal(1, "lower mismatch");
'@
    $staged = ($testbench -creplace '\r','').Replace(($combined -creplace '\r',''),($split -creplace '\r','')).Replace(
        '        stimulus = driven;', "        logic [1:0] expected_upper, expected_lower;`n        expected_upper = expected[3:2];`n        expected_lower = expected[1:0];`n        stimulus = driven;")
    $stagedSettings = ($settings | ConvertTo-Json -Depth 20) | ConvertFrom-Json -AsHashtable
    $stagedSettings.waveformAcceptance.locations = [ordered]@{
        lower=@{file='packed_tb.sv';anchor='if (lower !== expected_lower)';vcdSampleEvent=@{signals=@('packed_tb.lower');slots=2}}
        upper=@{file='packed_tb.sv';anchor='if (upper !== expected_upper) $fatal(1, "upper mismatch");';vcdSampleEvent=@{signals=@('packed_tb.upper');slots=2}}
    }
    [IO.File]::WriteAllText($tb,$staged.Replace('#10;', '#0;'))
    $sameTick = Invoke-SourceCheck $packed 'two-source-sites-at-zero' $stagedSettings
    if ($sameTick.status -cne 'ready' -or $sameTick.vcdSource -cne 'modelsim_wlf' -or $sameTick.vcdValueChecks -ne 10 -or
        $sameTick.vcdDriveChecks -ne 2 -or $sameTick.vcdModelSimAssertionChecks -ne 4) {
        throw "Expected two checks per drive at startup. $($sameTick.diagnostic) $($sameTick.samplingLogPath)"
    }
    $samples = @(Read-Evidence $sameTick.eventSamplesPath)
    if (($samples.tick -join ',') -cne '0,0,0,0' -or ($samples.site -join ',') -cne 'upper,lower,upper,lower' -or
        ($samples.slot -join ',') -cne '1,1,2,2' -or ($samples.drive.sequence -join ',') -cne '1,1,2,2' -or
        $samples[0].expectedValues.'packed_tb.upper' -cne '0Z' -or $samples[1].expectedValues.'packed_tb.lower' -cne '1X') {
        throw 'The four startup assertions lost distinct slots, drive order, or their original four-state operands.'
    }
    Write-Host 'PASS ModelSim distinguishes two original check sites per drive and keeps four-state operands at tick zero'

    $afterUpper = '        if (lower !== expected_lower)'
    [IO.File]::WriteAllText($tb,$staged.Replace($afterUpper,"        stimulus = expected;`n$afterUpper"))
    Assert-Rejected (Invoke-SourceCheck $packed 'new-input-write-between-checks' $stagedSettings) 'cannot bind drive to check through'
    Write-Host 'PASS ModelSim declines to pair a second comparison across another selected input write'

    $earlyFinish = @'
    initial begin
        #15;
        $display("PACKED_PASS");
        $finish;
    end
endmodule
'@
    $early = $staged.Replace($afterUpper,"        #20;`n$afterUpper").Replace('endmodule',$earlyFinish)
    [IO.File]::WriteAllText($tb,$early)
    Assert-Rejected (Invoke-SourceCheck $packed 'missing-second-check' $stagedSettings) 'ended with an unmatched original drive'
    Write-Host 'PASS ModelSim rejects an early successful finish before the last original check of a drive'

    $shadow = $testbench.Replace('        stimulus = driven;', "        logic [1:0] upper;`n        upper = expected[3:2];`n        stimulus = driven;")
    [IO.File]::WriteAllText($tb,$shadow)
    Assert-Rejected (Invoke-SourceCheck $packed 'shadow-output' $settings) 'does not resolve to selected output'
    $shadow = $testbench.Replace('        stimulus = driven;', "        logic [3:0] stimulus;`n        packed_tb.stimulus = driven;`n        stimulus = driven;")
    [IO.File]::WriteAllText($tb,$shadow)
    Assert-Rejected (Invoke-SourceCheck $packed 'shadow-input' $settings) 'does not resolve to selected input'
    Write-Host 'PASS ModelSim rejects local drive and assertion operands shadowing configured same-value module signals'

    [IO.File]::WriteAllText($tb,$testbench.Replace('input [3:0] expected','input [4:0] expected'))
    Assert-Rejected (Invoke-SourceCheck $packed 'different-width' $settings) 'has a different packed width'
    Write-Host 'PASS ModelSim rejects ambiguous expected width even when the HDL assertion passes'

    $seeded = $testbench.Replace('    initial begin', @'
    integer seed, noise;
    initial begin
        if (!$value$plusargs("seed=%d", seed)) $fatal(1);
        noise = $random(seed);
'@)
    [IO.File]::WriteAllText($tb,$seeded)
    $settings.plusArgs = @('+seed=41')
    Assert-Rejected (Invoke-SourceCheck $packed 'undeclared-seed' $settings) 'An HDL random call'
    $settings.waveformAcceptance.modelsimAssertion.randomSeeds = @{seed='42'}
    Assert-Rejected (Invoke-SourceCheck $packed 'wrong-seed' $settings) 'absent from the original simulation arguments'
    $settings.waveformAcceptance.modelsimAssertion.randomSeeds = @{seed='41'}
    $seededWave = Invoke-SourceCheck $packed 'declared-seed' $settings
    if ($seededWave.status -cne 'ready' -or $seededWave.randomSeeds.source -cne 'configuration' -or
        $seededWave.randomSeeds.values.seed -cne '41') { throw "ModelSim lost the matched original simulation seed. $($seededWave.diagnostic)" }
    Write-Host 'PASS ModelSim publishes declared seeds when they match the original +plusargs'
} finally {
    if (!$EvidenceDir -and [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($root)) -ceq [IO.Path]::GetFullPath($parent).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-ms-source-[0-9a-f]{32}$') { Remove-Item -LiteralPath $root -Recurse -Force }
}
