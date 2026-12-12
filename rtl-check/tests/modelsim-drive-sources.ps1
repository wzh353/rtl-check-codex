#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$ModelSimBin) {
    try { $ModelSimBin = Split-Path -Parent (Find-RtlExecutable 'vsim') }
    catch { Write-Host 'SKIP ModelSim source and process tests require ModelSim'; return }
}
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-ms-origins-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$source = Join-Path $kit 'examples/evaluation/quadrature'
$project = Join-Path $root 'quadrature'
Copy-Item -LiteralPath $source -Destination $project -Recurse
$inputs = @('quadrature.sv','quadrature_tb.sv','quad_history_tb.sv','quad_observer.sv','spec.txt')
$sourceDigest = Get-RtlInputDigest $source $inputs
$cli = Join-Path $kit 'rtl-check.ps1'
$config = Join-Path $project 'rtlcheck.json'
$tb = Join-Path $project 'quadrature_tb.sv'
$rtl = Join-Path $project 'quadrature.sv'
$observer = Join-Path $project 'quad_observer.sv'
$originalRtl = [IO.File]::ReadAllText($rtl)
$originalTb = [IO.File]::ReadAllText($tb)
$profile = [IO.File]::ReadAllText($config)
$rootA = '$root.quadrature_tb.a = level;'
$rootB = '$root.quadrature_tb.b = level;'
$rooted = $originalTb.Replace('a = level;', $rootA).Replace('b = level;', $rootB).Replace(
    'drive_a(0); drive_b(1); check_step(3, 1, "Two-pin jump");', 'drive_a(0); drive_b(1); drive_b(1); check_step(3, 1, "Two-pin jump");')
$readout = [IO.File]::ReadAllText($observer).Replace('module quad_observer;', ('module quad_observer;' + [Environment]::NewLine + '    timeunit 1fs; timeprecision 1fs;')).Replace('$simtime()', '$time')
$a = 'quadrature_tb.a'
$b = 'quadrature_tb.b'
$clock = 'quadrature_tb.dut.clk'

function Settings {
    $cfg = $profile | ConvertFrom-Json -AsHashtable
    $cfg.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    $cfg.waveformAcceptance.vcdDriveEvent.sources.phase_a.anchor = $rootA
    $cfg.waveformAcceptance.vcdDriveEvent.sources.phase_b.anchor = $rootB
    $cfg.waveformAcceptance.vcdDriveEvent.slots = 3
    return $cfg
}

function Check([string]$Name, $Settings, [string]$Bench = $rooted, [string]$DesignSource = $originalRtl, [string]$ObserverSource = $readout) {
    [IO.File]::WriteAllText($tb, $Bench)
    [IO.File]::WriteAllText($rtl, $DesignSource)
    [IO.File]::WriteAllText($observer, $ObserverSource)
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $Settings -Depth 16))
    $before = Get-RtlInputDigest $project $inputs
    $lines = & pwsh -NoProfile -File $cli check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 65 -Json
    $exitCode = $LASTEXITCODE
    $run = ($lines -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($exitCode -ne 0 -or $run.status -cne 'passed' -or $run.validation.status -cne 'passed' -or $run.error -or
        (Get-RtlInputDigest $project $inputs) -cne $before -or (Get-RtlInputDigest $source $inputs) -cne $sourceDigest -or
        !(Select-String -LiteralPath $run.validation.simulate.stdout -Pattern '^# CHECKED_QUADRATURE_HISTORIES 64$' -Quiet)) {
        throw "$Name should pass the original and independent tests with all inputs preserved. $($run.error) $($run.runDirectory)"
    }
    return $run.waveformAcceptance
}

