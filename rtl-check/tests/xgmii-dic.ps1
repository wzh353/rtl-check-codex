#requires -Version 7.2
param([string]$ModelSimBin,[string]$QuartusMap,[string]$Yowasp,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'xgmii-dic'
$manifestPath = Join-Path $examples 'xgmii-dic.json'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('xgmii-dic-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Write-Data([string]$Path,$Value) { [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 18)) }
function Copy-Fixture([string]$Name) {
    $copy = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $copy -Recurse
    return $copy
}
function Run-Check([string]$Config,[string]$Name,[int]$ExpectedExit=0) {
    $raw = & pwsh -NoProfile -File $cli check -Config $Config -OutDir (Join-Path $root $Name) -TimeoutSeconds 120 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $status = if ($ExpectedExit -eq 0) { 'passed' } else { 'failed' }
    if ($code -ne $ExpectedExit -or $result.status -cne $status) {
        throw "$Name got exit $code and status $($result.status). $($result.error) $($result.initial.diagnostic) $($result.runDirectory)"
    }
    return $result
}
function Pin($Sample,[string]$Name) { $Sample.pins["xgmii_dic_tb.$Name"] }
function Assert-ControlOctet($Sample,[int]$Lane,[string]$Bits) {
    $control = Pin $Sample 'm_txc'
    $data = Pin $Sample 'm_txd'
    if ($control[7-$Lane] -cne '1' -or $data.Substring(8*(7-$Lane),8) -cne $Bits) {
        throw "Expected control octet $Bits on lane $Lane at tick $($Sample.tick)."
    }
}

function Assert-WireTrain($Run,[string]$Timescale,[string]$DetailsName) {
    $wave = $Run.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.timescale -cne $Timescale -or $wave.sampleCount -ne 86 -or
        $wave.vcdValueChecks -ne 602 -or $wave.vcdEdgeChecks -ne 86 -or $wave.randomSeeds.status -cne 'not_used' -or
        $Run.validation.passedCount -ne 3) { throw "Incomplete TX waveform. $($wave.diagnostic) $($Run.runDirectory)" }
    $samples = Read-Data $wave.handshakeLedgerPath
    $frames = Read-Data $wave.xgmiiLedgerPath
    $reported = $frames.interpacketGaps.intervals
    if ($wave.xgmiiGapCounts.measured -ne 6 -or $wave.xgmiiGapCounts.nonIdle -ne 0 -or
        $wave.xgmiiGapCounts.unavailable -ne 0 -or $reported.Count -ne 6) {
        throw 'The reusable gap decoder did not report six complete Idle intervals.'
    }
    $vcdHash = (Get-FileHash -LiteralPath $wave.vcdPath).Hash
    foreach ($ledger in $samples,$frames) {
        if ($ledger.timescale -cne $Timescale -or $ledger.vcdSha256 -cne $vcdHash -or
            $ledger.rtlSha256 -cne $wave.rtlSha256 -or $ledger.testInputSha256 -cne $wave.testInputSha256) {
            throw 'The XGMII evidence digests differ from the accepted waveform.'
        }
    }
    if ($samples.samples.Count -ne 86 -or $samples.counts.descriptors.transfers -ne 7 -or
        $samples.holds.descriptors.held -ne 39 -or $samples.holds.descriptors.violations -ne 0 -or
        $frames.frames.Count -ne 7 -or $frames.counts.matched -ne 7 -or $frames.counts.formatIssues -ne 0) {
        throw 'The descriptor and frame ledgers disagree with the seven-frame test.'
    }
    $header = Read-RtlWaveformAcceptanceVcd $wave.vcdPath $wave.signals
    $records = @(foreach ($row in $samples.samples) {
        @{tick=$row.tick;kind='XGMII TX word';values=$row.pins;edge=$samples.edge}
    })
    if ((Confirm-RtlVcdRecords $wave.vcdPath $header $records -TrackEdges) -ne 688) {
        throw 'The descriptor and wire word samples differ from the original VCD.'
    }
    $indexByTick = [Collections.Generic.Dictionary[decimal,int]]::new()
    $transfers = [Collections.Generic.List[object]]::new()
    for ($i=0; $i -lt $samples.samples.Count; $i++) {
        $row = $samples.samples[$i]
        $expectedTick = ConvertTo-RtlVcdTick (16+10*$i) 'ns' $Timescale
        $transmit = if ($i -eq 0) { 'reset' } else { 'transfer' }
        if ($row.tick -ne $expectedTick -or $row.channels.transmit -cne $transmit) { throw "Missing XGMII word at tick $expectedTick." }
        $indexByTick.Add([decimal]$row.tick,$i)
        if ($row.channels.descriptors -ceq 'transfer') { $transfers.Add($row) }
    }
    $accepts = 26,36,136,246,356,466,736
    $plan = @(
        @{start=46; end=136; startLane=0; endLane=3; debt=0; length=63; fcs='4747a198'},
        @{start=146; end=236; startLane=4; endLane=7; debt=3; length=63; fcs='c9baa294'},
        @{start=256; end=346; startLane=4; endLane=7; debt=2; length=63; fcs='c2bf33dc'},
        @{start=366; end=456; startLane=4; endLane=7; debt=1; length=63; fcs='879abf87'},
        @{start=476; end=566; startLane=4; endLane=7; debt=0; length=63; fcs='6d5a6e58'},
        @{start=586; end=676; startLane=0; endLane=3; debt=3; length=63; fcs='17b29d33'},
        @{start=756; end=846; startLane=0; endLane=0; debt=0; length=60; fcs='7e92f5b2'}
    )
    $expectedGaps = 9,13,13,13,9,61
    $gaps = @(for ($i=0; $i -lt $plan.Count; $i++) {
        $frame = $frames.frames[$i]
        $expected = $plan[$i]
        $accepted = $transfers[$i]
        $start = $samples.samples[$indexByTick[[decimal]$frame.start.tick]]
        $end = $samples.samples[$indexByTick[[decimal]$frame.end.tick]]
        if ($accepted.tick -ne (ConvertTo-RtlVcdTick $accepts[$i] 'ns' $Timescale) -or
            [Convert]::ToUInt32((Pin $accepted 's_seed'),2) -ne (16+$i) -or
            [Convert]::ToUInt32((Pin $accepted 's_length'),2) -ne $expected.length -or
            $start.tick -ne (ConvertTo-RtlVcdTick $expected.start 'ns' $Timescale) -or
            $end.tick -ne (ConvertTo-RtlVcdTick $expected.end 'ns' $Timescale) -or
            $frame.start.lane -ne $expected.startLane -or $frame.end.lane -ne $expected.endLane -or
            $frame.end.kind -cne 'terminated' -or $frame.bodyOctets -ne $expected.length -or
            $frame.fcs.status -cne 'matched' -or $frame.fcs.received -cne $expected.fcs -or
            [Convert]::ToUInt32((Pin $start 'm_deficit'),2) -ne $expected.debt) {
            throw "Unexpected frame or accepted descriptor at index $i."
        }
        Assert-ControlOctet $start $frame.start.lane '11111011'
        Assert-ControlOctet $end $frame.end.lane '11111101'
        if ($i -eq 0) { continue }
        $previous = $frames.frames[$i-1].end
        $lastLane = 8*$indexByTick[[decimal]$previous.tick]+$previous.lane
        $nextLane = 8*$indexByTick[[decimal]$start.tick]+$frame.start.lane
        $gap = $nextLane-$lastLane
        $priorDebt = $plan[$i-1].debt
        if ($gap -ne $expectedGaps[$i-1] -or ($i -le 5 -and $gap -ne 12+$priorDebt-$expected.debt)) {
            throw "Frame $i begins after $gap octet times."
        }
        $actual = $reported[$i-1]
        if ($actual.status -cne 'measured' -or $actual.octetTimes -ne $gap -or $actual.idleOctets -ne $gap-1 -or
            $actual.terminate.tick -ne $previous.tick -or $actual.terminate.lane -ne $previous.lane -or
            $actual.start.tick -ne $start.tick -or $actual.start.lane -ne $frame.start.lane) {
            throw "The generic gap decoder differs from the raw VCD at frame $i."
        }
        for ($lane=$lastLane+1; $lane -lt $nextLane; $lane++) {
            $row = $samples.samples[[int][Math]::Floor($lane/8)]
            Assert-ControlOctet $row ($lane%8) '00000111'
        }
        [ordered]@{terminate=$previous;start=$frame.start;octetTimes=$gap;idleOctets=$gap-1;priorDebt=$priorDebt;nextDebt=$expected.debt}
    })
    $clearTick = ConvertTo-RtlVcdTick 696 'ns' $Timescale
    $empty = $samples.samples[$indexByTick[[decimal]$clearTick]]
    if ((Pin $empty 's_valid') -cne '0' -or (Pin $empty 'm_deficit') -cne '00' -or $empty.channels.descriptors -cne 'noTransfer') {
        throw 'Source starvation must clear the accumulated deficit during an idle cycle.'
    }
    Write-Data (Join-Path $root $DetailsName) ([ordered]@{engine=$wave.engine;timescale=$Timescale;wordPeriodNs=10;
        gaps=$gaps;firstFiveSum=($gaps[0..4].octetTimes | Measure-Object -Sum).Sum;deficitClearedTick=$clearTick;
        rtlSha256=$frames.rtlSha256;testInputSha256=$frames.testInputSha256;vcdSha256=$vcdHash;
        vcd=$wave.vcdPath;gtkw=$wave.gtkwPath;stimulus=$wave.stimulusPath;ledger=$wave.xgmiiLedgerPath;
        report=(Join-Path $Run.runDirectory 'summary.json')})
}

function Assert-Scoreboards($Run) {
    $markers = @{
        'enabled-burst'='DIC_BURST enabled=1 reset=0 frames=160 gaps=159 sum=1906 min=9 max=15 final_debt=2 start=11 end=ff debts=f states=ffffffff'
        'disabled-burst'='DIC_BURST enabled=0 reset=0 frames=160 gaps=159 sum=2150 min=12 max=15 final_debt=0 start=11 end=ff debts=1 states=000000ff'
        'reset-midframe'='DIC_BURST enabled=1 reset=1 frames=160 gaps=159 sum=1906 min=9 max=15 final_debt=2 start=11 end=ff debts=f states=ffffffff'
    }
    foreach ($case in $Run.validation.cases) {
        if (!$markers.ContainsKey($case.id) -or $case.check.status -cne 'passed') { throw "Missing acceptance for $($case.id)." }
        $pattern = '^(?:# )?' + [regex]::Escape($markers[$case.id]) + '$'
        if (-not (Select-String -LiteralPath $case.check.simulate.stdout -Pattern $pattern -CaseSensitive -Quiet)) {
            throw "Incomplete independent TX campaign $($case.id)."
        }
        $markers.Remove($case.id)
    }
    if ($markers.Count) { throw 'Missing TX scoreboard runs.' }
}

$portable = Run-Check (Join-Path $fixture 'rtlcheck.json') 'icarus'
Assert-WireTrain $portable '1ps' 'ifg-gaps.json'
Write-Host 'PASS Accepted XGMII words reproduce gaps 9,13,13,13,9,61 including Terminate and verify every intervening Idle octet'
Assert-Scoreboards $portable
Write-Host 'PASS Enabled DIC checks 160 frames, both Start lanes and all 32 prior-deficit and Terminate-lane combinations'
Write-Host 'PASS Disabled DIC checks 160 frames with no deficit and a minimum of 12 octet times'
Write-Host 'PASS Mid-frame reset drops a queued descriptor before checking 160 subsequent frames'

$matrixArgs = @('-Mode','testbench','-Manifest',$manifestPath,'-OutDir',(Join-Path $root 'matrix'),'-ReuseControls','-Json')
$raw = (& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @matrixArgs) -join [Environment]::NewLine
$code = $LASTEXITCODE
$matrix = $raw | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 16 -or
    $matrix.metrics.controlsPassed -ne 16 -or $matrix.metrics.faultsAtExpectedStage -ne 13) {
    throw "XGMII DIC mutation matrix failed. $($matrix.runDirectory)"
}
$onlyIndependent = 'ignores-disabled-dic','truncates-body-length','retains-pending-on-reset'
foreach ($row in $matrix.profileComparison.rows) {
    $public = if ($row.mutationId -cin $onlyIndependent) { 'survived' } else { 'public_detected' }
    $independent = if ($row.mutationId -cin $onlyIndependent) { 'validation_only' } else { 'public_detected' }
    if ($row.outcomes.public -cne $public -or $row.outcomes.independent -cne $independent) { throw "Wrong mutation outcome for $($row.mutationId)." }
    Write-Host "PASS $($row.mutationId)"
}

