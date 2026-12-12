#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if(!$Yosys){try{$Yosys=Find-RtlYosys ''}catch{Write-Host 'SKIP Earliest cover diagnostics require Yosys';return}}
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$parent=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{$temp}
$root=[IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-early-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
function Read-Data($p){Get-Content -LiteralPath $p -Raw|ConvertFrom-Json -AsHashtable}
function Write-Data($p,$v){[IO.File]::WriteAllText($p,(ConvertTo-Json -InputObject $v -Depth 30))}
function Run-Case($cfg,$label,[int]$exit){
    $path=Join-Path $root "$label.json";Write-Data $path $cfg
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root 'runs') -TimeoutSeconds 90 -Json
    $code=$LASTEXITCODE;$r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne $exit){throw "Expected $exit, got $code. $($r.error) $($r.initial.diagnostic) $($r.runDirectory)"}
    $r
}
try{
    [IO.File]::WriteAllText((Join-Path $root 'delay.sv'),'module delay(input clk,d,output reg q=0); always @(posedge clk) q<=d; endmodule')
    [IO.File]::WriteAllText((Join-Path $root 'policy.sv'),@'
module policy(input clk,d,output q);
    delay dut(.*);
    reg [3:0] age=0;
    always @(posedge clk) age<=age+1;
    always @* begin
        if(age==1) following_edge: assume(!q);
        startup: cover(age==0);
        request: cover(d);
        blink: cover(age==2 || age==5);
        late: cover(age==5);
        after_bound: cover(age==7);
        ordinary: cover(!d);
    end
endmodule
'@)
    $wanted=@('startup','request','blink','late','after_bound')
    $cfg=@{top='delay';sources=@('delay.sv');formal=@{top='policy';clock='clk';depth=6;executable=$Yosys;sources=@('policy.sv');
        requiredCovers=@('request','blink','late');earliestCovers=$wanted;replay=@{dut='delay';reuseStimuli=$true}}}
    $engines=@('icarus');if($ModelSimBin){$engines+='modelsim'}
    $runs=@(foreach($engine in $engines){
        if($engine -ceq 'modelsim'){$cfg.simulator=@{engine=$engine;binDirectory=$ModelSimBin}}
        $r=Run-Case $cfg $engine 0
        $p=$r.initial.formal
        if($p.earliestCoverSearch.status -cne 'verified' -or $p.earliestCoverSearch.depth -ne 6 -or $p.covers.Count -ne 6 -or $p.reachedCoverCount -ne 5){throw "Missing fixed-horizon results. $($r.runDirectory)"}
        $expected=@{startup=1;request=2;blink=3;late=6}
        foreach($cover in $p.covers){
            $min=$cover['earliest']
            if($cover.id -ceq 'ordinary'){if($min){throw 'Unexpected search on an unselected property.'};continue}
            if($cover.id -ceq 'after_bound'){if($min.status -cne 'unreached' -or $min.provedThroughStep -ne 6 -or $min.step){throw 'Unreached cover got a minimum.'};continue}
            $k=$expected[$cover.id]
            $trace=$p.replay.traces|Where-Object id -CEQ $cover.id
            if($min.status -cne 'verified' -or $min.step -ne $k -or $min.provedThroughStep -ne $k-1 -or $cover.witnessStep -lt $min.step -or
                $trace.step -ne $k -or $trace.status -cne 'reproduced' -or $trace.witnessSource -cne 'earliest' -or
                $trace.witnessPath -cne $min.witnessPath -or $trace.witnessSha256 -cne (Get-FileHash -LiteralPath $min.witnessPath).Hash){throw "Bad minimum or native sample for $engine/$($cover.id). $($r.runDirectory)"}
            $obs=@(Read-Data $trace.observationsPath)
            if($obs[-1].timePs -ne 10000*$k-5000 -or $obs[-1].target.event -cne 'hit' -or $obs.Count -ne $k){throw "Wrong sample phase at $engine/$($cover.id)."}
            if($k -gt 1 -and !(Select-String -SimpleMatch "SAT proof finished - no model found: SUCCESS!" -LiteralPath $min.prefixProof.log -Quiet)){throw 'No actual solver proof for earlier samples.'}
        }
        $trace=$p.replay.traces|Where-Object id -CEQ 'ordinary'
        if($trace.witnessSource -cne 'original'){throw 'Changed an unrequested cover replay.'}
        Write-Host "PASS $engine distinguishes full-depth reachability, intermittent hits and unreached covers at their exact native samples"
        [ordered]@{engine=$engine;report=(Join-Path $r.runDirectory 'summary.json')}
    })
    # Give the minimizer a real but deliberately late legal trace, independent
    # of which witness this Yosys version chooses for an unconstrained cover.
    $formal=(Read-Data $runs[0].report).initial.formal
    $project=Read-RtlProject (Join-Path $root 'icarus.json')
    $one=$formal.covers|Where-Object id -CEQ 'request'
    $formal.covers=@($one)
    $ports=@{d='input';q='output'}
    $lateDir=[IO.Directory]::CreateDirectory((Join-Path $root 'late-witness')).FullName
    $model=Join-Path $lateDir 'proof-model.json'
    [IO.File]::Copy($formal.proofModel,$model);$formal.proofModel=$model
    $hold=@(1..5|ForEach-Object {"-set-at $_ $($one.signal) 0"}) -join ' '
    [IO.File]::WriteAllLines((Join-Path $lateDir 'late.ys'),@('read_json proof-model.json',
        "sat -seq 6 -set-assumes $hold -set-at 6 $($one.signal) 1 -show-ports -dump_json $($one.query).json -dump_vcd $($one.query).vcd"))
    $lateProcess=Invoke-RtlFormalScript $Yosys 'late.ys' $lateDir (Join-Path $lateDir 'late') 60
    if($lateProcess.exitCode){throw 'Could not prepare the intentionally late feasible trace.'}
    Set-RtlFormalCoverWitness $one $lateDir $ports 6 $formal['witnessPortNames']
    $longHash=(Get-FileHash -LiteralPath $one.witnessPath).Hash
    Add-RtlEarliestFormalCovers @{earliestCovers=@('request');executable=$Yosys} $formal $ports $formal['witnessPortNames'] 60
    $min=$one.earliest
    if($min.status -cne 'verified' -or $one.witnessStep -ne 6 -or $min.step -ne 2 -or $min.provedThroughStep -ne 1 -or
        $min.witnessPath -ceq $one.witnessPath -or (Get-FileHash -LiteralPath $one.witnessPath).Hash -cne $longHash -or
        (Get-FileHash -LiteralPath $model).Hash -cne $formal.proofModelSha256){throw 'Minimum did not shorten the supplied trace on the original model.'}
    $compiler=Find-RtlExecutable 'iverilog';$simulator=Find-RtlExecutable 'vvp'
    Add-RtlFormalReplay $project $formal $root (Join-Path $root 'shorter') $compiler $simulator 60
    $trace=$formal.replay.traces[0]
    if($trace.witnessSource -cne 'earliest' -or $trace.status -cne 'reproduced' -or $trace.step -ne 2 -or
        $trace.witnessSha256 -cne $min.witnessSha256){throw 'The native simulator did not receive the shorter verified witness.'}
    Write-Host 'PASS Shortens an actual six-step witness to two on the unchanged proof model and reproduces it in Icarus'
    $changed=Join-Path $root 'changed.json'
    [IO.File]::Copy($min.witnessPath,$changed);[IO.File]::AppendAllText($changed," ")
    $caught=$false
    try {$null=Read-RtlFormalReplayFrames $formal @{} @{witnessPath=$changed;witnessSha256=$min.witnessSha256}}
    catch {if($_.Exception.Message -notlike '*witness changed*'){throw};$caught=$true}
    if(!$caught){throw 'Accepted a changed verified witness.'}
    Write-Host 'PASS Rejects changed WaveJSON even when the recorded port values still agree'
    # An unavailable optional query must leave the original six-step evidence usable.
    Add-RtlEarliestFormalCovers @{earliestCovers=@('request');executable=$compiler} $formal $ports $formal['witnessPortNames'] 60
    if($formal.earliestCoverSearch.status -cne 'inconclusive' -or $one.earliest.step -or $formal.status -cne 'passed'){throw 'Failed optional search changed the primary decision.'}
    Add-RtlFormalReplay $project $formal $root (Join-Path $root 'fallback') $compiler $simulator 60
    $fallback=$formal.replay.traces[0]
    if($fallback.witnessSource -cne 'original' -or $fallback.status -cne 'reproduced' -or $fallback.step -ne 6 -or
        $fallback.witnessSha256 -cne $longHash){throw 'Original evidence became unavailable after an optional query error.'}
    Write-Host 'PASS A failed optional solve preserves the primary decision and the original native six-step replay'
    $cfg.Remove('simulator')
    $cfg.formal.depth=1;$cfg.formal.requiredCovers=@('request');$cfg.formal.earliestCovers=@('request')
    $short=Run-Case $cfg 'depth-one' 0
    $request=$short.initial.formal.covers|Where-Object id -CEQ 'request'
    if($request.earliest.step -ne 1){throw 'Depth-one control did not reveal the future assumption.'}
    Write-Host 'PASS A one-step solve can satisfy a request that the complete horizon excludes at step one'
    $cfg.formal.Remove('earliestCovers')
    $plain=Run-Case $cfg 'default' 0
    if($plain.initial.formal.Contains('earliestCoverSearch') -or @($plain.initial.formal.covers|Where-Object {$_['earliest']}).Count){throw 'Default formal behavior changed.'}
    $cfg.formal.earliestCovers=@('REQUEST')
    $missing=Run-Case $cfg 'case-sensitive' 2
    if($missing.initial.formal.reason -cne 'unknown_cover'){throw 'Unknown case-sensitive label was accepted.'}
    foreach($bad in 'request',@('request','request'),@('')){
        $cfg.formal.earliestCovers=$bad;$path=Join-Path $root 'bad.json';Write-Data $path $cfg
        $caught=$false;try{$null=Read-RtlProject $path}catch{if($_.Exception.Message -notlike '*earliestCovers*'){throw};$caught=$true}
        if(!$caught){throw 'Accepted invalid earliest cover selection.'}
    }
    Write-Host 'PASS Validates exact labels and preserves ordinary cover analysis when the option is absent'
    $cfg.formal.depth=6;$cfg.formal.earliestCovers=@('request')
    $harness=Join-Path $root 'policy.sv'
    [IO.File]::WriteAllText($harness,([IO.File]::ReadAllText($harness)).Replace('startup: cover','broken: assert(!d); startup: cover'))
    $failed=Run-Case $cfg 'failed-assertion' 1
    if($failed.initial.formal.reason -cne 'assertion_failed' -or $failed.initial.formal.violations[0].id -cne 'broken' -or
        $failed.initial.formal.earliestCoverSearch.status -cne 'verified' -or $failed.initial.formal.replay.traces[0].kind -cne 'assert'){throw 'Optional minimum obscured the original assertion counterexample.'}
    Write-Host 'PASS A verified optional cover leaves the failing assertion and its native counterexample visible'
    if($EvidenceDir){Write-Data (Join-Path $root 'evidence.json') @{engines=$runs;short=(Join-Path $short.runDirectory 'summary.json');
        lateOriginal=$one.witnessPath;shortened=$min;native=$trace;fallback=$fallback;failed=(Join-Path $failed.runDirectory 'summary.json')}}
}finally{
    if(!$EvidenceDir -and [IO.Path]::GetDirectoryName($root) -ceq $temp -and [IO.Path]::GetFileName($root) -cmatch '^rtl-early-[0-9a-f]{8}$'){Remove-Item -LiteralPath $root -Recurse -Force}
}
