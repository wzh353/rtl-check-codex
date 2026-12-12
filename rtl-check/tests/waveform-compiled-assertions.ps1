#requires -Version 7.2
param([string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$name = 'rtl-compiled-assertions-' + [guid]::NewGuid().ToString('N')
$root = [IO.Directory]::CreateDirectory((Join-Path $temp $name)).FullName
$out = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { Join-Path $root 'runs' }

function Read-TraceData([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }

function Invoke-CompiledCheck([string]$Project, $Settings) {
    $config = Join-Path $Project 'replay.json'
    [IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $Settings -Depth 20))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir $out -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed') { throw "The original public tests did not pass. $($run.error) $($run.initial.diagnostic)" }
    return $run
}

function Assert-CompiledEvidenceRejected($Run, [string]$Diagnostic) {
    $wave = $Run.waveformAcceptance
    if ($wave.status -cne 'invalid_evidence' -or $wave.diagnostic -notmatch $Diagnostic -or $wave.vcdPath -or
        $wave.gtkwPath -or $wave.stimulusPath -or $wave.eventSamplesPath -or $wave.i2sLedgerPath) {
        throw "Expected invalid evidence matching $Diagnostic, got $($wave.status) $($wave.diagnostic)."
    }
}

try {
    $counter = Join-Path $root 'counter'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/counter') -Destination $counter -Recurse
    $settings = Read-TraceData (Join-Path $counter 'compiled-assertion-waveform.json')
    $inputs = @('counter.sv','counter_tb.sv','counter_validation_tb.sv','spec.txt')
    $digest = Get-RtlInputDigest $counter $inputs
    $run = Invoke-CompiledCheck $counter $settings
    $wave = $run.waveformAcceptance
    if ($run.validation.status -cne 'passed' -or $wave.status -cne 'ready' -or $wave.observerSha256 -or
        $wave.vcdCompiledAssertionChecks -ne 261 -or $wave.vcdDriveChecks -ne 261 -or $wave.vcdValueChecks -ne 1044 -or
        $wave.sourceProgram.binding -cne 'icarus_compiled_assertion' -or $wave.sourceProgram.expectedWidth -ne 8 -or
        $wave.sourceProgram.originalSha256 -cne (Get-FileHash -LiteralPath $wave.sourceProgram.originalPath).Hash -or
        $wave.sourceProgram.replaySha256 -cne (Get-FileHash -LiteralPath $wave.sourceProgram.replayPath).Hash -or
        $wave.sourceProgram.originalSha256 -ceq $wave.sourceProgram.replaySha256 -or
        (Get-RtlInputDigest $counter $inputs) -cne $digest) { throw "Incomplete original counter proof. $($wave.diagnostic)" }
    $events = @(Read-TraceData $wave.eventSamplesPath)
    $drives = @(Read-TraceData $wave.driveEventsPath)
    $rows = [IO.File]::ReadAllText($wave.stimulusPath)
    if ($events.Count -ne 261 -or $drives.Count -ne 261 -or $events[2].tick -ne 36000 -or $events[2].drive.tick -ne 30000 -or
        $events[257].tick -ne 2586000 -or $events[258].tick -ne 2596000 -or $events[258].drive.tick -ne 2590000 -or
        $drives[2].values.'counter_tb.rst_n' -cne '1' -or $drives[2].values.'counter_tb.en' -cne '1' -or
        $drives[258].values.'counter_tb.rst_n' -cne '1' -or $drives[258].values.'counter_tb.en' -cne '1' -or
        !$rows.Contains('| step #259 | 2590 ns | 2596 ns | counter_tb.rst_n=1, counter_tb.en=1 | counter_tb.count=0 | counter_tb.count=0 | counter_tb.sv:22 |')) {
        throw 'The original counter data or its actual assertion times differ.'
    }
    foreach ($item in @(@(2,'00000001'),@(257,'11111111'),@(258,'00000000'))) {
        $row = $events[$item[0]]
        if ($row.sampleSource -cne 'native_compiled_assertion' -or $row.drive.method -cne 'compiled_source' -or
            $row.values.'counter_tb.count' -cne $item[1] -or $row.expectedValues.'counter_tb.count' -cne $item[1]) { throw 'The compared operands differ.' }
    }
    Write-Host 'PASS Exports all 261 checks of the untouched counter, including its automatic task-local expected operand and wraparound'

    $settings.waveformAcceptance.vcdDriveEvent.anchor = 'rst_n = reset_released;'
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $counter $settings) 'selected input is stored again'
    $settings.waveformAcceptance.vcdDriveEvent.anchor = 'en = enable;'
    Write-Host 'PASS Rejects a drive anchor preceding a later assignment to another captured input'

    $settings.waveformAcceptance.locations.step.vcdSampleEvent.signals = @('counter_tb.en')
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $counter $settings) 'direct full-width !== comparison'
    Write-Host 'PASS Requires the captured output to be the actual operand of the original comparison'

    $watchdog = Join-Path $root 'watchdog'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/watchdog') -Destination $watchdog -Recurse
    $stagedSettings = Read-TraceData (Join-Path $watchdog 'icarus-staged-waveform.json')
    $locations = $stagedSettings.waveformAcceptance.locations
    $stagedSettings.waveformAcceptance.locations = [ordered]@{updated=$locations.updated; held=$locations.held}
    $inputs = @('tick_watchdog.sv','tick_watchdog_tb.sv','tick_watchdog_staged_tb.sv','tick_watchdog_validation_tb.sv','spec.txt')
    $digest = Get-RtlInputDigest $watchdog $inputs
    $stagedRun = Invoke-CompiledCheck $watchdog $stagedSettings
    $stagedWave = $stagedRun.waveformAcceptance
    if ($stagedRun.validation.status -cne 'passed' -or $stagedWave.status -cne 'ready' -or $stagedWave.vcdDriveChecks -ne 10 -or
        $stagedWave.vcdCompiledAssertionChecks -ne 20 -or $stagedWave.vcdValueChecks -ne 90 -or
        ($stagedWave.sourceProgram.checks.id -join ',') -cne 'held,updated' -or
        ($stagedWave.sourceProgram.checks.expectedWidth -join ',') -cne '4,4' -or
        (Get-RtlInputDigest $watchdog $inputs) -cne $digest) {
        throw "The original watchdog checks are incomplete. $($stagedWave.diagnostic)"
    }
    $samples = @(Read-TraceData $stagedWave.eventSamplesPath)
    for ($index = 0; $index -lt 10; $index++) {
        $before = $samples[2*$index]
        $after = $samples[2*$index+1]
        $drive = 10000 * ($index + 1)
        if ($before.site -cne 'held' -or $after.site -cne 'updated' -or $before.drive.tick -ne $drive -or
            $after.drive.tick -ne $drive -or $before.drive.sequence -ne ($index+1) -or $after.drive.sequence -ne ($index+1) -or
            $before.tick -ne ($drive+1000) -or $after.tick -ne ($drive+6000)) {
            throw "The compiled watchdog checks do not share drive $($index + 1)."
        }
    }
    if ($samples[8].values.'tick_watchdog_staged_tb.expired' -cne '1' -or $samples[9].expectedValues.'tick_watchdog_staged_tb.expired' -cne '1' -or
        $samples[12].values.'tick_watchdog_staged_tb.silence' -cne '011' -or $samples[13].values.'tick_watchdog_staged_tb.silence' -cne '000') {
        throw 'The two checks must preserve the pre-edge hold and show the edge that clears the watchdog.'
    }
    Write-Host 'PASS Icarus preserves both original checks of each watchdog drive in compiled order'

    $arbiter = Join-Path $root 'arbiter'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/arbiter') -Destination $arbiter -Recurse
    $arbiterSettings = Read-TraceData (Join-Path $arbiter 'icarus-literal-waveform.json')
    $run = Invoke-CompiledCheck $arbiter $arbiterSettings
    $wave = $run.waveformAcceptance
    if ($run.validation.status -cne 'passed' -or $wave.status -cne 'ready' -or
        $wave.vcdDriveChecks -ne 1 -or $wave.vcdCompiledAssertionChecks -ne 2 -or
        ($wave.sourceProgram.checks.id -join ',') -cne 'held,wrapped') {
        throw "Incomplete literal grant evidence. $($wave.diagnostic)"
    }
    $samples = @(Read-TraceData $wave.eventSamplesPath)
    $grant = 'round_robin_literal_tb.grant'
    if (($samples.tick -join ',') -cne '21000,26000' -or ($samples.drive.tick -join ',') -cne '20000,20000' -or
        $samples[0].expectedValues[$grant] -cne '10000' -or $samples[0].values[$grant] -cne '10000' -or
        $samples[1].expectedValues[$grant] -cne '00001' -or $samples[1].values[$grant] -cne '00001') {
        throw 'The arbiter comparison must keep the blocked grant until the accepting clock edge.'
    }
    Write-Host 'PASS Reads the original elaborated localparam and literal from the arbiter comparisons'

    $literals = [IO.Directory]::CreateDirectory((Join-Path $root 'literals')).FullName
    [IO.File]::WriteAllText((Join-Path $literals 'literal_echo.sv'),@'
module literal_echo(
    input wire [88:0] stimulus,
    output wire flag, output wire [71:0] data,
    output wire signed [7:0] signed_octet, output wire [7:0] zero_octet
);
    assign {flag, data, signed_octet, zero_octet} = stimulus;
endmodule
'@)
    $literalTb = Join-Path $literals 'literals_tb.sv'
    $literalSource = @'
`timescale 1ns/1ps
module literals_tb;
    localparam logic [71:0] WIDE_WORD = 72'hfedc_ba98_7654_32xz_12;
    reg [88:0] stimulus = 0;
    wire flag;
    wire [71:0] data;
    wire signed [7:0] signed_octet;
    wire [7:0] zero_octet;
    literal_echo dut (.*);

    initial begin
        #10;
        stimulus = {1'bz, WIDE_WORD, 8'shx5, 8'h00};
        #1;
        if ({flag, data} !== {1'bz, WIDE_WORD})
            $fatal(1, "Wide constant changed");
        if (flag !== 'z)
            $fatal(1, "Unbased Z changed");
        if (signed_octet !== 16'shxxx5)
            $fatal(1, "Sign extension changed");
        if (zero_octet !== 0)
            $fatal(1, "Zero extension changed");
        $display("LITERALS_PASS");
        $finish;
    end
endmodule
'@
    $wide = [ordered]@{file='literals_tb.sv';anchor="if ({flag, data} !== {1'bz, WIDE_WORD})";
        vcdSampleEvent=@{signals=@('literals_tb.flag','literals_tb.data')}}
    $filled = [ordered]@{file='literals_tb.sv';anchor="if (flag !== 'z)";vcdSampleEvent=@{signals=@('literals_tb.flag')}}
    $signed = [ordered]@{file='literals_tb.sv';anchor="if (signed_octet !== 16'shxxx5)";
        vcdSampleEvent=@{signals=@('literals_tb.signed_octet')}}
    $unsigned = [ordered]@{file='literals_tb.sv';anchor='if (zero_octet !== 0)';vcdSampleEvent=@{signals=@('literals_tb.zero_octet')}}
    $literalSettings = @{top='literals_tb';sources=@('literal_echo.sv');testbenches=@('literals_tb.sv');passMarker='LITERALS_PASS';
        waveformAcceptance=@{signals=@('literals_tb.stimulus','literals_tb.flag','literals_tb.data','literals_tb.signed_octet','literals_tb.zero_octet');
            expectedSource='testbench';verifyVcd=$true;icarusAssertion=@{randomSeeds=@{}};
            vcdDriveEvent=@{file='literals_tb.sv';anchor="stimulus = {1'bz, WIDE_WORD, 8'shx5, 8'h00};";signals=@('literals_tb.stimulus')};
            locations=[ordered]@{wide=$wide;filled=$filled;signed=$signed;unsigned=$unsigned}}}
    [IO.File]::WriteAllText($literalTb,$literalSource)
    $literalWave = (Invoke-CompiledCheck $literals $literalSettings).waveformAcceptance
    if ($literalWave.status -cne 'ready' -or $literalWave.vcdDriveChecks -ne 1 -or
        $literalWave.vcdCompiledAssertionChecks -ne 4 -or $literalWave.vcdValueChecks -ne 10 -or
        ($literalWave.sourceProgram.checks.expectedWidth -join ',') -cne '73,1,8,8') {
        throw "Incomplete four-state literal capture. $($literalWave.diagnostic)"
    }
    $samples = @(Read-TraceData $literalWave.eventSamplesPath)
    $dataBits = '1111 1110 1101 1100 1011 1010 1001 1000 0111 0110 0101 0100 0011 0010 XXXX ZZZZ 0001 0010'.Replace(' ','')
    foreach ($item in @(@(0,'flag','Z'),@(0,'data',$dataBits),@(1,'flag','Z'),@(2,'signed_octet','XXXX0101'),@(3,'zero_octet','00000000'))) {
        $event = $samples[$item[0]]
        $signal = 'literals_tb.' + $item[1]
        if ($event.tick -ne 11000 -or $event.drive.tick -ne 10000 -or
            $event.expectedValues[$signal] -cne $item[2] -or $event.values[$signal] -cne $item[2]) {
            throw "Original literal bits differ at $($event.site) for $signal."
        }
    }
    Write-Host 'PASS Replays wide literal chunks and preserves X/Z through signed and unsigned comparison padding'

    $rejectedHighBits = $signed.anchor.Replace("16'shxxx5","16'sh00x5")
    [IO.File]::WriteAllText($literalTb,$literalSource.Replace($signed.anchor,$rejectedHighBits).Replace(
        '$fatal(1, "Sign extension changed");','$display("Signed high bits did not match");'))
    $signed.anchor = $rejectedHighBits
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $literals $literalSettings) 'does not preserve the original comparison'
    $signed.anchor = "if (signed_octet !== 16'shxxx5)"
    Write-Host 'PASS Declines to discard meaningful high bits from the original comparison'

    $ordinaryInequality = $filled.anchor.Replace('!==','!=')
    [IO.File]::WriteAllText($literalTb,$literalSource.Replace($filled.anchor,$ordinaryInequality))
    $filled.anchor = $ordinaryInequality
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $literals $literalSettings) 'direct full-width !== comparison'
    Write-Host 'PASS Distinguishes case inequality from logical inequality in the compiled branch'

    $compoundStart = $literalSource.IndexOf('        ' + $wide.anchor, [StringComparison]::Ordinal)
    $compoundEnd = $literalSource.IndexOf('        $display("LITERALS_PASS");', [StringComparison]::Ordinal)
    $condition = "if ({flag, data} !== {1'bz, WIDE_WORD} || (signed_octet !== 16'shxxx5 || zero_octet !== 0))"
    $compoundSource = $literalSource.Substring(0,$compoundStart) + '        ' + $condition +
        ' $display("Compound mismatch");' + [Environment]::NewLine + $literalSource.Substring($compoundEnd)
    $combinedSignals = @('literals_tb.flag','literals_tb.data','literals_tb.signed_octet','literals_tb.zero_octet')
    $literalSettings.waveformAcceptance.locations = @{
        word=@{file='literals_tb.sv';anchor=($condition + ' $display("Compound mismatch");');vcdSampleEvent=@{signals=$combinedSignals}}
    }
    $compoundSite = $literalSettings.waveformAcceptance.locations.word
    [IO.File]::WriteAllText($literalTb,$compoundSource)
    $compoundWave = (Invoke-CompiledCheck $literals $literalSettings).waveformAcceptance
    if ($compoundWave.status -cne 'ready' -or $compoundWave.vcdDriveChecks -ne 1 -or
        $compoundWave.vcdCompiledAssertionChecks -ne 1 -or $compoundWave.vcdValueChecks -ne 6 -or
        $compoundWave.sourceProgram.expectedWidth -ne 89) {
        throw "Incomplete short-circuit evidence. $($compoundWave.diagnostic)"
    }
    $sample = @(Read-TraceData $compoundWave.eventSamplesPath)[0]
    $expected = @('Z',$dataBits,'XXXX0101','00000000')
    for ($pin = 0; $pin -lt $combinedSignals.Count; $pin++) {
        $signal = $combinedSignals[$pin]
        if ($sample.tick -ne 11000 -or $sample.drive.tick -ne 10000 -or
            $sample.expectedValues[$signal] -cne $expected[$pin] -or $sample.values[$signal] -cne $expected[$pin]) {
            throw "The original disjunction did not retain all four-state values at $signal."
        }
    }
    Write-Host 'PASS Reads a nested disjunction of wide, padded and literal operands as one original comparison event'

    $compoundSite.vcdSampleEvent.signals = @($combinedSignals[0,1,3,2])
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $literals $literalSettings) 'configured output order'
    $compoundSite.vcdSampleEvent.signals = @($combinedSignals[0,1,2])
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $literals $literalSettings) 'configured output order'
    $compoundSite.vcdSampleEvent.signals = $combinedSignals
    $andCondition = $condition.Replace(' || ', ' && ')
    [IO.File]::WriteAllText($literalTb,$compoundSource.Replace($condition,$andCondition))
    $compoundSite.anchor = $andCondition + ' $display("Compound mismatch");'
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $literals $literalSettings) 'direct full-width !== comparison'
    Write-Host 'PASS Requires every compared output in its native order and rejects an unproven boolean operation'

    foreach ($different in @($condition.Replace("{1'bz, WIDE_WORD}","{1'b0, WIDE_WORD}"),$condition.Replace('zero_octet !== 0','zero_octet !== 1'))) {
        [IO.File]::WriteAllText($literalTb,$compoundSource.Replace($condition,$different))
        $compoundSite.anchor = $different + ' $display("Compound mismatch");'
        Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $literals $literalSettings) 'disagrees with its original expected operand'
    }
    Write-Host 'PASS Rejects a mismatch at either end of the OR expression when the testbench only prints the failure'

    $frame = Join-Path $root 'frame-length'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/axis-frame-length') -Destination $frame -Recurse
    $frameSettings = Read-TraceData (Join-Path $frame 'icarus-or-waveform.json')
    $frameRun = Invoke-CompiledCheck $frame $frameSettings
    $frameWave = $frameRun.waveformAcceptance
    if ($frameRun.validation.status -cne 'passed' -or $frameWave.status -cne 'ready' -or $frameWave.vcdDriveChecks -ne 5 -or
        $frameWave.vcdCompiledAssertionChecks -ne 10 -or $frameWave.vcdValueChecks -ne 75 -or
        ($frameWave.sourceProgram.checks.id -join ',') -cne 'held,updated' -or
        ($frameWave.sourceProgram.checks.expectedWidth -join ',') -cne '7,7') {
        throw "Incomplete disjunction evidence for the frame-length meter. $($frameWave.diagnostic)"
    }
    $samples = @(Read-TraceData $frameWave.eventSamplesPath)
    $resultPin = 'axis_frame_length_or_tb.m_length'
    $lengths = @('0000','0000','0000','0000','0000','0001','0001','0010','0010','0010')
    for ($index = 0; $index -lt $samples.Count; $index++) {
        $event = $samples[$index]
        $drive = 20000 + 10000*[int][Math]::Floor($index/2)
        if ($event.drive.tick -ne $drive -or $event.tick -ne ($drive+1000+5000*($index%2)) -or
            $event.expectedValues[$resultPin] -cne $lengths[$index] -or $event.values[$resultPin] -cne $lengths[$index]) {
            throw "The original frame-length result differs at record $($index+1)."
        }
    }
    Write-Host 'PASS Replays both short-circuit shapes at every AXI-Stream frame drive, including packed reference operands'

    $originalSettings = Read-TraceData (Join-Path $frame 'icarus-original-waveform.json')
    $originalRun = Invoke-CompiledCheck $frame $originalSettings
    $originalWave = $originalRun.waveformAcceptance
    if ($originalRun.validation.status -cne 'passed' -or $originalWave.status -cne 'ready' -or
        $originalWave.vcdDriveChecks -ne 17 -or $originalWave.vcdCompiledAssertionChecks -ne 17 -or $originalWave.vcdValueChecks -ne 136 -or
        $originalWave.sourceProgram.driveLocation -cne 'axis_frame_length_tb.sv:22' -or
        $originalWave.sourceProgram.assertionLocation -cne 'axis_frame_length_tb.sv:27') {
        throw "Incomplete proof from the original frame testbench. $($originalWave.diagnostic)"
    }
    $samples = @(Read-TraceData $originalWave.eventSamplesPath)
    $readyPin = 'axis_frame_length_tb.s_ready'
    $validPin = 'axis_frame_length_tb.m_valid'
    if ($samples[1].tick -ne 25000 -or $samples[1].drive.tick -ne 20000 -or
        $samples[1].values[$readyPin] -cne '1' -or $samples[1].values[$validPin] -cne '0' -or
        $samples[1].expectedValues[$readyPin] -cne '1' -or $samples[1].expectedValues[$validPin] -cne '0' -or
        $samples[1].settledDifferences[$readyPin] -cne '0' -or $samples[1].settledDifferences[$validPin] -cne '1' -or
        $samples[4].tick -ne 55000 -or $samples[4].values[$readyPin] -cne '1' -or $samples[4].values[$validPin] -cne '1') {
        throw 'The original active-region control values or settled values differ.'
    }
    Write-Host 'PASS Replays the unchanged frame testbench with packed stores and original named events'

    $ddr = Join-Path $root 'ddr-input'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/ddr-input') -Destination $ddr -Recurse
    $ddrSettings = Read-TraceData (Join-Path $ddr 'icarus-branch-waveform.json')
    $ddrRun = Invoke-CompiledCheck $ddr $ddrSettings
    $ddrWave = $ddrRun.waveformAcceptance
    if ($ddrRun.validation.status -cne 'passed' -or $ddrWave.status -cne 'ready' -or
        $ddrWave.vcdDriveChecks -ne 6 -or $ddrWave.vcdCompiledAssertionChecks -ne 12 -or $ddrWave.vcdValueChecks -ne 42 -or
        ($ddrWave.sourceProgram.checkSuccessors['@drive'] -join ',') -cne 'rise,fall' -or
        ($ddrWave.sourceProgram.checkSuccessors.rise -join ',') -cne 'updated' -or
        ($ddrWave.sourceProgram.checkSuccessors.fall -join ',') -cne 'updated' -or
        $ddrWave.sourceProgram.checkSuccessors.updated.Count) {
        throw "Incomplete original DDR branch evidence. $($ddrWave.diagnostic)"
    }
    $samples = @(Read-TraceData $ddrWave.eventSamplesPath)
    $rise = 'ddr_input_tb.rise_q'
    $fall = 'ddr_input_tb.fall_q'
    $words = @('1010','0011','XZ01','01ZX','0101','1100')
    $riseWord = 'XXXX'
    $fallWord = 'XXXX'
    for ($index = 0; $index -lt $words.Count; $index++) {
        $edge = $samples[2*$index]
        $updated = $samples[2*$index+1]
        $phase = if ($index%2) { 'fall' } else { 'rise' }
        $drivenAt = 2000 + 6000*$index
        if ($edge.site -cne $phase -or $updated.site -cne 'updated' -or
            $edge.tick -ne ($drivenAt+3000) -or $updated.tick -ne $edge.tick -or
            $edge.drive.tick -ne $drivenAt -or $updated.drive.tick -ne $drivenAt -or
            $edge.drive.sequence -ne ($index+1) -or $updated.drive.sequence -ne ($index+1) -or
            $edge.sequence -ne ([int][Math]::Floor($index/2)+1) -or
            $edge.expectedValues[$rise] -cne $riseWord -or $edge.values[$rise] -cne $riseWord -or
            $edge.expectedValues[$fall] -cne $fallWord -or $edge.values[$fall] -cne $fallWord) {
            throw "The original DDR edge is not paired with its actual drive at step $($index+1)."
        }
        if ($phase -ceq 'rise') { $riseWord = $words[$index]; $changedPin = $rise }
        else { $fallWord = $words[$index]; $changedPin = $fall }
        if ($updated.values[$rise] -cne $riseWord -or $updated.expectedValues[$rise] -cne $riseWord -or
            $updated.values[$fall] -cne $fallWord -or $updated.expectedValues[$fall] -cne $fallWord -or
            $edge.settledDifferences[$changedPin] -cne $words[$index]) {
            throw "The original DDR update or held value differs at step $($index+1)."
        }
    }
    Write-Host 'PASS Follows either original DDR edge to the common check and reports both four-state samples at the same tick'

    $ddrTb = Join-Path $ddr 'ddr_input_tb.sv'
    $ddrOriginal = [IO.File]::ReadAllText($ddrTb)
    $earlyDdr = $ddrOriginal.Replace('            @(rise_q);','            #20;').Replace('endmodule',@'
    initial begin
        #7;
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@)
    [IO.File]::WriteAllText($ddrTb,$earlyDdr)
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $ddr $ddrSettings) 'has no following assertion ''updated'''
    Write-Host 'PASS Detects a replay that finishes after a selected DDR edge and before its required common check'

    $i2s = Join-Path $root 'i2s'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/i2s-rx') -Destination $i2s -Recurse
    $i2sSettings = Read-TraceData (Join-Path $i2s 'icarus-slots-waveform.json')
    $audioInputs = @('i2s_rx.sv','silence_tb.sv','slots_tb.sv','history_tb.sv','spec.txt')
    $audioDigest = Get-RtlInputDigest $i2s $audioInputs
    $audioRun = Invoke-CompiledCheck $i2s $i2sSettings
    $audio = $audioRun.waveformAcceptance
    if ($audioRun.validation.status -cne 'passed' -or $audio.status -cne 'ready' -or $audio.observerSha256 -or
        $audio.vcdDriveChecks -ne 195 -or $audio.vcdCompiledAssertionChecks -ne 389 -or
        $audio.vcdSampleEdges.before.sampleCount -ne 194 -or $audio.vcdValueChecks -ne 2141 -or
        ($audio.sourceProgram.checkSuccessors['@drive'] -join ',') -cne 'before,after' -or
        (Get-RtlInputDigest $i2s $audioInputs) -cne $audioDigest) {
        throw "Incomplete original I2S evidence. $($audio.diagnostic)"
    }
    $ledger = Read-TraceData $audio.i2sLedgerPath
    $samples = @(Read-TraceData $audio.eventSamplesPath)
    $first = $ledger.words[0]
    $output = $samples | Where-Object { $_.site -ceq 'after' -and $_.drive.sequence -eq 35 }
    if ($ledger.counts.left -ne 3 -or $ledger.counts.right -ne 3 -or $ledger.counts.unknownPayloads -ne 1 -or
        $ledger.counts.publicationChecks -ne 6 -or $ledger.randomSeeds.values.AUDIO_SEED -cne '73' -or
        $first.closingTick -ne 345000 -or $first.publication.sampleTick -ne 346000 -or
        $first.publication.driveSequence -ne 35 -or $first.publication.location -cne 'slots_tb.sv:33' -or
        $first.payloadBits -cne '100000000000000000000001' -or $first.paddingBits -cne '01XZ01XZ' -or
        $output.expectedValues.'slots_tb.sample' -cne $first.payloadBits -or
        $output.values.'slots_tb.sample' -cne $first.payloadBits -or
        $ledger.words[2].payloadBits -cne '00000000000000000000Z0X0' -or
        $samples[0].site -cne 'after' -or $samples[0].drive.sequence -ne 1) {
        throw 'The decoded I2S ledger lost the source check, selected edge or four-state word.'
    }
    Write-Host 'PASS Aligns native I2S checks with 194 real BCLK edges and cross-checks all six publications on their original drives'

    $i2sSettings.waveformAcceptance.locations.before.vcdSampleEdge.edge = 'negedge'
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $i2s $i2sSettings) 'requires an observed negedge|Missing I2S sample for negedge'
    $i2sSettings.waveformAcceptance.locations.before.vcdSampleEdge.edge = 'posedge'
    Write-Host 'PASS Rejects a native I2S sample that names the wrong BCLK edge'

    # Both scratch implementations swap channels to isolate the independent VCD comparison.
    $i2sSettings.Remove('validation')
    $receiver = Join-Path $i2s 'i2s_rx.sv'
    $slotsTb = Join-Path $i2s 'slots_tb.sv'
    [IO.File]::WriteAllText($receiver, [IO.File]::ReadAllText($receiver).Replace(
        'sample_channel <= previous_ws;', 'sample_channel <= ~previous_ws;'))
    [IO.File]::WriteAllText($slotsTb, [IO.File]::ReadAllText($slotsTb).Replace(
        'bit_index==SLOT_BITS-1,channel,value,label_text);', 'bit_index==SLOT_BITS-1,~channel,value,label_text);'))
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $i2s $i2sSettings) 'I2S publication at tick 346000 differs from the decoded channel or payload'
    Write-Host 'PASS Rejects swapped I2S channels even when the scratch RTL and bench agree'

    $packed = [IO.Directory]::CreateDirectory((Join-Path $root 'packed')).FullName
    [IO.File]::WriteAllText((Join-Path $packed 'echo.sv'),@'
module echo_word(input wire [1:0] stimulus, output wire valid, output wire [1:0] value);
    assign valid = 1'b1;
    assign value = stimulus;
endmodule
'@)
    $tb = Join-Path $packed 'packed_tb.sv'
    $testbench = @'
`timescale 1ns/1ps
module packed_tb;
    reg [1:0] stimulus = 0;
    wire valid;
    wire [1:0] value;
    echo_word dut (.*);
    task automatic step(input [1:0] driven, input [2:0] expected);
        stimulus = driven;
        #1;
        if ({valid, value} !== expected)
            $fatal(1, "packed mismatch");
    endtask
    initial begin
        #10;
        step(2'bxz, 3'b1xz);
        step(2'b10, 3'b110);
        $display("PACKED_PASS");
        $finish;
    end
endmodule
'@
    [IO.File]::WriteAllText($tb,$testbench)
    $packedSettings = @{top='packed_tb';sources=@('echo.sv');testbenches=@('packed_tb.sv');passMarker='PACKED_PASS';
        waveformAcceptance=@{signals=@('packed_tb.stimulus','packed_tb.valid','packed_tb.value');expectedSource='testbench';verifyVcd=$true;
            icarusAssertion=@{randomSeeds=@{}};vcdDriveEvent=@{file='packed_tb.sv';anchor='stimulus = driven;';signals=@('packed_tb.stimulus');slots=2};
            locations=@{word=@{file='packed_tb.sv';anchor='if ({valid, value} !== expected)';vcdSampleEvent=@{signals=@('packed_tb.valid','packed_tb.value');slots=2}}}}}
    $word = (Invoke-CompiledCheck $packed $packedSettings).waveformAcceptance
    if ($word.status -cne 'ready' -or $word.vcdCompiledAssertionChecks -ne 2 -or $word.sourceProgram.expectedWidth -ne 3) { throw "Unexpected packed proof. $($word.diagnostic)" }
    $xz = @(Read-TraceData $word.eventSamplesPath)[0]
    if ($xz.expectedValues.'packed_tb.valid' -cne '1' -or $xz.expectedValues.'packed_tb.value' -cne 'XZ' -or $xz.values.'packed_tb.value' -cne 'XZ') {
        throw 'Packed operands lost X/Z or their declared bit order.'
    }
    Write-Host 'PASS Captures concatenated operands in original order and preserves X/Z without an observer'

    $packedSettings.waveformAcceptance.locations.word.vcdSampleEvent.signals = @('packed_tb.value','packed_tb.valid')
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $packed $packedSettings) 'configured output order'
    $packedSettings.waveformAcceptance.locations.word.vcdSampleEvent.signals = @('packed_tb.valid','packed_tb.value')
    Write-Host 'PASS Rejects a same-width but differently ordered packed capture'

    $marked = $testbench.Replace('    wire valid;', "    event trace_marker, other_marker;`n    reg observed = 0;`n    wire valid;").
        Replace('        stimulus = driven;', "        event local_marker;`n        stimulus = driven;`n        -> trace_marker;`n        -> local_marker;").
        Replace('    initial begin', "    always @(other_marker) observed = 1;`n    initial begin")
    [IO.File]::WriteAllText($tb,$marked)
    $markedWave = (Invoke-CompiledCheck $packed $packedSettings).waveformAcceptance
    if ($markedWave.status -cne 'ready' -or $markedWave.vcdCompiledAssertionChecks -ne 2 -or
        @(Read-TraceData $markedWave.eventSamplesPath)[0].values.'packed_tb.value' -cne 'XZ') {
        throw "The original static or task-local trace marker was not replayed. $($markedWave.diagnostic)"
    }
    Write-Host 'PASS Replays static and task-local trace markers while an unrelated event has a waiter'

    $waiter = '    always @(other_marker) observed = 1;'
    foreach ($sensitivity in 'trace_marker','trace_marker or other_marker') {
        $listening = $marked.Replace($waiter,"    always @($sensitivity) observed = 1;").Replace(
            '        $display("PACKED_PASS");', '        if (!observed) $fatal(1, "Event was not observed");' + "`n" + '        $display("PACKED_PASS");')
        [IO.File]::WriteAllText($tb,$listening)
        Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $packed $packedSettings) "Original Icarus event 'trace_marker' has a compiled reference"
    }
    Write-Host 'PASS Rejects both direct waiters and combined event lists fed by an event on the drive-to-check path'

    $combined = @'
        #1;
        if ({valid, value} !== expected)
            $fatal(1, "packed mismatch");
