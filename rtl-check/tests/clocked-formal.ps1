#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if(!$Yosys){try{$Yosys=Find-RtlYosys ''}catch{Write-Host 'SKIP Clocked formal checks require Yosys';return}}
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$parent=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{$temp}
$root=[IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-edge-'+[guid]::NewGuid().ToString('N').Substring(0,16)))).FullName
$fixture=Join-Path $root 'spi-rx'
$source=Join-Path $kit 'examples/evaluation'
Copy-Item -LiteralPath (Join-Path $source 'spi-rx') -Destination $fixture -Recurse
$manifest=Join-Path $root 'spi-rx.json'
Copy-Item -LiteralPath (Join-Path $source 'spi-rx.json') -Destination $manifest
$cfg=Join-Path $fixture 'rtlcheck.json'
function Read-Data([string]$File){Get-Content -Raw -LiteralPath $File|ConvertFrom-Json -AsHashtable}
function Write-Data([string]$File,$Item){[IO.File]::WriteAllText($File,($Item|ConvertTo-Json -Depth 16))}
function Check([string]$Path,[int]$Expected=0){
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Path -OutDir (Join-Path $root 'runs') -TimeoutSeconds 75 -Json
    $code=$LASTEXITCODE;$r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne $Expected){throw "Unexpected CLI exit $code for $Path. $($r.error) $($r.initial.diagnostic) $($r.runDirectory)"}
    $r
}
function Run-Formal($Settings,[int]$Code=0){
    $conf=Join-Path $fixture 'study.json'; Write-Data $conf $Settings
    (Check $conf $Code).initial.formal
}
function Replay($Report,[string]$StepsPath,[string]$Tag,[string]$Scenario,[int]$Failure,[string]$Engine){
    $frames=Read-Data $StepsPath
    $dir=[IO.Directory]::CreateDirectory((Join-Path $root "replay/$Tag-$Engine")).FullName
    $words=@(foreach($row in $frames){
        $x=$row.inputs;$y=$row.outputs
        $bits=$x.rst_n+$x.cs_n+$x.sclk_rise+$x.mosi+$y.byte_valid+$y.rx_byte
        if($bits -notmatch '^[01xz]{13}$'){throw 'Malformed native SPI witness.'}
        $bits
    })
    [IO.File]::WriteAllLines((Join-Path $dir 'steps.mem'),[string[]]$words)
    $work=Split-Path -Parent $Report.initial.formal.preparedModel
    [IO.File]::Copy((Join-Path $work 'spi_rx.sv'),(Join-Path $dir 'spi_rx.sv'),$true)
    [IO.File]::Copy((Join-Path $fixture 'spi_replay_tb.sv'),(Join-Path $dir 'spi_replay_tb.sv'),$true)
    $argsList=@("+STEPS=$($frames.Count)","+FAIL_STEP=$Failure")
    if($Scenario){$argsList+="+$Scenario"}
    $conf=@{top='spi_replay_tb';sources=@('spi_rx.sv');testbenches=@('spi_replay_tb.sv');supportFiles=@('steps.mem');plusArgs=$argsList}
    if($Engine -ceq 'modelsim'){$conf.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}}
    $path=Join-Path $dir 'replay.json'; Write-Data $path $conf
    $r=Check $path
    $line=(Select-String -LiteralPath $r.initial.simulate.stdout -Pattern 'SPI_REPLAY step=').Line -creplace '^#\s*',''
    $ns=10*$frames.Count-5
    if($r.initial.engine -cne $Engine -or $line -notlike "SPI_REPLAY step=$($frames.Count) ns=$ns *first_difference=$Failure"){throw "Wrong replay boundary: $line"}
    [ordered]@{id=$Tag;engine=$Engine;log=$line;steps=$StepsPath;report=Join-Path $r.runDirectory 'summary.json'}
}
try{
    $s=Read-Data $cfg;$s.formal.executable=$Yosys;Write-Data $cfg $s
    $good=Check $cfg;$proof=$good.initial.formal
    $sites=$proof.clockedChecks
    if($sites.samplePhase -cne 'before_edge' -or $sites.clock -cne 'clk' -or $sites.sites.Count -ne 6 -or
        $proof.assumptionCount -ne 1 -or $proof.reachedCount -ne 3 -or $proof.reachedCoverCount -ne 2 -or
        !(Select-String -LiteralPath $good.validation.cases[0].check.simulate.stdout -SimpleMatch 'words=512 aborts=112 partial_resets=112' -Quiet)){throw 'Missing sampling or independent history evidence.'}
    $runs=[Collections.Generic.List[object]]::new()
    foreach($c in $proof.covers){
        $scene=if($c.id -ceq 'ordinary_byte'){'ORDINARY'}else{'RESUMED'}
        if($c.witnessStep -lt $(if($scene -ceq 'ORDINARY'){10}else{12}) -or $c.witnessStep -gt 12 -or $c.file -cne 'spi_formal.sv'){throw "Invalid SPI cover $($c.id)"}
        $runs.Add((Replay $good $c.stepsPath $c.id $scene 0 'icarus'))
    }
    Write-Host 'PASS Samples clocked assume/assert/cover at their native rising edge and replays both reached scenarios in Icarus'

    $env:PATH=(Split-Path -Parent $Yosys)+[IO.Path]::PathSeparator+$env:PATH
    $raw=pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode check -Manifest $manifest -ReuseControls -Parallelism 2 -OutDir (Join-Path $root 'eval') -TimeoutSeconds 75 -Json
    $code=$LASTEXITCODE;$eval=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne 0 -or $eval.metrics.faultsAtExpectedStage -ne 3 -or $eval.metrics.controlRuns -ne 1 -or $eval.metrics.modelCalls){throw "Incorrect mutation calibration. See $($eval.runDirectory)/summary.json. $($eval.error)"}
    foreach($case in $eval.cases){
        $bad=Read-Data $case.fault.reportPath;$hit=$bad.initial.formal.violations[0];$obs=$case.observedFailure.assertion
        if($obs.file -cne 'spi_formal.sv' -or $obs.line -ne $hit.line -or $obs.step -ne $hit.step -or $obs.id -cne $hit.id -or $obs.Contains('simulationTime')){throw 'Formal sampling step or source lost in evaluation.'}
        $runs.Add((Replay $bad $bad.initial.formal.stepsPath $case.id '' $hit.step 'icarus'))
    }
    Write-Host 'PASS Replays three native counterexamples and attributes every calibrated failure to its assertion, source line and step'
    if($ModelSimBin){
        foreach($c in $proof.covers){
            $scene=if($c.id -ceq 'ordinary_byte'){'ORDINARY'}else{'RESUMED'}
            $runs.Add((Replay $good $c.stepsPath $c.id $scene 0 'modelsim'))
        }
        foreach($case in $eval.cases){
            $bad=Read-Data $case.fault.reportPath
            $runs.Add((Replay $bad $bad.initial.formal.stepsPath $case.id '' $case.observedFailure.assertion.step 'modelsim'))
        }
        foreach($pair in $runs|Group-Object { $_.id }){if($pair.Count -ne 2 -or $pair.Group[0].log -cne $pair.Group[1].log){throw "Different native samples for $($pair.Name)."}}
        Write-Host 'PASS ModelSim reproduces all five Icarus witnesses at the same original sampling edges'
    }
    $s.formal.requiredCovers=@('ordinary_byte');$s.formal.depth=9
    $p=Run-Formal $s 2
    if($p.reason -cne 'required_cover_not_reached' -or ($p.covers|Where-Object id -CEQ 'ordinary_byte').reached){throw 'First full word credited too early.'}
    $s.formal.depth=10
    $p=Run-Formal $s
    if(($p.covers|Where-Object id -CEQ 'ordinary_byte').witnessStep -ne 10){throw 'Final in-bound sample was lost.'}
    $s.formal.Remove('requiredCovers')
    $rtl=Join-Path $fixture 'spi_rx.sv';$gold=[IO.File]::ReadAllText($rtl)
    $delta=(Read-Data $manifest).cases[-1].mutations[0]
    [IO.File]::WriteAllText($rtl,$gold.Replace($delta.before,$delta.after))
    $s.formal.depth=9
    $shallowConfig=Join-Path $fixture 'shallow.json';Write-Data $shallowConfig $s
    $shallow=Check $shallowConfig 1
    if($shallow.initial.formal.status -cne 'passed' -or $shallow.validation.status -cne 'failed'){throw 'Expected the shallow proof to pass and the independent scoreboard to detect the missing bit.'}
    $s.formal.depth=10
    $p=Run-Formal $s 1
    if($p.reason -cne 'assertion_failed' -or $p.violations[0].step -ne 10){throw 'Did not catch a violation at the last declared step.'}
    [IO.File]::WriteAllText($rtl,$gold)
    Write-Host 'PASS Distinguishes depth nine from depth ten for both first-byte coverage and a real failing eighth bit'

    $h=Join-Path $fixture 'edge_sites.sv';$policy=Join-Path $fixture 'policy.sv'
    $s.formal.top='edge_sites';$s.formal.sources=@('edge_sites.sv');$s.formal.depth=3;$s.formal.requiredCovers=@('last_frame')
    $tiny=@'
