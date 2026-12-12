#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$ModelSimBin) {
    try { $ModelSimBin = Split-Path -Parent (Find-RtlExecutable 'vsim') }
    catch { Write-Host 'SKIP ModelSim assertion events require ModelSim'; return }
}
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-ms-events-' + [guid]::NewGuid().ToString('N').Substring(0,10)))).FullName
$project = Join-Path $root 'sticky-status'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/sticky-status') -Destination $project -Recurse
$cli = Join-Path $kit 'rtl-check.ps1'
$config = Join-Path $project 'rtlcheck.json'
$tb = Join-Path $project 'sticky_status_tb.sv'
$observer = Join-Path $project 'sticky_observer.sv'
$profile = [IO.File]::ReadAllText($config)
$originalTb = [IO.File]::ReadAllText($tb)
$originalObserver = [IO.File]::ReadAllText($observer)
$signal = 'sticky_status_tb.status'

function Settings {
    $value = $profile | ConvertFrom-Json -AsHashtable
    $value.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    return $value
}

function Run-Check($Settings, [string]$Name, [int]$ExpectedExit = 0) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $Settings -Depth 16))
    $lines = & pwsh -NoProfile -File $cli check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 60 -Json
    $code = $LASTEXITCODE
    $report = ($lines -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit -or $report.error) { throw "$Name expected exit $ExpectedExit, got $code. $($report.error)" }
    return $report
}

function Assert-Rejected($Run, [string]$Reason) {
    $wave = $Run.waveformAcceptance
    if ($Run.status -cne 'passed' -or $wave.status -cne 'invalid_evidence' -or $wave.diagnostic -cnotmatch $Reason -or
        $wave.vcdPath -or $wave.gtkwPath -or $wave.stimulusPath -or $wave.eventSamplesPath -or $wave.openCommand) {
        throw "Expected evidence rejection for '$Reason'. Got '$($wave.status)' and '$($wave.diagnostic)'."
    }
}