if ($Yowasp) {
    $copy = Copy-Fixture 'proof'
    $config = Join-Path $copy 'formal.json'
    $settings = Read-Data $config
    $settings.formal.executable = $Yowasp
    Write-Data $config $settings
    $formal = (Run-Check $config 'proof').initial.formal
    $cover = $formal.covers | Where-Object id -CEQ 'repayment'
    $short = $formal.replay.traces | Where-Object id -CEQ 'short_gap'
    $repay = $formal.replay.traces | Where-Object id -CEQ 'repayment'
    $shortSample = (Read-Data $short.observationsPath)[-1]
    $repaySample = (Read-Data $repay.observationsPath)[-1]
    if ($formal.status -cne 'passed' -or $formal.depth -ne 11 -or $formal.reachedCount -ne 5 -or $formal.reachedCoverCount -ne 2 -or
        $cover.earliest.status -cne 'verified' -or $cover.earliest.step -ne 10 -or $cover.earliest.provedThroughStep -ne 9 -or
        $short.status -cne 'reproduced' -or $repay.status -cne 'reproduced' -or $shortSample.step -ne 7 -or $repaySample.step -ne 10 -or
        $shortSample.pins.m_txc -cne '00000001' -or $shortSample.pins.m_deficit -cne '11' -or
        $repaySample.pins.m_txc -cne '00011111' -or $repaySample.pins.m_deficit -cne '10') {
        throw 'The bounded debt proof or native witnesses differ.'
    }
    Write-Host 'PASS Eleven-step proof verifies five assertions and reproduces short-gap and earliest repayment witnesses'

    $redInput = Copy-Fixture 'red'
    $mutation = (Read-Data $manifestPath).cases[0].mutations[0]
    $sourcePath = Join-Path $redInput $mutation.path
    $source = [IO.File]::ReadAllText($sourcePath)
    if (!$source.Contains($mutation.before)) { throw 'Missing carried deficit mutation.' }
    [IO.File]::WriteAllText($sourcePath,$source.Replace($mutation.before,$mutation.after))
    $redConfig = Join-Path $redInput 'formal.json'
    $settings.formal.Remove('requiredCovers')
    $settings.formal.Remove('earliestCovers')
    Write-Data $redConfig $settings
    $red = (Run-Check $redConfig 'red' 1).initial.formal
    $refutation = $red.replay.traces | Where-Object { $_.kind -ceq 'assert' -and $_.id -ceq 'second_gap_repays' }
    $last = (Read-Data $refutation.observationsPath)[-1]
    if ($red.status -cne 'failed' -or $red.depth -ne $formal.depth -or $refutation.status -cne 'reproduced' -or
        $last.step -ne 10 -or $last.target.condition -cne '0' -or
        $last.pins.m_txc -cne '00000001' -or $last.pins.m_deficit -cne '11') {
        throw 'The bounded carried deficit refutation did not reproduce.'
    }
    Write-Host 'PASS Dropping the previous deficit violates second_gap_repays and reproduces the lane-zero Start'
} else { Write-Host 'SKIP Yosys without -Yowasp' }