'@
    $split = @'
        #0;
        if (valid !== expected_valid) $fatal(1, "valid mismatch");
        if (value !== expected_value)
            $fatal(1, "value mismatch");
'@
    $staged = ($testbench -creplace '\r','').Replace(($combined -creplace '\r',''),($split -creplace '\r','')).Replace(
        '        stimulus = driven;', "        logic expected_valid;`n        logic [1:0] expected_value;`n        expected_valid = expected[2];`n        expected_value = expected[1:0];`n        stimulus = driven;")
    $multi = ($packedSettings | ConvertTo-Json -Depth 20) | ConvertFrom-Json -AsHashtable
    $multi.waveformAcceptance.locations = [ordered]@{
        value=@{file='packed_tb.sv';anchor='if (value !== expected_value)';vcdSampleEvent=@{signals=@('packed_tb.value');slots=2}}
        valid=@{file='packed_tb.sv';anchor='if (valid !== expected_valid) $fatal(1, "valid mismatch");';vcdSampleEvent=@{signals=@('packed_tb.valid');slots=2}}
    }
    [IO.File]::WriteAllText($tb,$staged)
    $packedWave = (Invoke-CompiledCheck $packed $multi).waveformAcceptance
    if ($packedWave.status -cne 'ready' -or $packedWave.vcdDriveChecks -ne 2 -or
        $packedWave.vcdCompiledAssertionChecks -ne 4 -or $packedWave.vcdValueChecks -ne 10) { throw "Incomplete distinct Icarus slots. $($packedWave.diagnostic)" }
    $samples = @(Read-TraceData $packedWave.eventSamplesPath)
    if (($samples.tick -join ',') -cne '10000,10000,10000,10000' -or ($samples.site -join ',') -cne 'valid,value,valid,value' -or
        ($samples.slot -join ',') -cne '1,1,2,2' -or ($samples.drive.sequence -join ',') -cne '1,1,2,2' -or
        $samples[1].expectedValues.'packed_tb.value' -cne 'XZ' -or $samples[1].values.'packed_tb.value' -cne 'XZ') {
        throw 'The same-tick multiple checks lost their original order, drive, or four-state operand.'
    }
    Write-Host 'PASS Captures four original same-tick checks from two Icarus drives, including the X/Z operand'

    $afterValid = '        if (value !== expected_value)'
    [IO.File]::WriteAllText($tb,$staged.Replace($afterValid,"        stimulus = expected_value;`n$afterValid"))
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $packed $multi) 'selected input is stored again'
    [IO.File]::WriteAllText($tb,$staged.Replace($afterValid,"        if (valid) #0;`n$afterValid"))
    $conditionalDelay = (Invoke-CompiledCheck $packed $multi).waveformAcceptance
    if ($conditionalDelay.status -cne 'ready' -or $conditionalDelay.vcdCompiledAssertionChecks -ne 4) {
        throw "An allowed forward branch lost the common check. $($conditionalDelay.diagnostic)"
    }
    [IO.File]::WriteAllText($tb,$staged.Replace($afterValid,"        while (value === 2'b11) #0;`n$afterValid"))
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $packed $multi) 'jump after .* must target a later instruction'
    $skipCheck = $staged.Replace($afterValid,"        if (valid) begin`n$afterValid").Replace(
        '            $fatal(1, "value mismatch");','            $fatal(1, "value mismatch");'+"`n        end")
    [IO.File]::WriteAllText($tb,$skipCheck)
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $packed $multi) 'before the final selected check'
    Write-Host 'PASS Allows a forward branch with a common check and rejects input rewrites, cycles and branches bypassing that check'

    $finishEarly = @'
    initial begin
        #15;
        $display("PACKED_PASS");
        $finish;
    end