module edge_sites(input wire clk,other,a);
    reg [2:0] age=0;
    initial initial_value: assume (!a);
    always @(posedge clk) begin
        age<=age+1;
        if (age==0) initial_guard: assert (!a);
        if (age==2) final_environment: assume (a);
        if (age==2) last_frame: cover (a);
    end
    always @* if (age==2) same_frame: assert (a);
endmodule
'@
    [IO.File]::WriteAllText($h,$tiny)
    $p=Run-Formal $s
    $steps=Read-Data $p.covers[0].stepsPath
    if($p.covers[0].witnessStep -ne 3 -or $steps[0].inputs.a -cne '0' -or $steps[-1].inputs.a -cne '1' -or $p.reachedCount -ne 2){throw 'Clocked assumption was shifted or the initial-only assumption leaked.'}
    $s.formal.Remove('requiredCovers');$s.formal.depth=1
    $single='module edge_sites(input wire clk,other,a); always @(posedge clk) first_frame: assert (a); endmodule'
    [IO.File]::WriteAllText($h,$single)
    $p=Run-Formal $s 1
    $firstStep=@(Read-Data $p.stepsPath)
    if($p.violations[0].step -ne 1 -or $p.clockedChecks.sites[0].kind -cne 'assert' -or $firstStep.Count -ne 1 -or $firstStep[0].inputs.a -cne '0'){throw 'First-edge failure hidden behind a generated register.'}
    [IO.File]::WriteAllText($h,'module edge_sites(input wire clk, input wire [7:0] data); always @(posedge clk) first_word: cover(data==8''ha5); endmodule')
    $s.formal.requiredCovers=@('first_word')
    $p=Run-Formal $s
    $firstStep=@(Read-Data $p.covers[0].stepsPath)
    if($p.covers[0].witnessStep -ne 1 -or $firstStep[0].inputs.data -cne '10100101'){throw 'Missing first-step cover or shifted native vector.'}
    $s.formal.Remove('requiredCovers')
    $s.formal.depth=3
    [IO.File]::WriteAllText($h,"module edge_sites(input wire clk); reg [1:0] age=0; always @(posedge clk) begin age<=age+1; if(age==2) a_later: assert(1'b0); if(age==0) z_first: assert(1'b0); end endmodule")
    $p=Run-Formal $s 1
    if(($p.violations.ForEach({$_.step}) -join ',') -cne '1,3' -or $p.violations[0].id -cne 'z_first' -or @(Read-Data $p.stepsPath).Count -ne 1){throw 'The evidence did not end at the earliest actual violation.'}
    Write-Host 'PASS Preserves initial-only and final-step assumptions, mixed combinational checks and violations at the very first edge'
    $withNames=@'
