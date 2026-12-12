#requires -Version 7.2
param([string]$ModelSimBin,[string]$QuartusMap,[string]$Yowasp,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'xgmii-fcs'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('xgmii-fcs-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Write-Data([string]$Path,$Value) { [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 20)) }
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
function Pin($Sample,[string]$Name) { $Sample.pins["xgmii_fcs_tb.$Name"] }
function BinaryNumber([string]$Digits) { [Convert]::ToUInt32($Digits,2) }
function Assert-AcceptedFrames($Run,[string]$Timescale,[string]$EvidenceName) {
    $w = $Run.waveformAcceptance
    if ($w.status -cne 'ready' -or $w.timescale -cne $Timescale -or $w.sampleCount -ne 42 -or
        $w.vcdValueChecks -ne 299 -or $w.vcdEdgeChecks -ne 42 -or $w.randomSeeds.status -cne 'not_used' -or
        $Run.validation.passedCount -ne 3) { throw "Incomplete accepted trace. $($w.diagnostic) $($Run.runDirectory)" }
    $ledger = Read-Data $w.handshakeLedgerPath
    if ($ledger.timescale -cne $Timescale -or $ledger.rtlSha256 -cne $w.rtlSha256 -or $ledger.testInputSha256 -cne $w.testInputSha256 -or
        $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $w.vcdPath).Hash -or $ledger.samples.Count -ne 37 -or
        $ledger.counts.source.transfers -ne 31 -or $ledger.counts.verdict.transfers -ne 3 -or
        $ledger.holds.source.held -ne 2 -or $ledger.holds.verdict.held -ne 2 -or $ledger.holds.source.violations -or
        $ledger.holds.verdict.violations) { throw 'The waveform, input digests or accepted handshakes differ.' }
    $waveHeader = Read-RtlWaveformAcceptanceVcd $w.vcdPath $w.signals
    $records = @(foreach ($row in $ledger.samples) {
        @{tick=$row.tick;kind='XGMII sampled word';values=$row.pins;edge=$ledger.edge}
    })
    $valueCount = ($ledger.samples | ForEach-Object { $_.pins.Count } | Measure-Object -Sum).Sum
    if ((Confirm-RtlVcdRecords $w.vcdPath $waveHeader $records -TrackEdges) -ne $valueCount) { throw 'The original VCD does not confirm the ledger.' }
    $bubbleTick = ConvertTo-RtlVcdTick 126 'ns' $Timescale
    $bubble = $ledger.samples | Where-Object tick -EQ $bubbleTick
    if ($bubble.channels.source -cne 'noTransfer' -or (Pin $bubble 's_valid') -cne '0') { throw 'Missing bubble between FCS bytes.' }

    $decoded = Read-Data $w.xgmiiLedgerPath
    if ($decoded.vcdSha256 -cne $ledger.vcdSha256 -or $decoded.rtlSha256 -cne $ledger.rtlSha256 -or
        $decoded.testInputSha256 -cne $ledger.testInputSha256 -or $decoded.timescale -cne $Timescale -or
        $decoded.counts.terminated -ne 3 -or $decoded.counts.matched -ne 2 -or $decoded.counts.mismatch -ne 1 -or
        $decoded.counts.verdictsPaired -ne 3 -or $decoded.counts.formatIssues -ne 1 -or
        $decoded.uncertainEdges.Count -or $decoded.uncertainLanes.Count) { throw 'The XGMII ledger is incomplete or bound to different evidence.' }
    $frames = @(foreach ($packet in $decoded.frames) {
        foreach ($octet in $packet.fcs.bytes) {
            $edge = $ledger.samples | Where-Object tick -EQ $octet.tick
            $data = Pin $edge 's_rxd'
            $ctrl = Pin $edge 's_rxc'
            if ($edge.channels.source -cne 'transfer' -or $ctrl[7-$octet.lane] -cne '0' -or
                $data.Substring(8*(7-$octet.lane),8) -cne $octet.bits) { throw 'The FCS byte is not present on the recorded accepted lane.' }
            $octet.byte = [Convert]::ToByte($octet.hex,16)
        }
        [ordered]@{startTick=$packet.start.tick;startLane=$packet.start.lane;endTick=$packet.end.tick;endLane=$packet.end.lane;
            length=$packet.bodyOctets;fcsBytes=$packet.fcs.bytes;wireFcs=$packet.fcs.received;referenceFcs=$packet.fcs.computed;
            errorSymbols=@($packet.issues | Where-Object kind -CEQ 'error_character' | ForEach-Object { @{tick=$_.tick;lane=$_.lane;hex='fe'} });
            errorCode=if ($packet.issues.Count) { 3 } elseif ($packet.fcs.status -ceq 'mismatch') { 5 } else { 0 }}
    })
    $delivered = @($ledger.samples | Where-Object { $_.channels.verdict -ceq 'transfer' })
    $expected = @(
        @{start=26; finish=136; deliver=166; length=66; startLane=4; endLane=2; wire='7a84cac9'; crc='7a84cac9'; error=0},
        @{start=166; finish=256; deliver=266; length=63; startLane=0; endLane=3; wire='6885ad6e'; crc='42ad950c'; error=5},
        @{start=266; finish=356; deliver=366; length=60; startLane=0; endLane=1; wire='bc719f1f'; crc='bc719f1f'; error=3}
    )
    if ($frames.Count -ne 3 -or $delivered.Count -ne 3) { throw 'The public trace must have three completed frames and verdicts.' }
    for ($i = 0; $i -lt 3; $i++) {
        $frame = $frames[$i]
        $actual = $delivered[$i]
        $plan = $expected[$i]
        $seen = (BinaryNumber (Pin $actual 'm_seen_fcs')).ToString('x8')
        $computed = (BinaryNumber (Pin $actual 'm_computed_fcs')).ToString('x8')
        if ($frame.startTick -ne (ConvertTo-RtlVcdTick $plan.start 'ns' $Timescale) -or
            $frame.endTick -ne (ConvertTo-RtlVcdTick $plan.finish 'ns' $Timescale) -or
            $actual.tick -ne (ConvertTo-RtlVcdTick $plan.deliver 'ns' $Timescale) -or
            $frame.length -ne $plan.length -or $frame.startLane -ne $plan.startLane -or $frame.endLane -ne $plan.endLane -or
            $seen -cne $frame.wireFcs -or $seen -cne $plan.wire -or $computed -cne $frame.referenceFcs -or $computed -cne $plan.crc -or
            $frame.errorCode -ne $plan.error -or (BinaryNumber (Pin $actual 'm_error')) -ne $frame.errorCode -or
            (BinaryNumber (Pin $actual 'm_length')) -ne $frame.length -or (BinaryNumber (Pin $actual 'm_start_lane')) -ne $frame.startLane -or
            (BinaryNumber (Pin $actual 'm_end_lane')) -ne $frame.endLane -or (Pin $actual 'm_terminated') -cne '1' -or
            ((Pin $actual 'm_good') -ceq '1') -ne ($frame.errorCode -eq 0)) { throw "Wire and verdict reconstruction differs for index $i." }
        $frame.deliveryTick = $actual.tick
        if ($decoded.frames[$i].verdict.tick -ne $actual.tick -or $decoded.frames[$i].verdict.values['xgmii_fcs_tb.m_seen_fcs'] -cne (Pin $actual 'm_seen_fcs')) {
            throw "The XGMII ledger attached a different verdict for index $i."
        }
        $frame.observedFcs = $seen
        $frame.computedFcs = $computed
    }
    $firstTail = $frames[0].fcsBytes
    $earlyTick = ConvertTo-RtlVcdTick 116 'ns' $Timescale
    $lateTick = ConvertTo-RtlVcdTick 136 'ns' $Timescale
    if (($firstTail.hex -join ',') -cne 'c9,ca,84,7a' -or ($firstTail.lane -join ',') -cne '6,7,0,1' -or
        ($firstTail.tick -join ',') -cne (@($earlyTick,$earlyTick,$lateTick,$lateTick) -join ',') -or
        $frames[2].errorSymbols.Count -ne 1 -or $frames[2].errorSymbols[0].lane -ne 1 -or
        $frames[2].errorSymbols[0].tick -ne (ConvertTo-RtlVcdTick 296 'ns' $Timescale)) { throw 'The observed FCS bytes or /E/ location differ.' }

    Write-Data (Join-Path $root $EvidenceName) ([ordered]@{engine=$w.engine;timescale=$Timescale;bubbleTick=$bubbleTick;
        frames=$frames;rtlSha256=$ledger.rtlSha256;testInputSha256=$ledger.testInputSha256;vcdSha256=$ledger.vcdSha256;
        vcd=$w.vcdPath;gtkw=$w.gtkwPath;stimulus=$w.stimulusPath;handshakes=$w.handshakeLedgerPath;report=(Join-Path $Run.runDirectory 'summary.json')})
}
function Assert-Scoreboards($Run) {
    $markers = @{
        layouts='XGMII_LAYOUT start0=16 start4=16 end_mask0=ff end_mask4=ff split_fcs=12 checks=32'
        errors='XGMII_ERRORS fcs_bits=256 preamble=7 starts=7 error_symbols=8 boundaries=2 checks=280'
        boundaries='XGMII_BOUNDARY four_state=4 lengths=5 partial_reset=1 checks=10'
    }
    foreach ($case in $Run.validation.cases) {
        if (!$markers.ContainsKey($case.id) -or $case.check.status -cne 'passed') { throw "Missing acceptance for $($case.id)." }
        $pattern = '^(?:# )?' + [regex]::Escape($markers[$case.id]) + '$'
        if (-not (Select-String -LiteralPath $case.check.simulate.stdout -Pattern $pattern -CaseSensitive -Quiet)) {
            throw "Incomplete independent campaign $($case.id)."
        }
        $markers.Remove($case.id)
    }
    if ($markers.Count) { throw 'Missing independent XGMII scoreboard runs.' }
}

$portable = Run-Check (Join-Path $fixture 'rtlcheck.json') 'icarus'
Assert-AcceptedFrames $portable '1ps' 'fcs-bytes.json'
Write-Host 'PASS Reconstructs the split FCS from accepted VCD bytes and agrees with hardware verdicts across the bubble and held cycles'
Assert-Scoreboards $portable
Write-Host 'PASS Tests both Start positions, all eight Terminate lanes and wire-order FCS spanning two words'
Write-Host 'PASS Detects 256 single-bit FCS corruptions and marks controlled errors despite a correct CRC'
Write-Host 'PASS Distinguishes X/Z metadata, incomplete FCS, length saturation and partial frame reset'

$manifestPath = Join-Path $examples 'xgmii-fcs.json'
$matrixArgs = @('-Mode','testbench','-Manifest',$manifestPath,'-OutDir',(Join-Path $root 'matrix'),'-ReuseControls','-Json')
$raw = (& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @matrixArgs) -join [Environment]::NewLine
$code = $LASTEXITCODE
$matrix = $raw | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 18 -or
    $matrix.metrics.controlsPassed -ne 18 -or $matrix.metrics.faultsAtExpectedStage -ne 15) {
    throw "XGMII FCS mutation matrix failed. $($matrix.runDirectory)"
}
$onlyIndependent = 'ignores-sfd','ignores-length-bounds','wraps-byte-count'
foreach ($row in $matrix.profileComparison.rows) {
    $public = if ($row.mutationId -cin $onlyIndependent) { 'survived' } else { 'public_detected' }
    $independent = if ($row.mutationId -cin $onlyIndependent) { 'validation_only' } else { 'public_detected' }
    if ($row.outcomes.public -cne $public -or $row.outcomes.independent -cne $independent) { throw "Wrong mutation outcome for $($row.mutationId)." }
    Write-Host "PASS $($row.mutationId)"
}

