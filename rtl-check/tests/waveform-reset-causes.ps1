#requires -Version 7.2
param([string]$ModelSimBin)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root=[IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-reset-causes-'+[guid]::NewGuid().ToString('N')))).FullName
$fixture=Join-Path $kit 'examples/evaluation/reset-release'
$project=Join-Path $root 'reset-release'
Copy-Item -LiteralPath $fixture -Destination $project -Recurse
$config=Join-Path $project 'rtlcheck.json'
$public=Join-Path $project 'reset_release_tb.sv'
$observer=Join-Path $project 'reset_observer.sv'
$clock='reset_release_tb.dut.clk'; $reset='reset_release_tb.arst_n'
function Settings { Get-Content -Raw -LiteralPath (Join-Path $fixture 'rtlcheck.json')|ConvertFrom-Json -AsHashtable }
function Check($Settings,[int]$Expected=0){
    [IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $Settings -Depth 20))
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root 'runs') -Json
    $code=$LASTEXITCODE
    $run=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne $Expected){throw "Expected CLI $Expected, got $code ($($run.error) $($run.initial.diagnostic))."}
    $run
}
function Read-Rows([string]$Path){ Get-Content -Raw -LiteralPath $Path|ConvertFrom-Json -AsHashtable }
function Assert-NoEvidence($Wave,[string]$Reason){
    if($Wave.status -cne 'invalid_evidence' -or $Wave.diagnostic -notmatch $Reason -or $Wave.stimulusPath -or $Wave.vcdPath -or $Wave.gtkwPath -or $Wave.captureEventsPath){throw "Unexpected evidence: $($Wave.status) $($Wave.diagnostic)"}
}
try {
    $run=Check (Settings)
    $w=$run.waveformAcceptance
    if($w.status -cne 'ready' -or $w.timescale -cne '1ps' -or $w.vcdCaptureCauseChecks -ne 6 -or $w.vcdCaptureCauseCandidates -ne 6 -or $w.vcdAmbiguousCaptures -ne 0 -or
        $run.validation.status -cne 'passed' -or !(Select-String -LiteralPath $run.validation.simulate.stdout -Pattern '^CHECKED_RESET_HISTORIES 64$' -Quiet)){throw "Incomplete asynchronous process replay: $($w.diagnostic)"}
    $caps=@(Read-Rows $w.captureEventsPath); $samples=@(Read-Rows $w.eventSamplesPath)
    if(($caps.ForEach({$_.tick}) -join ',') -cne '3000,7000,12000,16000,20000,25000' -or
        ($samples.ForEach({$_.tick}) -join ',') -cne '4000,8000,13000,17000,21000,26000'){throw 'Drive, process and assertion times disagree.'}
    foreach($i in 0..5){
        $edge=$caps[$i].cause.candidates[0]
        $signal=if($i -in 0,3){$reset}else{$clock}
        if($caps[$i].cause.status -cne 'unique' -or $edge.signal -cne $signal -or $edge.tick -ne $caps[$i].tick -or $samples[$i].drive.capture.tick -ne $edge.tick -or
            $samples[$i].drive.meaning -cne 'inputs_at_process' -or $caps[$i].location -cne 'reset_release.sv:3'){throw "Wrong cause at sample $i."}
    }
    Write-Host 'PASS Matches both asynchronous assertions and four clock activations to six original output checks'

    $rtl=Join-Path $project 'reset_release.sv'
    $rtlText=[IO.File]::ReadAllText($rtl)
    $original=[IO.File]::ReadAllText($public)
    $pressure=@'
#3; clk=1; drive_reset(0); #1; verify(0,"Coincident clock and reset");
#1; clk=0; #1; clk=1; #1; verify(0,"Clock during held reset"); #1; clk=0;
#1; drive_reset(1); clock_check(0,"Release first"); clock_check(1,"Release second without redrive");
#2; arst_n=0; drive_reset(1); #1; verify(1,"Reset pulse already over");
#2; drive_reset(0); clk=1; #1; verify(0,"Separated reset then clock");
#1; clk=0; #1; drive_reset(1); #1; clk=1'bx; #1; verify(0,"Clock zero to X");
#1; clk=1; #1; verify(1,"Clock X to one");
#1; clk=0; #1; drive_reset(1'bz); #1; verify(1,"Reset one to Z");
#1; drive_reset(0); #1; verify(0,"Reset Z to zero");
#2; arst_n=1; #1; clk=1;
repeat (9) begin arst_n=0; arst_n=1; end
drive_reset(0); #1; verify(0,"Eleven candidates before one activation");
$display("RTL_CHECK_PASS");
'@
    $extra=$original.Replace('input bit level','input reg level').Replace('$display("RTL_CHECK_PASS");',$pressure)
    [IO.File]::WriteAllText($public,$extra)
    $settings=Settings
    $settings.waveformAcceptance.locations.release.vcdSampleEvent.driveCaptureEdge.slots=2
    $mixed=(Check $settings).waveformAcceptance
    if($mixed.status -cne 'ready' -or $mixed.vcdCaptureCauseChecks -ne 18 -or $mixed.vcdCaptureCauseCandidates -ne 29 -or $mixed.vcdAmbiguousCaptures -ne 2){throw "Missing mixed activations: $($mixed.diagnostic)"}
    $rows=@(Read-Rows $mixed.eventSamplesPath)
    $caps=@(Read-Rows $mixed.captureEventsPath)
    $both=$rows[6].drive.capture
    if($both.cause.status -cne 'multiple' -or ($both.cause.candidates.ForEach({$_.signal}) -join ',') -cne "$clock,$reset" -or
        ($both.cause.counters.ForEach({$_.count}) -join ',') -cne '1,1' -or $both.cause.vcdHistory.hex -cne '0114' -or
        !(Select-String -LiteralPath $mixed.stimulusPath -Pattern 'Coincident clock and reset.*唯一唤醒来源未确定' -Quiet)){throw 'Two eligible transitions were collapsed to a unique cause.'}
    Write-Host 'PASS Preserves both ordered candidate transitions for one DUT entry and marks the unique cause undetermined'
    if($rows[7].drive.sequence -ne $rows[6].drive.sequence -or $rows[7].drive.capture.cause.candidates[0].signal -cne $clock -or
        $rows[8].drive.sequence -ne $rows[9].drive.sequence -or $rows[8].drive.capture.tick -ge $rows[9].drive.capture.tick){throw 'Stable reset was mistaken for a new drive or a reset edge.'}
    Write-Host 'PASS Separates the clock while reset is held and both release edges following one input drive'
    $pulse=$caps[10]
    if($pulse.cause.candidates.Count -ne 1 -or $pulse.cause.candidates[0].signal -cne $reset -or $pulse.cause.candidates[0].to -cne '0' -or
        $pulse.values[$reset] -cne '1' -or $pulse.values[$clock] -cne '0'){throw 'A recovered pin level hid the triggering reset pulse.'}
    Write-Host 'PASS Records the reset falling edge even when the original process reads a released reset pin'
    if($caps[11].tick -ne $caps[12].tick -or $caps[11].slot -ne 1 -or $caps[12].slot -ne 2 -or
        $caps[11].cause.candidates[0].signal -cne $reset -or $caps[12].cause.candidates[0].signal -cne $clock -or
        $rows[11].drive.capture.sequence -ne $caps[12].sequence){throw 'Two delta-separated process activations lost their own pins or causes.'}
    Write-Host 'PASS Keeps two DUT activations at one VCD tick in separate GTKWave lanes'
    $states=@($caps[13..16]|ForEach-Object {$edge=$_.cause.candidates[0]; $edge.from+$edge.to})
    if(($states -join ',') -cne '0X,X1,1Z,Z0'){throw 'Missing four-state edge transitions.'}
    Write-Host 'PASS Preserves four-state positive and negative transitions with their independent input samples'
    $burst=$caps[-1].cause
    if($burst.candidates.Count -ne 11 -or $burst.candidates[0].signal -cne $clock -or $burst.counters[1].count -ne 10 -or
        $burst.vcdHistory.firstCandidate -ne 4 -or $burst.vcdHistory.count -ne 8 -or $burst.vcdHistory.hex -cne '1414141414141414'){throw 'A long burst lost native transitions or misrepresented the retained GTKWave bytes.'}
    Write-Host 'PASS Retains all eleven ordered native candidates and verifies the last eight against the packed GTKWave lane'
    $few=Settings
    Assert-NoEvidence (Check $few).waveformAcceptance 'driveCaptureEdge.slots to at least 2'
    Write-Host 'PASS Withholds unverifiable same-tick activation output when its second capture slot is missing'
    [IO.File]::WriteAllText($public,$original)

    $wrong=Settings; $wrong.waveformAcceptance.locations.release.vcdSampleEvent.driveCaptureEdge.async.edge='posedge'
    Assert-NoEvidence (Check $wrong).waveformAcceptance 'both complete scalar sensitivity terms'
    $wrong=Settings; $wrong.waveformAcceptance.locations.release.vcdSampleEvent.driveCaptureEdge.Remove('async')
    Assert-NoEvidence (Check $wrong).waveformAcceptance 'one original posedge clock process'
    $wrong=Settings; $wrong.waveformAcceptance.locations.release.vcdSampleEvent.driveCaptureEdge.async.signal=$clock
    if((Check $wrong 2).error -notmatch 'distinct selected scalar'){throw 'Duplicated sensitivity input accepted.'}
    Write-Host 'PASS Rejects incorrect polarity, omitted and duplicated inputs while preserving the functional verdict'
    $three=$rtlText.Replace('    reg first_stage;',"    reg spare=0, first_stage;").Replace('or negedge arst_n)','or negedge arst_n or posedge spare)')
    [IO.File]::WriteAllText($rtl,$three)
    $wrong=Settings; $wrong.waveformAcceptance.locations.release.vcdSampleEvent.driveCaptureEdge.anchor='always @(posedge clk or negedge arst_n or posedge spare) begin'
    Assert-NoEvidence (Check $wrong).waveformAcceptance 'complete scalar sensitivity terms'
    [IO.File]::WriteAllText($rtl,$rtlText)
    Write-Host 'PASS Rejects a declaration that covers only two terms of a three-input sensitivity list'
    $independent=Join-Path $project 'reset_history_tb.sv'
    $historyText=[IO.File]::ReadAllText($independent)
    foreach($file in $public,$independent){
        $content=[IO.File]::ReadAllText($file).Replace('clk=0','clk=HOLD').Replace('clk=1','clk=0').Replace('clk=HOLD','clk=1')
        [IO.File]::WriteAllText($file,$content)
    }
    [IO.File]::WriteAllText($rtl,$rtlText.Replace('posedge clk','negedge clk'))
    $negative=Settings; $edge=$negative.waveformAcceptance.locations.release.vcdSampleEvent.driveCaptureEdge
    $edge.edge='negedge'; $edge.anchor=$edge.anchor.Replace('posedge clk','negedge clk')
    $falling=(Check $negative).waveformAcceptance
    if($falling.status -cne 'ready' -or $falling.vcdCaptureCauseChecks -ne 6 -or @((Read-Rows $falling.captureEventsPath)|Where-Object {$_.cause.candidates[0].edge -cne 'negedge'}).Count){throw "Grouped same-polarity event was not matched: $($falling.diagnostic)"}
    [IO.File]::WriteAllText($rtl,$rtlText)
    [IO.File]::WriteAllText($public,$original)
    [IO.File]::WriteAllText($independent,$historyText)
    Write-Host 'PASS Resolves two same-polarity sensitivity inputs stored in one Icarus event node'
    if($ModelSimBin){
        $model=Settings; $model.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}
        $other=Check $model
        if($other.initial.engine -cne 'modelsim' -or $other.waveformAcceptance.status -cne 'invalid_evidence' -or
            $other.waveformAcceptance.diagnostic -cnotmatch 'explicit \$root path' -or $other.waveformAcceptance.vcdPath -or
            !(Select-String -LiteralPath $other.validation.simulate.stdout -Pattern '^# CHECKED_RESET_HISTORIES 64$' -Quiet)){throw 'Missing ModelSim functional results.'}
        Write-Host 'PASS ModelSim preserves both original verdicts when the Icarus drive site lacks the explicit root path'
    }
}finally{
    $checked=[IO.Path]::GetFullPath($root)
    if((Split-Path -Parent $checked) -eq $temp.TrimEnd('\','/') -and (Split-Path -Leaf $checked) -match '^rtl-reset-causes-[0-9a-f]{32}$'){
        Remove-Item -LiteralPath $checked -Recurse -Force
    }
}
