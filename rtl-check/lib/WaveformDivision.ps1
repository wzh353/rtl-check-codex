function Assert-RtlDivision($Rule,$Source,$Sink,$Reset) {
    $inputRoles='signedMode','dividend','divisor'
    $roles=$inputRoles+@('quotient','remainder')
    if ($Rule -isnot [Collections.IDictionary] -or $Rule.psbase.Count -ne $roles.Count -or
        @($Rule.psbase.Keys | Where-Object {$_ -cnotin $roles}).Count) {
        throw 'orderedPipeline.division requires signedMode, dividend, divisor, quotient and remainder.'
    }
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $controls=@($Reset.signal,$Source.ready,$Source.valid,$Sink.ready,$Sink.valid)
    foreach ($key in $roles) {
        $ch=if ($key -cin $inputRoles) {$Source} else {$Sink}
        $pin=$Rule[$key]
        if ($pin -isnot [string] -or $pin -cin $controls -or $pin -cnotin $ch.payload -or !$seen.Add($pin)) {
            throw "orderedPipeline.division.$key must be a distinct payload pin on its channel."
        }
        if (!$ch['holdWhileStalled'] -or $ch['payloadChangeWhen'] -or $ch['payloadMasks'] -or $ch['holdCancellation']) {
            throw 'orderedPipeline.division requires stable unmasked payloads without hold cancellation.'
        }
    }
}

function ConvertFrom-RtlDivisionBits([string]$Bits,[bool]$Signed,[bigint]$Modulus) {
    if ($Bits -cnotmatch '\A[01]+\z') {return}
    $value=[bigint][Convert]::ToUInt64($Bits,2)
    if ($Signed -and $Bits[0] -ceq '1') {$value-=$Modulus}
    return $value
}

function Get-RtlDivisionCheck($Item,$Rule,[bigint]$Modulus) {
    # Preserve exact values in JSON even when the reader uses JavaScript numbers.
    $row=[ordered]@{index=$Item.index;epoch=$Item.epoch;inputTick=$Item.inputTick;firstValidTick=$Item.firstValidTick
        transferTick=$Item.transferTick;signedMode=$Item.inputPayload[$Rule.signedMode]
        dividendBits=$Item.inputPayload[$Rule.dividend];divisorBits=$Item.inputPayload[$Rule.divisor]
        quotientBits=$Item.outputPayload[$Rule.quotient];remainderBits=$Item.outputPayload[$Rule.remainder]
        dividend=$null;divisor=$null;expectedQuotient=$null;expectedRemainder=$null;actualQuotient=$null;actualRemainder=$null
        operation=$null;reconstructed=$null;identity=$null;identityModuloWidth=$null;remainderInRange=$null;remainderSignOk=$null
        status='indeterminate';reason='unknown_mode'}
    if ($row.signedMode -cin '0','1') {
        $signed=$row.signedMode -ceq '1'
        $a=ConvertFrom-RtlDivisionBits $row.dividendBits $signed $Modulus
        $b=ConvertFrom-RtlDivisionBits $row.divisorBits $signed $Modulus
        $q=ConvertFrom-RtlDivisionBits $row.quotientBits $signed $Modulus
        $r=ConvertFrom-RtlDivisionBits $row.remainderBits $signed $Modulus
        $culture=[Globalization.CultureInfo]::InvariantCulture
        $row.dividend=${a}?.ToString($culture)
        $row.divisor=${b}?.ToString($culture)
        $row.actualQuotient=${q}?.ToString($culture)
        $row.actualRemainder=${r}?.ToString($culture)
        $row.reason='unknown_operands'
        if ($null -ne $a -and $null -ne $b) {
            [bigint]$er=0
            if ($b.IsZero) {
                $row.operation='divide_by_zero'
                $eq=if ($signed) { [bigint]::MinusOne } else { $Modulus-[bigint]::One }
                $er=$a
            } elseif ($signed -and $a -eq -($Modulus -shr 1) -and $b -eq -1) {
                $row.operation='signed_overflow'
                $eq=$a
            } else {
                $row.operation='normal'
                $eq=[bigint]::DivRem($a,$b,[ref]$er)
                if ($null -ne $r) {
                    $row.remainderInRange=[bigint]::Abs($r) -lt [bigint]::Abs($b)
                    $row.remainderSignOk=$r.IsZero -or $r.Sign -eq $a.Sign
                }
                if ($null -ne $q -and $null -ne $r) {
                    $sum=$b*$q+$r
                    $row.reconstructed=$sum.ToString($culture)
                    $row.identity=($sum -eq $a)
                    $row.identityModuloWidth=(($sum-$a) % $Modulus).IsZero
                }
            }
            $row.expectedQuotient=$eq.ToString($culture)
            $row.expectedRemainder=$er.ToString($culture)
            $badQ=$null -ne $q -and $q -ne $eq
            $badR=$null -ne $r -and $r -ne $er
            if ($badQ -or $badR) {
                $row.status='mismatch'
                $row.reason=if ($badQ -and $badR) {'quotient_and_remainder'} elseif ($badQ) {'quotient'} else {'remainder'}
            } elseif ($null -eq $q -or $null -eq $r) {
                $row.reason='unknown_result'
            } else {
                $row.status='matched'
                $row.reason='exact'
            }
        }
    }
    if ($Item.Contains('firstHoldViolationTick')) {
        $row.firstHoldViolationTick=$Item.firstHoldViolationTick
        $row.status='mismatch'
        $row.reason='unstable_output'
    }
    return $row
}