if ($Yowasp) {
    $formalInput = Copy-Fixture 'proof'
    $config = Join-Path $formalInput 'formal.json'
    $settings = Read-Data $config
    $settings.formal.executable = $Yowasp
    Write-Data $config $settings
    $formal = (Run-Check $config 'proof').initial.formal
    $good = $formal.replay.traces | Where-Object id -CEQ 'good_after_bubble'
    $bad = $formal.replay.traces | Where-Object id -CEQ 'mismatch_after_bubble'
    $earliest = ($formal.covers | Where-Object id -CEQ 'good_after_bubble').earliest
    $goodSample = (Read-Data $good.observationsPath)[-1]
    $badSample = (Read-Data $bad.observationsPath)[-1]
    if ($formal.status -cne 'passed' -or $formal.depth -ne 9 -or $formal.reachedCount -ne 5 -or $formal.reachedCoverCount -ne 2 -or
        $formal.replay.status -cne 'reproduced' -or $earliest.step -ne 6 -or $earliest.provedThroughStep -ne 5 -or
        $good.status -cne 'reproduced' -or $bad.status -cne 'reproduced' -or
        $goodSample.pins.m_error -cne '000' -or $badSample.pins.m_error -cne '101') {
        throw 'The bounded split-FCS proof or native verdict witnesses differ.'
    }
    Write-Host 'PASS Bounded split-FCS proof compares all two-byte values and replays both acceptance and mismatch'
 
    $redInput = Copy-Fixture 'red'
    $mutation = (Read-Data $manifestPath).cases[0].mutations[0]
    $path = Join-Path $redInput $mutation.path
    $source = [IO.File]::ReadAllText($path)
    if (!$source.Contains($mutation.before)) { throw 'Missing FCS-tail mutation.' }
    [IO.File]::WriteAllText($path,$source.Replace($mutation.before,$mutation.after))
    $redConfig = Join-Path $redInput 'formal.json'
    Write-Data $redConfig $settings
    $red = (Run-Check $redConfig 'red' 1).initial.formal
    $witness = $red.replay.traces | Where-Object { $_.kind -ceq 'assert' -and $_.id -ceq 'crc_fields' }
    $last = (Read-Data $witness.observationsPath)[-1]
    if ($red.status -cne 'failed' -or $red.depth -ne $formal.depth -or $witness.status -cne 'reproduced' -or
        $last.target.condition -cne '0' -or $last.pins.m_valid -cne '1') { throw 'The discarded-tail refutation did not replay.' }
    Write-Host 'PASS The bubble mutation violates the CRC fields assertion and the native witness reproduces'
} else { Write-Host 'SKIP Yosys without -Yowasp' }

