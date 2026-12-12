#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root=[IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-cdc-'+[guid]::NewGuid().ToString('N')))).FullName
$fixture=Join-Path $kit 'examples/evaluation/pulse-cdc'
$project=Join-Path $root 'project'
Copy-Item -LiteralPath $fixture -Destination $project -Recurse
function Settings { Get-Content -Raw -LiteralPath (Join-Path $fixture 'structural.json')|ConvertFrom-Json -AsHashtable }
function Check($Config,[int]$Code=0){
    if($Config['cdc'] -and $Yosys){$Config.cdc.executable=$Yosys}
    $path=Join-Path $project 'active.json'
    [IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $Config -Depth 18))
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root 'runs') -Json
    $actual=$LASTEXITCODE
    $report=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($actual -ne $Code){throw "Expected exit $Code, got $actual ($($report.error) $($report.initial.diagnostic))."}
    $report
}
function Shape([string]$Rtl,$Chain){
    [IO.File]::WriteAllText((Join-Path $project 'shape.sv'),$Rtl)
    $s=Settings; $s.sources+=@('shape.sv'); $s.cdc.top='shape'; $s.cdc.chains=@($Chain)
    $s
}
try{
    if(!$Yosys){try{$Yosys=Find-RtlYosys}catch{Write-Host 'SKIP CDC tests require Yosys'; return}}
    $cfg=Settings
    $healthy=Check $cfg
    $cdc=$healthy.initial['cdc']
    if(!$cdc -or $cdc.status -cne 'passed' -or $cdc.chains[0].stages.Count -ne 2 -or $healthy.validation.status -cne 'passed' -or
        !(Test-Path -LiteralPath $cdc.netlistPath) -or !(Test-Path -LiteralPath $cdc.evidencePath)){throw 'Missing verified structural CDC chain and evidence.'}
    Write-Host 'PASS Finds a two-stage clock crossing whose first receiver has only the next D input as its load'
    $manifest=Get-Content -Raw -LiteralPath (Join-Path $kit 'examples/evaluation/pulse-cdc.json')|ConvertFrom-Json -AsHashtable
    $file=Join-Path $project 'pulse_sync.sv'
    $original=[IO.File]::ReadAllText($file)
    $faulty=$original
    foreach($mutation in $manifest.cases[-1].mutations){$faulty=$faulty.Replace($mutation.before,$mutation.after)}
    [IO.File]::WriteAllText($file,$faulty)
    $binary=Check (Get-Content -Raw -LiteralPath (Join-Path $fixture 'rtlcheck.json')|ConvertFrom-Json -AsHashtable)
    $failed=Check $cfg 1
    if($binary.validation.status -cne 'passed' -or $failed.initial.stage -cne 'cdc' -or $failed.initial.cdc.reason -cne 'chain_violation' -or
        $failed.initial.firstError.message -cnotmatch 'extra load' -or $failed.initial.firstError.inputFile -cne 'pulse_sync.sv'){throw 'Unsafe fanout did not produce a repairable source-linked failure.'}
    Write-Host 'PASS Rejects the XOR branch with its real source location while functional simulation passes'
    $evidence=Get-Content -Raw -LiteralPath $failed.initial.cdc.evidencePath | ConvertFrom-Json -AsHashtable
    $item=$evidence.chains[0].findings[0]
    if((Get-FileHash -LiteralPath $failed.initial.cdc.netlistPath).Hash -cne $evidence.netlistSha256 -or
        $healthy.initial.cdc.inputSha256 -ceq $failed.initial.cdc.inputSha256 -or $item.pin.type -cne '$xor' -or $item.pin.location.file -cne 'pulse_sync.sv'){throw 'Incorrect candidate digest or cell attribution.'}
    Write-Host 'PASS Binds the failed candidate and exact XOR pin to a separately hashed Yosys model'
    [IO.File]::WriteAllText($file,$original)
    $lane=@{id='line';source='d[4]';destination='q[4]';destinationClock='clk';stages=2}
    $vector='module shape(input clk,input [4:7] d,output reg [4:7] q,output spill); reg [4:7] a; always @(posedge clk) begin a<=d; q<=a; end assign spill=a[7]; endmodule'
    $vec=Shape $vector $lane
    $g=(Check $vec).initial.cdc.chains[0]
    if($g.stages[0].index -ne 3 -or $g.stages[1].index -ne 3 -or $g.stages[0].loads.Count -ne 1){throw 'Wrong packed register lane for HDL [4:7].'}
    $vec.cdc.chains+=@(@{id='other';source='d[7]';destination='q[7]';destinationClock='clk';stages=2})
    $multi=(Check $vec 1).initial.cdc.chains
    if($multi[0].status -cne 'passed' -or $multi[1].findings[0].pin.kind -cne 'port' -or $multi[1].findings[0].pin.pin -cne 'spill' -or $multi[1].stages[0].index -ne 0){throw 'Output leakage attributed to the wrong selected bit.'}
    Write-Host 'PASS Resolves ascending HDL indices and distinguishes an extra top-port load on the neighboring vector lane'
    $bad=Settings; $bad.cdc.chains[0].sourceClock='dst_clk'
    if((Check $bad 2).initial.cdc.reason -cne 'cdc_inconclusive'){throw 'Aliased clock domains received a CDC verdict.'}
    $bad=Settings;$bad.cdc.chains[0].destination='absent'
    if((Check $bad 2).initial.cdc.chains[0].diagnostic -notmatch 'missing'){throw 'Missing destination was accepted.'}
    $bad=Settings;$bad.cdc.chains[0].destinationEdge='negedge'
    if((Check $bad 1).initial.cdc.chains[0].findings[0].code -cne 'receiver_clock'){throw 'Wrong polarity was accepted.'}
    Write-Host 'PASS Separates unresolvable clock or endpoint declarations from a verified polarity mismatch'
    $single=@{id='external';source='d';destination='q';destinationClock='clk';stages=2}
    $child='module recv(input clk,d,output reg q); reg renamed; always @(posedge clk) begin renamed<=d; q<=renamed; end endmodule'
    $nested=Shape ($child+[Environment]::NewLine+'module shape(input clk,d,output y);recv u(clk,d,y);endmodule') $single
    $single.destination='u.q'
    if((Check $nested).initial.cdc.chains[0].stages.Count -ne 2){throw 'Flattened receiver lookup failed.'}
    Write-Host 'PASS Traces a flattened child receiver from a primary input through renamed storage'
    $generated='module shape(input clk,input [3:0] d,output [3:0] q,output debug); genvar n; for(n=0;n<2;n=n+1) begin: lane reg [1:0] a,b; always @(posedge clk) begin a<=d[2*n+:2]; b<=a; end assign q[2*n+:2]=b; end assign debug=lane[0].a[1]; endmodule'
    $lanes=Shape $generated @{id='clean';source='d[3]';destination='lane[1].b[1]';destinationClock='clk';stages=2}
    $lanes.cdc.chains+=@(@{id='leak';source='d[1]';destination='lane[0].b[1]';destinationClock='clk';stages=2})
    $found=(Check $lanes 1).initial.cdc.chains
    if($found[0].status -cne 'passed' -or $found[1].findings[0].pin.pin -cne 'debug' -or $found[0].destinationBit -eq $found[1].destinationBit){throw 'Failed to distinguish generated scope indices from HDL vector bit indices.'}
    Write-Host 'PASS Distinguishes indexed generate scopes with a packed endpoint and locates the leaking lane'
    $single.destination='q'
    $three='module shape(input clk,d,output reg q,output wire debug);reg a,b;always @(posedge clk)begin a<=d; b<=a; q<=b;end assign debug=b;endmodule'
    $single.stages=3
    $long=Shape $three $single
    $row=(Check $long 1).initial.cdc.chains[0]
    if($row.stages.Count -ne 3 -or $row.findings[0].message -notmatch '^Stage 2 has an extra load'){throw 'Leaking middle stage missed.'}
    Write-Host 'PASS Checks every intermediate stage of a longer chain'
    $single.stages=2
    $gated=Shape 'module shape(input clk,d,en,output reg q);reg a;always @(posedge clk)begin if(en) a<=d; q<=a;end endmodule' $single
    if((Check $gated 1).initial.cdc.chains[0].findings[0].code -cne 'receiver_clock'){throw 'Conditionally sampled receiver was accepted.'}
    Write-Host 'PASS Checks destination clock enables independently of the enabled source launch register'
    $opaque='(* blackbox *) module unknown(input a,output z);endmodule'
    $unresolved=Shape ($opaque+[Environment]::NewLine+'module shape(input clk,d,output reg q);wire a;unknown u(d,a);always @(posedge clk)q<=a;endmodule') $single
    if((Check $unresolved 2).initial.cdc.reason -cne 'cdc_inconclusive'){throw 'Opaque receiver was treated as a proven register.'}
    $drivers=Shape ($opaque+[Environment]::NewLine+'module shape(input clk,d,output reg q);reg a;wire tap;always @(posedge clk)begin a<=d;q<=tap;end assign tap=a;unknown u(d,tap);endmodule') $single
    if((Check $drivers 2).initial.cdc.chains[0].diagnostic -notmatch 'multiple drivers'){throw 'Conflicting drivers yielded a conclusive chain.'}
    Write-Host 'PASS Withholds a structural verdict for an opaque receiver and a multiply driven receiver bit'
    $aliased='module shape(input clk,alt,d,spare,output reg q); assign d=alt; reg a; always @(posedge clk) begin a<=d; q<=a; end endmodule'
    if((Check (Shape $aliased $single) 2).initial.cdc.reason -cne 'cdc_inconclusive'){throw 'Two primary inputs drive the declared source bit.'}
    $clockAlias=$aliased.Replace('assign d=alt;', 'assign clk=alt;')
    if((Check (Shape $clockAlias $single) 2).initial.cdc.reason -cne 'cdc_inconclusive'){throw 'Two primary inputs drive the declared clock bit.'}
    $unrelated=$aliased.Replace('assign d=alt;', 'assign spare=alt;')
    if((Check (Shape $unrelated $single)).initial.cdc.status -cne 'passed'){throw 'An unrelated input alias invalidated the selected chain.'}
    Write-Host 'PASS Counts distinct primary port drivers on a selected bit without invalidating an unrelated chain'
    $inc=[IO.Directory]::CreateDirectory((Join-Path $project 'includes with spaces')).FullName
    $header='module shape #(parameter LEAK=0)(input d,clk,output reg q,output x);reg a;always @(posedge clk)begin a<=d;q<=a;end'
    $header+=([Environment]::NewLine+[char]96+'ifdef TEST_CDC'+[Environment]::NewLine+'assign x=(LEAK && '+[char]96+'TEST_CDC == 7) ? a : 0;'+[Environment]::NewLine+[char]96+'else'+[Environment]::NewLine+'assign x=0;'+[Environment]::NewLine+[char]96+'endif'+[Environment]::NewLine+'endmodule')
    [IO.File]::WriteAllText((Join-Path $inc 'receiver.svh'),$header)
    $headers=Shape ([char]96+'include "receiver.svh"') $single
    $headers.supportFiles=@('includes with spaces/receiver.svh');$headers.includeDirs=@('includes with spaces')
    $headers.cdc.parameters=@{LEAK=1};$headers.cdc.defines=@()
    $off=(Check $headers).initial.cdc
    $headers.cdc.defines=@('TEST_CDC=(3 + 4)');$on=(Check $headers 1).initial.cdc
    if($off.parameters.LEAK -ne 1 -or $on.defines -cnotcontains 'TEST_CDC=(3 + 4)' -or $on.chains[0].findings[0].location.file -cne 'includes with spaces/receiver.svh'){throw 'Lost original header source or elaboration settings.'}
    Write-Host 'PASS Uses the frozen header, include directory with spaces, conditional define and actual top parameter'
    $malformed=Settings;$malformed.cdc.chains[0].stages=1
    if((Check $malformed 2).error -notmatch 'at least two'){throw 'Invalid stage count accepted.'}
    Write-Host 'PASS Validates the structural contract before attempting simulation'
    $evaluationConfig=Settings; $evaluationConfig.cdc.executable=$Yosys
    [IO.File]::WriteAllText((Join-Path $project 'structural.json'),(ConvertTo-Json -InputObject $evaluationConfig -Depth 12))
    $structCase=$manifest.cases[-1]; $structCase.config='project/structural.json'
    $localManifest=Join-Path $root 'cases.json'
    [IO.File]::WriteAllText($localManifest,(ConvertTo-Json -InputObject @{cases=@($structCase)} -Depth 12))
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $localManifest -Mode testbench -OutDir (Join-Path $root 'evaluation') -Json
    $measured=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($LASTEXITCODE -ne 0 -or $measured.detectionCounts.hardware_rejected -ne 1 -or $measured.detectionCounts.public_detected -ne 0 -or
        $measured.cases[0].detection.stage -cne 'cdc'){throw 'A structural rejection was miscounted as a simulation detection.'}
    Write-Host 'PASS Scores a structural rejection separately from the public testbench in mutation assessment'
    if($ModelSimBin){
        [IO.File]::WriteAllText($file,$faulty)
        $sim=Settings;$sim.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}
        $physical=Check $sim 1
        $sim.Remove('cdc')
        $digital=Check $sim
        if($physical.initial.engine -cne 'modelsim' -or $physical.initial.cdc.reason -cne 'chain_violation' -or
            !(Select-String -LiteralPath $digital.validation.simulate.stdout -Pattern '^# LEGAL_PHASE_HISTORIES 16 DELIVERED 32$' -Quiet)){throw 'ModelSim test or CDC distinction failed.'}
        Write-Host 'PASS Independently reproduces the functional survivor in ModelSim while the structural gate rejects the extra load'
    }
} finally {
    $abs=[IO.Path]::GetFullPath($root)
    if([IO.Path]::GetDirectoryName($abs) -ceq $temp.TrimEnd('\','/') -and [IO.Path]::GetFileName($abs) -cmatch '^rtl-cdc-[0-9a-f]{32}$'){Remove-Item -LiteralPath $abs -Recurse -Force}
}