function Read-RtlDivisionWindow($Settings,$Window,$Pipeline) {
    if (!$Window.rows.Count) {throw 'division needs sampled handshake edges.'}
    $rule=$Settings.division
    $pins=$Window.rows[0].pins
    $w=$pins[$rule.dividend].Length
    if ($w -lt 2 -or $w -gt 64 -or $pins[$rule.signedMode].Length -ne 1 -or $pins[$rule.divisor].Length -ne $w -or
        $pins[$rule.quotient].Length -ne $w -or $pins[$rule.remainder].Length -ne $w) {
        throw 'division requires a one-bit signedMode and equal 2..64 bit operands and results.'
    }
    $modulus=[bigint]::One -shl $w
    $counts=$Pipeline.counts
    $s=[ordered]@{status='inconclusive';width=$w;delivered=$counts.delivered;matched=0;mismatched=0;indeterminate=0
        divideByZero=0;signedOverflow=0;truncatedIdentityOnly=0;holdViolations=0;holdIndeterminate=0
        discardedOnReset=$counts.discardedOnReset;pendingAtEnd=$counts.pendingAtEnd;gaps=$Pipeline.gaps.Count}
    # Include hold evidence from both channels, even for inputs later cancelled by reset.
    if ($Window['holds']) {
        foreach ($channel in $Settings.input,$Settings.output) {
            $s.holdViolations+=$Window.holds[$channel].violations
            $s.holdIndeterminate+=$Window.holds[$channel].indeterminate
        }
    }
    $checks=@(foreach ($item in $Pipeline.samples) {
        if ($item.status -cne 'delivered') {continue}
        $row=Get-RtlDivisionCheck $item $rule $modulus
        if ($row.status -ceq 'mismatch') {$s.mismatched++} else {$s[$row.status]++}
        if ($row.operation -ceq 'divide_by_zero') {$s.divideByZero++}
        if ($row.operation -ceq 'signed_overflow') {$s.signedOverflow++}
        if ($row.identityModuloWidth -and !$row.identity) {$s.truncatedIdentityOnly++}
        $row
    })
    if ($s.mismatched -or $s.holdViolations) {$s.status='mismatch'}
    elseif ($s.matched -and !$s.indeterminate -and !$s.gaps -and !$s.pendingAtEnd -and !$s.holdIndeterminate) {$s.status='matched'}
    [ordered]@{reference='riscv_div_rem';rounding='toward_zero';summary=$s;checks=$checks}
}

function Format-RtlDivision($Result) {
    $s=$Result.summary
    ''
    '### 整数除法与余数'
    ''
    "按接收沿前的有符号模式、被除数和除数配对交付沿前的商与余数。实测位串来自 VCD。参考模型按 $($s.width) 位 DIV/REM 语义向零截断。除零时商为全 1、余数为被除数，最小负数除以 −1 时商保持原值、余数为 0。"
    ''
    "诊断 $($s.status)。交付 $($s.delivered) 笔，符合 $($s.matched) 笔，失配 $($s.mismatched) 笔，数值未定 $($s.indeterminate) 笔。除零 $($s.divideByZero) 笔，溢出 $($s.signedOverflow) 笔。仅截短乘加后等式成立 $($s.truncatedIdentityOnly) 笔。保持违规 $($s.holdViolations) 次，保持未定 $($s.holdIndeterminate) 次。"
    ''
    '普通除法用全精度计算除数 × 实测商 + 实测余数，并核对余数范围和符号。异常分支单独比较。以下最多列出 32 笔，完整位串与诊断见 ordered-pipeline.json 的 division.checks。'
    ''
    '| 样本 | 模式 | 被除数 | 除数 | 商 参考 / 实测 | 余数 参考 / 实测 | 全精度重构 | 分支 | 结论 |'
    '|---|---|---|---|---|---|---|---|---|'
    foreach ($r in $Result.checks | Select-Object -First 32) {
        $mode=switch ($r.signedMode) {'1' {'有符号'} '0' {'无符号'} default {$r.signedMode}}
        "| $($r.index) | $mode | $($r.dividend ?? $r.dividendBits) | $($r.divisor ?? $r.divisorBits) | $($r.expectedQuotient ?? '未指定') / $($r.actualQuotient ?? $r.quotientBits) | $($r.expectedRemainder ?? '未指定') / $($r.actualRemainder ?? $r.remainderBits) | $($r.reconstructed ?? '—') | $($r.operation ?? '未定') | $($r.reason) |"
    }
}
