#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) {try {$Yosys=Find-RtlYosys ''}catch {Write-Host 'SKIP Witness reuse needs Yosys';return}}
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$parent=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{$temp}
$root=[IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-reuse-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
function Read-Data($Path){Get-Content -LiteralPath $Path -Raw|ConvertFrom-Json -AsHashtable}
function Write-Data($Path,$Data){[IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Data -Depth 20))}
function Check-Fixture($Config,$Label){
    $path=Join-Path $root "$Label.json"
    Write-Data $path $Config
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root 'runs') -TimeoutSeconds 75 -Json
    ($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
}
try {
    [IO.File]::WriteAllText((Join-Path $root 'probe.sv'),@'
module probe(input clk, input d, output reg q);
`ifndef FORMAL
    initial begin
        q=0;
        if ($test$plusargs("FAIL_REPLAY")) $fatal(1,"Requested replay failure");
    end
`endif
    always @(posedge clk) q <= d;
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $root 'h.sv'),@'
module h(input clk,input d,output q);
    probe dut(.*);
    reg past=0, started_low=0;
    always @(posedge clk) begin past <= 1; started_low <= !q; end
    always @* begin
        low: cover(!past && !d && !q);
        high: cover(!past && !d && q);
        other: cover(!past && d && !q);
        later: cover(past && started_low && !d && !q);
    end
endmodule
'@)
    $config=@{top='probe';sources=@('probe.sv');formal=@{top='h';sources=@('h.sv');clock='clk';depth=2;
        requiredCovers=@('low','high','other','later');executable=$Yosys;replay=@{dut='probe'}}}
    $engines=@('icarus');if($ModelSimBin){$engines+='modelsim'}
    $evidence=[Collections.Generic.List[object]]::new()
    foreach($engine in $engines){
        if($engine -ceq 'modelsim'){$config.simulator=@{engine=$engine;binDirectory=$ModelSimBin}}
        $config.formal.replay.Remove('reuseStimuli')
        $baseline=Check-Fixture $config "$engine-single"
        $config.formal.replay.reuseStimuli=$true
        $shared=Check-Fixture $config "$engine-shared"
        $a=$baseline.initial.formal.replay;$b=$shared.initial.formal.replay
        if($a.nativeRuns -ne 4 -or $a.reusedTraces -ne 0 -or $b.nativeRuns -ne 3 -or $b.reusedTraces -ne 1 -or
            $baseline.initial.formal.reachedCoverCount -ne 4 -or $shared.initial.formal.reachedCoverCount -ne 4){throw "Expected four independent executions and three shared ones. $($baseline.runDirectory) $($shared.runDirectory)"}
        foreach($group in @($a,$b)){
            $physical=@(Get-ChildItem -LiteralPath (Split-Path -Parent (Split-Path -Parent $group.monitor)) -Recurse -File -Filter '*.vcd')
            if($physical.Count -ne $group.nativeRuns){throw "Native VCD files differ from run count ($($physical.Count))."}
        }
        $low=$b.traces|Where-Object id -CEQ 'low';$high=$b.traces|Where-Object id -CEQ 'high'
        if($low.status -cne 'reproduced' -or $high.status -cne 'diverged' -or $high.firstDifference.port -cne 'q' -or
            $high.knownDifferenceBits -ne 1 -or $high.firstDifference.solver -cne '1' -or $high.firstDifference.actual -cne '0' -or
            $low.executionId -cne $high.executionId -or $low.vcdPath -cne $high.vcdPath -or $low.gtkwPath -cne $high.gtkwPath -or
            $low.simulate.stdout -cne $high.simulate.stdout -or $low.witnessPath -ceq $high.witnessPath -or $low.observationsPath -ceq $high.observationsPath){throw "$engine conflated property expectations or incorrectly attributed a native execution."}
        foreach($t in $b.traces){
            $original=$a.traces|Where-Object id -CEQ $t.id
            $prev=@(Read-Data $original.observationsPath);$current=@(Read-Data $t.observationsPath)
            if($original.status -cne $t.status -or $original.step -ne $t.step -or $original.knownDifferenceBits -ne $t.knownDifferenceBits -or
                $t.vcdValueChecks -le 0 -or $current.Count -ne $prev.Count){throw "$engine replay mismatch at $($t.id)."}
            for($i=0;$i -lt $current.Count;$i++){
                if($prev[$i].flags -cne $current[$i].flags -or $prev[$i].timePs -ne $current[$i].timePs -or $prev[$i].target.event -cne $current[$i].target.event -or
                    $prev[$i].pins.q -cne $current[$i].pins.q -or $prev[$i].pins.d -cne $current[$i].pins.d){throw "$engine replay sample differs at $($t.id) step $($i+1)."}
            }
        }
        $evidence.Add(@{engine=$engine;independent=(Join-Path $baseline.runDirectory 'summary.json');shared=(Join-Path $shared.runDirectory 'summary.json')})
        Write-Host "PASS $engine shares a waveform for opposite solver predictions and separately runs different drive values and lengths"
    }
    foreach($bad in @('false',1,$null)){
        $config.formal.replay.reuseStimuli=$bad
        $path=Join-Path $root 'invalid.json';Write-Data $path $config
        $caught=$false
        try{$null=Read-RtlProject $path}catch{if($_.Exception.Message -like '*reuseStimuli*'){$caught=$true}else{throw}}
        if(!$caught){throw 'Accepted a non-boolean reuse option.'}
    }
    Write-Host 'PASS Rejects string, integer and null stimulus-reuse settings'
    $project=Read-RtlProject (Join-Path $root 'icarus-shared.json')
    $report=Read-Data $evidence[0].shared
    $work=Join-Path $report.runDirectory '00-initial/work'
    $compiler=Find-RtlExecutable 'iverilog';$simulator=Find-RtlExecutable 'vvp'
    $proof=(Read-Data $evidence[0].shared).initial.formal
    $cover=$proof.covers|Where-Object id -CEQ 'low'
    $changed=@(Read-Data $cover.stepsPath);$changed[0].outputs.q='1'
    $cover.stepsPath=Join-Path $root 'changed-steps.json';Write-Data $cover.stepsPath $changed
    Add-RtlFormalReplay $project $proof $work (Join-Path $root 'changed') $compiler $simulator 75
    $bad=$proof.replay.traces|Where-Object id -CEQ 'low'
    if($proof.replay.nativeRuns -ne 3 -or $proof.replay.reusedTraces -ne 0 -or $bad.status -cne 'error' -or
        $bad.diagnostic -notlike '*Saved port values differ*' -or $bad['executionId']){throw 'A matching input masked a disagreement with its own WaveJSON.'}
    Write-Host 'PASS Checks each witness against its original WaveJSON before sharing measured values'
    $project.PlusArgs=@('+FAIL_REPLAY')
    $proof=(Read-Data $evidence[0].shared).initial.formal
    Add-RtlFormalReplay $project $proof $work (Join-Path $root 'failed-native') $compiler $simulator 75
    if($proof.replay.nativeRuns -ne 4 -or $proof.replay.reusedTraces -ne 0 -or
        @($proof.replay.traces|Where-Object {$_.status -ceq 'error' -and $_.simulate.exitCode -ne 0}).Count -ne 4){throw 'A failed simulation was reused.'}
    Write-Host 'PASS Executes the next matching input afresh after an actual native simulation failure'
    $clean=Read-Data (Join-Path $root 'icarus-shared.json')
    [IO.File]::WriteAllText((Join-Path $root 'clean.sv'),'module clean(input clk,d,output q); probe dut(.*); always @* sane: assert(q===q); endmodule')
    $clean.formal.top='clean';$clean.formal.sources=@('clean.sv');$clean.formal.Remove('requiredCovers')
    $empty=Check-Fixture $clean 'no-witness'
    if($empty.initial.formal.status -cne 'passed' -or $empty.initial.formal.replay.reason -cne 'no_witness' -or
        $empty.initial.formal.replay.nativeRuns -ne 0 -or $empty.initial.formal.replay.reusedTraces -ne 0){throw 'Incorrect empty replay accounting.'}
    Write-Host 'PASS Reports zero executions when a passing proof has no witnesses'
    $source=Join-Path $kit 'examples/evaluation/bcd-add'
    $fixture=Join-Path $root 'bcd-add';Copy-Item -LiteralPath $source -Destination $fixture -Recurse
    $manifest=Join-Path $root 'bcd-add.json';Copy-Item -LiteralPath (Join-Path (Split-Path $source) 'bcd-add.json') -Destination $manifest
    $cfgPath=Join-Path $fixture 'rtlcheck.json';$cfg=Read-Data $cfgPath;$cfg.formal.executable=$Yosys;Write-Data $cfgPath $cfg
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode check -Manifest $manifest -ReuseControls -Parallelism 2 -TimeoutSeconds 75 -OutDir (Join-Path $root 'eval') -Json
    $code=$LASTEXITCODE;$assessment=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -or $assessment.metrics.faultsAtExpectedStage -ne 3 -or $assessment.metrics.controlRuns -ne 1 -or $assessment.metrics.modelCalls){throw "BCD mutation calibration failed. $($assessment.runDirectory)"}
    $control=Read-Data $assessment.cases[0].control.reportPath
    if($control.initial.formal.replay.nativeRuns -ne 2 -or $control.initial.formal.replay.reusedTraces -ne 1 -or $control.initial.formal.replay.status -cne 'reproduced' -or
        $control.validation.status -cne 'passed' -or !(Select-String -LiteralPath $control.validation.cases[0].check.simulate.stdout -SimpleMatch 'BCD_EXHAUSTIVE vectors=20000 hundreds=10000' -Quiet)){throw 'Incomplete BCD coverage or independent arithmetic checks.'}
    foreach($case in $assessment.cases){
        $fault=(Read-Data $case.fault.reportPath).initial.formal
        $t=$fault.replay.traces[0]
        if ($t.kind -cne 'assert' -or $t.status -cne 'reproduced' -or $t.endpoint.condition -cne '0' -or $t.id -cne $fault.violations[0].id){throw "Native BCD failure missing for $($case.id)."}
    }
    Write-Host 'PASS Tests all 20,000 BCD input triples and reproduces three independent carry mutations'
    if($EvidenceDir){Write-Data (Join-Path $root 'evidence.json') $evidence.ToArray();Write-Host (Join-Path $root 'evidence.json')}
}finally{
    if(!$EvidenceDir -and [IO.Path]::GetDirectoryName($root) -ceq $temp -and [IO.Path]::GetFileName($root) -cmatch '^rtl-reuse-[0-9a-f]{8}$'){Remove-Item -LiteralPath $root -Recurse -Force}
}
