#requires -Version 7.2
$ErrorActionPreference='Stop'
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib/WaveformPipeline.ps1')
function New-DivisionFixture {
    $channels=@{
        src=@{valid='iv';ready='ir';payload=@('s','a','b');holdWhileStalled=$true}
        dst=@{valid='ov';ready='o_ready';payload=@('q','r');holdWhileStalled=$true}
    }
    $domain=@{channels=$channels;reset=@{signal='rst';active=1}}
    $rule=@{signedMode='s';dividend='a';divisor='b';quotient='q';remainder='r'}
    @{settings=@{domain='d';input='src';output='dst';division=$rule};hs=@{domains=@{d=$domain}}}
}
function Assert-DivisionTest($ok,[string]$message) {if (!$ok) {throw $message}}
function ConvertTo-DivisionBits([bigint]$v,[int]$w) {
    $value=[uint64]($v -band (([bigint]::One -shl $w)-1))
    [Convert]::ToString([BitConverter]::ToInt64([BitConverter]::GetBytes($value),0),2).PadLeft($w,'0')
}
function New-DivisionRecord([int]$w,[string]$mode,[bigint]$a,[bigint]$b,[bigint]$q,[bigint]$r) {
    @{index=1;epoch=1;status='delivered';inputTick=25;firstValidTick=115;transferTick=135
      inputPayload=@{s=$mode;a=ConvertTo-DivisionBits $a $w;b=ConvertTo-DivisionBits $b $w}
      outputPayload=@{q=ConvertTo-DivisionBits $q $w;r=ConvertTo-DivisionBits $r $w}}
}
$f=New-DivisionFixture
$cfg=Read-RtlOrderedPipelineSettings $f.settings $f.hs
$rule=$cfg.division
$large=[bigint]::One -shl 64
foreach ($v in @(
    @('1','9007199254740995','-2','-4503599627370497','1','normal'),
    @('1','-9223372036854775808','-1','-9223372036854775808','0','signed_overflow'),
    @('1','-9223372036854775808','0','-1','-9223372036854775808','divide_by_zero'),
    @('0','18446744073709551615','1','18446744073709551615','0','normal'),
    @('0','18446744073709551615','0','18446744073709551615','18446744073709551615','divide_by_zero')
)) {
    $item=New-DivisionRecord 64 $v[0] $v[1] $v[2] $v[3] $v[4]
    $row=Get-RtlDivisionCheck $item $rule $large
    $json=$row|ConvertTo-Json -Compress|ConvertFrom-Json -AsHashtable
    Assert-DivisionTest ($json.status -ceq 'matched' -and $json.operation -ceq $v[5] -and $json.dividend -ceq $v[1] -and
        $json.divisor -ceq $v[2] -and $json.expectedQuotient -is [string] -and $json.expectedQuotient -ceq $v[3] -and
        $json.expectedRemainder -is [string] -and $json.expectedRemainder -ceq $v[4]) "64-bit $v"
}
'PASS Exact signed and unsigned 64-bit values, exceptions and decimal-string round trip'
$row=Get-RtlDivisionCheck (New-DivisionRecord 4 0 8 2 12 0) $rule 16
Assert-DivisionTest ($row.identityModuloWidth -and !$row.identity -and $row.reconstructed -ceq '24' -and $row.status -ceq 'mismatch') 'Truncated product'
$row=Get-RtlDivisionCheck (New-DivisionRecord 4 1 -7 3 -3 2) $rule 16
Assert-DivisionTest ($row.identity -and $row.remainderInRange -and !$row.remainderSignOk -and $row.status -ceq 'mismatch') 'Wrong sign'
$row=Get-RtlDivisionCheck (New-DivisionRecord 4 0 7 3 1 4) $rule 16
Assert-DivisionTest ($row.identity -and !$row.remainderInRange -and $row.remainderSignOk -and $row.status -ceq 'mismatch') 'Wrong range'
$row=Get-RtlDivisionCheck (New-DivisionRecord 64 0 0 ($large-1) ($large-1) 0) $rule $large
Assert-DivisionTest ($row.reconstructed -ceq '340282366920938463426481119284349108225') '128-bit product'
'PASS Rejects width-limited aliases and exact but noncanonical quotient and remainder pairs'
$item=New-DivisionRecord 4 1 -7 3 -2 -1
$item.outputPayload.q='x1z0'
$row=Get-RtlDivisionCheck $item $rule 16
Assert-DivisionTest ($row.status -ceq 'indeterminate' -and $row.expectedQuotient -ceq '-2' -and $row.quotientBits -ceq 'x1z0') 'Four-state output'
$item.outputPayload.r='0001'
$row=Get-RtlDivisionCheck $item $rule 16
Assert-DivisionTest ($row.reason -ceq 'remainder' -and $row.status -ceq 'mismatch') 'Known mismatch with unknown quotient'
$item.inputPayload.a='10XZ'
$row=Get-RtlDivisionCheck $item $rule 16
Assert-DivisionTest ($row.status -ceq 'indeterminate' -and $null -eq $row.expectedQuotient) 'Unknown dividend'
$item.inputPayload.s='Z'
$row=Get-RtlDivisionCheck $item $rule 16
Assert-DivisionTest ($row.reason -ceq 'unknown_mode' -and $null -eq $row.actualRemainder) 'Unknown mode'
$item=New-DivisionRecord 4 0 8 2 4 0
$window=@{rows=@(@{pins=@{s='0';a='0000';b='0000';q='0000';r='0000'}})}
$pipe=@{samples=@($item);counts=@{delivered=1;discardedOnReset=0;pendingAtEnd=0};gaps=@()}
foreach ($scenario in 'normal','pending','gap','unknown_hold','source_violation','unstable','empty') {
    $expected=switch ($scenario) {
        normal {'matched'}
        pending {$pipe.counts.pendingAtEnd=1;'inconclusive'}
        gap {$pipe.counts.pendingAtEnd=0;$pipe.gaps=@(@{tick=44});'inconclusive'}
        unknown_hold {$pipe.gaps=@();$window.holds=@{src=@{indeterminate=1};dst=@{}};'inconclusive'}
        source_violation {$window.holds.src=@{violations=1};'mismatch'}
        unstable {$window.holds.src=@{};$item.firstHoldViolationTick=125;'mismatch'}
        empty {$pipe.samples=@();$pipe.counts.delivered=0;'inconclusive'}
    }
    $out=Read-RtlDivisionWindow $cfg $window $pipe
    Assert-DivisionTest ($out.summary.status -ceq $expected) "Status $scenario"
}
'PASS Unknowns, conclusive errors, partial windows and protocol hold evidence'
$invalid=@(
    {$r.quotient='r'},{$r.divisor='q'},{$r.dividend='s'},{$r.signedMode='iv'},{$r.signedMode=1},{$r.Remove('signedMode')},
    {$r.modulus=16},{$r.Remove('divisor');$r.DivisoR='b'},{$src.payload+=@('rst');$r.divisor='rst'},
    {$src.holdWhileStalled=$false},{$src.payloadMasks=@{a='b'}},{$dst.payloadChangeWhen=@{q='x'}},
    {$f.settings.fifo=@{}},{$f.settings.phaseVector=@{}},{$f.settings.division=$null}
)
foreach ($change in $invalid) {
    $f=New-DivisionFixture
    $r=$f.settings.division
    $src=$f.hs.domains.d.channels.src
    $dst=$f.hs.domains.d.channels.dst
    & $change
    $failed=$false
    try {$null=Read-RtlOrderedPipelineSettings $f.settings $f.hs} catch {$failed=$true}
    Assert-DivisionTest $failed "Accepted invalid mapping $change"
}
foreach ($pin in 'q','r','a','b','s','all') {
    $pins=@{s='0';a='00';b='00';q='00';r='00'}
    if ($pin -ceq 'all') {foreach ($name in 'q','r','a','b') {$pins[$name]='0'*65}} else {$pins[$pin]='000'}
    $failed=$false
    try {$null=Read-RtlDivisionWindow $cfg @{rows=@(@{pins=$pins})} $pipe} catch {$failed=$true}
    Assert-DivisionTest $failed "Accepted invalid width $pin"
}
'PASS Rejects ambiguous pin roles, unsupported widths and incompatible decoding policies'
