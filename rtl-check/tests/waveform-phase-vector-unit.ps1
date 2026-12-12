#requires -Version 7.2
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/WaveformPipeline.ps1')

function New-PhaseCase {
    $channels=@{
        src=@{valid='iv';ready='ir';payload=@('x','y');holdWhileStalled=$true}
        dst=@{valid='ov';ready='or';payload=@('phase','defined_out');holdWhileStalled=$true}
    }
    $domain=@{reset=@{signal='rst';active=1};channels=$channels}
    $rule=@{x='x';y='y';phase='phase';defined='defined_out';maxErrorCodes=1;exactOctants=$true}
    @{settings=@{domain='clk';input='src';output='dst';phaseVector=$rule};handshakes=@{domains=@{clk=$domain}}}
}
function ConvertTo-PhaseBits([int]$Number,[int]$Width) {
    [Convert]::ToString(($Number -band ((1 -shl $Width)-1)),2).PadLeft($Width,'0')
}
function New-PhaseEdge($Kind,[int]$X=0,[int]$Y=0,[int]$Value=0,[string]$Defined='1') {
    $pins=@{rst='0';iv='0';ir='1';ov='0';'or'='1';x=ConvertTo-PhaseBits $X $xyWidth
        y=ConvertTo-PhaseBits $Y $xyWidth;phase=ConvertTo-PhaseBits $Value $phaseWidth;defined_out=$Defined}
    $state=@{src='noTransfer';dst='noTransfer'}
    switch ($Kind) {
        reset { $pins.rst='1'; $state.src=$state.dst='reset' }
        take  { $pins.iv='1'; $state.src='transfer' }
        give  { $pins.ov='1'; $state.dst='transfer' }
        stall { $pins.ov='1'; $pins['or']='0' }
        gap   { $pins.iv='x'; $state.src='indeterminate' }
        default { throw "Unknown edge $Kind." }
    }
    @{pins=$pins;channels=$state}
}
function Read-PhaseCase($Case,[array]$Rows) {
    $s=Read-RtlOrderedPipelineSettings $Case.settings $Case.handshakes
    for ($i=0;$i -lt $Rows.Count;$i++) { $Rows[$i].tick=5+10*$i }
    Read-RtlOrderedPipelineWindow $s @{settings=$Case.handshakes.domains.clk;rows=$Rows}
}
function Confirm-Phase([array]$Rows,[string]$Status,[hashtable]$Counts=@{}) {
    $p=Read-PhaseCase $fixture $Rows
    $s=$p.phaseVector.summary
    $Counts.status=$Status
    foreach ($key in $Counts.Keys) {
        if ($null -eq $s[$key] -or $s[$key] -cne $Counts[$key]) {
            throw "Phase summary $key expected $($Counts[$key]), got $($s[$key])."
        }
    }
    if ($p.phaseVector.checks.Count -ne $s.delivered -or $s.matched+$s.mismatched+$s.indeterminate -ne $s.delivered) {
        throw 'Phase counts did not reconcile with delivered checks.'
    }
    return $p
}

# Fixed signed values calculated independently. Columns are x, y, ideal,
# actual, actual-minus-ideal modulo one turn, defined, matched, wrapped.
$fixture=New-PhaseCase
$xyWidth=$phaseWidth=12
$vectors=@(
    @(-2048,1,-2048,2047,-1,1,1,1), @(-1303,1,2047,-2048,1,1,1,1),
    @(-1304,1,-2048,2046,-2,1,0,1), @(-1303,1,2047,-2047,2,1,0,1),
    @(-1,0,-2048,0,-2048,1,0,1), @(1,0,0,-2048,-2048,1,0,0),
    @(2,1,302,303,1,1,1,0), @(-2,-1,-1746,-1748,-2,1,0,0),
    @(0,1,1024,1024,0,1,1,0), @(-1,0,-2048,2047,-1,1,0,1),
    @(1,-1,-512,-511,1,1,0,0), @(-2048,-2048,-1536,-1536,0,1,1,0),
    @(0,0,0,0,0,0,1,0), @(0,0,0,1,1,0,0,0), @(0,0,0,0,0,1,0,0), @(1,0,0,0,0,0,0,0)
)
foreach ($v in $vectors) {
    $x,$y,$ideal,$actual,$errorCode,$defined,$matched,$wrapped=$v
    $status=if ($matched) {'matched'} else {'mismatch'}
    $rows=@((New-PhaseEdge reset),(New-PhaseEdge take $x $y),(New-PhaseEdge give 0 0 $actual $defined))
    $p=Confirm-Phase $rows $status @{delivered=1;matched=$matched;mismatched=(1-$matched);indeterminate=0
        wrapped=$wrapped;maxAbsErrorCodes=[Math]::Abs($errorCode);zeroVectors=[int]($x -eq 0 -and $y -eq 0)}
    $c=$p.phaseVector.checks[0]
    if ($c.index -ne 1 -or $c.status -cne $status -or $c.x -ne $x -or $c.y -ne $y -or
        $c.expectedPhase -ne $ideal -or $c.actualPhase -ne $actual -or $c.errorCodes -ne $errorCode -or
        $c.wrapped -ne [bool]$wrapped -or (!$matched -and !$c.reason)) { throw "Wrong phase check for $v." }
}