try {
    $inputs = @('sticky_status.sv','sticky_status_tb.sv','sticky_history_tb.sv','sticky_observer.sv')
    $before = Get-RtlInputDigest $project $inputs
    $run = Run-Check (Settings) 'assertion-events'
    $wave = $run.waveformAcceptance
    if ($run.validation.status -cne 'passed' -or $wave.status -cne 'ready' -or $wave.engine -cne 'modelsim' -or
        $wave.timescale -cne '1fs' -or $wave.vcdEventChecks -ne 7 -or $wave.vcdSettledDifferenceSamples -ne 2 -or
        $wave.vcdSampleEvents.bus.binding -cne 'modelsim_breakpoint' -or
        $wave.vcdSampleEvents.bus.triggerLocation -cne 'sticky_status_tb.sv:14' -or
        $wave.vcdSampleEvents.bus.assertionLocation -cne 'sticky_status_tb.sv:15' -or
        (Get-RtlInputDigest $project $inputs) -cne $before -or ![IO.File]::Exists($wave.gtkwPath)) {
        throw "Expected ModelSim to capture the original assertion sequence. $($wave.status) $($wave.diagnostic) $($run.runDirectory)"
    }
    $rows = [IO.File]::ReadAllText($wave.eventSamplesPath) | ConvertFrom-Json -AsHashtable
    if ($rows.Count -ne 7 -or ($rows.tick -join ',') -cne '10000000,10000000,20000000,21000000,22000000,25000000,25000000' -or
        ($rows.slot -join ',') -cne '1,2,1,1,1,1,2' -or ($rows.sequence -join ',') -cne '1,2,3,4,5,6,7' -or
        (($rows | ForEach-Object {$_.values[$signal]}) -join ',') -cne '01,11,10,1Z,1X,10,00' -or
        $rows[0].settledDifferences[$signal] -cne '11' -or $rows[5].settledDifferences[$signal] -cne '00' -or
        $rows[0].sampledSignals[$signal] -ceq $rows[1].sampledSignals[$signal]) { throw 'Assertion slots or four-state values differ from the original simulation.' }
    $view = [IO.File]::ReadAllLines($wave.gtkwPath)
    if ($view -cnotcontains ($rows[0].sampledSignals[$signal] + '[1:0]') -or
        $view -cnotcontains ($rows[1].sampledSignals[$signal] + '[1:0]') -or
        $wave.testParameters.compile -ccontains '-linedebug' -or $wave.compile.arguments -cnotcontains '-linedebug') {
        throw 'GTKWave did not select both native slots or replay changed the accepted test parameters.'
    }
    Write-Host 'PASS ModelSim binds seven checks to the original assertion and keeps two distinct same-tick slots and X/Z'

    $small = Settings
    $small.waveformAcceptance.locations.bus.vcdSampleEvent.slots = 1
    Assert-Rejected (Run-Check $small 'not-enough-slots') 'vcdSampleEvent.slots to at least 2'
    Write-Host 'PASS ModelSim rejects same-tick capture with too few slots'

    [IO.File]::WriteAllText($observer, $originalObserver.Replace('sticky_status_tb.expected, sticky_status_tb.status',
        '(sticky_status_tb.scene == "Live request before latch" ? 2''b11 : sticky_status_tb.expected), (sticky_status_tb.scene == "Live request before latch" ? 2''b11 : sticky_status_tb.status)'))
    Assert-Rejected (Run-Check (Settings) 'observer-reports-settled') "sampled 01. Observer logged '11'"
    [IO.File]::WriteAllText($observer, $originalObserver)
    Write-Host 'PASS ModelSim rejects an observer that substitutes the end-of-tick value for the assertion value'

    [IO.File]::WriteAllText($tb, $originalTb.Replace('-> checked_status;', "-> checked_status;`n        #0;"))
    Assert-Rejected (Run-Check (Settings) 'detached-assertion') 'directly before'
    [IO.File]::WriteAllText($tb, $originalTb)
    Write-Host 'PASS ModelSim requires the event statement directly before the original executable check'

    $extraPulse = $originalTb.Replace('sticky_status dut (.*);', 'sticky_status dut (.*); initial #7 -> checked_status;')
    [IO.File]::WriteAllText($tb, $extraPulse)
    [IO.File]::WriteAllText($observer, $originalObserver.Replace('always @(sticky_status_tb.checked_status) begin',
        'always @(sticky_status_tb.checked_status) if (drive_tick != 0) begin'))
    Assert-Rejected (Run-Check (Settings) 'unbound-pulse') 'event pulse.*7000000'
    [IO.File]::WriteAllText($tb, $originalTb)
    [IO.File]::WriteAllText($observer, $originalObserver)
    Write-Host 'PASS ModelSim rejects a native named event pulse omitted by both the check site and observer'

    $shadow = $originalTb.Replace('        -> checked_status;', "        -> sticky_status_tb.checked_status;`n        -> checked_status;").
        Replace('        expected = value;', "        event checked_status;`n        expected = value;")
    [IO.File]::WriteAllText($tb, $shadow)
    $run = Run-Check (Settings) 'same-tick-shadow'
    Assert-Rejected $run 'did not occur.*between.*breakpoints'
    if (@(Select-String -LiteralPath $run.waveformAcceptance.samplingLogPath -Pattern '^# RTL_WAVE_SAMPLE\|' -CaseSensitive).Count -ne 7) {
        throw 'The shadow case must still produce all seven observer samples.'
    }
    [IO.File]::WriteAllText($tb, $originalTb)
    Write-Host 'PASS ModelSim rejects a shadowed event even when the correct event pulses at the same ticks'

    $alternate = Settings
    $relative = 'tb copies/sticky [phase].sv'
    $nested = Join-Path $project $relative
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($nested))
    [IO.File]::WriteAllText($nested, $originalTb.Replace('        if (status !== expected)',
        "        // The immediate check still starts at the next executable line.`n`n        assert (status === expected) else"))
    $alternate.testbenches = @($relative)
    $alternate.waveformAcceptance.locations.bus.file = $relative
    $alternate.waveformAcceptance.locations.bus.anchor = 'assert (status === expected) else'
    $immediate = (Run-Check $alternate 'immediate-check').waveformAcceptance
    if ($immediate.status -cne 'ready' -or $immediate.vcdEventChecks -ne 7 -or
        $immediate.vcdSampleEvents.bus.triggerLocation -cne "${relative}:14" -or
        $immediate.vcdSampleEvents.bus.assertionLocation -cne "${relative}:17") {
        throw "ModelSim immediate assertion binding failed. $($immediate.status) $($immediate.diagnostic)"
    }
    Write-Host 'PASS ModelSim binds immediate assertions across comment lines in a quoted nested testbench path'

    [IO.File]::WriteAllText($observer, $originalObserver.Replace('endmodule', "    initial #12000000 `$error(`"Replay-only failure`");`nendmodule"))
    $run = Run-Check (Settings) 'replay-simulation-error'
    if ($run.status -cne 'passed' -or $run.waveformAcceptance.status -cne 'replay_failed' -or $run.waveformAcceptance.vcdPath -or
        $run.waveformAcceptance.diagnostic -cnotmatch 'Replay-only failure') { throw 'An actual ModelSim simulation error must block replay acceptance.' }
    [IO.File]::WriteAllText($observer, $originalObserver)
    Write-Host 'PASS ModelSim still rejects real simulation errors during assertion replay'

    [IO.File]::WriteAllText((Join-Path $project 'word_link.sv'), @'
module word_link(input [3:0] drive_value, output [3:0] sampled);
    assign sampled = drive_value;
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $project 'two_words_tb.sv'), @'
`timescale 1ns/1ps
module word_tb #(parameter [3:0] FIRST = 0, SECOND = 0);
    reg [3:0] drive_value, expected;
    wire [3:0] sampled;
    event checked;
    word_link dut (.*);
    task automatic check_word(input [3:0] value);
        drive_value = value;
        expected = value;
        #0;
        -> checked;
        if (sampled !== expected)
            $fatal(1, "Instance read differs");
        #0;
    endtask
    initial begin
        #10;
        check_word(FIRST);
        check_word(SECOND);
    end
endmodule
module two_words_tb;
    reg started = 0;
    word_tb #(.FIRST(4'bx01z), .SECOND(4'b10zx)) left();
    word_tb #(.FIRST(4'b0110), .SECOND(4'bzx11)) right();
    initial begin
        #9 started = 1;
        #2;
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $project 'two_words_observer.sv'), @'
`timescale 1fs/1fs
module two_words_observer;
    time drive_tick;
    initial $display("RTL_WAVE_SEED|none");
    always @(posedge two_words_tb.started) begin
        drive_tick = $time;
        $display("RTL_WAVE_DRIVE|%0d|started=%b", drive_tick, two_words_tb.started);
    end
    always @(two_words_tb.left.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|Left instance|left|two_words_tb.left.sampled=%b|two_words_tb.left.sampled=%b",
            drive_tick, $time, two_words_tb.left.expected, two_words_tb.left.sampled);
    always @(two_words_tb.right.checked)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|Right instance|right|two_words_tb.right.sampled=%b|two_words_tb.right.sampled=%b",
            drive_tick, $time, two_words_tb.right.expected, two_words_tb.right.sampled);
endmodule
'@)
    $duplicate = @{top='two_words_tb';sources=@('word_link.sv');testbenches=@('two_words_tb.sv');simulator=(Settings).simulator
        waveformAcceptance=@{observer='two_words_observer.sv';observerTop='two_words_observer';expectedSource='testbench';verifyVcd=$true
            signals=@('two_words_tb.started','two_words_tb.left.sampled','two_words_tb.right.sampled');locations=[ordered]@{}}}
    foreach ($side in 'left','right') {
        $duplicate.waveformAcceptance.locations[$side] = @{file='two_words_tb.sv';anchor='if (sampled !== expected)'
            vcdSampleEvent=@{trigger="two_words_tb.$side.checked";signals=@("two_words_tb.$side.sampled");slots=2}}
    }
    $parallel = (Run-Check $duplicate 'duplicate-source-instances').waveformAcceptance
    if ($parallel.status -cne 'ready' -or $parallel.vcdEventChecks -ne 4 -or $parallel.vcdSettledDifferenceSamples -ne 2) {
        throw "ModelSim did not keep the two assertion instances distinct. $($parallel.status) $($parallel.diagnostic)"
    }
    $parallelRows = [IO.File]::ReadAllText($parallel.eventSamplesPath) | ConvertFrom-Json -AsHashtable
    foreach ($side in 'left','right') {
        $perSide = @($parallelRows | Where-Object site -CEQ $side)
        $bits = ($perSide | ForEach-Object {$_.values["two_words_tb.$side.sampled"]}) -join ','
        $expected = if ($side -ceq 'left') { 'X01Z,10ZX' } else { '0110,ZX11' }
        if ($bits -cne $expected -or ($perSide.tick -join ',') -cne '10000000,10000000' -or ($perSide.slot -join ',') -cne '1,2') {
            throw "ModelSim attached the wrong instance values or slot to '$side'."
        }
    }
    Write-Host 'PASS ModelSim distinguishes four simultaneous checks from two instances of the same testbench source lines'

    [IO.File]::WriteAllText((Join-Path $project 'sticky_history_tb.sv'), 'module sticky_history_tb; initial $fatal(1,"Independent check failed"); endmodule')
    $bad = Run-Check (Settings) 'independent-validation' 1
    if ($bad.initial.status -cne 'passed' -or $bad.validation.status -cne 'failed' -or $bad.waveformAcceptance.status -cne 'not_run' -or
        $bad.waveformAcceptance.eventSamplesPath) { throw 'ModelSim event replay must wait for independent acceptance.' }
    Write-Host 'PASS ModelSim assertion event export remains downstream of independent validation'
}
finally {
    if ($EvidenceDir) { Write-Host "EVIDENCE $root" }
    elseif ([IO.Path]::GetDirectoryName($root) -ceq [IO.Path]::GetFullPath($parent).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-ms-events-[0-9a-f]{10}$') { Remove-Item -LiteralPath $root -Recurse -Force }
}
