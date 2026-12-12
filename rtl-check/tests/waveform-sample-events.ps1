#requires -Version 7.2
param([string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
$toolkit = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolkit 'lib/Check.ps1')
$cli = Join-Path $toolkit 'rtl-check.ps1'
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$token = [guid]::NewGuid().ToString('N')
$root = [IO.Directory]::CreateDirectory((Join-Path $temp "rtl-wave-event-$token")).FullName
$project = Join-Path $root 'sticky-status'
Copy-Item -LiteralPath (Join-Path $toolkit 'examples/evaluation/sticky-status') -Destination $project -Recurse
$config = Join-Path $project 'rtlcheck.json'
$original = [IO.File]::ReadAllText($config)
$observer = Join-Path $project 'sticky_observer.sv'
$originalObserver = [IO.File]::ReadAllText($observer)
$tb = Join-Path $project 'sticky_status_tb.sv'
$originalTb = [IO.File]::ReadAllText($tb)
$statusSignal = 'sticky_status_tb.status'

function Invoke-EventCheck($Settings, [int]$ExitCode = 0) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $Settings -Depth 12))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $cli check -Config $config -OutDir (Join-Path $root 'runs') -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExitCode) { throw "Expected exit $ExitCode, got $code. $($run.error) $($run.initial.diagnostic)" }
    return $run
}

function Assert-EventRejected($Run, [string]$Pattern) {
    $wave = $Run.waveformAcceptance
    if ($Run.status -cne 'passed' -or $Run.validation.status -cne 'passed' -or $wave.status -cne 'invalid_evidence' -or
        $wave.vcdPath -or $wave.gtkwPath -or $wave.stimulusPath -or $wave.eventSamplesPath -or
        -not [IO.File]::Exists($wave.diagnosticVcdPath) -or $wave.diagnostic -notmatch $Pattern) {
        throw "Expected rejected evidence matching '$Pattern'. Got '$($wave.status) $($wave.diagnostic)'."
    }
}