$fixture.settings.phaseVector.exactOctants=$false
$null=Confirm-Phase @((New-PhaseEdge reset),(New-PhaseEdge take 1 -1),(New-PhaseEdge give 0 0 -511)) matched
$null=Confirm-Phase @((New-PhaseEdge reset),(New-PhaseEdge take),(New-PhaseEdge give 0 0 1 0)) mismatch
$fixture.settings.phaseVector.maxErrorCodes=0
$null=Confirm-Phase @((New-PhaseEdge reset),(New-PhaseEdge take 2 1),(New-PhaseEdge give 0 0 303)) mismatch
$fixture=New-PhaseCase
foreach ($v in @(@(2,3,-2,-2,-3),@(8,8,2,-1,-19),@(24,24,-8388608,0,-8388608))) {
    $xyWidth,$phaseWidth,$x,$y,$value=$v
    $null=Confirm-Phase @((New-PhaseEdge reset),(New-PhaseEdge take $x $y),(New-PhaseEdge give 0 0 $value)) matched @{maxAbsErrorCodes=0}
}

# Independent decimal atan2 results. The first case lies 7.5e-10 below
# 8388525.5, despite the double-precision expression landing on the cut.
foreach ($v in @(@(24,-7800153,241,8388525),@(24,-7800153,-241,-8388525),
    @(24,7800153,241,83),@(24,7800153,-241,-83),@(24,622,3449325,4193822),
    @(24,622,-3449325,-4193822),@(12,3317796,710363,137))) {
    $xyWidth=24
    $phaseWidth,$x,$y,$ideal=$v
    foreach ($delta in -2,-1,1,2) {
        $outcome=if ([math]::Abs($delta) -eq 1) {'matched'} else {'mismatch'}
        $p=Confirm-Phase @((New-PhaseEdge reset),(New-PhaseEdge take $x $y),
            (New-PhaseEdge give 0 0 ($ideal+$delta))) $outcome
        $record=$p.phaseVector.checks[0]
        if ($record.expectedPhase -ne $ideal -or $record.errorCodes -ne $delta) {
            throw "Incorrect side of half-code for $v and delta $delta."
        }
    }
}
Write-Host 'PASS Resolves sub-nanocode offsets on both sides of signed 24-bit rounding boundaries'

