#requires -Version 7.2
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3.0
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib/Check.ps1')
$report=[IO.Path]::GetTempFileName()
$places=[IO.Path]::GetTempFileName()
$part='GW1NR-LV9QN88PC6/I5'
$usagePanel=@('1. PnR Messages','<Report Title>: PnR Report','<Tool Version>: V1.9.11.03 Education',"<Part Number>: $part",'<Device>: GW1NR-9','<Device Version>: C','<Created Time>: Wed Dec  2 19:53:56 2026','','3. Resource Usage Summary','------','Resources | Usage | Utilization','------','Logic | 8/8640 | <1%','--SSRAM(RAM16) | 0 | -','Register | 1/6693 | <1%')
$ending=@('======','','4. I/O Bank Usage Summary')
$heading=@('//File Title: Post-Place file','//Tool Version: V1.9.11.03 Education',"//Part Number: $part",'//Device: GW1NR-9','//Device Version: C','//Created Time: Wed Dec  2 19:53:56 2026','')
$a='top/u_mem[0] PLACE_BSRAM_R10[5]'
$b='top/u_mem[1] PLACE_BSRAM_R10[6]'
$one=@($usagePanel+'BSRAM | 1/26 | 4%'+'--SDPB | 1'+$ending)
$zero=@($usagePanel+$ending)
$present=@($heading+$a)
$limits=@{BSRAM=@{min=1;max=1}}
function Confirm-GowinRam([string]$Name,[string[]]$Rpt,[string[]]$Pos,$Range,[string]$Status,[scriptblock]$Verify){
    [IO.File]::WriteAllLines($report,$Rpt)
    if($null -eq $Pos){[IO.File]::Delete($places)}else{[IO.File]::WriteAllLines($places,$Pos)}
    $f=@{status='passed';reason=$null;diagnostic=$null;reportPath=$report;placementPath=$places;process=@{stdout=$report;stderr=$report}}
    Add-RtlGowinRamEvidence $f (Read-RtlRamBlockLimits $Range 'gowin') $part
    if($f.status -cne $Status -or -not (& $Verify $f)){throw "$Name failed: $($f|ConvertTo-Json -Depth 8 -Compress)"}
    Write-Host "PASS $Name"
}
try{
    Confirm-GowinRam 'Binds routed usage and capacity to the actual BSRAM placement' $one $present $limits 'passed' {
        param($f) $r=$f.ramBlocks;$c=$r.counts.BSRAM; $e=$r.placements[0]
        $c.used -eq 1 -and $c.available -eq 26 -and $c.source -ceq 'pnr_report' -and [IO.File]::ReadAllLines($report)[$c.line-1].Trim() -ceq $c.text -and
        $e.instance -ceq 'top/u_mem[0]' -and $e.site -ceq 'PLACE_BSRAM_R10[5]' -and [IO.File]::ReadAllLines($places)[$e.line-1].Trim() -ceq $e.text -and
        $r.placementSha256 -ceq (Get-FileHash $places).Hash
    }
    Confirm-GowinRam 'Detects two locations for a one-block budget' @($usagePanel+'BSRAM | 2/26 | 8%'+$ending) @($heading+$a+$b) $limits 'failed' {
        param($f) $f.reason -ceq 'ram_block_limit' -and $f.ramBlocks.violations[0].used -eq 2
    }
    Confirm-GowinRam 'Proves a sparse native zero without inventing capacity or a BSRAM report line' @($zero -replace 'RAM16\) \| 0','RAM16) | 64') $heading @{BSRAM=@{max=0}} 'passed' {
        param($f) $c=$f.ramBlocks.counts.BSRAM; $c.used -eq 0 -and $null -eq $c.available -and $null -eq $c.line -and $null -eq $c.text -and
        $c.source -ceq 'post_place' -and $f.ramBlocks.placements.Count -eq 0 -and $f.ramBlocks.ram16.used -eq 64
    }
    Confirm-GowinRam 'Zero placed sites violates a minimum even when device capacity is unreported' $zero $heading $limits 'failed' {
        param($f) $f.reason -ceq 'ram_block_limit' -and $f.ramBlocks.violations[0].used -eq 0
    }
    Confirm-GowinRam 'An explicit zero keeps its reported capacity' @($usagePanel+'BSRAM | 0/26 | 0%'+$ending) $heading @{BSRAM=@{max=0}} 'passed' {
        param($f) $f.ramBlocks.counts.BSRAM.available -eq 26 -and $f.ramBlocks.counts.BSRAM.source -ceq 'pnr_report'
    }
    Confirm-GowinRam 'An impossible minimum is separated from a repairable design' $one $present @{BSRAM=@{min=27}} 'error' {param($f) $f.reason -ceq 'ram_block_capacity'}
    $invalid=@(
        @('Missing post-place file', $zero,$null),
        @('Empty placement file',$zero,@()),
        @('Missing native report title',@($one -notmatch '<Report Title>'),$present),
        @('Different requested device',@($one -replace '9QN88','4QN48'),$present),
        @('Different placement and report device', $one,@($present -replace 'Device: GW1NR-9','Device: GW1NR-4')),
        @('Malformed site name', $one,@($heading+'x PLACE_OTHER_R1[0]')),
        @('Duplicate physical site',@($usagePanel+'BSRAM | 2/26 | 8%'+$ending),@($heading+$a+'other PLACE_BSRAM_R10[5]')),
        @('Duplicate placed instance',@($usagePanel+'BSRAM | 2/26 | 8%'+$ending),@($heading+$a+'top/u_mem[0] PLACE_BSRAM_R10[6]')),
        @('Truncated placement header', $zero,@($heading -notmatch '^//Created Time:')),
        @('Missing separator after placement metadata',$zero,@($heading | Where-Object {$_})),
        @('Truncated routed resource table',@($one -notmatch '^=+$'),$present),
        @('Duplicate routed resource tables',@($one+''+$one),$present),
        @('Duplicate BSRAM summary line',@($usagePanel+'BSRAM | 1/26 | 4%'+'BSRAM | 1/26 | 4%'+$ending),$present),
        @('Invalid used versus capacity',@($usagePanel+'BSRAM | 2/1 | 4%'+$ending),$present),
        @('Malformed usage',@($usagePanel+'BSRAM | 1,2/26 | 4%'+$ending),$present),
        @('Malformed BSRAM row cannot be mistaken for sparse zero',@($usagePanel+'BSRAM 1/26 | 4%'+$ending),$heading),
        @('A primitive count without its BSRAM total is inconclusive',@($usagePanel+'--SDPB | 1'+$ending),$heading),
        @('Truncated sparse report without usage rows',@($zero -notmatch '^Logic\s*\|'),$heading),
        @('Different placement and summary counts',$one,$heading),
        @('Omitted BSRAM line despite a reported physical location',$zero,$present)
    )
    foreach($t in $invalid){Confirm-GowinRam ("Rejects "+$t[0].ToLowerInvariant()) $t[1] $t[2] @{BSRAM=@{max=3}} 'error' {param($f) $f.reason -ceq 'unrecognized_ram_blocks'}}
    foreach($bad in @(@{M9K=@{max=1}},@{bsram=@{max=1}},@{BSRAM=@{byEntity=@{'|top'=@{min=1}}}})){
        $caught=$false;try{$null=Read-RtlRamBlockLimits $bad 'gowin'}catch{$caught=$true};if(-not $caught){throw 'Unsupported Gowin RAM policy accepted.'}
    }
    Write-Host 'PASS Gowin policies reject Quartus scope and resource names'
}finally{[IO.File]::Delete($report);[IO.File]::Delete($places)}
