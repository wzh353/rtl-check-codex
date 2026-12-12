#requires -Version 7.2
param([string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root = [IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-origins-'+[guid]::NewGuid().ToString('N')))).FullName
$project = Join-Path $root 'quadrature'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/quadrature') -Destination $project -Recurse
$config = Join-Path $project 'rtlcheck.json'
$source = Join-Path $project 'quadrature_tb.sv'
$design = Join-Path $project 'quadrature.sv'
$validation = Join-Path $project 'quad_history_tb.sv'
$observer = Join-Path $project 'quad_observer.sv'
$originalConfig = [IO.File]::ReadAllText($config)
$tb = [IO.File]::ReadAllText($source)
$rtl = [IO.File]::ReadAllText($design)
$obs = [IO.File]::ReadAllText($observer)
$hist = [IO.File]::ReadAllText($validation)
$a = 'quadrature_tb.a'; $b = 'quadrature_tb.b'; $clock = 'quadrature_tb.dut.clk'
function Settings { $originalConfig | ConvertFrom-Json -AsHashtable }
function Check($Cfg,[int]$Code=0) {
    [IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $Cfg -Depth 14))
    $raw=& ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root 'runs') -Json
    $rc=$LASTEXITCODE
    $run=($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if($rc -ne $Code -or ($rc -eq 0 -and ($run.status -cne 'passed' -or $run.validation.status -cne 'passed'))){
        throw "Unexpected project result $rc. $($run.error) $($run.initial.diagnostic)"
    }
    return $run
}
function Rejected($Wave,[string]$Pattern) {
    if($Wave.status -cne 'invalid_evidence' -or $Wave.diagnostic -notmatch $Pattern -or
        $Wave.vcdPath -or $Wave.gtkwPath -or $Wave.stimulusPath -or $Wave.eventSamplesPath -or $Wave.driveEventsPath -or $Wave.captureEventsPath -or
        -not [IO.File]::Exists($Wave.diagnosticVcdPath)){throw "Expected '$Pattern' with diagnostic evidence only. Got $($Wave.status) $($Wave.diagnostic)"}
}
function Rows([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
try {
    $base=Settings
    $frozen=@('quadrature.sv','quadrature_tb.sv','quad_history_tb.sv','quad_observer.sv','spec.txt')
    $fingerprint=Get-RtlInputDigest $project $frozen
    $run=Check $base; $w=$run.waveformAcceptance
    if($w.status -cne 'ready' -or $w.vcdDriveChecks -ne 8 -or $w.vcdEventChecks -ne 7 -or $w.vcdValueChecks -ne 30 -or
        $w.vcdCaptureChecks -ne 8 -or $w.vcdCaptureValueChecks -ne 24 -or $w.randomSeeds.status -cne 'not_used' -or
        $w.timescale -cne '1ps' -or (Get-RtlInputDigest $project $frozen) -cne $fingerprint -or
        -not (Select-String -LiteralPath $run.validation.simulate.stdout -Pattern '^CHECKED_QUADRATURE_HISTORIES 64$' -Quiet)){throw "Incomplete source-aware replay: $($w.diagnostic)"}
    $drives=@(Rows $w.driveEventsPath); $checks=@(Rows $w.eventSamplesPath); $cp=@(Rows $w.captureEventsPath)
    if(($drives.ForEach({$_.sourceId}) -join ',') -cne 'phase_b,phase_a,phase_b,phase_a,phase_a,phase_a,phase_b,phase_b' -or
        ($checks.ForEach({$_.drive.sequence}) -join ',') -cne '1,2,3,4,5,7,8' -or $drives[5].tick -ne 30000 -or $drives[6].tick -ne 30000 -or
        $drives[5].values[$a]+$drives[5].values[$b] -cne '00' -or $drives[6].values[$a]+$drives[6].values[$b] -cne '01' -or
        $cp[6].tick -ne 32000 -or $cp[6].precedingDriveSequence -ne 7 -or $cp[6].values[$a]+$cp[6].values[$b] -cne '01' -or
        $checks[5].tick -ne 33000 -or $checks[5].drive.meaning -cne 'inputs_at_clock' -or $checks[5].drive.capture.location -cne 'quadrature.sv:4' -or
        $checks[5].values.'quadrature_tb.position' -cne '00000011' -or $checks[5].values.'quadrature_tb.invalid' -cne '1' -or
        -not ([IO.File]::ReadAllText($w.stimulusPath).Contains('32 ns，quadrature_tb.dut.clk posedge，quadrature.sv:4'))){throw 'Incorrect drive, DUT process edge or original assertion.'}
    Write-Host 'PASS Resolves two source lines at 30 ns, independently samples the DUT inputs at 32 ns and binds the original 33 ns assertion'

    $program=$w.sourceProgram
    $before=[IO.File]::ReadAllLines($program.originalPath)
    $after=[IO.File]::ReadAllLines($program.replayPath)
    $extra=0
    $sites=$w.vcdDriveEvent.sourceMap
    $cap=$w.vcdCaptureEdges.phase
    for($i=0;$i -lt $before.Length;$i++){
        $origin=@($sites|Where-Object instructionLine -eq ($i+1))
        if($origin.Count){
            if($after[$i+$extra].Trim() -cne "%pushi/vec4 $($origin[0].code), 0, 32;" -or $after[$i+$extra+1] -cnotmatch '^\s*%store/vec4 v\w+, 0, 32;$'){throw 'Unexpected input origin instrumentation.'}
            $extra+=2
        }
        if($before[$i] -cne $after[$i+$extra]){throw 'An original executable instruction changed.'}
        if($cap.waitInstructionLine -eq $i+1){$extra++;if($after[$i+$extra] -cnotmatch '^\s*%event E_\w+;$'){throw 'Missing private process marker.'}}
    }
    if($program.driveEmitters -ne 2 -or $program.clockWaits -ne 1 -or $extra -ne 5 -or $before.Length+$extra -ne $after.Length -or
        (Get-FileHash $program.originalPath).Hash -cne $program.originalSha256 -or (Get-FileHash $program.replayPath).Hash -cne $program.replaySha256){throw 'Replay program provenance incomplete.'}
    Write-Host 'PASS Preserves every original VVP instruction and hashes both programs with exactly two private source writes and one process marker'

    $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $view=[IO.File]::ReadAllLines($w.gtkwPath)
    $entries=@(foreach($drive in $drives){
        $origin=$sites[$drive.sourceCode-1]
        if($origin.id -cne $drive.sourceId -or $origin.assignmentLocation -cne $drive.location -or $origin.triggerLocation -cne $drive.triggerLocation -or
            $origin.assignedSignals -cnotcontains $(if($origin.id -ceq 'phase_a'){$a}else{$b})){throw 'Wrong source map.'}
        $null=$names.Add($drive.sourceSignal)
        @{tick=$drive.tick;kind='Source code';values=@{$drive.sourceSignal=[Convert]::ToString([long]$drive.sourceCode,2).PadLeft(32,'0')}}
    })
    $entries+=@(foreach($row in $cp){
        foreach($name in $row.values.Keys){
            $held=$row.sampledSignals[$name];$null=$names.Add($held)
            @{tick=$row.tick;kind='DUT input';values=@{$held=$row.values[$name]}}
        }
    })
    $header=Read-RtlWaveformAcceptanceVcd $w.vcdPath @($names)
    foreach($name in $names){if($view -cnotcontains $header.variables[$name].viewName){throw "GTKWave omitted $name"}}
    if((Confirm-RtlVcdRecords $w.vcdPath $header $entries) -ne 32){throw 'Missing raw VCD source/capture values.'}
    Write-Host 'PASS Reads every drive source code and all native capture data from the VCD and GTKWave selection'

    $same=@'
        drive_b(0); drive_a(0); check_step(2, 0, "B then A");
        drive_a(0); drive_b(0); check_step(2, 0, "A then B");
        $display("RTL_CHECK_PASS");
'@
    [IO.File]::WriteAllText($source,$tb.Replace('$display("RTL_CHECK_PASS");',$same))
    $sameWave=(Check $base).waveformAcceptance
    if($sameWave.status -cne 'ready'){throw $sameWave.diagnostic}
    $last=@(Rows $sameWave.driveEventsPath|Select-Object -Last 4)
    if(($last.ForEach({$_.sourceId}) -join ',') -cne 'phase_b,phase_a,phase_a,phase_b' -or
        ($last.ForEach({$_.values[$a]+$_.values[$b]}) -join ',') -cne '00,00,00,00'){throw 'Identical values lost their executable origins.'}
    [IO.File]::WriteAllText($source,$tb)
    Write-Host 'PASS Distinguishes unchanged two-bit snapshots from both source statements in either order'

    $noEdge=Settings; $noEdge.waveformAcceptance.locations.phase.vcdSampleEvent.Remove('driveCaptureEdge')
    Rejected (Check $noEdge).waveformAcceptance 'delayed responses.*driveSequenceSignal'
    $old=Settings; $decl=$old.waveformAcceptance.vcdDriveEvent
    $decl.Remove('sources');$decl.file='quadrature_tb.sv';$decl.anchor='a = level;'
    Rejected (Check $old).waveformAcceptance '2 identifiable trigger statements'
    $half=Settings; $half.waveformAcceptance.vcdDriveEvent.sources.Remove('phase_b')
    Rejected (Check $half).waveformAcceptance 'cover every compiled emitter'
    $duplicate=Settings; $duplicate.waveformAcceptance.vcdDriveEvent.sources.phase_b.anchor='a = level;'
    Rejected (Check $duplicate).waveformAcceptance 'distinct original assignment'
    Write-Host 'PASS Requires every original emitter exactly once and preserves rejection of ambiguous delayed input without a DUT sampling point'

    $wrong=Settings; $wrong.waveformAcceptance.locations.phase.vcdSampleEvent.driveCaptureEdge.edge='negedge'
    Rejected (Check $wrong).waveformAcceptance 'original negedge clock process'
    $wrong=Settings; $wrong.waveformAcceptance.locations.phase.vcdSampleEvent.driveCaptureEdge.signal=$a
    Rejected (Check $wrong).waveformAcceptance 'original posedge clock process'
    $wrong=Settings; $wrong.waveformAcceptance.locations.phase.vcdSampleEvent.driveCaptureEdge.anchor='previous <= current;'
    Rejected (Check $wrong).waveformAcceptance 'original posedge clock process'
    Write-Host 'PASS Rejects a different edge polarity, a different scalar pin and a source line that is not the selected DUT wait'

    [IO.File]::WriteAllText($source,$tb.Replace('reg signed [7:0] expected;', 'reg spare = 0; reg signed [7:0] expected;').Replace('drive_b(1); check_step(1,','drive_b(1); spare=1; check_step(1,'))
    [IO.File]::WriteAllText($observer,$obs.Replace('a=%b,b=%b','a=%b,b=%b,spare=%b').Replace('quadrature_tb.a, quadrature_tb.b);','quadrature_tb.a, quadrature_tb.b, quadrature_tb.spare);'))
    $sp=Settings; $sp.waveformAcceptance.signals+='quadrature_tb.spare';$sp.waveformAcceptance.vcdDriveEvent.signals+='quadrature_tb.spare'
    Rejected (Check $sp).waveformAcceptance 'directly connected selected inputs'
    [IO.File]::WriteAllText($design,$rtl.Replace('input wire clk, rst, a, b,','input wire clk, rst, a, b, spare,'))
    [IO.File]::WriteAllText($validation,$hist.Replace('reg clk=0, rst, a, b;', 'reg clk=0, rst, a, b, spare=0;'))
    Rejected (Check $sp).waveformAcceptance "Clocked input 'quadrature_tb.spare'.*differs from drive #1"
    [IO.File]::WriteAllText($design,$rtl);[IO.File]::WriteAllText($observer,$obs);[IO.File]::WriteAllText($validation,$hist)
    Write-Host 'PASS Rejects both an unrelated shadow signal and a real DUT input changed after the reported drive'

    [IO.File]::WriteAllText($source,$tb.Replace('drive_b(1); check_step(1,', 'drive_a(0); #1; clk=1; #1; clk=0; check_step(0,0,"Repeated capture"); drive_b(1); check_step(1,'))
    Rejected (Check $base).waveformAcceptance 'Multiple clocked input captures'
    [IO.File]::WriteAllText($source,$tb.Replace('reg clk = 0, rst', "reg clk = 1'bx, rst"))
    Rejected (Check $base).waveformAcceptance 'Clock edge|requires.*edge|VCD.*->'
    [IO.File]::WriteAllText($source,$tb)
    Write-Host 'PASS Rejects repeated captures for one stimulus and a first edge arriving from an unknown clock level'

    $tagged=Settings
    $tag='quadrature_tb.txn'
    $tagged.waveformAcceptance.signals+=$tag
    $tagged.waveformAcceptance.locations.phase.vcdSampleEvent.driveSequenceSignal=$tag
    $tagTb=$tb.Replace('event phase_driven, checked;', 'reg [7:0] txn=0; event phase_driven, checked;').
        Replace('        a = level;', "        txn = txn+1;`n        a = level;").Replace('        b = level;', "        txn = txn+1;`n        b = level;")
    [IO.File]::WriteAllText($source,$tagTb)
    $tagWave=(Check $tagged).waveformAcceptance
    if($tagWave.status -cne 'ready' -or $tagWave.vcdValueChecks -ne 37){throw "Missing scoreboard evidence: $($tagWave.diagnostic)"}
    $both=@(Rows $tagWave.eventSamplesPath)[5].drive
    if($both.meaning -cne 'scoreboard_transaction' -or $both.method -cne 'sampled_sequence' -or $both.sequence -ne 7 -or $both.capture.tick -ne 32000){throw 'Clock/scoreboard association differs.'}
    [IO.File]::WriteAllText($source,$tagTb.Replace('drive_a(0); drive_b(1); check_step(3, 1,', 'drive_a(0); drive_b(1); txn=6; check_step(3, 1,'))
    Rejected (Check $tagged).waveformAcceptance 'No clocked input capture'
    [IO.File]::WriteAllText($source,$tb)
    Write-Host 'PASS Combines a real scoreboard tag and the DUT input capture and rejects a tagged drive superseded before the active edge'

    foreach($kind in @('mixed','foreign','unknown','clock','source-id')){
        $bad=Settings
        switch($kind){
            mixed {$bad.waveformAcceptance.vcdDriveEvent.file='quadrature_tb.sv'}
            foreign {$bad.waveformAcceptance.vcdDriveEvent.sources.phase_a.file='quad_history_tb.sv'}
            unknown {$bad.waveformAcceptance.vcdDriveEvent.sources.phase_b.foo=1}
            clock {$bad.waveformAcceptance.locations.phase.vcdSampleEvent.driveCaptureEdge.file='quadrature_tb.sv'}
            source-id {$bad.waveformAcceptance.vcdDriveEvent.sources['a|b']=@{file='quadrature_tb.sv';anchor='a = level;'}}
        }
        if((Check $bad 2).error -notmatch 'vcdDriveEvent|driveCaptureEdge'){throw "Invalid $kind settings accepted."}
    }
    Write-Host 'PASS Validates source maps, source ownership and the RTL clock process configuration before simulation'
    $strict=Rows (Join-Path $project 'four-state.json')
    $four=Check $strict
    if($four.waveformAcceptance.status -cne 'ready' -or
        -not (Select-String -LiteralPath $four.initial.regressions[0].check.simulate.stdout -Pattern '^CHECKED_FOUR_STATE_PAIRS 256 AMBIGUOUS 192$' -Quiet)){throw 'Missing four-state oracle coverage.'}
    $manifest=Rows (Join-Path $kit 'examples/evaluation/quadrature-four-state.json')
    $mutation=$manifest.cases[0].mutations[0]
    [IO.File]::WriteAllText($design,$rtl.Replace($mutation.before,$mutation.after))
    $binary=Check $base
    $rejected=Check $strict 1
    if($binary.waveformAcceptance.status -cne 'ready' -or $rejected.initial.failedRegression -cne 'four-state-phase-pairs' -or
        -not (Select-String -LiteralPath $rejected.initial.regressions[0].check.simulate.stdout -Pattern '00->1x expected=0/x actual=0/0' -Quiet)){throw 'Binary-compatible X suppression was not distinguished.'}
    [IO.File]::WriteAllText($design,$rtl)
    Write-Host 'PASS Keeps the binary profile and detects a diagonal truth table that masks 192 unresolved invalid flags in the optional four-state profile'
    if($ModelSimBin){
        $other=$strict;$other.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}
        $model=Check $other
        $wave=$model.waveformAcceptance
        if($model.initial.engine -cne 'modelsim' -or $wave.status -cne 'invalid_evidence' -or $wave.diagnostic -cnotmatch 'explicit \$root' -or
            $wave.vcdPath -or $wave.gtkwPath -or $wave.stimulusPath -or $wave.driveEventsPath -or $wave.captureEventsPath -or
            -not (Select-String -LiteralPath $model.initial.regressions[0].check.simulate.stdout -Pattern '^# CHECKED_FOUR_STATE_PAIRS 256 AMBIGUOUS 192$' -Quiet) -or
            -not (Select-String -LiteralPath $model.validation.simulate.stdout -Pattern '^# CHECKED_QUADRATURE_HISTORIES 64$' -Quiet)){throw 'Missing second simulator validation.'}
        Write-Host 'PASS Repeats all public assertions, 256 four-state pairs and 64 independent three-frame phase histories under ModelSim'
    }
} finally {
    if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($root)) -ceq $temp.TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-origins-[0-9a-f]{32}$') { Remove-Item -LiteralPath $root -Recurse -Force }
}
