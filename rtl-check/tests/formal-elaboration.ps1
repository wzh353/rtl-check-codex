#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Formal elaboration requires Yosys'; return } }
$parent=if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath().TrimEnd('/','\') }
$root=[IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-elab-'+[guid]::NewGuid().ToString('N')))).FullName
$examples=Join-Path $kit 'examples/evaluation'
$fixture=Join-Path $root 'window'
function Read-Data($file){Get-Content -Raw -LiteralPath $file|ConvertFrom-Json -AsHashtable}
function Save-Data($file,$data){[IO.File]::WriteAllText($file,(ConvertTo-Json -InputObject $data -Depth 15))}
function Check-Case($name,$config,$dir,[int]$expected){
    $path=Join-Path $dir 'rtlcheck.json'
    Save-Data $path $config
    $raw=& ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $name) -TimeoutSeconds 45 -Json
    $code=$LASTEXITCODE
    $report=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne $expected){throw "$name expected $expected, received $code. $($report.error) $($report.runDirectory)"}
    return $report
}
try {
    Copy-Item -LiteralPath (Join-Path $examples 'address-window') -Destination $fixture -Recurse
    $config=Read-Data (Join-Path $fixture 'rtlcheck.json')
    $config.formal.executable=$Yosys
    $good=Check-Case 'healthy' $config $fixture 0
    $f=$good.initial.formal
    $baseline=$f.elaboration
    if($baseline.parameters.AW -cne '6' -or $f.replay.elaborationSha256 -cne $baseline.sha256 -or
       $f.replay.status -cne 'reproduced' -or $f.replay.ports.Where({$_.name -ceq 'addr'})[0].width -ne 6 -or
       $f.replay.instances[0].parameters.BASE -cne '111101' -or $f.reachedCount -ne 2 -or $f.reachedCoverCount -ne 2 -or
       !(Select-String -LiteralPath $good.validation.simulate.stdout -Pattern '^WINDOW_HISTORY addresses=64 maps=2 checks=128$' -Quiet)){throw 'Incorrect formal or native configuration.'}
    Write-Host 'PASS Proves the clipped upper aperture, binds the six-bit native instance and checks both physical maps exhaustively'

    $other=Join-Path $root 'relocated'
    Copy-Item -LiteralPath $fixture -Destination $other -Recurse
    $config.formal.parameters=[ordered]@{WORDS=5;BASE=61;AW=6}
    $config.formal.depth=2
    $config.formal.earliestCovers=@('inside_window')
    $config.formal.induction=@{maxDepth=1}
    $same=(Check-Case 'reordered' $config $other 0).initial.formal
    if($same.elaboration.sha256 -cne $baseline.sha256 -or $same.modelTop -ceq $f.modelTop -or $same.induction.provedDepth -ne 1 -or
       $same.earliestCoverSearch.status -cne 'verified' -or $same.covers.Where({$_.id -ceq 'inside_window'})[0].earliest.status -cne 'verified' -or
       $same.replay.traces.Where({$_.witnessSource -ceq 'earliest' -and $_.status -ceq 'reproduced'}).Count -ne 1){throw 'Reordered keys, relocation or proof options changed the frontend binding.'}
    $config.formal.Remove('earliestCovers')
    $config.formal.Remove('induction')
    $config.formal.parameters=@{AW=4;BASE=4;WORDS=3}
    $different=(Check-Case 'other-map' $config $other 0).initial.formal
    if($different.inputSha256 -cne $f.inputSha256 -or $different.elaboration.sha256 -ceq $baseline.sha256 -or
       $different.replay.instances[0].parameters.BASE -cne '0100'){throw 'Actual parameter change was missed.'}
    Write-Host 'PASS Keeps the elaboration identity across directories, JSON order and proof modes, and changes it for a different address map'

    $config=Read-Data (Join-Path $fixture 'rtlcheck.json')
    $mutation=(Read-Data (Join-Path $examples 'address-window.json')).cases[1].mutations[0]
    $dut=Join-Path $fixture $mutation.path
    [IO.File]::WriteAllText($dut,[IO.File]::ReadAllText($dut).Replace($mutation.before,$mutation.after))
    foreach($engine in @('icarus')+@(if($ModelSimBin){'modelsim'})){
        if($engine -ceq 'modelsim'){$config.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}}
        $failed=(Check-Case "alias-$engine" $config $fixture 1).initial.formal
        $t=$failed.replay.traces[0];$pins=@(Read-Data $t.observationsPath)[-1].pins
        if($failed.replay.engine -cne $engine -or $failed.replay.status -cne 'reproduced' -or $t.kind -cne 'assert' -or
           $t.endpoint.condition -cne '0' -or $pins.hit -cne '1' -or [Convert]::ToInt32($pins.addr,2) -gt 1 -or
           $failed.elaboration.sha256 -ceq $baseline.sha256){throw "Unexpected low-address alias in $engine."}
        Write-Host "PASS $engine reproduces a false chip select at physical address zero or one from the same specialized proof"
    }

    $lit=[IO.Directory]::CreateDirectory((Join-Path $root 'literals')).FullName
    [IO.File]::WriteAllText((Join-Path $lit 'identity.sv'),@'
module identity #(parameter signed [63:0] DELTA=0, parameter [63:0] KEY=0)
    (input wire en, output wire signed [63:0] delta, output wire [63:0] key);
    assign delta=en ? DELTA : 64'sd0;
    assign key=KEY;
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $lit 'properties.sv'),@'
module properties #(parameter BIAS=0, parameter BIG=0) (input en, output wire signed [63:0] delta, output wire [63:0] key);
    identity #(.DELTA(BIAS),.KEY(BIG)) dut(.*);
    always @* begin
        signed_value: assert (!en || delta == -64'sd2);
        signed_expression: assert (BIAS < 0 && $bits(BIAS)==32 && $bits(BIG)==64);
        exact_value: assert (key == 64'h0020000000000001);
        applied: cover (en);
    end
endmodule
'@)
    $literal=@{top='identity';sources=@('identity.sv');formal=@{top='properties';sources=@('properties.sv');depth=1;
        parameters=@{BIAS=-2;BIG=[long]9007199254740993};requiredCovers=@('applied');replay=@{dut='identity'};executable=$Yosys}}
    $proof=(Check-Case 'wide-signed' $literal $lit 0).initial.formal
    $row=@(Read-Data $proof.replay.traces[0].observationsPath)[-1]
    if($proof.elaboration.parameters.BIG -isnot [string] -or $proof.elaboration.parameters.BIG -cne '9007199254740993' -or
       $row.pins.key.Length -ne 64 -or [Convert]::ToUInt64($row.pins.key,2) -ne 9007199254740993L -or
       [Convert]::ToInt64($row.pins.delta,2) -ne -2 -or $proof.replay.status -cne 'reproduced' -or
       $proof.replay.nativeBindingsSha256 -cne (Get-FileHash -LiteralPath $proof.replay.nativeBindingsPath).Hash){throw 'A signed or wide parameter changed in Yosys or native replay.'}
    $literal.formal.parameters.BAD=2
    $unknown=(Check-Case 'unknown-parameter' $literal $lit 2).initial.formal
    if($unknown.reason -cne 'formal_preparation_error' -or $unknown.proofModel -or $unknown.reachedCount){throw 'Unknown named parameter accepted.'}
    Write-Host 'PASS Preserves signed untyped parameters and integers beyond JavaScript precision, and rejects an unknown override before proof'

    [IO.File]::WriteAllText((Join-Path $lit 'limits.sv'),@'
module limits #(parameter P=0, LO=0, HI=0, UNDER=0, OVER=0)(input en, output [4:0] checks);
    localparam signed [63:0] widened=P;
    assign checks=en ? {
        $bits(P)==32 && P<0 && widened==64'hffffffff80000000,
        $bits(LO)==64 && LO<0 && LO==64'h8000000000000000,
        $bits(HI)==64 && HI>=0 && HI==64'h7fffffffffffffff,
        $bits(UNDER)==64 && UNDER<0 && UNDER==64'hffffffff7fffffff,
        $bits(OVER)==64 && OVER>=0 && OVER==64'h0000000080000000
    } : 5'b0;
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $lit 'limit_properties.sv'),@'
module limit_properties #(parameter P=0, LO=0, HI=0, UNDER=0, OVER=0)(input en, output [4:0] checks);
    limits #(.P(P),.LO(LO),.HI(HI),.UNDER(UNDER),.OVER(OVER)) dut(.*);
    always @* begin if(en) shape: assert(&checks); enabled: cover(en); end
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $lit 'limit_tb.sv'),@'
module limit_tb #(parameter P=0, LO=0, HI=0, UNDER=0, OVER=0);
    reg en=1; wire [4:0] checks;
    limits #(.P(P),.LO(LO),.HI(HI),.UNDER(UNDER),.OVER(OVER)) dut(.*);
    initial begin #1; if(checks!==5'b11111) $fatal(1,"parameter limits %b",checks); $display("LIMITS_PASS"); $finish; end
endmodule
'@)
    $edges=@{P=[int]::MinValue;LO=[long]::MinValue;HI=[long]::MaxValue;UNDER=[long]-2147483649;OVER=[long]2147483648}
    $limits=@{top='limit_tb';sources=@('limits.sv');testbenches=@('limit_tb.sv');passMarker='LIMITS_PASS';parameters=$edges;
        formal=@{top='limit_properties';sources=@('limit_properties.sv');depth=1;executable=$Yosys;parameters=$edges;requiredCovers=@('enabled');replay=@{dut='limits'}}}
    foreach($engine in @('icarus')+@(if($ModelSimBin){'modelsim'})){
        if($engine -ceq 'modelsim'){$limits.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}}
        $checked=(Check-Case "signed-limits-$engine" $limits $lit 0).initial.formal
        $native=@(Read-Data $checked.replay.traces[0].observationsPath)[-1]
        if($checked.replay.status -cne 'reproduced' -or $native.pins.checks -cne '11111' -or
           $checked.elaboration.parameters.LO -cne '-9223372036854775808' -or $checked.elaboration.parameters.HI -cne '9223372036854775807'){
            throw "Incorrect parameter width or value at integer boundaries in $engine."
        }
    }
    Write-Host 'PASS Keeps the signed 32-bit minimum, both signed 64-bit limits and the two adjacent out-of-range values exact in public simulation, proof and replay'

    [IO.File]::WriteAllText((Join-Path $lit 'required.sv'),@'
module configured_leaf #(parameter W=0) (input [W-1:0] a, output [W-1:0] q);
    if (W==0) initial $error("set the word width");
    assign q=a;
endmodule
module configured_top #(parameter W=0, parameter BIG=0) (input [W-1:0] a, output [W-1:0] q);
    if (W==0) initial $error("set the word width");
    configured_leaf #(.W(W)) dut(.*);
`ifdef FORMAL
    always @* begin identity: assert(q==a); shape: assert($bits(BIG)==64 && BIG==64'h0020000000000001); top_bit: cover(a[W-1]); end
`endif
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $lit 'width_tb.sv'),@'
module width_tb #(parameter BIG=0);
    initial begin
        if ($bits(BIG)!=64 || BIG!==64'h0020000000000001) $fatal(1,"wrong public parameter");
        $display("WIDTH_PASS"); $finish;
    end
endmodule
'@)
    $sameTop=@{top='configured_top';sources=@('required.sv');parameters=@{W=9;BIG=9007199254740993L};
        formal=@{top='configured_top';depth=1;requiredCovers=@('top_bit');replay=@{dut='configured_leaf'};executable=$Yosys};
        regressions=@(@{id='wide-at-runtime';top='width_tb';testbenches=@('width_tb.sv');parameters=@{BIG=9007199254740993L};passMarker='WIDTH_PASS'})}
    foreach($engine in @('icarus')+@(if($ModelSimBin){'modelsim'})){
        if($engine -ceq 'modelsim'){$sameTop.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}}
        $compiled=Check-Case "inherited-$engine" $sameTop $lit 0
        $sameProof=$compiled.initial.formal
        if($compiled.initial.regressions[0].check.status -cne 'passed' -or $sameProof.elaboration.parameters.W -cne '9' -or
           $sameProof.replay.deferredPrepare -or $sameProof.replay.prepare.arguments[-1] -cne 'prepare-configured.ys' -or
           $sameProof.replay.prepare.exitCode -ne 0 -or
           $sameProof.replay.status -cne 'reproduced' -or $sameProof.replay.ports.Where({$_.name -ceq 'a'})[0].width -ne 9){
            throw "Failed same-top inheritance or deferred $engine replay."
        }
    }
    $sameTop.formal.parameters=@{}
    $cleared=Check-Case 'cleared-defaults' $sameTop $lit 2
    if($cleared.initial.formal.reason -cne 'formal_preparation_error' -or $cleared.initial.formal.elaboration.parameters.psbase.Count){throw 'Explicit empty parameters did not restore HDL defaults.'}
    Write-Host 'PASS Inherits parameters only for the same top, checks wide public overrides and replays a design with illegal HDL defaults'

    $weakConfig=Read-Data (Join-Path $other 'rtlcheck.json')
    $weakConfig.Remove('formal')
    $weakConfig.Remove('validation')
    Save-Data (Join-Path $other 'public.json') $weakConfig
    $recipe=@{id='high-aperture'; config='relocated/public.json'; mutations=@($mutation);
        equivalence=@{top='address_window';parameters=@{AW=6;BASE=-3;WORDS=5};executable=$Yosys;replay=$true}}
    $manifest=Join-Path $root 'audit.json'
    Save-Data $manifest @{cases=@($recipe)}
    $raw=& ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -OutDir (Join-Path $root 'equivalence') -TimeoutSeconds 45 -Json
    $exitCode=$LASTEXITCODE
    $audit=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    $eq=$audit.cases[0].equivalence
    if($exitCode -ne 0 -or $eq.outcome -cne 'different' -or $eq.replay.status -cne 'reproduced' -or
       $eq.vector.controlOutputs.hit -cne '0' -or $eq.vector.faultOutputs.hit -cne '1'){throw "Missing signed-base equivalence witness. $($audit.error) $($audit.runDirectory)"}
    Write-Host 'PASS Compares both elaborated address decoders at a negative base and reproduces the missed alias in native HDL'

    [IO.File]::WriteAllText((Join-Path $lit 'clock_pair.sv'),@'
module clock_pair #(parameter BIAS=0, parameter BIG=0) (input clk, d, output reg q, output tap);
    reg first;
    always @(posedge clk) begin first<=d; q<=first; end
    assign tap=(BIAS<0 && BIG==64'h0020000000000001) ? first : 1'b0;
endmodule
'@)
    $clockConfig=@{top='clock_pair';sources=@('clock_pair.sv');cdc=@{top='clock_pair';executable=$Yosys;parameters=@{BIAS=1;BIG=9007199254740993L};
        chains=@(@{id='receiver';source='d';destination='q';destinationClock='clk';stages=2})}}
    $safe=(Check-Case 'cdc-safe' $clockConfig $lit 0).initial.cdc
    $clockConfig.cdc.parameters.BIAS=-2
    $leak=(Check-Case 'cdc-tap' $clockConfig $lit 1).initial.cdc
    if($safe.inputSha256 -cne $leak.inputSha256 -or $leak.chains[0].status -cne 'failed' -or
       !($leak.chains[0].findings|Where-Object {$_.pin.pin -ceq 'tap'})){throw 'The configured receiver load was not found in the CDC netlist.'}
    Write-Host 'PASS Finds the extra synchronizer load enabled only by the signed and wide CDC parameters'

    $project=Read-RtlProject (Join-Path $other 'rtlcheck.json')
    $project.Formal.parameters.AW=8
    try {
        $null=New-RtlReplayMonitor $project $different @{} (Join-Path $root 'stale-replay') 'stale' 30
        throw 'A stale parameter was accepted.'
    }catch{if($_.Exception.Message -notmatch 'elaboration inputs changed'){throw}}
    $project.Formal.parameters.AW=4
    $project.Defines=@('FEATURE=1','OTHER=2')
    $a=Get-RtlFormalElaboration $project $different.inputSha256
    $project.Defines=@('OTHER=2','FEATURE=1')
    $b=Get-RtlFormalElaboration $project $different.inputSha256
    $project.IncludeDirs=@('a','b')
    $c=Get-RtlFormalElaboration $project $different.inputSha256
    $project.IncludeDirs=@('b','a')
    $d=Get-RtlFormalElaboration $project $different.inputSha256
    $project.Sources=@('alternate.sv','address_window.sv')
    $e=Get-RtlFormalElaboration $project $different.inputSha256
    [array]::Reverse($project.Sources)
    $g=Get-RtlFormalElaboration $project $different.inputSha256
    if(@(@($a,$b,$c,$d,$e,$g).sha256|Select-Object -Unique).Count -ne 6){throw 'Frontend order was lost.'}
    Write-Host 'PASS Rejects a changed parameter before replay and retains macro, include-search and compilation order'
} finally {
    if(!$EvidenceDir -and (Split-Path -Parent $root) -ceq $parent -and (Split-Path -Leaf $root) -cmatch '^rtl-elab-[0-9a-f]{32}$'){Remove-Item -LiteralPath $root -Force -Recurse}
}