module history(input wire clk, input wire [7:0] data);
    reg seen=0;
    always @(posedge clk) begin
        seen<=1;
        if (seen) two_bytes: cover ($past(data)==8'hc3 && data==8'ha5);
    end
endmodule
module edge_sites(input wire clk, input wire [7:0] \bus\q , output wire [7:0] \out"q );
    assign \out"q = ~\bus\q ;
    history history_port(clk, \bus\q );
    always @(posedge clk) top_word: cover (\bus\q == 8'ha5);
endmodule
'@
    [IO.File]::WriteAllText($h,$withNames)
    $s.formal.depth=2;$s.formal.requiredCovers=@('top_word')
    $p=Run-Formal $s
    if($p.reachedCoverCount -ne 2 -or $p.witnessPortNames.Count -ne 2){throw 'Missing hierarchical or escaped port evidence.'}
    foreach($c in $p.covers){
        $raw=Read-Data $c.witnessPath;$frames=@(Read-Data $c.stepsPath)
        if(!$raw.signal.Count -or $frames[-1].inputs['bus\q'] -cne '10100101' -or $frames[-1].outputs['out"q'] -cne '01011010'){throw 'The parseable native witness did not preserve both original port names.'}
    }
    $s.formal.Remove('requiredCovers')
    [IO.File]::WriteAllText($h,$withNames.Replace('top_word: cover','top_word: assert'))
    $p=Run-Formal $s 1
    $frames=@(Read-Data $p.stepsPath);$raw=Read-Data $p.witnessPath
    if(!$raw.signal.Count -or $frames[-1].inputs['bus\q'] -notmatch '^[01]{8}$' -or $frames[-1].outputs['out"q'] -notmatch '^[01]{8}$'){throw 'Original port names missing in the hierarchical counterexample.'}
    Write-Host 'PASS Produces valid native WaveJSON for flattened history registers and restores quoted or backslashed port names'
    foreach($trigger in 'negedge clk','posedge other','posedge (clk & other)'){
        [IO.File]::WriteAllText($h,$single.Replace('posedge clk',$trigger))
        if((Run-Formal $s 2).reason -cne 'unsupported_clock'){throw "Accepted unsupported clock $trigger"}
    }
    [IO.File]::WriteAllText($h,$single);$s.formal.Remove('clock')
    if((Run-Formal $s 2).reason -cne 'unsupported_clock'){throw 'Accepted edge without a declared clock.'}
    $s.formal.clock='clk'
    Write-Host 'PASS Rejects negative, unrelated, gated and undeclared clocks before reducing any edge-triggered assertion'

    $scoped=@'
module edge_sites(input wire clk,mode,ok);
    policy environment(mode);
    always @(posedge clk) begin
        always_on: assert (mode || !mode);
        if (mode) cold: assert (ok);
    end
endmodule
'@
    [IO.File]::WriteAllText($h,$scoped)
    [IO.File]::WriteAllText($policy,'module policy(input wire mode); always @* assume(!mode); endmodule')
    $s.formal.sources=@('edge_sites.sv','policy.sv');$s.formal.depth=1
    $strict=Run-Formal $s 2
    if($strict.reason -cne 'assertion_not_reached' -or $strict.reachedCount -ne 1){throw 'Default assertion activation was relaxed.'}
    $entry=@{id='cold';fileSha256=(Get-FileHash -LiteralPath $h).Hash;reason='The configured environment holds mode low.'}
    $s.formal.reachabilityExemptions=@($entry)
    $p=Run-Formal $s
    if($p.reachedCount -ne 1 -or $p.properties.Count -ne 2 -or !$p.reachabilityExemptions[0].applied){throw 'Waived activation credited as a hit.'}
    $entry.id='COLD'
    if((Run-Formal $s 2).reason -cne 'invalid_reachability_exemption'){throw 'Accepted an unknown assertion id.'}
    $entry.id='cold';[IO.File]::AppendAllText($h,[Environment]::NewLine)
    if((Run-Formal $s 2).reason -cne 'invalid_reachability_exemption'){throw 'A changed source kept its previous waiver.'}
    [IO.File]::WriteAllText($h,$scoped)
    Write-Host 'PASS Binds optional reachability exemptions to exact assertion IDs and source bytes without crediting a hit'
    [IO.File]::WriteAllText($policy,'module policy(input wire mode); endmodule')
    $p=Run-Formal $s 1
    if($p.reason -cne 'assertion_failed' -or $p.violations[0].id -cne 'cold' -or $p.violations[0].step -ne 1){throw 'Exemption silenced a genuine assertion failure.'}
    [IO.File]::WriteAllText($policy,'module policy(input wire mode); always @* begin assume(!mode); assume(mode); end endmodule')
    if((Run-Formal $s 2).reason -cne 'inconsistent_assumptions'){throw 'Exemption masked an infeasible environment.'}
    [IO.File]::WriteAllText($policy,'module policy(input wire mode); always @* assume(!mode); endmodule')
    [IO.File]::WriteAllText($h,$scoped.Replace('always_on: assert (mode || !mode);',''))
    $entry.fileSha256=(Get-FileHash -LiteralPath $h).Hash
    if((Run-Formal $s 2).reason -cne 'assertion_not_reached'){throw 'An entirely inactive safety suite passed.'}
    Write-Host 'PASS Keeps every assertion in the proof and rejects genuine violations, contradictory assumptions and wholly inactive suites'
    if($EvidenceDir){
        Write-Data (Join-Path $root 'evidence.json') ([ordered]@{report=Join-Path $good.runDirectory 'summary.json';calibration=Join-Path $eval.runDirectory 'summary.json';replays=$runs.ToArray()})
        Write-Host (Join-Path $root 'evidence.json')
    }
}finally{
    $path=[IO.Path]::GetFullPath($root)
    if(!$EvidenceDir -and [IO.Path]::GetDirectoryName($path) -ceq $temp -and [IO.Path]::GetFileName($path) -cmatch '^rtl-edge-[0-9a-f]{16}$'){Remove-Item -LiteralPath $path -Recurse -Force}
}
