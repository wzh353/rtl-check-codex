# A registered reflected-Gray unit counter, asynchronously cleared to zero.
# A sampled destination pointer need not be adjacent to the previous sample.
function Assert-RtlGrayCrossings($Rules,$Edges,[string[]]$Signals) {
    if ($Rules -isnot [array] -or !$Rules.Count) { throw 'grayCrossings requires a non-empty array.' }
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $keys = 'id','sourceLocation','destinationLocation','request','blocked','pointer','stages','reset','sourceEdges','destinationEdges'
    foreach ($rule in $Rules) {
        if ($rule -isnot [Collections.IDictionary] -or @($rule.psbase.Keys | Where-Object { $_ -cnotin $keys }).Count -or
            $rule['id'] -isnot [string] -or $rule.id -cnotmatch '\A[A-Za-z_][A-Za-z0-9_-]*\z' -or !$names.Add($rule.id)) {
            throw 'grayCrossings requires unique IDs and supported fields.'
        }
        foreach ($key in 'sourceLocation','destinationLocation') {
            if ($rule[$key] -isnot [string] -or $rule[$key] -cnotin $Edges.psbase.Keys) {
                throw "grayCrossings.$key must name a check with vcdSampleEdge."
            }
        }
        foreach ($key in 'sourceEdges','destinationEdges') {
            if ($rule.Contains($key) -and (($rule[$key] -isnot [int] -and $rule[$key] -isnot [long]) -or
                $rule[$key] -lt 1 -or $rule[$key] -gt [int]::MaxValue)) { throw "grayCrossings.$key must be a positive integer." }
        }
        Assert-RtlHandshakeLevel $rule['reset'] $Signals 'grayCrossings.reset'
        if ($rule['stages'] -isnot [array] -or $rule.stages.Count -lt 2) {
            throw 'grayCrossings.stages must name at least two ordered synchronizer stages.'
        }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $pins = @($Edges[$rule.sourceLocation].signal,$Edges[$rule.destinationLocation].signal,$rule.reset.signal,
            $rule['request'],$rule['blocked'],$rule['pointer']) + $rule.stages
        foreach ($pin in $pins) {
            if ($pin -isnot [string] -or $pin -cnotin $Signals -or !$seen.Add($pin)) {
                throw 'grayCrossings requires distinct selected clocks, reset, request, blocked, pointer and stage pins.'
            }
        }
    }
}

function New-RtlGrayWindow($Rule,$Edges,$Trace,$Vcd) {
    $a = New-RtlClockSampleWindow @{location=$Rule.sourceLocation} $Edges[$Rule.sourceLocation] $Trace $Vcd 'Gray source'
    $b = New-RtlClockSampleWindow @{location=$Rule.destinationLocation} $Edges[$Rule.destinationLocation] $Trace $Vcd 'Gray destination'
    if ($a.clock -ceq $b.clock) { throw 'Gray clocks share a VCD identifier.' }
    $all = @($Rule.pointer) + $Rule.stages
    $width = $Vcd.variables[$Rule.pointer].width
    $tracked = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $dataIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($pin in @($a.edge.signal,$b.edge.signal,$Rule.request,$Rule.blocked,$Rule.reset.signal) + $all) {
        $var = $Vcd.variables[$pin]
        $data = $pin -cin $all
        if (($data -and $var.width -ne $width) -or (!$data -and $var.width -ne 1)) {
            throw "Gray $($Rule.id) requires scalar controls and equal pointer and stage widths. Check '$pin'."
        }
        $ids = if ($var['bitIds']) { $var.bitIds } else { $var.id }
        foreach ($id in $ids) {
            if (!$tracked.Add($id)) { throw "Gray $($Rule.id) has aliased VCD signals at '$pin'." }
            if ($data) { $null = $dataIds.Add($id) }
        }
    }
    $summary = [ordered]@{id=$Rule.id;status='inconclusive';sourceEdges=0;destinationEdges=0;coincidentEdges=0
        accepted=0;blocked=0;wraps=0;resets=0;resetsBetweenEdges=0;skippedSamples=0;multiBitSamples=0
        mismatchTicks=0;unknownTicks=0}
    return @{rule=$Rule;source=$a;destination=$b;first=[Math]::Min($a.first,$b.first);last=[Math]::Max($a.last,$b.last)
        variables=$Vcd.variables;pins=$all;width=$width;dataIds=$dataIds;resetId=$Vcd.variables[$Rule.reset.signal].id
        events=[Collections.Generic.List[object]]::new();summary=$summary;position=$null;sampled=$null;inReset=$false
        epoch=0;lastCapture=$null;clean=$false;observedDelivery=$false
        captureTicks=[object[]]::new($Rule.stages.Count);positions=[object[]]::new($Rule.stages.Count)}
}

