#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
if(!$Yosys){try{$Yosys=Find-RtlYosys ''}catch{Write-Host 'SKIP Signed witness tests require Yosys';return}}
$base=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-signed-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$examples=Join-Path $kit 'examples/evaluation'
function Read-Data($path){Get-Content -Raw -LiteralPath $path|ConvertFrom-Json -AsHashtable}
function Check-Case($name,$config,$dir,[int]$expected){
    $path=Join-Path $dir 'rtlcheck.json'
    [IO.File]::WriteAllText($path,(ConvertTo-Json $config -Depth 12))
    $raw=& ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $name) -TimeoutSeconds 50 -Json
    $code=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne $expected){throw "$name expected $expected, got $code. $($r.error) $($r.runDirectory)"}
    $r
}
try {
    $fixture=Join-Path $root 'fixture'
    Copy-Item -LiteralPath (Join-Path $examples 'signed-clamp') -Destination $fixture -Recurse
    $config=Read-Data (Join-Path $fixture 'rtlcheck.json')
    $config.formal.executable=$Yosys
    $r=Check-Case 'O''Brien $board' $config $fixture 0
    $f=$r.initial.formal
    $trace=@($f.replay.traces|Where-Object id -ceq 'negative_limit')[0]
    $row=@(Read-Data $trace.observationsPath)[-1]
    $step=@(Read-Data $trace.stepsPath)[-1]
    if($r.validation.status -cne 'passed' -or !(Select-String -LiteralPath $r.validation.simulate.stdout -Pattern '^CLAMP_HISTORY signed_inputs=512 output_widths=2 comparisons=1024$' -Quiet) -or
        $f.replay.status -cne 'reproduced' -or $f.reachedCount -ne 2 -or $f.reachedCoverCount -ne 3 -or
        !$f.portTypes.sample.signed -or $f.portTypes.raw_sample.signed -or $f.portTypes.sample.width -ne 9 -or
        $row.pins.sample -cne '100000000' -or $row.pins.raw_sample -cne $row.pins.sample -or $row.decimalPins.sample -cne '-256' -or
        $row.decimalPins.raw_sample -cne '256' -or $row.decimalPins.value -cne '-16' -or $row.decimalPins.expected -cne '-16' -or
        $step.decimalInputs.sample -cne '-256' -or $step.decimalOutputs.raw_sample -cne '256' -or $trace.signedSample.timePs -ne 5000 -or
        $trace.signedSample.signedDecimal.Contains('raw_sample')){throw 'Missing independent clamp checks or typed native and SAT samples.'}
    Write-Host 'PASS Distinguishes -256 and 256 on the same nine bits and verifies 1024 independent clamp results'

    $tokens=$null
    $parseErrors=$null
    $ast=[System.Management.Automation.Language.Parser]::ParseInput($trace.openCommand,[ref]$tokens,[ref]$parseErrors)
    $call=$ast.EndBlock.Statements[0].PipelineElements[0]
    if($parseErrors.Count -or $call.CommandElements.Count -ne 3 -or
        $call.CommandElements[1].SafeGetValue() -cne $trace.vcdPath -or
        $call.CommandElements[2].SafeGetValue() -cne $trace.gtkwPath){
        throw 'The GTKWave command must pass the literal VCD and save file paths to the viewer.'
    }
    Write-Host 'PASS Keeps spaces, apostrophes and literal dollar signs in the GTKWave command'

    $copy=Join-Path $root 'tampered-steps.json'
    $edited=@(Read-Data $trace.stepsPath)
    $edited[0].decimalInputs.sample='256'
    [IO.File]::WriteAllText($copy,(ConvertTo-Json -InputObject $edited -Depth 8))
    $target=@{}+$trace;$target.stepsPath=$copy
    $plan=@{ports=$f.replay.ports;portTypes=$f.portTypes;clock=$null}
    $rejected=$false
    try{$null=Read-RtlFormalReplayFrames $f $plan $target}catch{if($_.Exception.Message -notlike '*Saved decimal value*'){throw};$rejected=$true}
    if(!$rejected){throw 'Replay accepted conflicting numeric metadata.'}
    Write-Host 'PASS Refuses a modified decimal sample while its raw bits and solver witness remain unchanged'

    $special=[IO.Directory]::CreateDirectory((Join-Path $root 'special')).FullName
    [IO.File]::WriteAllText((Join-Path $special 'pins.sv'),@'
module signed_pins(input en, output wire signed [0:128] negative, output wire [139:11] raw,
                   output wire signed flag, output wire signed [10:2] mixed);
    assign negative=en ? {1'b1,{127{1'b0}},1'b1} : 129'b0;
    assign raw=negative;
    assign flag=en;
`ifdef FORMAL
    assign mixed=en ? 9'b100000001 : 9'b0;
`else
    assign mixed=en ? 9'b10xz00001 : 9'b0;
`endif
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $special 'props.sv'),@'
module pin_properties(input en,output wire signed [0:128] negative,output wire [139:11] raw,
                      output wire signed flag, output wire signed [10:2] mixed);
    signed_pins dut(.*);
    always @* begin if(en) false_sign: assert(!flag); selected: cover(en); end
endmodule
'@)
    $cfg=@{top='signed_pins';sources=@('pins.sv');repairFiles=@('pins.sv');formal=@{top='pin_properties';sources=@('props.sv');
        executable=$Yosys;depth=1;requiredCovers=@('selected');replay=@{dut='signed_pins';reuseStimuli=$true}}}
    foreach($engine in @('icarus')+@(if($ModelSimBin){'modelsim'})){
        if($engine -ceq 'modelsim'){$cfg.simulator=@{engine=$engine;binDirectory=$ModelSimBin}}
        $r=Check-Case "four-state-$engine" $cfg $special 1
        $f=$r.initial.formal
        $t=@($f.replay.traces|Where-Object kind -ceq 'assert')[0]
        $native=@(Read-Data $t.observationsPath)[-1]
        $solver=@(Read-Data $t.stepsPath)[-1]
        $prompt=New-RtlRepairPrompt (Read-RtlProject (Join-Path $special 'rtlcheck.json')) @('pins.sv') $special '' $r.initial.firstError $null $null $r.initial
        $ctx=(($prompt -split '\r?\n')[-1]|ConvertFrom-Json -AsHashtable).formalContext
        if($f.replay.status -cne 'reproduced' -or $f.replay.nativeRuns -ne 1 -or $f.replay.reusedTraces -ne 1 -or
           !$f.portTypes.negative.signed -or $f.portTypes.negative.msbIndex -ne 0 -or $f.portTypes.negative.lsbIndex -ne 128 -or $f.portTypes.raw.msbIndex -ne 139 -or
           $native.decimalPins.negative -isnot [string] -or $native.decimalPins.negative -cne '-340282366920938463463374607431768211455' -or
           $native.decimalPins.raw -isnot [string] -or $native.decimalPins.raw -cne '340282366920938463463374607431768211457' -or
           $native.decimalPins.flag -cne '-1' -or $native.pins.mixed -cne '10xz00001' -or !$native.decimalPins.Contains('mixed') -or $null -ne $native.decimalPins.mixed -or
           $solver.decimalOutputs.mixed -cne '-255' -or $ctx.samples[0].signedDecimal.mixed -cne '-255' -or
           !$ctx.nativeReplay.trace.observations[0].signedDecimal.Contains('mixed') -or $null -ne $ctx.nativeReplay.trace.observations[0].signedDecimal.mixed -or
           $ctx.nativeReplay.trace.observations[0].pins.mixed -cne '10xz00001' -or $ctx.samples[0].signedDecimal.negative -cne $native.decimalPins.negative -or
           $t.signedSample.signedDecimal.Contains('raw') -or $t.signedSample.timePs -ne $native.timePs){throw "Wrong signed/source interpretation in $engine. $($r.runDirectory)"}
        Write-Host "PASS $engine retains ascending 129-bit signed limits, unsigned aliases, a signed one-bit flag and mixed X/Z in native and repair evidence"
    }

    $cfg.formal.Remove('replay')
    $only=(Check-Case 'solver-only' $cfg $special 1).initial.formal
    if($only.Contains('replay') -or $only.failureSamples[0].decimalOutputs.mixed -cne '-255' -or (Get-RtlFeedbackSolverSamples $only).signedDecimal.flag -cne '-1'){throw 'Solver-only report lost declared semantics.'}
    $legacy=@{failureSamples=@(@{step=1;inputs=@{en='1'};outputs=@{flag='1'}})}
    if((Get-RtlFeedbackSolverSamples $legacy).Contains('signedDecimal')){throw 'Legacy report acquired unverified signedness.'}
    $long='9'*550
    $types=@{large=@{signed=$true};small=@{signed=$true}}
    $brief=Get-RtlSignedFeedback $types @(,[ordered]@{large=$long;small='-3'})
    if($brief.signedDecimalOmittedCount -ne 1 -or $brief.signedDecimal.small -cne '-3' -or $brief.signedDecimal.Contains('large')){throw 'Truncated or mislabeled large signed value in compact feedback.'}
    Write-Host 'PASS Keeps typed solver-only samples, leaves legacy evidence raw and accounts for complete signed values outside the excerpt budget'

    [IO.File]::WriteAllText((Join-Path $special 'params_tb.sv'),@'
module params_tb #(parameter Count=2, Keys=3);
    initial begin if(Count!=0 || Keys!=7) $fatal(1,"parameter value"); $display("PARAMETERS_PASS"); $finish; end
endmodule
'@)
    foreach($engine in @('icarus')+@(if($ModelSimBin){'modelsim'})){
        $cfg=@{top='params_tb';sources=@('pins.sv');testbenches=@('params_tb.sv');passMarker='PARAMETERS_PASS';parameters=@{Count=0;Keys=7}}
        if($engine -ceq 'modelsim'){$cfg.simulator=@{engine=$engine;binDirectory=$ModelSimBin}}
        $null=Check-Case "count-ok-$engine" $cfg $special 0
        $cfg.parameters.Missing=1
        $err=Check-Case "count-error-$engine" $cfg $special 2
        if($err.status -cne 'error' -or $err.initial.diagnostic -notmatch '(?is)parameter.*Missing'){throw "Unapplied override was accepted by $engine."}
        Write-Host "PASS $engine applies legal Count and Keys parameters and rejects a missing override even when Count is zero"
    }
} finally {
    if(!$EvidenceDir){
        $parent=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\')
        if([IO.Path]::GetDirectoryName($root).TrimEnd('/','\') -ceq $parent -and [IO.Path]::GetFileName($root) -match '^rtl-signed-[0-9a-f]{8}$'){
            Remove-Item -LiteralPath $root -Recurse -Force
        }
    }
}