function Rows([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }

function Reject($Wave, [string]$Reason) {
    if ($Wave.status -cne 'invalid_evidence' -or $Wave.diagnostic -cnotmatch $Reason -or $Wave.vcdPath -or $Wave.gtkwPath -or
        $Wave.stimulusPath -or $Wave.driveEventsPath -or $Wave.eventSamplesPath -or $Wave.captureEventsPath -or $Wave.openCommand) {
        throw "Expected rejected evidence for '$Reason', got '$($Wave.status)' and '$($Wave.diagnostic)'."
    }
}

try {
    $tagged = Settings
    $spec = $tagged.waveformAcceptance.locations.phase.vcdSampleEvent
    [void]$spec.Remove('driveCaptureEdge')
    $tag = 'quadrature_tb.drive_no'
    $spec.driveSequenceSignal = $tag
    $spec.signals += $tag
    $tagged.waveformAcceptance.signals += $tag
    $newline = [Environment]::NewLine
    $numbered = $rooted.Replace('    event phase_driven, checked;', '    event phase_driven, checked;' + $newline + '    integer unsigned drive_no = 0;')
    foreach ($anchor in $rootA,$rootB) {
        $numbered = $numbered.Replace("        $anchor", '        drive_no = drive_no + 1;' + $newline + "        $anchor")
    }
    $tagObserver = $readout.Replace('|position=%b,invalid=%b"', '|position=%b,invalid=%b,drive_no=%b"').Replace(
        'quadrature_tb.position, quadrature_tb.invalid);', "quadrature_tb.position, quadrature_tb.invalid, $tag);")
    $wave = Check 'tagged-origins' $tagged $numbered -ObserverSource $tagObserver
    if ($wave.status -cne 'ready' -or $wave.vcdDriveChecks -ne 9 -or $wave.vcdEventChecks -ne 7) {
        throw "ModelSim must bind both drive sources and the original transaction number. $($wave.status) $($wave.diagnostic)"
    }
    $links = (Rows $wave.eventSamplesPath).drive
    if (($links.sequence -join ',') -cne '1,2,3,4,5,8,9' -or
        ($links.sourceId -join ',') -cne 'phase_b,phase_a,phase_b,phase_a,phase_a,phase_b,phase_b' -or
        @($links | Where-Object method -cne 'sampled_sequence').Count) { throw 'The original transaction numbers resolved to the wrong source.' }
    Write-Host 'PASS ModelSim resolves two original source lines and pairs each assertion through its sampled scoreboard sequence'

    $wave = Check 'origins-and-process' (Settings)
    if ($wave.status -cne 'ready' -or $wave.engine -cne 'modelsim' -or $wave.timescale -cne '1fs' -or
        $wave.vcdDriveChecks -ne 9 -or $wave.vcdEventChecks -ne 7 -or $wave.vcdCaptureChecks -ne 8 -or $wave.vcdCaptureValueChecks -ne 24 -or
        $wave.vcdDriveEvent.sourceMap.Count -ne 2 -or $wave.vcdCaptureEdges.phase.processLocation -cne 'quadrature.sv:4') {
        throw "ModelSim must supply all three timeline views. $($wave.status) $($wave.diagnostic) $($wave.samplingLogPath)"
    }
    $drives = Rows $wave.driveEventsPath
    $captures = Rows $wave.captureEventsPath
    $checks = Rows $wave.eventSamplesPath
    $same = @($drives | Where-Object tick -eq 30000000)
    $at = $captures[6]
    if (($drives.sourceId -join ',') -cne 'phase_b,phase_a,phase_b,phase_a,phase_a,phase_a,phase_b,phase_b,phase_b' -or
        ($same.slot -join ',') -cne '1,2,3' -or (($same | ForEach-Object {$_.values[$a] + $_.values[$b]}) -join ',') -cne '00,01,01' -or
        ($same.valueBeforeWrite -join ',') -cne '1,0,1' -or $same[2].location -cne 'quadrature_tb.sv:18' -or
        $same[2].triggerLocation -cne 'quadrature_tb.sv:19' -or
        ($checks.drive.sequence -join ',') -cne '1,2,3,4,5,8,9' -or
        $at.tick -ne 32000000 -or $at.precedingDriveSequence -ne 8 -or $at.values[$a] -cne '0' -or
        $at.values[$b] -cne '1' -or $at.values[$clock] -cne '1' -or $checks[5].tick -ne 33000000 -or
        $checks[5].drive.meaning -cne 'inputs_at_clock' -or $checks[5].drive.capture.location -cne 'quadrature.sv:4' -or
        $checks[5].values.'quadrature_tb.position' -cne '00000011' -or $checks[5].values.'quadrature_tb.invalid' -cne '1') {
        throw 'The 30 ns drive sequence, 32 ns DUT inputs, or 33 ns original assertion differed.'
    }
    $view = [IO.File]::ReadAllText($wave.gtkwPath)
    if (!$view.Contains($same[2].sourceSignal) -or !$view.Contains($at.sampledSignals[$a]) -or
        !([IO.File]::ReadAllText($wave.stimulusPath).Contains('32 ns，quadrature_tb.dut.clk posedge，quadrature.sv:4'))) {
        throw 'The waveform view and table must include both the source lane and DUT process entry.'
    }
    $proof = $wave.vcdCaptureEdges.phase
    if ($proof.inputPins[$a] -cne 'quadrature_tb.dut.a' -or $proof.inputPins[$b] -cne 'quadrature_tb.dut.b' -or
        $proof.outputPins.'quadrature_tb.position' -cne 'quadrature_tb.dut.position' -or
        $proof.outputDrivers.'quadrature_tb.position' -cne 'quadrature.sv:4' -or $proof.processEntryLocation -cne 'quadrature.sv:5' -or
        $at.pulseSource -cne 'modelsim_process_breakpoint' -or $wave.simulate.arguments -cnotcontains '-debugdb' -or
        $wave.testParameters.simulate -ccontains '-debugdb') { throw 'The ModelSim report must identify the real ports, compiled output driver and original parameters.' }
    Write-Host 'PASS ModelSim proves three same-tick writes, an unchanged write, the DUT inputs at 32 ns, and the 33 ns assertion'

    $immediate = $rooted.Replace('#2; clk = 1;', '#0; clk = 1;').Replace('        #1; clk = 0;', '        #1; clk = 0; #1;')
    $wave = Check 'same-tick-input-and-clock' (Settings) $immediate
    if ($wave.status -cne 'ready') { throw "Expected a capture of the updated pins within the clock tick. $($wave.diagnostic)" }
    $first = (Rows $wave.captureEventsPath)[1]
    if ($first.tick -ne 10000000 -or $first.precedingDriveSequence -ne 1 -or $first.values[$b] -cne '1') {
        throw 'The capture substituted an input from before the clock timestamp.'
    }
    Write-Host 'PASS ModelSim identifies the actual DUT pin value when input drive and clock edge share one timestamp'

    $duplicate = Settings
    $duplicate.waveformAcceptance.locations.invalid = @{
        file='quadrature_tb.sv';anchor='if (invalid !== expected_invalid)'
        vcdSampleEvent=@{trigger='quadrature_tb.checked_invalid';signals=@('quadrature_tb.invalid')
            driveCaptureEdge=$duplicate.waveformAcceptance.locations.phase.vcdSampleEvent.driveCaptureEdge}
    }
    $twoChecks = $rooted.Replace('event phase_driven, checked;', 'event phase_driven, checked, checked_invalid;').Replace(
        '        #1; clk = 0;',
        ('        -> checked_invalid;' + $newline + '        if (invalid !== expected_invalid)' + $newline +
            '            $fatal(1, "Second invalid check");' + $newline + '        #1; clk = 0;'))
    $twoObservers = $readout.Replace('endmodule', @'
    always @(quadrature_tb.checked_invalid)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|invalid|invalid=%b|invalid=%b",
                 drive_tick, $time, quadrature_tb.scene, quadrature_tb.expected_invalid, quadrature_tb.invalid);
endmodule
'@)
    $wave = Check 'shared-process' $duplicate $twoChecks -ObserverSource $twoObservers
    if ($wave.status -cne 'ready' -or $wave.vcdEventChecks -ne 14 -or $wave.vcdCaptureChecks -ne 16 -or
        $wave.vcdCaptureEdges.phase.processEntryLocation -cne $wave.vcdCaptureEdges.invalid.processEntryLocation) {
        throw "Two check locations should share one bound DUT process. $($wave.status) $($wave.diagnostic)"
    }
    Write-Host 'PASS ModelSim lets two assertions use the same compiled process entry with separate input lanes'

    $inline = $originalRtl.Replace('previous <= current;', 'if (rst) previous <= 0; else previous <= current;').Replace(
        '            previous <= 0;', '')
    $wave = Check 'inline-clock-entry' (Settings) -DesignSource $inline
    if ($wave.status -cne 'ready' -or $wave.vcdCaptureChecks -ne 8 -or
        @((Rows $wave.captureEventsPath) | Where-Object tick -eq 1000000).Count -ne 1) {
        throw "ModelSim should capture the first breakpoint on the same original source line. $($wave.status) $($wave.diagnostic)"
    }
    Write-Host 'PASS ModelSim records one process capture when the condition and its assignment share a source line'

    $missing = Settings
    [void]$missing.waveformAcceptance.vcdDriveEvent.sources.Remove('phase_b')
    Reject (Check 'unlisted-origin' $missing) 'has no bound original drive'
    Write-Host 'PASS ModelSim rejects a named drive pulse from a source omitted by its configuration'

    $shadowConfig = Settings
    $shadowConfig.waveformAcceptance.vcdDriveEvent.sources.phase_b.anchor = 'b = level;'
    $shadow = $rooted.Replace("        $rootB", ('        bit b;' + $newline + "        $rootB" + $newline + '        b = level;'))
    Reject (Check 'shadowed-origin' $shadowConfig $shadow) 'explicit \$root'
    Write-Host 'PASS ModelSim rejects a same-named task local as a claimed public drive source'

    $copied = $rooted.Replace('    quadrature dut (.*);', ('    reg a_copy = 0;' + $newline +
        '    always @(a) a_copy <= a;' + $newline + '    quadrature dut (.a(a_copy), .*);'))
    Reject (Check 'copied-input' (Settings) $copied) 'requires one directly connected DUT port'
    Write-Host 'PASS ModelSim rejects a separate stimulus copy even when every assertion observes the same data'

    $wrongProcess = Settings
    $wrongProcess.waveformAcceptance.locations.phase.vcdSampleEvent.driveCaptureEdge.anchor = 'always @( posedge clk ) begin'
    $rival = $originalRtl.Replace('    reg [1:0] previous;', ('    reg [1:0] previous;' + $newline +
        '    reg spare;' + $newline + '    always @( posedge clk ) begin' + $newline + '        spare <= a;' + $newline + '    end'))
    Reject (Check 'unrelated-process' $wrongProcess -DesignSource $rival) 'does not drive checked output'
    Write-Host 'PASS ModelSim uses compiled output provenance to reject a different process on the same DUT clock'

    $ambiguous = $rooted.Replace('#1; clk = 1; #1; clk = 0; rst = 0;', '#1; clk = 1; #0; clk = 0; #0; clk = 1; #1; clk = 0; rst = 0;')
    Reject (Check 'ambiguous-clock' (Settings) $ambiguous) 'Invalid ModelSim DUT process breakpoint|multiple recorded changes'
    Write-Host 'PASS ModelSim rejects multiple DUT clock transitions at one time step as a unique input capture'
} finally {
    if ($EvidenceDir) { Write-Host "ModelSim source and process evidence: $root" }
}