if ($ModelSimBin) {
    $copy = Copy-Fixture 'modelsim'
    $config = Join-Path $copy 'rtlcheck.json'
    $settings = Read-Data $config
    $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    Write-Data $config $settings
    $native = Run-Check $config 'modelsim'
    Assert-WireTrain $native '1fs' 'ifg-gaps-modelsim.json'
    Assert-Scoreboards $native
    Write-Host 'PASS ModelSim reproduces accepted per-lane gaps and all three independent campaigns at its native timebase'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }

if ($QuartusMap) {
    $copy = Copy-Fixture 'quartus'
    $config = Join-Path $copy 'quartus.json'
    $settings = Read-Data $config
    $settings.synthesis.executable = $QuartusMap
    Write-Data $config $settings
    $netlist = (Run-Check $config 'quartus').initial.netlist
    if ($netlist.status -cne 'passed' -or $netlist.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $netlist.check.simulate.stdout -Pattern '^XGMII_DIC_PASS words=86 frames=7$' -CaseSensitive -Quiet)) {
        throw 'The Quartus functional netlist did not pass the original XGMII assertions.'
    }
    Write-Host 'PASS Quartus functional netlist passes the original seven-frame and descriptor assertions'
} else { Write-Host 'SKIP Quartus without -QuartusMap' }
Write-Host "Evidence $root"
