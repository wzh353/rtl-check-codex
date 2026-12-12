function Assert-RtlPhaseVector($Rule, $Source, $Sink, $Reset) {
    $where='orderedPipeline.phaseVector'
    if ($Rule -isnot [Collections.IDictionary] -or $Rule.psbase.Count -ne 6 -or
        @($Rule.psbase.Keys | Where-Object {$_ -cnotin 'x','y','phase','defined','maxErrorCodes','exactOctants'}).Count -or
        $Rule.exactOctants -isnot [bool] -or ($Rule.maxErrorCodes -isnot [int] -and $Rule.maxErrorCodes -isnot [long]) -or
        $Rule.maxErrorCodes -lt 0 -or $Rule.maxErrorCodes -ge 8388608) {
        throw "$where needs x, y, phase, defined, a nonnegative integer maxErrorCodes and a Boolean exactOctants."
    }
    foreach ($ch in $Source,$Sink) {
        if (!$ch['holdWhileStalled'] -or $ch['holdCancellation'] -or $ch['payloadChangeWhen'] -or $ch['payloadMasks']) {
            throw "$where requires stable, unmasked input and output with no cancellation."
        }
    }
    $signals=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $controls=@($Reset.signal,$Source.valid,$Source.ready,$Sink.valid,$Sink.ready)
    foreach ($key in 'x','y','phase','defined') {
        $ch=if($key -cin 'x','y'){$Source}else{$Sink}
        $pin=$Rule[$key]
        if ($pin -isnot [string] -or $pin -cin $controls -or $pin -cnotin $ch['payload'] -or !$signals.Add($pin)) {
            throw "$where.$key must select a distinct payload pin on its channel."
        }
    }
}

function ConvertFrom-RtlPhaseBits([string]$Bits) {
    if ($Bits -cnotmatch '\A[01]+\z') { return }
    $value=[Convert]::ToInt32($Bits,2)
    if ($Bits[0] -ceq '1') { $value -= 1 -shl $Bits.Length }
    return $value
}

# Near a half-code even a correctly rounded double atan2 can lose the side
# of the boundary. Reduce to |z| <= sqrt(2)-1 before summing atan(z) in decimal.
function Get-RtlPhaseReference([int]$X, [int]$Y, [int]$Turn) {
    if (!$X -and !$Y) {return 0}
    $approx=[Math]::Atan2($Y,$X)*$Turn/(2*[Math]::PI)
    if ([Math]::Abs(($approx-[Math]::Floor($approx))-0.5) -gt 0.000001) {
        return [int][Math]::Round($approx,[MidpointRounding]::AwayFromZero)
    }
    $pi=3.1415926535897932384626433833d
    $a=[decimal][Math]::Abs($X)
    $b=[decimal][Math]::Abs($Y)
    $z=if ($a -ge $b) {$b/$a} else {$a/$b}
    $offset=0d
    if ($z -gt 0.4142135623730950488d) {
        $offset=$pi/4d
        $z=($z-1d)/($z+1d)
    }
    $power=$z
    $angle=$offset+$z
    for ($odd=3; $odd -le 81; $odd+=2) {
        $power=-$power*$z*$z
        $term=$power/[decimal]$odd
        if ($term -eq 0d) {break}
        $angle+=$term
    }
    if ($b -gt $a) { $angle=$pi/2d-$angle }
    if ($X -lt 0) { $angle=$pi-$angle }
    $units=$angle*$Turn/(2d*$pi)
    # Do not guess if decimal precision still cannot resolve the boundary.
    if ([Math]::Abs(($units-[Math]::Floor($units))-0.5d) -le 0.000000000000001d) {return}
    if ($Y -lt 0) {$units=-$units}
    return [int][Math]::Round($units,[MidpointRounding]::AwayFromZero)
}

# A phase word encodes one whole turn modulo 2^P. A signed subtraction
# across the negative x axis can overstate the error by a whole turn.
function Get-RtlPhaseCheck($Item, $Rule, [int]$Turn) {
    $xBits=$Item.inputPayload[$Rule.x]
    $yBits=$Item.inputPayload[$Rule.y]
    $phaseBits=$Item.outputPayload[$Rule.phase]
    $flag=$Item.outputPayload[$Rule.defined]
    $x=ConvertFrom-RtlPhaseBits $xBits
    $y=ConvertFrom-RtlPhaseBits $yBits
    $actual=ConvertFrom-RtlPhaseBits $phaseBits
    $row=[ordered]@{index=$Item.index;epoch=$Item.epoch;inputTick=$Item.inputTick;firstValidTick=$Item.firstValidTick
        transferTick=$Item.transferTick;xBits=$xBits;yBits=$yBits;x=$x;y=$y;phaseBits=$phaseBits;actualPhase=$actual
        definedBits=$flag;expectedDefined=$null;expectedPhase=$null;linearErrorCodes=$null;errorCodes=$null
        allowedCodes=$null;wrapped=$false;status='indeterminate';reason='unknown_input'}
    if ($null -ne $x -and $null -ne $y) {
        $zero=($x -eq 0 -and $y -eq 0)
        $axis=($x -eq 0 -or $y -eq 0 -or [Math]::Abs($x) -eq [Math]::Abs($y))
        $half=$Turn -shr 1
        $row.expectedDefined=[int](!$zero)
        $row.allowedCodes=if ($zero -or ($Rule.exactOctants -and $axis)) {0} else {$Rule.maxErrorCodes}
        $code=Get-RtlPhaseReference $x $y $Turn
        $row.expectedPhase=if($code -eq $half){-$half}else{$code}
        if ($null -ne $actual -and $null -ne $code) {
            $linear=$actual-$row.expectedPhase
            $row.linearErrorCodes=$linear
            $row.errorCodes=(($linear+$Turn+$half) % $Turn)-$half
            $row.wrapped=$linear -ne $row.errorCodes
        }
        if ($flag -cin '0','1' -and $flag -cne [string]$row.expectedDefined) {
            $row.status='mismatch'; $row.reason='defined_flag'
        } elseif ($null -eq $code) {
            $row.reason='ambiguous_rounding'
        } elseif ($null -ne $actual -and [Math]::Abs($row.errorCodes) -gt $row.allowedCodes) {
            $row.status='mismatch'
            $row.reason=if ($zero) {'zero_phase'} elseif ($axis -and $Rule.exactOctants) {'exact_octant'} else {'angular_error'}
        } elseif ($null -eq $actual -or $flag -cnotin '0','1') {
            $row.reason='unknown_output'
        } else {
            $row.status='matched'
            $row.reason=if ($zero) {'zero_vector'} elseif ($row.errorCodes -eq 0) {'exact'} else {'within_tolerance'}
        }
    }
    if ($Item.Contains('firstHoldViolationTick')) {
        $row.status='mismatch'; $row.reason='unstable_output'; $row.firstHoldViolationTick=$Item.firstHoldViolationTick
    }
    return $row
}

