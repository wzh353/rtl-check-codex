#requires -Version 7.2
param([string]$QuartusMap,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. "$kit/lib/Check.ps1"
. "$kit/lib/Repair.ps1"
if (!$QuartusMap) {
    try {$QuartusMap=Find-RtlQuartusMap} catch {'SKIP Quartus is required for I/O placement evidence';return}
}
$base=if ($EvidenceDir) {[IO.Path]::GetFullPath($EvidenceDir)} else {[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory("$base/io placement $([guid]::NewGuid().ToString('N').Substring(0,8))").FullName
$project="$kit/examples/evaluation"
function Assert-Pin($ok,[string]$description) {if (!$ok) {throw "$description in $root"}}
function Invoke-PinCheck([string]$Id,[int]$Width=0){
    $dir=[IO.Directory]::CreateDirectory("$root/$Id").FullName
    $source=if ($Id -eq 'stream') {'byte-divrem'} else {'quartus-io-fit'}
    $name=if ($Id -eq 'stream') {'quartus.json'} else {'rtlcheck.json'}
    $cfg=Get-Content "$project/$source/$name" -Raw|ConvertFrom-Json -AsHashtable
    $cfg.synthesis.executable=$QuartusMap
    if ($Width) {
        Copy-Item -LiteralPath "$project/divrem/divrem.sv","$project/divrem/div_tb.sv","$project/divrem/spec.txt","$project/$source/divider.sdc" -Destination $dir
        $top="div_w$Width"
        $wrapper=@"
module $top(input wire clk,rst,in_valid,signed_mode,output wire in_ready,
             input wire [$($Width-1):0] dividend,divisor,output wire out_valid,
             input wire out_ready,output wire [$($Width-1):0] quotient,remainder);
    divrem #(.WIDTH($Width)) core_dut(.*);
endmodule
"@
        [IO.File]::WriteAllText("$dir/$top.sv",$wrapper)
        $cfg.top='div_tb'
        $cfg.passMarker='DIV_PASS'
        $cfg.sources=@('divrem.sv',"$top.sv")
        $cfg.testbenches=@('div_tb.sv')
        $cfg.specification='spec.txt'
        $cfg.parameters=@{WIDTH=$Width}
        $cfg.synthesis.top=$top
        $cfg.synthesis.timing.sdcFiles=@('divider.sdc')
    }else{Copy-Item -Path "$project/$source/*" -Destination $dir -Recurse}
    $path="$dir/rtlcheck.json"
    [IO.File]::WriteAllText($path,($cfg|ConvertTo-Json -Depth 18))
    $pinned=Get-ChildItem -LiteralPath $dir -File|Get-FileHash
    # Exercise temporary execution paths even on machines with a short TEMP directory.
    $logs=Join-Path "$root/$Id-log" ('placement-' + ('x' * 68))
    $raw=& ([Environment]::ProcessPath) -NoProfile -File "$kit/rtl-check.ps1" check -Config $path -TimeoutSeconds 150 -OutDir $logs -Json
    $exit=$LASTEXITCODE
    $run=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable -Depth 100
    $fit=$run.initial.fit
    $a=$fit.ioPlacement
    Assert-Pin ($run.initial.simulate.exitCode -eq 0 -and $run.initial.synthesis.status -ceq 'passed' -and
        $a.status -cin 'placed','limited' -and $a.device -ceq $cfg.synthesis.device -and $a.top -ceq $cfg.synthesis.top -and
        $a.packagePins -eq 92 -and $a.noExactLocation.count -eq $a.totalPins) "$Id Fitter evidence $($run.error) $($a.diagnostic)"
    foreach ($f in $pinned) {Assert-Pin ((Get-FileHash -LiteralPath $f.Path).Hash -ceq $f.Hash) $f.Path}
    Assert-Pin ($a.reportPath -ceq $fit.reportPath -and $a.summaryPath -ceq $fit.summaryPath -and
        $a.stdoutPath -ceq $fit.process.stdout) "$Id durable evidence paths"
    foreach ($field in 'summary','report','stdout') {
        Assert-Pin ($a[$field+'Sha256'] -ceq (Get-FileHash -LiteralPath $a[$field+'Path']).Hash) "$Id $field hash"
    }
    if ($Id -eq 'stream') {
        Assert-Pin ($exit -eq 0 -and $run.status -ceq 'passed' -and $run.initial.timing.status -ceq 'passed' -and
            $run.validation.status -ceq 'passed' -and $a.status -ceq 'placed' -and $a.totalPins -eq 22 -and !$a.limits.Count) 'stream'
    }else{
        Assert-Pin ($exit -eq 1 -and $run.status -ceq 'failed' -and $run.initial.stage -ceq 'fit' -and !$run.initial.timing -and
            $fit.reason -ceq 'io_placement_capacity' -and $a.status -ceq 'limited' -and $a.limits[0].code -eq $fit.firstError.code) $Id
    }
    $report=[IO.File]::ReadAllLines($a.reportPath)
    $log=[IO.File]::ReadAllLines($a.stdoutPath)
    foreach ($line in @($a.limits)+$a.unplacedPins+$a.bankTrials+$a.bankWindows+$a.groups+@($a.noExactLocation)) {
        $content=$report[$line.reportLine-1].Trim()
        Assert-Pin ($content.Contains("($($line.code))") -and $content -ceq $log[$line.stdoutLine-1].Trim()) "line $($line.reportLine)"
    }
    @{config=$path;settings=$cfg.synthesis;initial=$run.initial;fit=$fit;io=$a}
}
$bank=Invoke-PinCheck 'outputs'
Assert-Pin ($bank.io.limits[0].kind -eq 'unplaced' -and $bank.io.limits[0].shortfall -eq 1 -and $null -eq $bank.io.limits[0].available -and
    $bank.io.totalPins -eq 83 -and $bank.io.bankTrials.Count -eq 3 -and $bank.io.unplacedPins.Count -eq 1 -and
    !($bank.io.bankTrials | Where-Object { $_.port -cne $bank.io.unplacedPins[0].port -or $_.attempted -ne $_.available+1 })) 'per-port attempts'
'PASS One unavailable output is distinct from three bank attempts'
$standard=Invoke-PinCheck 'standard' 21
$io=$standard.io
Assert-Pin ($io.totalPins -eq 91 -and $io.limits[0].standard -ceq '2.5 V' -and $io.limits[0].requested -eq 90 -and
    $io.limits[0].available -eq 86 -and $io.limits[0].shortfall -eq 4 -and $io.groups[0].inputs -eq 46 -and $io.groups[0].outputs -eq 44 -and
    ($io.bankWindows.phase -join ',') -ceq 'before,after' -and ($io.bankWindows.reportedFree -join ',') -ceq '86,86') 'standard'
'PASS 91 of 92 pins, reported 90 versus 86 in one standard and separate before/after snapshots'
$both=Invoke-PinCheck 'directions' 64
Assert-Pin (($both.io.limits.kind -join ',') -ceq 'input,output' -and ($both.io.limits.requested -join ',') -ceq '133,130' -and
    ($both.io.limits.available -join ',') -ceq '92,85' -and ($both.io.limits.shortfall -join ',') -ceq '41,45') 'independent directions'
'PASS Separates input and output budgets without counting a shared pad twice'
$stream=Invoke-PinCheck 'stream'
'PASS Fitted the byte-stream design, preserving physical success and the missing-location warning'
$prompt=New-RtlRepairPrompt (Read-RtlProject $standard.config) 'divrem.sv' (Split-Path $standard.config) 'review' -Check $standard.initial
$ctx=($prompt -split 'Project inputs and diagnostic data:',2)[1]|ConvertFrom-Json -AsHashtable -Depth 100
Assert-Pin ($ctx.hardwareContext.ioPlacement.limits[0].shortfall -eq 4 -and
    $ctx.hardwareContext.ioPlacement.reportSha256 -ceq $io.reportSha256 -and
    $ctx.hardwareContext.ioPlacement.guidance.Contains('Preserve the external interface')) 'repair context'
'PASS Includes measured placement limits and immutable interface guidance in the repair prompt'
$sample=$standard.fit
$copy=[IO.Directory]::CreateDirectory("$root/cross-check").FullName
$rp="$copy/$($io.revision).fit.rpt"
$baseline=[IO.File]::ReadAllText($io.reportPath)
foreach ($revised in @(
    $baseline.Replace('only 86 such free pins','only 95 such free pins'),
    $baseline.Replace($io.revision,'stale_revision'),
    $baseline.Replace('Fitter Messages ;','Other Messages ;'),
    $baseline.Replace('I/O bank number 5 ','I/O bank number 4 ')
)) {
    Assert-Pin ($baseline -cne $revised) 'corruption test setup'
    [IO.File]::WriteAllText($rp,$revised)
    $sample.reportPath=$rp
    Add-RtlQuartusIoPlacement $sample $standard.settings
    Assert-Pin ($sample.ioPlacement.status -ceq 'unavailable' -and !$sample.ioPlacement.Contains('limits') -and
        $sample.firstError.code -eq 176205 -and $sample.status -eq 'failed') 'contradictory records'
}
'PASS Rejects contradictory counts, foreign revisions, absent message panels and changed bank identities'
"Evidence: $root"