function Get-RtlGrayCode([long]$Position,[int]$Width) {
    # Mask the binary position before reflecting it, including on wrap.
    if ($Width -lt 63) { $Position = $Position -band ((1L -shl $Width)-1L) }
    return [Convert]::ToString(($Position -bxor ($Position -shr 1)),2).PadLeft($Width,'0')
}

# Read adjacent reflected Gray words from MSB to LSB. An increment leaves
# the binary prefix equal, flips one 0 to 1, then all lower ones to zeros.
# The wrap case enters the all-ones tail immediately. X/Z take either value.
function Test-RtlGraySuccessorPossible([string]$Before,[string]$After) {
    if (!$Before.Length -or $Before.Length -ne $After.Length) { return $false }
    $equal0=$true
    $equal1=$pivot=$tail=$false
    for ($i=0; $i -lt $Before.Length; $i++) {
        $a=$Before[$i]
        $b=$After[$i]
        $bothZero=$a -cne '1' -and $b -cne '1'
        $bothOne=$a -cne '0' -and $b -cne '0'
        $rise=$a -cne '1' -and $b -cne '0'
        $fall=$a -cne '0' -and $b -cne '1'
        $tail=($pivot -and $bothOne) -or ($tail -and $bothZero) -or (!$i -and $fall)
        $pivot=($equal0 -and $rise) -or ($equal1 -and $fall)
        $new0=($equal0 -and $bothZero) -or ($equal1 -and $bothOne)
        $equal1=($equal1 -and $bothZero) -or ($equal0 -and $bothOne)
        $equal0=$new0
    }
    return ($pivot -or $tail)
}

function Get-RtlNextGrayWord([string]$Bits) {
    if ($Bits -cmatch '[XZ]') { return 'X' * $Bits.Length }
    $word = $Bits.ToCharArray()
    # Even parity toggles bit zero. Otherwise toggle the bit immediately
    # above the lowest one, or the MSB itself to wrap the reflected code.
    $flip = if (($Bits.Replace('0','').Length % 2) -eq 0) { $Bits.Length-1 }
        else { [Math]::Max(0, $Bits.LastIndexOf('1')-1) }
    $word[$flip] = if ($word[$flip] -ceq '1') { '0' } else { '1' }
    return (-join $word)
}

# A lost absolute position still permits a local exclusion test. An unknown
# shared reset may clear every stage or none, never an arbitrary subset.
function Get-RtlGrayAlternatives($BeforePins,$AfterPins,$Src,$Dst,$Request,$Blocked,[bool]$UnknownReset) {
    $options = [Collections.Generic.List[object]]::new()
    if ($UnknownReset) {
        $options.Add(@{kind='clear';values=@(('0' * $BeforePins[0].Length)) * $BeforePins.Count})
    }
    $normal = $BeforePins.ToArray()
    $old = $BeforePins[0]
    if ($Dst) {
        for ($j=1; $j -lt $normal.Count; $j++) { $normal[$j] = $BeforePins[$j-1] }
        if ($old -cmatch '[XZ]') {
            # Both the source update and the first stage read the same old word.
            $combined=$old.ToCharArray()
            for ($j=0; $j -lt $combined.Length; $j++) {
                if ($combined[$j] -cin 'X','Z') { $combined[$j]=$AfterPins[1][$j] }
            }
            $old=-join $combined
            $normal[0]=$old
        }
    }
    if (!$Src -or $Request -cne '1' -or $Blocked -cne '0') {
        $options.Add(@{kind='hold';values=$normal.Clone()})
    }
    if ($Src -and $Request -cne '0' -and $Blocked -cne '1') {
        $normal[0] = Get-RtlNextGrayWord $old
        $options.Add(@{kind='advance';values=$normal})
    }
    foreach ($option in $options) {
        $option.possible = $true
        if ($option.kind -ceq 'advance' -and !(Test-RtlGraySuccessorPossible $old $AfterPins[0])) {
            $option.possible=$false
            continue
        }
        for ($j=0; $j -lt $normal.Count; $j++) {
            if (Test-RtlKnownHoldChange $option.values[$j] $AfterPins[$j]) { $option.possible = $false; break }
        }
    }
    return $options.ToArray()
}