endmodule
'@
    $early = $staged.Replace($afterValid,"        #20;`n$afterValid").Replace('endmodule',$finishEarly)
    [IO.File]::WriteAllText($tb,$early)
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $packed $multi) 'has no following assertion ''value'''
    Write-Host 'PASS Rejects an Icarus replay that finishes before the second check of its current drive'

    $parallel = $testbench -creplace "(?m)^        step\(2'bxz, 3'b1xz\);\r?\n        step\(2'b10, 3'b110\);", "        fork step(2'bxz, 3'b1xz); step(2'bxz, 3'b1xz); join"
    [IO.File]::WriteAllText($tb,$parallel)
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $packed $packedSettings) 'Overlapping compiled input drives'
    Write-Host 'PASS Rejects two concurrent activations of the same testbench task before assigning a check to a drive'

    $seeded = $testbench.Replace('    initial begin', "    integer seed, noise;`n    initial begin`n        if (!" + '$value$plusargs' + '("seed=%d", seed)) ' + '$fatal' + "(1);`n        noise = " + '$random' + '(seed);')
    [IO.File]::WriteAllText($tb,$seeded)
    $packedSettings.plusArgs = @('+seed=41')
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $packed $packedSettings) 'calls an HDL random function'
    $packedSettings.waveformAcceptance.icarusAssertion.randomSeeds = @{seed='42'}
    Assert-CompiledEvidenceRejected (Invoke-CompiledCheck $packed $packedSettings) 'absent from the original simulation arguments'
    $packedSettings.waveformAcceptance.icarusAssertion.randomSeeds = @{seed='41'}
    $seededWave = (Invoke-CompiledCheck $packed $packedSettings).waveformAcceptance
    if ($seededWave.status -cne 'ready' -or $seededWave.randomSeeds.status -cne 'recorded' -or
        $seededWave.randomSeeds.source -cne 'configuration' -or $seededWave.randomSeeds.values.seed -cne '41') {
        throw "The original simulation seed was lost. $($seededWave.diagnostic)"
    }
    Write-Host 'PASS Publishes declared seeds only when they match the original simulation arguments'
} finally {
    if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($root)) -ceq $temp -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-compiled-assertions-[0-9a-f]{32}$') { Remove-Item -LiteralPath $root -Recurse -Force }
}