if ($ModelSimBin) {
    $copy = Copy-Fixture 'modelsim'
    $config = Join-Path $copy 'rtlcheck.json'
    $settings = Read-Data $config
    $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    Write-Data $config $settings
    $native = Run-Check $config 'modelsim'
    Assert-AcceptedFrames $native '1fs' 'fcs-bytes-modelsim.json'
    Assert-Scoreboards $native
    Write-Host 'PASS ModelSim reproduces accepted FCS bytes and independent campaigns at its native timebase'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }

if ($QuartusMap) {
    $copy = Copy-Fixture 'quartus'
    $config = Join-Path $copy 'quartus.json'
    $settings = Read-Data $config
    $settings.synthesis.executable = $QuartusMap
    Write-Data $config $settings
    $netlist = (Run-Check $config 'quartus').initial.netlist
    if ($netlist.status -cne 'passed' -or $netlist.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $netlist.check.simulate.stdout -Pattern '^XGMII_FCS_PASS steps=37 inputs=31 outputs=3 observations=5$' -CaseSensitive -Quiet)) {
        throw 'The Quartus functional netlist did not pass the original verdict assertions.'
    }
    Write-Host 'PASS Quartus functional netlist passes the original split-FCS and framing assertions'
} else { Write-Host 'SKIP Quartus without -QuartusMap' }
Write-Host "Evidence $root"