try {
    $settings = $original | ConvertFrom-Json -AsHashtable
    $inputs = @('sticky_status.sv','sticky_status_tb.sv','sticky_history_tb.sv','sticky_observer.sv')
    $digest = Get-RtlInputDigest $project $inputs
    $run = Invoke-EventCheck $settings
    $w = $run.waveformAcceptance
    if ($w.status -cne 'ready' -or $run.validation.status -cne 'passed' -or
        -not (Select-String -LiteralPath $run.validation.simulate.stdout -Pattern '^CHECKED_STICKY_HISTORIES 4096$' -Quiet) -or
        $w.vcdEventChecks -ne 7 -or $w.vcdValueChecks -ne 22 -or $w.sampleCount -ne 7 -or
        $w.vcdSampleEvents.bus.maxAtOneTick -ne 2 -or $w.vcdSampleEvents.bus.sampleCount -ne 7 -or
        $w.vcdSampleEvents.bus.triggerLocation -cne 'sticky_status_tb.sv:14' -or
        $w.vcdSampleEvents.bus.assertionLocation -cne 'sticky_status_tb.sv:15' -or
        $w.eventProbeBuild.sourceSha256 -cne (Get-FileHash -LiteralPath (Join-Path $toolkit 'lib/rtl_event.c')).Hash -or
        $w.eventProbeBuild.moduleSha256 -cne (Get-FileHash -LiteralPath $w.eventProbeBuild.modulePath).Hash -or
        $w.randomSeeds.status -cne 'not_used' -or $w.timescale -cne '1ps' -or
        (Get-RtlInputDigest $project $inputs) -cne $digest) { throw "Incomplete native acceptance: $($w.diagnostic)" }
    Write-Host 'PASS Binds a single native Icarus replay to the original assertions and 4096 independently checked histories'

    $events = Get-Content -Raw -LiteralPath $w.eventSamplesPath | ConvertFrom-Json -AsHashtable
    $bits = @($events | ForEach-Object { $_.values[$statusSignal] })
    if (($bits -join ',') -cne '01,11,10,1Z,1X,10,00' -or
        (($events | ForEach-Object { $_.tick }) -join ',') -cne '10000,10000,20000,21000,22000,25000,25000' -or
        (($events | ForEach-Object { $_.sequence }) -join ',') -cne '1,2,3,4,5,6,7' -or
        (($events | ForEach-Object { $_.slot }) -join ',') -cne '1,2,1,1,1,1,2') { throw 'Native event order or four-state values changed.' }
    $group = $w.vcdSampleEvents.bus
    $selected = @($statusSignal,$group.trigger,$group.counterSignal) + @($group.lanes | ForEach-Object { $_.sequenceSignal; $_.signals[$statusSignal] })
    $vcd = Read-RtlWaveformAcceptanceVcd $w.vcdPath $selected @($group.trigger)
    $gtkw = [IO.File]::ReadAllLines($w.gtkwPath)
    $expectedRecords = foreach ($event in $events) {
        $lane = $group.lanes[$event.slot - 1]
        $held = $lane.signals[$statusSignal]
        if ($event.triggerLocation -cne $group.triggerLocation -or $event.location -cne $group.assertionLocation -or
            $held -cne $event.sampledSignals[$statusSignal] -or $vcd.variables[$held].width -ne 2 -or
            $gtkw -cnotcontains $vcd.variables[$held].viewName -or $gtkw -cnotcontains $vcd.variables[$lane.sequenceSignal].viewName) {
            throw 'Native capture signals do not match the GTKWave selection or the source width.'
        }
        @{tick=$event.tick; kind='Asserted'; values=@{$held=$event.values[$statusSignal]}}
        @{tick=$event.tick; kind='Ordinal'; changedSignal=$lane.sequenceSignal
          values=@{$lane.sequenceSignal=[Convert]::ToString([long]$event.sequence,2).PadLeft(64,'0')}}
    }
    $expectedRecords += @(@{tick=9999; kind='Raw before'; values=@{$statusSignal='00'}},
        @{tick=10000; kind='Raw settled'; values=@{$statusSignal='11'}},
        @{tick=25000; kind='Final count'; values=@{$group.counterSignal=('111'.PadLeft(64,'0'))}})
    if ((Confirm-RtlVcdRecords $w.vcdPath $vcd $expectedRecords -TrackEdges) -ne 17) { throw 'Missing captured or raw VCD data.' }
    Write-Host 'PASS Reads both event values and ordinals at each repeated timestamp directly from the native VCD, including X and Z'

    $plain = $original | ConvertFrom-Json -AsHashtable
    $plain.waveformAcceptance.locations.bus.Remove('vcdSampleEvent')
    Assert-EventRejected (Invoke-EventCheck $plain) 'tick 10000.*Logged=01 VCD=11'
    $plain.waveformAcceptance.verifyVcd = $false
    $logged = (Invoke-EventCheck $plain).waveformAcceptance
    if ($logged.status -cne 'ready' -or $logged.sampleCount -ne 7 -or $logged.vcdValueChecks -or $logged.Contains('vcdEventChecks')) {
        throw 'Legacy logged-only output unexpectedly claimed native event checks.'
    }
    Write-Host 'PASS Demonstrates why settled data cannot reproduce the intermediate assertion and preserves logged-only results'

    $small = $original | ConvertFrom-Json -AsHashtable
    $small.waveformAcceptance.locations.bus.vcdSampleEvent.Remove('slots')
    Assert-EventRejected (Invoke-EventCheck $small) 'at least 2 times at tick 10000.*slots to at least 2'
    Write-Host 'PASS Diagnoses multiple events exceeding the default one-slot capacity without publishing an overwritten value'

    [IO.File]::WriteAllText($observer,$originalObserver.Replace('sticky_status_tb.expected, sticky_status_tb.status',
        '(sticky_status_tb.scene == "Live request before latch" ? 2''b11 : sticky_status_tb.expected), (sticky_status_tb.scene == "Live request before latch" ? 2''b11 : sticky_status_tb.status)'))
    Assert-EventRejected (Invoke-EventCheck $settings) "event 'bus' #1 at tick 10000.*sampled 01.*logged '11'"
    [IO.File]::WriteAllText($observer,$originalObserver)
    Write-Host 'PASS Rejects jointly incorrect observer expected and actual values even when the original assertions pass'

    [IO.File]::WriteAllText($observer,$originalObserver.Replace('$display("RTL_WAVE_SAMPLE','if (sticky_status_tb.scene != "Pending cleared") $display("RTL_WAVE_SAMPLE'))
    Assert-EventRejected (Invoke-EventCheck $settings) "event 'bus' #7 at tick 25000 has no observer sample"
    [IO.File]::WriteAllText($observer,$originalObserver)
    $withDormant = @'
    event drove, checked_status, dormant;
    initial if ($test$plusargs("RUN_DORMANT")) begin
        -> dormant;
        if (status !== 2'b00) $fatal(1, "dormant reset check");
    end
'@
    [IO.File]::WriteAllText($tb,$originalTb.Replace('event drove, checked_status;', $withDormant))
    $unused = $original | ConvertFrom-Json -AsHashtable
    $unused.waveformAcceptance.locations.idle = @{file='sticky_status_tb.sv'; anchor='if (status !== 2''b00) $fatal(1, "dormant reset check");'
        vcdSampleEvent=@{trigger='sticky_status_tb.dormant'; signals=@($statusSignal)}}
    $idle = (Invoke-EventCheck $unused).waveformAcceptance
    if ($idle.status -cne 'ready' -or $idle.vcdSampleEvents.idle.sampleCount -ne 0 -or $idle.vcdEventChecks -ne 7) {
        throw "Dormant event was incorrectly counted: $($idle.diagnostic)"
    }
    $unused.waveformAcceptance.locations.bus.vcdSampleEvent.trigger = 'sticky_status_tb.dormant'
    Assert-EventRejected (Invoke-EventCheck $unused) "sample for 'bus' at tick 10000 has no native event"
    $unused.waveformAcceptance.locations.bus.vcdSampleEvent.trigger = 'sticky_status_tb.clk'
    Assert-EventRejected (Invoke-EventCheck $unused) 'clk.*named Verilog event'
    [IO.File]::WriteAllText($tb,$originalTb)
    Write-Host 'PASS Distinguishes an unreached site, a missing observer row, a missing native event and an ordinary clock signal'

    $wrongTrigger = $original | ConvertFrom-Json -AsHashtable
    $wrongTrigger.waveformAcceptance.locations.bus.vcdSampleEvent.trigger = 'sticky_status_tb.drove'
    $wrongObserver = $originalObserver.Replace('always @(sticky_status_tb.checked_status)', 'always @(sticky_status_tb.drove)').
        Replace('drive_tick, observed_tick(),', 'observed_tick(), observed_tick(),').
        Replace('sticky_status_tb.scene, sticky_status_tb.expected, sticky_status_tb.status', '"Drive", sticky_status_tb.status, sticky_status_tb.status')
    [IO.File]::WriteAllText($observer, $wrongObserver)
    Assert-EventRejected (Invoke-EventCheck $wrongTrigger) 'drove.*sticky_status_tb.sv:15.*sticky_status_tb.sv:22'
    [IO.File]::WriteAllText($observer, $originalObserver)
    $secondTrigger = $originalTb.Replace('sticky_status dut (.*);', 'initial if ($test$plusargs("ANOTHER_TRIGGER")) -> checked_status; sticky_status dut (.*);')
    [IO.File]::WriteAllText($tb,$secondTrigger)
    Assert-EventRejected (Invoke-EventCheck $settings) 'checked_status.*trigger statements'
    $bypassed = $originalTb.Replace('-> checked_status;', 'if (!$test$plusargs("OMIT_TRIGGER")) -> checked_status;')
    [IO.File]::WriteAllText($tb,$bypassed)
    Assert-EventRejected (Invoke-EventCheck $settings) 'checked_status.*anchor'
    [IO.File]::WriteAllText($tb,$originalTb)
    Write-Host 'PASS Binds the original compiled assertion to its actual event and rejects a jointly miswired observer, extra emitters and conditional bypasses'

    $burst = $originalTb.Replace('#0; // Let event monitors read the exact value used by this assertion.',
        'if (label_text != "Extra assertion") #0;').Replace('check_now(2''b01, "Live request before latch");',
        'check_now(2''b01, "Extra assertion"); check_now(2''b01, "Live request before latch");')
    [IO.File]::WriteAllText($tb,$burst)
    $three = $original | ConvertFrom-Json -AsHashtable
    $three.waveformAcceptance.locations.bus.vcdSampleEvent.slots = 3
    $missed = Invoke-EventCheck $three
    Assert-EventRejected $missed "event 'bus' #2 at tick 10000.*sampled 01.*logged '11'"
    $log = [IO.File]::ReadAllLines($missed.waveformAcceptance.samplingLogPath)
    if (@($log -cmatch '^RTL_SAMPLE_.*\|bus\|\d+\|').Count -ne 8 -or @($log -cmatch '^RTL_WAVE_SAMPLE\|').Count -ne 7) {
        throw 'Expected two consecutive triggers before the Verilog observer could rearm.'
    }
    Write-Host 'PASS Detects an eighth real assertion when a Verilog event listener silently merges two consecutive triggers'

    # An inline recorder sees every comparison even when the same process triggers twice without yielding.
    $record = '$display("RTL_WAVE_SAMPLE|%0d|%0d|%s|bus|status=%b|status=%b", $simtime(), $simtime(), scene, expected, status);'
    $inline = $burst.Replace('if (label_text != "Extra assertion") #0;', $record + [Environment]::NewLine + '        if (label_text != "Extra assertion") #0;')
    $inline = $inline.Replace('#5 clk = 1;', '#0; drive(0,0,0); check_now(2''bx0, "Initial pending"); #5 clk = 1;')
    $drivesOnly = $originalObserver.Substring(0,$originalObserver.IndexOf('always @(sticky_status_tb.checked_status)')) + 'endmodule'
    [IO.File]::WriteAllText($tb,$inline)
    [IO.File]::WriteAllText($observer,$drivesOnly)
    $exact = (Invoke-EventCheck $three).waveformAcceptance
    if ($exact.status -cne 'ready' -or $exact.vcdEventChecks -ne 9 -or $exact.vcdValueChecks -ne 27 -or
        $exact.vcdSampleEvents.bus.maxAtOneTick -ne 3) { throw "Missing direct event capture: $($exact.diagnostic)" }
    $exactRows = Get-Content -Raw -LiteralPath $exact.eventSamplesPath | ConvertFrom-Json -AsHashtable
    $atTen = @($exactRows | Where-Object { $_.tick -eq 10000 })
    if ($exactRows[0].tick -ne 0 -or $exactRows[0].values[$statusSignal] -cne 'X0' -or
        (($atTen | ForEach-Object { $_.values[$statusSignal] }) -join ',') -cne '01,01,11' -or
        (($atTen | ForEach-Object { $_.slot }) -join ',') -cne '1,2,3') { throw 'Lost the initial or repeated direct signal value.' }
    [IO.File]::WriteAllText($observer,$originalObserver)
    [IO.File]::WriteAllText($tb,$originalTb)
    Write-Host 'PASS Preserves the time-zero assertion and three same-tick native slots when the original recorder reports every invocation'

    $extra = $original | ConvertFrom-Json -AsHashtable
    $extra.waveformAcceptance.locations.bus.vcdSampleEvent.signals += 'sticky_status_tb.request'
    Assert-EventRejected (Invoke-EventCheck $extra) 'sticky_status_tb.request.*logged'
    [IO.File]::WriteAllText($observer,$originalObserver.Replace('bus|status=%b|status=%b','bus|status=%b|status=%b,sticky_status_tb.request=%b').
        Replace('sticky_status_tb.expected, sticky_status_tb.status);','sticky_status_tb.expected, sticky_status_tb.status, sticky_status_tb.request);'))
    $two = (Invoke-EventCheck $extra).waveformAcceptance
    if ($two.status -cne 'ready' -or $two.vcdValueChecks -ne 29 -or $two.vcdEventChecks -ne 7 -or
        -not (Select-String -SimpleMatch -LiteralPath $two.stimulusPath -Pattern 'sticky_status_tb.request=未指定' -Quiet)) {
        throw "Expected independently checked scalar and vector with an unspecified expectation. $($two.diagnostic)"
    }
    [IO.File]::WriteAllText($observer,$originalObserver)
    Write-Host 'PASS Checks every declared signal with its full width and preserves unspecified expectations for additional samples'

    $mixed = $original | ConvertFrom-Json -AsHashtable
    $mixed.parameters = @{WIDTH=9}
    $wide = 'sticky_status_tb.n_s0_bus_1'
    $mixed.waveformAcceptance.signals += $wide
    $mixed.waveformAcceptance.locations.bus.vcdSampleEvent.signals += $wide
    $mixed.waveformAcceptance.locations.first = @{file='sticky_status_tb.sv';anchor='if (n_s0_bus_1 !== 0) $fatal(1, "first edge");'
        vcdSampleEdge=@{signal='sticky_status_tb.clk';edge='posedge'}}
    $mixed.waveformAcceptance.locations.settled = @{file='sticky_status_tb.sv';anchor='if (n_s0_bus_1 !== 0) $fatal(1, "settled");'}
    $declarations = @'
    wire [0:WIDTH-1] n_s0_bus_1 = {WIDTH{request}};
    event checked_settled;
    always @(posedge clk) if ($simtime() == 5000) begin
        if (n_s0_bus_1 !== 0) $fatal(1, "first edge");
    end
    sticky_status dut (.*);
'@
    $settledCheck = @'
        -> checked_settled;
        if (n_s0_bus_1 !== 0) $fatal(1, "settled");
        #0;
        check_now(2'b10, "Pending with live input low");
'@
    [IO.File]::WriteAllText($tb, $originalTb.Replace('module sticky_status_tb;', 'module sticky_status_tb #(parameter WIDTH=3);').
        Replace('sticky_status dut (.*);',$declarations).Replace('check_now(2''b10, "Pending with live input low");',$settledCheck))
    $extraSites = @'
    initial #1 $display("RTL_WAVE_DRIVE|%0d|n_s0_bus_1=%b", $simtime(), sticky_status_tb.n_s0_bus_1);
    always @(posedge sticky_status_tb.clk) if ($simtime() == 5000)
        $display("RTL_WAVE_SAMPLE|1000|%0d|First edge|first|n_s0_bus_1=000000000|n_s0_bus_1=%b", $simtime(), sticky_status_tb.n_s0_bus_1);
    always @(sticky_status_tb.checked_settled)
        $display("RTL_WAVE_SAMPLE|%0d|%0d|Settled|settled|n_s0_bus_1=000000000|n_s0_bus_1=%b", drive_tick, $simtime(), sticky_status_tb.n_s0_bus_1);
endmodule
'@
    [IO.File]::WriteAllText($observer, $originalObserver.Replace('bus|status=%b|status=%b','bus|status=%b|status=%b,n_s0_bus_1=%b').
        Replace('sticky_status_tb.expected, sticky_status_tb.status);','sticky_status_tb.expected, sticky_status_tb.status, sticky_status_tb.n_s0_bus_1);').
        Replace('endmodule',$extraSites))
    $mixedWave = (Invoke-EventCheck $mixed).waveformAcceptance
    if ($mixedWave.status -cne 'ready' -or $mixedWave.vcdEventChecks -ne 7 -or $mixedWave.vcdEdgeChecks -ne 1 -or
        $mixedWave.sampleCount -ne 9 -or $mixedWave.vcdValueChecks -ne 32) { throw "Incomplete mixed replay: $($mixedWave.diagnostic)" }
    $mixedRows = Get-Content -Raw -LiteralPath $mixedWave.eventSamplesPath | ConvertFrom-Json -AsHashtable
    if ($mixedRows[0].values[$wide] -cne '111111111' -or $mixedRows[3].values[$wide] -cne 'ZZZZZZZZZ' -or
        $mixedRows[4].values[$wide] -cne 'XXXXXXXXX') { throw 'Ascending parameterized source lost its elaborated width or four-state values.' }
    [IO.File]::WriteAllText($tb,$originalTb)
    [IO.File]::WriteAllText($observer,$originalObserver)
    Write-Host 'PASS Combines settled, clock-edge and event sites with an overridden ascending bus sharing a native sequence register name'

    foreach ($invalid in @('ordinary-and-event','verify-off','foreign-trigger','empty','duplicate','unselected','unknown','zero','fraction')) {
        $bad = $original | ConvertFrom-Json -AsHashtable
        $site = $bad.waveformAcceptance.locations.bus
        switch ($invalid) {
            'ordinary-and-event' { $site.vcdSampleEdge = @{signal='sticky_status_tb.clk';edge='posedge'} }
            'verify-off' { $bad.waveformAcceptance.verifyVcd = $false }
            'foreign-trigger' { $site.vcdSampleEvent.trigger = 'other.checked' }
            'empty' { $site.vcdSampleEvent.signals = @() }
            'duplicate' { $site.vcdSampleEvent.signals += $statusSignal }
            'unselected' { $site.vcdSampleEvent.signals = @('sticky_status_tb.unselected') }
            'unknown' { $site.vcdSampleEvent.foo = 1 }
            'zero' { $site.vcdSampleEvent.slots = 0 }
            'fraction' { $site.vcdSampleEvent.slots = 1.25 }
        }
        $errorRun = Invoke-EventCheck $bad 2
        if ($errorRun.error -notmatch 'vcdSampleEvent' -or $errorRun.waveformAcceptance) { throw "Invalid setting accepted: $invalid" }
    }
    Write-Host 'PASS Rejects conflicting sampling modes, foreign or duplicate signals and invalid slot declarations before simulation'

    if ($ModelSimBin) {
        $other = $original | ConvertFrom-Json -AsHashtable
        $other.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
        $model = Invoke-EventCheck $other
        if ($model.initial.engine -cne 'modelsim' -or $model.validation.status -cne 'passed' -or
            $model.waveformAcceptance.status -cne 'ready' -or $model.waveformAcceptance.vcdEventChecks -ne 7 -or
            -not (Select-String -LiteralPath $model.validation.simulate.stdout -Pattern '^# CHECKED_STICKY_HISTORIES 4096$' -Quiet)) {
            throw 'Original public assertions and independent histories must also pass on ModelSim.'
        }
        Write-Host 'PASS Repeats the original assertion sequence and all 4096 independent histories with ModelSim'
    }
}
finally {
    $expected = [IO.Path]::GetFullPath((Join-Path $temp "rtl-wave-event-$token"))
    if ($root -ceq $expected -and (Test-Path -LiteralPath $root -PathType Container)) { Remove-Item -LiteralPath $root -Recurse -Force }
}
