#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$ModelSimBin) {
    try { $ModelSimBin = Split-Path -Parent (Find-RtlExecutable 'vsim') }
    catch { Write-Host 'SKIP ModelSim reset cause checks require ModelSim'; return }
}
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-ms-reset-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$fixture = Join-Path $kit 'examples/evaluation/reset-release'
$project = Join-Path $root 'reset-release'
Copy-Item -LiteralPath $fixture -Destination $project -Recurse
$inputs = @('reset_release.sv','reset_release_tb.sv','reset_history_tb.sv','reset_observer.sv','spec.txt')
$fixtureDigest = Get-RtlInputDigest $fixture $inputs
$config = Join-Path $project 'rtlcheck.json'
$public = Join-Path $project 'reset_release_tb.sv'
$rtl = Join-Path $project 'reset_release.sv'
$history = Join-Path $project 'reset_history_tb.sv'
$observer = Join-Path $project 'reset_observer.sv'
$assignment = '$root.reset_release_tb.arst_n = level;'
$original = [IO.File]::ReadAllText($public).Replace('arst_n = level;', $assignment)
$design = [IO.File]::ReadAllText($rtl)
$histories = [IO.File]::ReadAllText($history)
$text = [IO.File]::ReadAllText($observer).Replace('module reset_observer;', "module reset_observer;`n    timeunit 1fs; timeprecision 1fs;").Replace('$simtime()', '$time')
[IO.File]::WriteAllText($observer,$text)
$clock = 'reset_release_tb.dut.clk'
$reset = 'reset_release_tb.arst_n'
$physicalReset = 'reset_release_tb.dut.arst_n'

function Settings {
    $cfg = Get-Content -Raw -LiteralPath (Join-Path $fixture 'rtlcheck.json') | ConvertFrom-Json -AsHashtable
    $cfg.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    $cfg.waveformAcceptance.vcdDriveEvent.anchor = $assignment
    return $cfg
}

function Check([string]$Name, $Settings, [string]$Bench = $original, [string]$DesignSource = $design, [string]$HistoryBench = $histories) {
    [IO.File]::WriteAllText($public,$Bench)
    [IO.File]::WriteAllText($rtl,$DesignSource)
    [IO.File]::WriteAllText($history,$HistoryBench)
    [IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $Settings -Depth 18))
    $before = Get-RtlInputDigest $project $inputs
    $lines = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 65 -Json
    $code = $LASTEXITCODE
    $run = ($lines -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.initial.engine -cne 'modelsim' -or $run.status -cne 'passed' -or $run.validation.status -cne 'passed' -or
        !(Select-String -LiteralPath $run.validation.simulate.stdout -Pattern '^# CHECKED_RESET_HISTORIES 64$' -Quiet) -or
        (Get-RtlInputDigest $project $inputs) -cne $before -or (Get-RtlInputDigest $fixture $inputs) -cne $fixtureDigest) {
        throw "$Name should pass both testbenches with their inputs preserved. $($run.error) $($run.runDirectory)"
    }
    return $run.waveformAcceptance
}

