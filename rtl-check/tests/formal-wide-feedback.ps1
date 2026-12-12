#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
if(!$Yosys){try{$Yosys=Find-RtlYosys ''}catch{Write-Host 'SKIP Wide feedback requires Yosys';return}}
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$base=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{$temp}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-wf-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
function Decode-Value($entry){
    if($entry.Contains('runs')){
        $bits=-join @($entry.runs|ForEach-Object{([string]$_[1])*[int]$_[0]})
    }else{
        $bits=-join @(foreach($d in $entry.hex.ToCharArray()){
            if($d -in 'x','z'){([string]$d)*4}else{[Convert]::ToString([Convert]::ToInt32([string]$d,16),2).PadLeft(4,'0')}
        })
        $bits=$bits.Substring($bits.Length-$entry.width)
    }
    if($bits.Length -ne $entry.width){throw 'Invalid lossless width.'};$bits
}
function Prompt-Context($project,$result){
    $prompt=New-RtlRepairPrompt $project @('wide_bus.sv') $project.Root '' $result.initial.firstError $null $null $result.initial
    (($prompt -split '\r?\n')[-1]|ConvertFrom-Json -AsHashtable).formalContext
}
function Run-Bus($engine,$range,[int]$declaredBit,$nativeLiteral,$observedBit,$status,$event,$kind){
    $dut="module wide_bus(input request,output wire $range lane);"
    [IO.File]::WriteAllLines((Join-Path $root 'wide_bus.sv'),@($dut,'`ifdef FORMAL',"assign lane={4101{request}};",'`else',
        "assign lane=$nativeLiteral;",'`endif','endmodule'))
    [IO.File]::WriteAllText((Join-Path $root 'h.sv'),
        "module h(input request,output wire $range lane); wide_bus dut(.*); always @* begin assume(!request); required_bit: assert(lane[$declaredBit]); end endmodule")
    $cfg=@{top='wide_bus';sources=@('wide_bus.sv');formal=@{top='h';depth=1;sources=@('h.sv');executable=$Yosys;replay=@{dut='wide_bus'}}}
    if($engine -ceq 'modelsim'){$cfg.simulator=@{engine=$engine;binDirectory=$ModelSimBin}}
    $path=Join-Path $root 'rtlcheck.json';[IO.File]::WriteAllText($path,($cfg|ConvertTo-Json -Depth 7))
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root 'r') -TimeoutSeconds 90 -Json
    $code=$LASTEXITCODE;$r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne 1 -or $r.initial.formal.reason -cne 'assertion_failed'){throw "Wrong formal decision. $($r.runDirectory)"}
    $project=Read-RtlProject $path;$f=Prompt-Context $project $r
    $t=$r.initial.formal.replay.traces[0];$rawRow=@(Get-Content -Raw -LiteralPath $t.observationsPath|ConvertFrom-Json -AsHashtable)[0]
    $short=$f.nativeReplay.trace;$row=$short.observations[0];$window=$short[$kind]
    if($short.status -cne $status -or $row.target.event -cne $event -or $row.timePs -ne 5000 -or $row.pins.request -cne '0' -or
        (Decode-Value $row.encodedPins.lane) -cne $rawRow.pins.lane -or $f.samples[0].inputs.request -cne '0' -or
        (Decode-Value $f.samples[0].encodedOutputs.lane) -cne $t[$kind].solver){throw "Wide evidence omitted a control or changed its port value. $($r.runDirectory)"}
    $index=$t[$kind].offsetFromMsb
    $start=$window.windowOffsetFromMsb
    if($window.declaredBit -ne $declaredBit -or $window.offsetFromMsb -ne $index -or $window.width -ne 4101 -or
        $window.actual.Length -gt 32 -or $index -lt $start -or $index -ge $start+$window.actual.Length -or
        $rawRow.pins.lane.Substring($start,$window.actual.Length) -cne $window.actual -or
        $t[$kind].solver.Substring($start,$window.solver.Length) -cne $window.solver -or
        $t[$kind].actual.Length -ne 4101 -or (ConvertTo-Json $f -Depth 16 -Compress).Length -gt 1700){throw "Invalid diagnostic bit or excessive prompt size for $range. $($r.runDirectory)"}
    if([string]$window.actual[$index-$start] -cne $observedBit){throw 'Window bit differs from the HDL literal.'}
    $legacy=$r.initial.formal.replay.ports | Where-Object name -CEQ 'lane'
    $legacy.Remove('msbIndex');$legacy.Remove('lsbIndex');$t[$kind].Remove('offsetFromMsb')
    $old=(Prompt-Context $project $r).nativeReplay.trace[$kind]
    if($old.offsetFromMsb -ne $index -or $old.Contains('declaredBit') -or $old.actual -cne $window.actual){throw 'Older evidence acquired an unverified HDL index.'}
    [ordered]@{engine=$engine;range=$range;declaredBit=$declaredBit;status=$status;window=$window;report=Join-Path $r.runDirectory 'summary.json'}
}
try{
    $pins=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $pins['sel']='00001001';$pins['SEL']='1';$pins['strobe']='1'*1400;$pins['data']='0'+('11110000xxxxzzzz'*256)
    $export=Get-RtlFeedbackPorts 'pins' $pins 2000
    if($export.pins['sel'] -cne '00001001' -or $export.pins['SEL'] -cne '1' -or $export['pinsOmittedCount'] -or
        (Decode-Value $export.encodedPins.strobe) -cne $pins['strobe'] -or (Decode-Value $export.encodedPins.data) -cne $pins['data'] -or
        (ConvertTo-Json $export -Depth 8 -Compress).Length -gt 2000){throw 'Odd-width hex, four-state nibbles or case-sensitive short ports changed.'}
    $pins['data']=('x'+'0'*95+'z'+'1'*31)*32
    $export=Get-RtlFeedbackPorts 'pins' $pins 2000
    if((Decode-Value $export.encodedPins.data) -cne $pins['data'] -or !$export.encodedPins.data.runs){throw 'Representable mixed X/Z runs were dropped.'}
    $pins['data']='10xz'*1024
    $export=Get-RtlFeedbackPorts 'pins' $pins 2000
    if($export.pins['SEL'] -cne '1' -or $export.pinsOmittedCount -ne 1 -or $export.encodedPins.Contains('data') -or
        $export.pins.Contains('data')){throw 'Lossy four-state data was presented as complete.'}
    Write-Host 'PASS Losslessly round-trips odd hex widths and mixed X/Z runs and retains short controls when exact wide data cannot fit'
    $engines=@('icarus');if($ModelSimBin){$engines+='modelsim'}
    $results=@(foreach($engine in $engines){
        Run-Bus $engine '[17:4117]' 17 "4101'bz" 'z' 'inconclusive' 'unknown' 'firstUnknown'
        # A single known one at printed position 4080 in descending indices.
        Run-Bus $engine '[4117:17]' 37 "{4080'b0,1'b1,20'b0}" '1' 'diverged' 'miss' 'firstDifference'
        Run-Bus $engine '[-10:4090]' 37 "{47'b0,1'bx,4053'b0}" 'x' 'inconclusive' 'unknown' 'firstUnknown'
        Write-Host "PASS $engine preserves controls and four-state data and locates the exact HDL bit across ascending, descending and negative ranges"
    })
    if($EvidenceDir){[IO.File]::WriteAllText((Join-Path $root 'evidence.json'),(ConvertTo-Json -InputObject $results -Depth 12))}
}finally{
    if(!$EvidenceDir -and [IO.Path]::GetDirectoryName($root) -ceq $temp -and [IO.Path]::GetFileName($root) -cmatch '^rtl-wf-[0-9a-f]{8}$'){Remove-Item -LiteralPath $root -Recurse -Force}
}
