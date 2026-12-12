#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try {$Yosys=Find-RtlYosys ''} catch {Write-Host 'SKIP Four-state formal replay requires Yosys';return} }
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$parent=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{$temp}
$root=[IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-four-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
function Read-Data($Path){Get-Content -LiteralPath $Path -Raw|ConvertFrom-Json -AsHashtable}
function Write-Data($Path,$Value){[IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Value -Depth 20))}
function Run-Check($Config,$Out){$raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Config -OutDir $Out -TimeoutSeconds 75 -Json;($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable}
try{
    $p=[IO.Directory]::CreateDirectory((Join-Path $root 'probe')).FullName
    [IO.File]::WriteAllText((Join-Path $p 'probe.sv'),@'
module probe(input [1:0] mode,output reg s);
`ifdef FORMAL
    always @* s=mode[0];
`else
    always @* case (mode)
        0: s=0; 1: s=1; 2: s=1'bx; 3: s=1'bz;
    endcase
`endif
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $p 'predicates.sv'),@'
module predicates(input s, input low_bit, output [7:0] flags);
    reg procedural_high,case_high,comb_high;
    always @* begin
        if (s) procedural_high=1; else procedural_high=0;
        case(s) 1'b1: case_high=1; default: case_high=0; endcase
    end
    always_comb if(s) comb_high=1; else comb_high=0;
    assign flags={s==s,s!=s,s===s,!(s^s),procedural_high==low_bit,
                  (s ? 1'b1 : 1'b0)==low_bit,case_high==low_bit,comb_high==low_bit};
endmodule
module input_policy(input [1:0] mode);
`ifdef FORMAL
    always @* forced: assume(mode==`FORCED_MODE);
`endif
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $p 'oracle.sv'),@'
`timescale 1ns/1ps
module oracle;
    reg [1:0] mode; wire s; wire [7:0] flags;
    probe dut(.*); predicates expressions(s,mode[0],flags);
    initial begin
        mode=`FORCED_MODE; #5;
        $display("SOURCE %b %b",s,flags);
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $p 'h.sv'),@'
module h(input [1:0] mode,output s);
    wire [7:0] flags; reg comb_high;
    probe dut(.*); predicates expressions(s,mode[0],flags); input_policy policy(mode);
    always_comb if(s) comb_high=1; else comb_high=0;
    always @* begin
`ifdef REQUIRE_KNOWN
        environment: assume(s==s);
`endif
        logic_eq: cover(s==s);
        logic_ne: assert(s!=s);
        case_eq: cover(s===s);
        xor_cancel: cover(!(s^s));
        if_result: cover(flags[3]);
        mux_result: cover((s ? 1'b1 : 1'b0)==mode[0]);
        case_result: cover(flags[1]);
        comb_result: cover(comb_high==mode[0]);
    end
endmodule
'@)
    $ids=@('logic_eq','logic_ne','case_eq','xor_cancel','if_result','mux_result','case_result','comb_result')
    $cfg=@{top='oracle';sources=@('probe.sv','predicates.sv');testbenches=@('oracle.sv');
        formal=@{top='h';sources=@('h.sv');depth=1;executable=$Yosys;replay=@{dut='probe';reuseStimuli=$true};requiredCovers=@($ids|Where-Object {$_ -cne 'logic_ne'})}}
    $runs=[Collections.Generic.List[object]]::new()
    $engines=@('icarus');if($ModelSimBin){$engines+='modelsim'}
    foreach ($engine in $engines) {
        if($engine -ceq 'modelsim'){$cfg.simulator=@{engine=$engine;binDirectory=$ModelSimBin}}
        $path=Join-Path $p "$engine.json"
        foreach ($mode in 0..3) {
            $cfg.defines=@("FORCED_MODE=$mode");Write-Data $path $cfg
            $r=Run-Check $path (Join-Path $root 'runs')
            $proof=$r.initial.formal
            if($proof.reason -cne 'assertion_failed' -or $proof.reachedCoverCount -ne 7 -or $proof.replay.traces.Count -ne 8 -or
                $proof.replay.nativeRuns -ne 1 -or $proof.replay.reusedTraces -ne 7 -or
                @($proof.replay.traces|ForEach-Object {$_.observationsPath}|Sort-Object -Unique).Count -ne 8 -or
                $proof.replay.nativeLeaves.Count -ne 1 -or $proof.replay.nativeLeaves[0].module -cne 'predicates' -or
                $proof.assumptionCount -ne 1){throw "Missing solver witnesses, source binding or environment. $($r.runDirectory)"}
            $line=(Select-String -LiteralPath $r.initial.simulate.stdout -Pattern 'SOURCE [01xz] [01xz]{8}').Matches.Value
            $symbol=@('0','1','x','z')[$mode]
            $expected=@('10111111','10111111','xx1xxxx1','xx1x0x00')[$mode]
            if($line -cne "SOURCE $symbol $expected"){throw "Unexpected $engine source oracle: $line"}
            foreach($t in $proof.replay.traces){
                $index=[Array]::IndexOf($ids,$t.id)
                $want=if($t.kind -ceq 'assert'){'0'}else{'1'}
                $val=[string]$expected[$index]
                $status=if($val -ceq 'x'){'inconclusive'}elseif($val -ceq $want){'reproduced'}else{'diverged'}
                $row=@(Read-Data $t.observationsPath)[0]
                if($index -lt 0 -or $t.endpoint.condition -cne $val -or $t.endpoint.enable -cne '1' -or $t.status -cne $status -or
                   $t.witnessSha256 -cne (Get-FileHash -LiteralPath $t.witnessPath).Hash -or $row.pins.s -cne $symbol -or
                   ($val -ceq 'x' -and ($t.firstUnknownTarget.step -ne 1 -or $t.firstUnknownTarget.timePs -ne 5000)) -or
                   $t.vcdValueChecks -ne 4 -or !(Test-Path -LiteralPath $t.gtkwPath)){throw "$engine mode $mode, $($t.id) disagrees with source oracle $line. $($r.runDirectory)"}
            }
            $runs.Add(@{engine=$engine;mode=$mode;oracle=$line;report=Join-Path $r.runDirectory 'summary.json'})
        }
        Write-Host "PASS $engine checks eight replay predicates against original HDL at 0, 1, X and Z from the identical cold start"
    }
    $cfg.Remove('simulator');$cfg.defines=@('FORCED_MODE=2','REQUIRE_KNOWN')
    $path=Join-Path $p 'env.json';Write-Data $path $cfg
    $r=Run-Check $path (Join-Path $root 'runs')
    $case=$r.initial.formal.replay.traces|Where-Object id -CEQ 'case_eq'
    if($r.initial.formal.reason -cne 'assertion_failed' -or $case.endpoint.event -cne 'hit' -or $case.status -cne 'inconclusive' -or
       $case.firstUnknownAssumption.id -cne 'environment' -or $case.firstUnknownAssumption.condition -cne 'x'){throw 'An indeterminate source assumption was folded or ignored.'}
    Write-Host 'PASS Preserves an unknown assumption even when the native target predicate is definitely true'
    $evalDir=Join-Path $kit 'examples/evaluation';$folder=Join-Path $root 'hamming84'
    Copy-Item -LiteralPath (Join-Path $evalDir 'hamming84') -Destination $folder -Recurse
    $manifest=Join-Path $root 'hamming84.json';Copy-Item -LiteralPath (Join-Path $evalDir 'hamming84.json') -Destination $manifest
    $cfile=Join-Path $folder 'rtlcheck.json';$config=Read-Data $cfile;$config.formal.executable=$Yosys;Write-Data $cfile $config
    $env:PATH=(Split-Path $Yosys)+[IO.Path]::PathSeparator+$env:PATH
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode check -Manifest $manifest -ReuseControls -Parallelism 2 -TimeoutSeconds 75 -OutDir (Join-Path $root 'eval') -Json
    $code=$LASTEXITCODE;$ev=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -or $ev.metrics.faultsAtExpectedStage -ne 3 -or $ev.metrics.controlRuns -ne 1 -or $ev.metrics.modelCalls){throw "Hamming mutation calibration failed. $($ev.runDirectory)"}
    $control=Read-Data $ev.cases[0].control.reportPath
    if($control.initial.formal.replay.status -cne 'reproduced' -or $control.initial.formal.reachedCoverCount -ne 2 -or $control.validation.status -cne 'passed' -or
       !(Select-String -LiteralPath $control.validation.cases[0].check.simulate.stdout -SimpleMatch 'unique_words=256 clean=32 single=128 double=448 bubbles=32' -Quiet)){throw 'Incomplete SECDED input campaign.'}
    $faults=@(foreach($item in $ev.cases){
        $f=Read-Data $item.fault.reportPath;$t=$f.initial.formal.replay.traces[0]
        if($t.kind -cne 'assert' -or $t.status -cne 'reproduced' -or $t.firstHitStep -ne $f.initial.formal.violations[0].step -or
           $t.id -cne $f.initial.formal.violations[0].id -or $t.endpoint.condition -cne '0'){throw "Missed $($item.id) native failure."}
        @{id=$item.id;report=$item.fault.reportPath;assertion=$t.id;step=$t.step;wave=$t.gtkwPath}
    })
    Write-Host 'PASS All single and double corruptions calibrate the independent SECDED checker and three actual fault witnesses'
    if($EvidenceDir){Write-Data (Join-Path $root 'evidence.json') @{sourceOracles=$runs.ToArray();unknownEnvironment=Join-Path $r.runDirectory 'summary.json';calibration=Join-Path $ev.runDirectory 'summary.json';control=$ev.cases[0].control.reportPath;faults=$faults};Write-Host (Join-Path $root 'evidence.json')}
} finally {
    $resolved=[IO.Path]::GetFullPath($root)
    if(!$EvidenceDir -and [IO.Path]::GetDirectoryName($resolved) -ceq $temp -and [IO.Path]::GetFileName($resolved) -cmatch '^rtl-four-[0-9a-f]{8}$'){Remove-Item -LiteralPath $resolved -Recurse -Force}
}