function Test-RtlGrayEdge($Clock,[decimal]$Tick,$Values,$Before,$Multiple) {
    if (!$Before.ContainsKey($Clock.clock)) { return $false }
    $levels = $Before[$Clock.clock] + $Values[$Clock.clock]
    if ($Multiple.Contains($Clock.clock) -or $levels -cnotin '01','10') { throw "Ambiguous $($Clock.kind) clock at tick $Tick." }
    if (($levels -ceq '01') -ne ($Clock.edge.edge -ceq 'posedge')) { return $false }
    if (!$Clock.samples.ContainsKey($Tick)) { throw "Missing $($Clock.kind) assertion at tick $Tick." }
    return $true
}

function Add-RtlGrayTick($Window,[decimal]$Tick,$Values,$Before,$Multiple) {
    if ($Tick -lt $Window.first -or $Tick -gt $Window.last) { return }
    $src = Test-RtlGrayEdge $Window.source $Tick $Values $Before $Multiple
    $dst = Test-RtlGrayEdge $Window.destination $Tick $Values $Before $Multiple
    $changed = $Before.ContainsKey($Window.resetId)
    if (!$src -and !$dst -and !$changed -and !$Window.dataIds.Overlaps($Before.Keys)) { return }
    $rule = $Window.rule
    $stats = $Window.summary
    if ($src) { $stats.sourceEdges++ }
    if ($dst) { $stats.destinationEdges++ }
    if ($src -and $dst) { $stats.coincidentEdges++ }
    if ($Multiple.Contains($Window.resetId) -or ($changed -and ($src -or $dst))) {
        throw "Ambiguous Gray reset transition at tick $Tick. Separate reset changes from clock edges."
    }
    $level = $Values[$Window.resetId]
    $reset = $level -ceq [string]$rule.reset.active
    $beforePins = [Collections.Generic.List[string]]::new()
    $afterPins = [Collections.Generic.List[string]]::new()
    foreach ($pin in $Window.pins) {
        $var = $Window.variables[$pin]
        $pre = Get-RtlVcdSignalBits $var $Values $Before $Multiple "Gray '$pin' at $Tick"
        $post = Get-RtlVcdSignalBits $var $Values $null $null "Gray '$pin' at $Tick"
        if (!$pre -or !$post -or $pre.Length -ne $Window.width -or $post.Length -ne $Window.width) {
            throw "Missing Gray pointer bits for '$pin' at tick $Tick."
        }
        $beforePins.Add($pre)
        $afterPins.Add($post)
    }
    $issues = [Collections.Generic.List[string]]::new()
    $unknown = [Collections.Generic.List[string]]::new()
    $advance = $null
    $sample = $null
    $distance = $null
    $bitsChanged = $null
    $priorCapture = $Window.lastCapture
    $clean = $Window.clean
    $request = $null
    $blocked = $null
    if ($src -and !$reset) {
        $request = Get-RtlVcdSignalBits $Window.variables[$rule.request] $Values $Before $Multiple 'Gray request'
        $blocked = Get-RtlVcdSignalBits $Window.variables[$rule.blocked] $Values $Before $Multiple 'Gray block flag'
    }
    $expected = $beforePins.ToArray()
    if ($reset) {
        if (!$Window.inReset) {
            $Window.epoch++
            $stats.resets++
            if ($changed -and !$src -and !$dst) { $stats.resetsBetweenEdges++ }
        }
        $Window.position = 0L
        $Window.sampled = 0L
        $Window.lastCapture = $null
        $Window.clean = $true
        for ($i=0; $i -lt $expected.Count; $i++) { $expected[$i] = '0' * $Window.width }
    } elseif ($level -cnotin '0','1') {
        $unknown.Add('unknown_reset')
        $Window.position = $null
        $Window.sampled = $null
        $Window.lastCapture = $null
        $Window.clean = $false
        $expected = [string[]]::new($Window.pins.Count)
    } else {
        # All RHS values come from the same pre-edge snapshot, even on coincident clocks.
        if ($dst) {
            $sample = $Window.position
            if ($null -ne $sample -and $null -ne $Window.sampled) { $distance = $sample - $Window.sampled }
            for ($i=1; $i -lt $expected.Count; $i++) { $expected[$i] = $beforePins[$i-1] }
            $Window.sampled = $sample
            $Window.lastCapture = $Tick
            if ($beforePins[0] -cnotmatch '[XZ]' -and $beforePins[1] -cnotmatch '[XZ]') {
                $bitsChanged = 0
                for ($i=0; $i -lt $Window.width; $i++) {
                    if ($beforePins[0][$i] -cne $beforePins[1][$i]) { $bitsChanged++ }
                }
            }
        }
        if ($null -eq $Window.position) {
            $unknown.Add('awaiting_reset')
        } else {
            $model = Get-RtlGrayCode $Window.position $Window.width
            if (Test-RtlKnownHoldChange $model $beforePins[0]) { $issues.Add('source_before') }
            elseif ($beforePins[0] -cmatch '[XZ]') { $unknown.Add('unknown_source') }
        }
        if ($src) {
            if ($request -ceq '0' -or $blocked -ceq '1') {
                $advance = $false
                if ($request -ceq '1') { $stats.blocked++ }
            } elseif ($request -ceq '1' -and $blocked -ceq '0') {
                $advance = $true
                $stats.accepted++
                if ($null -ne $Window.position) { $Window.position++ }
            } else {
                $unknown.Add('unknown_acceptance')
                $Window.position = $null
            }
        }
        if ($null -ne $Window.position) {
            $expected[0] = Get-RtlGrayCode $Window.position $Window.width
            if ($advance -and $expected[0] -cnotmatch '1') { $stats.wraps++ }
        } elseif ($src -and $advance -ne $false) { $expected[0] = $null }
    }
    $Window.inReset = $reset
    $alternatives = @()
    if ($null -eq $Window.position) {
        $alternatives = @(Get-RtlGrayAlternatives $beforePins $afterPins $src $dst $request $blocked ($level -cnotin '0','1'))
        if ($alternatives.possible -notcontains $true) { $issues.Add('impossible_update') }
        if ($alternatives.Count -eq 1) { $expected = $alternatives[0].values }
    }
    # Carry the original receiving edge through the stages. Equal Gray words can
    # come from different captures, including after a full counter wrap.
    if ($reset -or $level -cnotin '0','1') {
        $Window.captureTicks = [object[]]::new($rule.stages.Count)
        $Window.positions = [object[]]::new($rule.stages.Count)
    } elseif ($dst) {
        for ($j=$rule.stages.Count-1; $j -gt 0; $j--) {
            $Window.captureTicks[$j] = $Window.captureTicks[$j-1]
            $Window.positions[$j] = $Window.positions[$j-1]
        }
        $Window.captureTicks[0] = $Tick
        $Window.positions[0] = if ($null -ne $sample -and (Get-RtlGrayCode $sample $Window.width) -ceq $beforePins[0]) { $sample }
    }
    for ($i=0; $i -lt $expected.Count; $i++) {
        if (!$expected[$i]) { continue }
        $name = $Window.pins[$i]
        if ($i -and ($expected[$i] -cne $afterPins[$i] -or $afterPins[$i] -cmatch '[XZ]')) {
            $Window.captureTicks[$i-1] = $null
            $Window.positions[$i-1] = $null
        }
        if (Test-RtlKnownHoldChange $expected[$i] $afterPins[$i]) { $issues.Add("value_mismatch/$name") }
        elseif ($expected[$i] -cmatch '[XZ]' -or $afterPins[$i] -cmatch '[XZ]') { $unknown.Add("unknown_bits/$name") }
    }
    $status = if ($issues.Count) { $stats.mismatchTicks++; 'mismatch' }
        elseif ($unknown.Count) { $stats.unknownTicks++; 'inconclusive' } else { 'matched' }
    if ($status -cne 'matched') { $Window.clean = $false }
    if ($dst -and $Window.positions[-1] -gt 0) { $Window.observedDelivery = $true }
    $skip = $dst -and !$reset -and $clean -and $distance -gt 1 -and $status -ceq 'matched'
    if ($skip) {
        $stats.skippedSamples++
        if ($bitsChanged -gt 1) { $stats.multiBitSamples++ }
    }
    $Window.events.Add([ordered]@{tick=$Tick;epoch=$Window.epoch;sourceEdge=$src;destinationEdge=$dst;reset=$level
        request=$request;blocked=$blocked;accepted=$advance;capturePosition=$sample;previousCaptureTick=$priorCapture
        sourceSteps=$distance;changedBits=$bitsChanged;legalSkip=$skip;status=$status;reasons=@($issues.ToArray()+$unknown.ToArray())
        stageCaptureTicks=$Window.captureTicks.Clone();stagePositions=$Window.positions.Clone();alternatives=$alternatives
        before=$beforePins.ToArray();expected=$expected;after=$afterPins.ToArray()})
}

