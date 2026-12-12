#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
if(!$Yosys){try{$Yosys=Find-RtlYosys ''}catch{Write-Host 'SKIP Mixed four-state feedback requires Yosys';return}}
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$base=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{$temp}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-mix-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Write-Config($config,$engine,[string]$name){
    if($engine -ceq 'modelsim'){$config.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}}
    $path=Join-Path $root $name
    [IO.File]::WriteAllText($path,($config|ConvertTo-Json -Depth 8))
    return $path
}
function Invoke-Check([string]$config,[int]$expectedExit){
    $raw=pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root 'r') -TimeoutSeconds 90 -Json
    $exitCode=$LASTEXITCODE
    $report=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($exitCode -ne $expectedExit){throw "Unexpected checker exit $exitCode for $config. $($report.runDirectory)"}
    return $report
}
try{
    # Embed every possible four-state nibble between nonuniform known bytes.
    $alphabet='01xz'
    $catalog=-join @(foreach($n in 0..255){foreach($shift in 6,4,2,0){$alphabet[($n -shr $shift) -band 3]}})
    $known='01101001'*96
    $cases=@(foreach($outline in 'z','xz','z01','10zx'){
        $bits=$outline+$known+$catalog+$known+'0xz1'
        $entry=ConvertTo-RtlFeedbackVector $bits 1750
        if(!$entry -or !$entry.Contains('literal') -or $entry.width -ne $bits.Length -or
            (ConvertTo-Json $entry -Compress).Length -gt 1750){throw "Could not preserve mixed nibble literals for $outline"}
        @{bits=$bits;literal=$entry.literal}
    })
    if(ConvertTo-RtlFeedbackVector ('10xz'*1024) 1700){throw 'Unrepresentable data exceeded the budget'}
    Write-Host 'PASS Fits all 256 four-state nibble patterns and partial leading digits within the feedback budget'
    [IO.File]::WriteAllLines((Join-Path $root 'pad_trace.sv'),@(
        'module pad_trace(input take, output wire [50:4657] bus);',
        "wire [50:4657] ref_word={576{take ? 8'hc3 : 8'h96}};",
        ([string][char]96+'ifdef FORMAL'),'assign bus=ref_word;',([string][char]96+'else'),
        "assign bus={ref_word[50:733],1'bz,ref_word[735:3608],~ref_word[3609],ref_word[3610:4657]};",
        ([string][char]96+'endif'),'endmodule'))
    [IO.File]::WriteAllText((Join-Path $root 'properties.sv'),
        'module properties(input take, output wire [50:4657] bus); pad_trace dut(.*); always @* begin assume(!take); check_bit:assert(!bus[50]); end endmodule')
    $engines=@('icarus');if($ModelSimBin){$engines+='modelsim'}
    $proof=@(foreach($engine in $engines){
        $file=Write-Config @{top='pad_trace';sources=@('pad_trace.sv');formal=@{top='properties';depth=1;sources=@('properties.sv');executable=$Yosys;replay=@{dut='pad_trace'}}} $engine "$engine-formal.json"
        $r=Invoke-Check $file 1
        $f=$r.initial.formal;$t=$f.replay.traces[0]
        $prompt=New-RtlRepairPrompt (Read-RtlProject $file) @('pad_trace.sv') $root '' $r.initial.firstError $null $null $r.initial
        $feedback=(($prompt -split '\r?\n')[-1]|ConvertFrom-Json -AsHashtable).formalContext
        $trace=$feedback.nativeReplay.trace;$row=$trace.observations[0]
        $actual=@(Get-Content -Raw -LiteralPath $t.observationsPath|ConvertFrom-Json -AsHashtable)[0].pins.bus
        $entry=$row.encodedPins.bus
        if($f.reason -cne 'assertion_failed' -or $trace.status -cne 'diverged' -or $row.target.event -cne 'hit' -or
            $row.timePs -ne 5000 -or $row.pins.take -cne '0' -or $row.pinsOmittedCount -or !$entry.literal -or $entry.width -ne 4608 -or
            $trace.firstUnknown.declaredBit -ne 734 -or $trace.firstDifference.declaredBit -ne 3609 -or $actual.Length -ne 4608){
            throw "Incomplete native mixed-bit feedback for $engine. $($r.runDirectory)"
        }
        # Ask the simulator itself to evaluate the representation as actual HDL.
        $vectors=@($cases)+@(@{bits=$actual;literal=$entry.literal})
        $program=@('module literal_tb; initial begin')
        foreach($v in $vectors){
            $literal=$v.literal
            $bin="$($v.bits.Length)'b"+$v.bits
            $program+=('if ($bits('+ $literal+') != '+$v.bits.Length+' || '+$literal+' !== '+$bin+') $fatal(1,"Literal width or value differs");')
        }
        $program+='$display("LITERAL_PASS"); $finish; end endmodule'
        [IO.File]::WriteAllLines((Join-Path $root 'literal_tb.sv'),[string[]]$program)
        $verify=Write-Config @{top='literal_tb';sources=@('pad_trace.sv');testbenches=@('literal_tb.sv');passMarker='LITERAL_PASS'} $engine "$engine-literal.json"
        $matched=Invoke-Check $verify 0
        if($matched.status -cne 'passed'){throw "Simulator could not read the serialized Verilog literals"}
        Write-Host "PASS $engine executes the prompt's complete 4608-bit value and four nibble alignments as exact Verilog literals"
        [ordered]@{engine=$engine;report=Join-Path $r.runDirectory 'summary.json';literalCheck=Join-Path $matched.runDirectory 'summary.json';
            observations=$t.observationsPath;width=$entry.width;literalChars=$entry.literal.Length;knownDifference=$trace.firstDifference.declaredBit;unknown=$trace.firstUnknown.declaredBit}
    })
    if($EvidenceDir){[IO.File]::WriteAllText((Join-Path $root 'evidence.json'),(ConvertTo-Json -InputObject $proof -Depth 8))}
}finally{
    if(!$EvidenceDir -and [IO.Path]::GetDirectoryName($root) -ceq $temp -and [IO.Path]::GetFileName($root) -cmatch '^rtl-mix-[0-9a-f]{8}$'){Remove-Item -LiteralPath $root -Recurse -Force}
}