function Rows([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
function Reject($Wave, [string]$Reason) {
    if ($Wave.status -cne 'invalid_evidence' -or $Wave.diagnostic -cnotmatch $Reason -or $Wave.vcdPath -or $Wave.gtkwPath -or
        $Wave.captureEventsPath -or $Wave.eventSamplesPath -or $Wave.stimulusPath -or $Wave.openCommand) {
        throw "Expected '$Reason', got '$($Wave.status)' and '$($Wave.diagnostic)'."
    }
}

try {
    $wave = Check 'regular' (Settings)
    if ($wave.status -cne 'ready' -or $wave.timescale -cne '1fs' -or $wave.vcdCaptureCauseChecks -ne 6 -or
        $wave.vcdCaptureCauseCandidates -ne 6 -or $wave.vcdAmbiguousCaptures -ne 0 -or
        $wave.vcdCaptureEdges.release.inputPins[$reset] -cne $physicalReset -or
        ($wave.vcdCaptureEdges.release.outputDriverStatements.'reset_release_tb.released' -join ',') -cne 'reset_release.sv:6,reset_release.sv:9' -or
        !(Select-String -LiteralPath $wave.gtkwPath -Pattern ([regex]::Escape($physicalReset)) -Quiet)) {
        throw "Incomplete ModelSim reset replay. $($wave.status) $($wave.diagnostic) $($wave.samplingLogPath)"
    }
    $captures = @(Rows $wave.captureEventsPath)
    $samples = @(Rows $wave.eventSamplesPath)
    if (($captures.tick -join ',') -cne '3000000,7000000,12000000,16000000,20000000,25000000' -or
        ($samples.tick -join ',') -cne '4000000,8000000,13000000,17000000,21000000,26000000') { throw 'The original activations or assertions changed time.' }
    foreach ($i in 0..5) {
        $edge = $captures[$i].cause.candidates[0]
        $signal = if ($i -in 0,3) { $reset } else { $clock }
        if ($edge.signal -cne $signal -or $edge.tick -ne $captures[$i].tick -or $captures[$i].cause.status -cne 'unique' -or $captures[$i].cause.source -cne 'modelsim_vcd' -or
            $samples[$i].drive.capture.tick -ne $edge.tick -or $captures[$i].location -cne 'reset_release.sv:3') {
            throw "Wrong reset or clock cause at assertion $i."
        }
    }
    Write-Host 'PASS ModelSim matches each original assertion to one verified reset or clock wake and reads 64 independent histories'

    $pressure = @'
#3; clk=1; drive_reset(0); #1; verify(0,"Coincident clock and reset");
#1; clk=0; #1; clk=1; #1; verify(0,"Clock during held reset"); #1; clk=0;
#1; drive_reset(1); clock_check(0,"Release first"); clock_check(1,"Release second without redrive");
#2; arst_n=0; arst_n=1; #0; #1; verify(1,"Unpropagated reset pulse");
#2; drive_reset(0); clk=1; #1; verify(0,"Separated reset then clock");
#1; clk=0; #1; drive_reset(1); #1; clk=1'bx; #1; verify(0,"Clock zero to X");
#1; clk=1; #1; verify(1,"Clock X to one");
#1; clk=0; #1; drive_reset(1'bz); #1; verify(1,"Reset one to Z");
#1; drive_reset(0); #1; verify(0,"Reset Z to zero");
#2; arst_n=1; #1; clk=1;
repeat (9) begin arst_n=0; arst_n=1; end
drive_reset(0); #1; verify(0,"Physical inputs after a source burst");
$display("RTL_CHECK_PASS");
'@
    $mixedBench = $original.Replace('input bit level','input reg level').Replace('$display("RTL_CHECK_PASS");',$pressure)
    $mixed = Settings
    $mixed.waveformAcceptance.locations.release.vcdSampleEvent.driveCaptureEdge.slots = 2
    $wave = Check 'mixed' $mixed $mixedBench
    if ($wave.status -cne 'ready' -or $wave.vcdCaptureCauseChecks -ne 17 -or $wave.vcdCaptureCauseCandidates -ne 19 -or $wave.vcdAmbiguousCaptures -ne 2) {
        throw "Incomplete ModelSim mixed replay. $($wave.status) $($wave.diagnostic) $($wave.samplingLogPath)"
    }
    $captures = @(Rows $wave.captureEventsPath)
    $samples = @(Rows $wave.eventSamplesPath)
    $both = $captures[6].cause
    if ($both.status -cne 'multiple' -or ($both.candidates.signal -join ',') -cne "$clock,$reset" -or $both.vcdHistory.hex -cne '0114' -or
        $captures[10].tick -ne 49000000 -or $captures[11].tick -ne 49000000 -or ($captures[10..11].slot -join ',') -cne '1,2' -or
        $captures[10].cause.candidates[0].signal -cne $reset -or $captures[11].cause.candidates[0].signal -cne $clock -or
        $samples[11].drive.capture.sequence -ne $captures[11].sequence) { throw 'Coincident and delta-separated DUT activations were conflated.' }
    Write-Host 'PASS ModelSim keeps both eligible edges for one wake and separates two wakes at the same tick'
    $states = @($captures[12..15] | ForEach-Object { $edge = $_.cause.candidates[0]; $edge.from + $edge.to })
    if (($states -join ',') -cne '0X,X1,1Z,Z0' -or ($captures[-1].cause.counters.ForEach({$_.count}) -join ',') -cne '1,1' -or
        @($captures | Where-Object tick -eq 46000000).Count -or $samples[10].drive.capture.tick -ne 42000000) {
        throw 'Four-state port transitions or an upstream-only pulse were misattributed.'
    }
    Write-Host 'PASS ModelSim keeps X/Z transitions and excludes source pulses that never reached the DUT port'
    Reject (Check 'overflow' (Settings) $mixedBench) 'driveCaptureEdge.slots to at least 2'
    Write-Host 'PASS ModelSim withholds acceptance when a second same-tick capture exceeds the configured slots'
    $wave = Check 'zero-wake' (Settings) ($original.Replace('#3; drive_reset(0);','#0; drive_reset(0);'))
    if ($wave.status -cne 'ready' -or $wave.vcdCaptureCauseChecks -ne 6) { throw "Missing ModelSim startup cause: $($wave.diagnostic)" }
    $startup = @(Rows $wave.captureEventsPath)[0].cause
    if ($startup.source -cne 'modelsim_list') { throw 'The tick-zero cause lacked native delta evidence.' }
    $zero = $startup.candidates[0]
    if ($zero.tick -ne 0 -or $zero.signal -cne $reset -or $zero.from -cne '1' -or $zero.to -cne '0') { throw 'The startup list did not establish the real reset transition.' }
    Write-Host 'PASS ModelSim recovers the tick-zero reset wake from the native delta list'

    $prelude = $original.Replace('#3; drive_reset(0);',"#0; arst_n=0; #1; arst_n=1;`n        #3; drive_reset(0);")
    $wave = Check 'zero-before-drive' (Settings) $prelude
    if ($wave.status -cne 'ready' -or $wave.vcdCaptureCauseChecks -ne 7 -or !$wave.startupEventListPath) {
        throw "The reset-only startup wake lost its published evidence. $($wave.status) $($wave.diagnostic)"
    }
    $startup = @(Rows $wave.captureEventsPath)[0]
    $drive = @(Rows $wave.driveEventsPath)[0]
    $native = [IO.File]::ReadAllText($wave.startupEventListPath)
    if ($startup.tick -ne 0 -or $startup.precedingDriveSequence -or $startup.cause.source -cne 'modelsim_list' -or
        $startup.cause.vcdHistory.hex -cne '14' -or $drive.tick -ne 4000000 -or
        $native -cnotmatch "(?m)^/reset_release_tb/dut/arst_n (?:1'h)?0\s*$" -or $native -cmatch '(?m)^@[1-9]' -or
        !(Select-String -LiteralPath $wave.stimulusPath -Pattern 'startup-events\.lst' -Quiet)) {
        throw 'The published startup list does not describe the original reset edge before the first drive.'
    }
    Write-Host 'PASS ModelSim publishes the original startup pin evidence even before the first annotated drive'

    $zeroBench = $original.Substring(0,$original.IndexOf('    initial begin',[StringComparison]::Ordinal)) + @'
    initial begin
        #0; drive_reset(0);
        clk=1;
        wait (released === 1'b0);
        verify(0,"Tick-zero reset assertion");
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
'@
    $wave = Check 'startup-only' $mixed $zeroBench
    if ($wave.status -cne 'ready' -or $wave.vcdSource -cne 'modelsim_wlf' -or $wave.vcdCaptureCauseChecks -ne 2) {
        throw "The ModelSim WLF did not preserve mixed process evidence. $($wave.status) $($wave.diagnostic)"
    }
    $startup = @(Rows $wave.captureEventsPath)
    if (($startup.slot -join ',') -cne '1,2' -or ($startup.cause.vcdHistory.hex -join ',') -cne '14,01' -or
        @($startup | Where-Object { $_.tick -ne 0 -or $_.cause.source -cne 'modelsim_list' }).Count) { throw 'The two startup wakes lost their native order or held histories.' }
    Write-Host 'PASS ModelSim checks two tick-zero wakes and held histories when the entire replay ends in the first tick'

    $aliased = Settings
    $header = 'always_ff @(negedge rst_pin, posedge clk) begin'
    $aliased.waveformAcceptance.locations.release.vcdSampleEvent.driveCaptureEdge.anchor = $header
    $aliasDesign = $design.Replace('always @(posedge clk or negedge arst_n) begin',$header).Replace('clk, arst_n','clk, rst_pin').Replace("if (!arst_n) begin`r`n            first_stage",'if (!rst_pin) begin first_stage').Replace("if (!arst_n) begin`n            first_stage",'if (!rst_pin) begin first_stage')
    $connection = 'reset_release dut (.clk(clk), .rst_pin(arst_n), .released(released));'
    $wave = Check 'alias' $aliased ($original.Replace('reset_release dut (.*);',$connection)) $aliasDesign ($histories.Replace('reset_release dut (.*);',$connection))
    if ($wave.status -cne 'ready' -or $wave.vcdCaptureCauseChecks -ne 6 -or $wave.vcdCaptureEdges.release.inputPins[$reset] -cne 'reset_release_tb.dut.rst_pin') {
        throw "The native connection or inline process entry differs. $($wave.status) $($wave.diagnostic) $($wave.samplingLogPath)"
    }
    Write-Host 'PASS ModelSim resolves a renamed reset pin, a reversed comma sensitivity list and repeated PCs on the entry line'

    $wrong = Settings
    $wrong.waveformAcceptance.locations.release.vcdSampleEvent.driveCaptureEdge.async.edge = 'posedge'
    Reject (Check 'wrong-edge' $wrong) 'complete scalar sensitivity terms'
    Write-Host 'PASS ModelSim withholds waveform acceptance for a sensitivity declaration with the wrong polarity'
    $wrong = Settings
    $spare = 'always @(posedge clk or negedge arst_n) begin // unrelated process'
    $wrong.waveformAcceptance.locations.release.vcdSampleEvent.driveCaptureEdge.anchor = $spare
    $other = "reg spare;`n    $spare`n        spare <= arst_n;`n    end`n    endmodule"
    Reject (Check 'wrong-process' $wrong -DesignSource ($design.Replace('endmodule',$other))) 'does not drive checked output'
    Write-Host 'PASS ModelSim rejects a different process with the same sensitivity terms'
    if ($EvidenceDir) { Write-Host "Evidence: $root" }
} finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root) -eq $parent.TrimEnd('\','/') -and (Split-Path -Leaf $root) -match '^rtl-ms-reset-[0-9a-f]{8}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