$xyWidth=$phaseWidth=8
$r=New-PhaseEdge reset
$a=New-PhaseEdge take 2 -1
$b=New-PhaseEdge give 0 0 -19
$seamIn=New-PhaseEdge take -128 1
$seamOut=New-PhaseEdge give 0 0 127
$p=Confirm-Phase @($r,$a,$seamIn,$b,$seamOut) matched @{delivered=2;matched=2;wrapped=1;maxAbsErrorCodes=1}
$last=$p.phaseVector.checks[1]
if ($last.expectedPhase -ne -128 -or $last.linearErrorCodes -ne 255 -or $last.errorCodes -ne -1) {
    throw 'Expected signed 8-bit wrap and FIFO pairing.'
}
$null=Confirm-Phase @($r,$a,$seamIn,$seamOut,$b) mismatch @{mismatched=2;matched=0}
$stall=New-PhaseEdge stall 0 0 -19
$p=Confirm-Phase @($r,$a,$stall,$b) matched @{delivered=1}
if ($p.samples[0].stalledCycles -ne 1) {throw 'Stall was not observed.'}
$changed=New-PhaseEdge give 0 0 -18
$changed.holds=@{dst=@{status='violation'}}
$p=Confirm-Phase @($r,$a,$stall,$changed) mismatch @{mismatched=1}
if ($p.samples[0].firstHoldViolationTick -ne 35 -or $p.phaseVector.checks[0].reason -cne 'unstable_output') {
    throw 'A numerically acceptable phase cannot override a hold violation.'
}
$p=Confirm-Phase @($r,(New-PhaseEdge take 1 0),(New-PhaseEdge reset),$a,$b) matched @{discardedOnReset=1;delivered=1}
if ($p.phaseVector.checks[0].index -ne 2) {throw 'Wrong sample survived reset.'}
$null=Confirm-Phase @($r,$a,$b,(New-PhaseEdge take 1 0)) inconclusive @{pendingAtEnd=1;matched=1}
$null=Confirm-Phase @($r) inconclusive @{delivered=0}
$null=Confirm-Phase @($r,$a,(New-PhaseEdge gap),(New-PhaseEdge reset),(New-PhaseEdge take 2 -1),$b) inconclusive @{matched=1}
$null=Confirm-Phase @($r,$b) inconclusive @{delivered=0}
foreach ($field in 'x','y','phase','defined_out') {
    foreach ($unknown in 'X','Z') {
        $rows=@($r,(New-PhaseEdge take 2 -1),(New-PhaseEdge give 0 0 -19))
        $pins=$rows[1+[int]($field -cin 'phase','defined_out')].pins
        $pins[$field]=$unknown+$pins[$field].Substring(1)
        $p=Confirm-Phase $rows inconclusive @{indeterminate=1;delivered=1}
        if ($p.phaseVector.checks[0].status -cne 'indeterminate') {throw "Unknown $field was coerced."}
    }
}

$bad=[ordered]@{
    missing={ $rule.Remove('defined') }; extra={ $rule.extra=1 }; repeated={ $rule.y='x' }
    wrongInput={ $rule.x='phase' }; wrongOutput={ $rule.defined='x' }; typo={ $rule.y='Y' }
    duplicateOutput={ $rule.defined='phase' }; noHold={ $ch.src.holdWhileStalled=$false }
    masked={ $ch.dst.payloadMasks=@{phase='mask'} }; cancel={ $ch.src.holdCancellation=@{signal='cancel'} }
    changing={ $ch.src.payloadChangeWhen=@{signal='go'} }; octants={ $rule.exactOctants=1 }
    negative={ $rule.maxErrorCodes=-1 }; fractional={ $rule.maxErrorCodes=0.5 }; string={ $rule.maxErrorCodes='1' }
    fifo={ $case.settings.fifo=@{depth=2;fields=@(@{input='x';output='phase'},@{input='y';output='defined_out'})} }
    halfTurn={ $rule.maxErrorCodes=128 }; unequal={ $pins.x='00' }; shortXY={ $pins.x=$pins.y='0' }
    wideXY={ $pins.x=$pins.y='0'*25 }; shortPhase={ $pins.phase='00' }; widePhase={ $pins.phase='0'*25 }
    wideFlag={ $pins.defined_out='00' }; control={ $ch.src.payload+=@('iv'); $rule.x='iv' }
    resetPin={ $ch.dst.payload+=@('rst'); $rule.defined='rst' }; noOutputHold={ $ch.dst.holdWhileStalled=$false }
}
foreach ($entry in $bad.GetEnumerator()) {
    $case=New-PhaseCase
    $rule=$case.settings.phaseVector
    $ch=$case.handshakes.domains.clk.channels
    $first=New-PhaseEdge reset
    $pins=$first.pins
    & $entry.Value
    try { $null=Read-PhaseCase $case @($first,$a,$b) }
    catch { if ($_.Exception.Message -notmatch 'phase|orderedPipeline') {throw}; continue }
    throw "Accepted bad phase configuration $($entry.Key)."
}
Write-Host "PASS Phase-vector signed circular arithmetic, X/Z, ordering, reset, stalls, and $($bad.Count) rejected configurations."