function Complete-RtlGrayWindow($Window) {
    $stats = $Window.summary
    foreach ($key in 'sourceEdges','destinationEdges') {
        if ($Window.rule.Contains($key) -and $stats[$key] -ne $Window.rule[$key]) {
            throw "Gray $($Window.rule.id) $key expected $($Window.rule[$key]) but observed $($stats[$key])."
        }
    }
    if ($stats.mismatchTicks) { $stats.status='mismatch' }
    elseif (!$stats.unknownTicks -and $stats.resets -and $Window.observedDelivery) { $stats.status='matched' }
    return [ordered]@{settings=$Window.rule;sourceClock=$Window.source.edge;destinationClock=$Window.destination.edge
        firstTick=$Window.first;lastTick=$Window.last;order=$Window.pins;width=$Window.width
        summary=$stats;events=$Window.events.ToArray()}
}

function Format-RtlGrayCrossings($Crossings,[decimal]$TickNs) {
    ''
    '### Gray 指针跨域采样'
    ''
    '源端按请求和阻塞标志推算单步计数。目的端首级取源端沿前值，后级取上一级沿前值。时钟重合时仍按旧值采样。以下诊断不改变原断言的验收结果。'
    foreach ($path in $Crossings) {
        $s = $path.summary
        ''
        "**$($s.id)** 的源端接受 $($s.accepted) 次，回绕 $($s.wraps) 次。目的端采样跨过多个源步 $($s.skippedSamples) 次，其中多位变化 $($s.multiBitSamples) 次。观测到沿间复位 $($s.resetsBetweenEdges) 次。结果 $($s.status)，不符 $($s.mismatchTicks) 个时刻，无法判定 $($s.unknownTicks) 个时刻。"
        $firstIssues = @(foreach ($kind in 'mismatch','inconclusive') {
            $path.events | Where-Object { $_.status -ceq $kind } | Select-Object -First 1
        })
        foreach ($row in ($firstIssues + @($path.events | Where-Object legalSkip | Select-Object -First 8))) {
            $time = ($row.tick*$TickNs).ToString('0.######',[Globalization.CultureInfo]::InvariantCulture)
            if ($row.legalSkip) { "- $time ns，源端经过 $($row.sourceSteps) 步，首级 $($row.before[1]) → $($row.after[1])，变化 $($row.changedBits) 位。" }
            else { "- $time ns，$($row.status)，$($row.reasons -join '、')。" }
        }
    }
    ''
    '[双域沿前值、预期与实际更新](gray-crossings.json)'
}