function Read-RtlPhaseVectorWindow($Rule, $Window, $Pipeline) {
    if (!$Window.rows.Count) {throw 'phaseVector needs sampled handshake edges.'}
    $pins=$Window.rows[0].pins
    $w=$pins[$Rule.x].Length
    $p=$pins[$Rule.phase].Length
    if ($w -lt 2 -or $w -gt 24 -or $pins[$Rule.y].Length -ne $w -or
        $p -lt 3 -or $p -gt 24 -or $pins[$Rule.defined].Length -ne 1 -or
        $Rule.maxErrorCodes -ge (1 -shl ($p-1))) {
        throw 'phaseVector requires equal 2..24 bit inputs, 3..24 bit phase, 1 bit defined and tolerance below half a turn.'
    }
    $turn=1 -shl $p
    $counts=$Pipeline.counts
    $summary=[ordered]@{status='inconclusive';inputWidth=$w;phaseWidth=$p;delivered=$counts.delivered;matched=0;mismatched=0
        indeterminate=0;wrapped=0;zeroVectors=0;maxAbsErrorCodes=$null;discardedOnReset=$counts.discardedOnReset
        pendingAtEnd=$counts.pendingAtEnd;gaps=$Pipeline.gaps.Count}
    $checks=@(foreach ($item in $Pipeline.samples) {
        if ($item.status -cne 'delivered') {continue}
        $row=Get-RtlPhaseCheck $item $Rule $turn
        if ($row.status -ceq 'mismatch') {$summary.mismatched++} else {$summary[$row.status]++}
        if ($row.wrapped) {$summary.wrapped++}
        if ($row.expectedDefined -eq 0) {$summary.zeroVectors++}
        if ($null -ne $row.errorCodes) {
            $magnitude=[Math]::Abs($row.errorCodes)
            if ($null -eq $summary.maxAbsErrorCodes -or $magnitude -gt $summary.maxAbsErrorCodes) {$summary.maxAbsErrorCodes=$magnitude}
        }
        $row
    })
    if ($summary.mismatched) { $summary.status='mismatch' }
    elseif ($summary.matched -and !$summary.indeterminate -and !$summary.gaps -and !$summary.pendingAtEnd) {
        $summary.status='matched'
    }
    return [ordered]@{unitsPerTurn=$turn;reference='atan2(y,x)';rounding='nearest_ties_away_from_zero'
        summary=$summary;checks=$checks}
}

function Format-RtlPhaseVector($Result) {
    $s=$Result.summary
    ''
    '### 向量相位与环形误差'
    ''
    "一圈 $($Result.unitsPerTurn) 码。按接收顺序配对，输入和实测值来自 VCD 握手沿前的引脚。参考值为 atan2(y,x) 换算成相位码后取最近整数，半码远离零。零向量要求定义位与相位均为零。"
    ''
    "诊断 $($s.status)。交付 $($s.delivered) 笔，符合 $($s.matched) 笔，失配 $($s.mismatched) 笔，数值未定 $($s.indeterminate) 笔。复位取消 $($s.discardedOnReset) 笔，未交付 $($s.pendingAtEnd) 笔，配对缺口 $($s.gaps) 个。"
    ''
    '直接差为实测减参考，环形差折回半圈以内。临近半码时使用十进制高精度复算，仍无法确定的参考记为未指定。下表最多显示 32 笔，完整记录见 ordered-pipeline.json 的 phaseVector.checks。'
    ''
    '| 样本 | x | y | 定义位 参考 / 实测 | 参考相位 | 实测相位 | 直接差 | 环形差 | 容差 | 结论 |'
    '|---|---|---|---|---|---|---|---|---|---|'
    foreach ($r in $Result.checks | Select-Object -First 32) {
        "| $($r.index) | $($r.x ?? $r.xBits) | $($r.y ?? $r.yBits) | $($r.expectedDefined ?? '未指定') / $($r.definedBits) | $($r.expectedPhase ?? '未指定') | $($r.actualPhase ?? $r.phaseBits) | $($r.linearErrorCodes ?? '未定') | $($r.errorCodes ?? '未定') | $($r.allowedCodes ?? '未定') | $($r.reason) |"
    }
}
