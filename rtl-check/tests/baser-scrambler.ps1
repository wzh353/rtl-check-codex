#requires -Version 7.2
param([string]$ModelSimBin,[string]$QuartusMap,[string]$Yowasp,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'baser-scrambler'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('baser-scrambler-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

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
function Get-Pin($Sample,[string]$Pin) { $Sample.pins["baser_scrambler_tb.$Pin"] }
function Get-ChangedBits([string]$Original,[string]$Observed) {
    if ($Original -cnotmatch '^[01]{64}$' -or $Observed -cnotmatch '^[01]{64}$') {
        throw "Expected two known 64-bit payloads. Got $Original and $Observed."
    }
    for ($bit = 0; $bit -lt 64; $bit++) {
        if ($Original[63-$bit] -cne $Observed[63-$bit]) { $bit }
    }
}
function Get-TraceEvidence($Run,[string]$Timescale) {
    $wave = $Run.waveformAcceptance
    if ($Run.validation.passedCount -ne 3 -or $wave.status -cne 'ready' -or $wave.timescale -cne $Timescale -or
        $wave.sampleCount -ne 34 -or $wave.vcdValueChecks -ne 222 -or $wave.vcdEdgeChecks -ne 34 -or
        $wave.randomSeeds.status -cne 'not_used') {
        throw "The accepted capture is incomplete. $($wave.diagnostic) $($Run.runDirectory)"
    }
    $ledger = Read-Data $wave.handshakeLedgerPath
    if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or
        $ledger.rtlSha256 -cne $wave.rtlSha256 -or $ledger.testInputSha256 -cne $wave.testInputSha256 -or
        $ledger.timescale -cne $Timescale -or $ledger.samples.Count -ne 17) {
        throw 'The handshake ledger does not match the accepted VCD, RTL and test inputs.'
    }
    $expectedHold = @{source=2;line=3;delivery=3}
    $expectedTransfers = [ordered]@{
        source=@(16,26,56,76,106,116,136)
        line=@(26,56,76,86,116,146)
        delivery=@(56,76,86,96,156)
    }
    foreach ($channel in $expectedTransfers.Keys) {
        $holds = $wave.handshakeHolds[$channel]
        $counts = $ledger.counts[$channel]
        $actual = ($ledger.samples | Where-Object { $_.channels[$channel] -ceq 'transfer' }).tick
        $expected = $expectedTransfers[$channel] | ForEach-Object { ConvertTo-RtlVcdTick $_ 'ns' $Timescale }
        if ($counts.transfers -ne $expectedTransfers[$channel].Count -or $counts.indeterminate -ne 0 -or
            $holds.held -ne $expectedHold[$channel] -or $holds.violations -ne 0 -or
            ($actual -join ',') -cne ($expected -join ',')) {
            throw "Transfer or backpressure evidence differs on $channel."
        }
    }
    $reset = ($ledger.samples | Where-Object { $_.channels.source -ceq 'reset' }).tick
    $expectedReset = 6,126 | ForEach-Object { ConvertTo-RtlVcdTick $_ 'ns' $Timescale }
    if (($reset -join ',') -cne ($expectedReset -join ',')) { throw 'Reset timing differs.' }
    $header = Read-RtlWaveformAcceptanceVcd $wave.vcdPath $wave.signals
    $records = @(foreach ($sample in $ledger.samples) {
        @{tick=$sample.tick;kind='64b/66b observed handshake';values=$sample.pins;edge=$ledger.edge}
    })
    $valueCount = ($ledger.samples | ForEach-Object { $_.pins.Count } | Measure-Object -Sum).Sum
    if ((Confirm-RtlVcdRecords $wave.vcdPath $header $records -TrackEdges) -ne $valueCount) {
        throw 'The VCD did not confirm every pin in the handshake ledger.'
    }

    $epoch = 0
    $words = [System.Collections.Generic.List[object]]::new()
    $lineIndex = 0
    $deliveryIndex = 0
    $dropped = 0
    $injections = [System.Collections.Generic.List[object]]::new()
    $differences = [System.Collections.Generic.List[object]]::new()
    foreach ($sample in $ledger.samples) {
        if ($sample.channels.source -ceq 'reset') {
            $epoch++
            $dropped += $words.Count - $deliveryIndex
            $words.Clear()
            $lineIndex = 0
            $deliveryIndex = 0
            continue
        }
        if ($sample.channels.line -ceq 'transfer') {
            if ((Get-Pin $sample 'link_header') -cne (Get-Pin $words[$lineIndex] 's_header')) {
                throw "The transmit header changed at tick $($sample.tick)."
            }
            $bits = @(Get-ChangedBits (Get-Pin $sample 'link_payload') (Get-Pin $sample 'wire_payload'))
            $mask = @(Get-ChangedBits ('0' * 64) (Get-Pin $sample 'error_mask'))
            if (($bits -join ',') -cne ($mask -join ',')) { throw "Physical injection differs at tick $($sample.tick)." }
            foreach ($bit in $bits) {
                $injections.Add(@{epoch=$epoch;tick=$sample.tick;word=$lineIndex;bit=$bit;streamBit=$lineIndex*64+$bit})
            }
            $lineIndex++
        }
        if ($sample.channels.delivery -ceq 'transfer') {
            $source = $words[$deliveryIndex]
            if ((Get-Pin $sample 'm_header') -cne (Get-Pin $source 's_header')) {
                throw "The receive header changed at tick $($sample.tick)."
            }
            foreach ($bit in (Get-ChangedBits (Get-Pin $source 's_payload') (Get-Pin $sample 'm_payload'))) {
                $differences.Add(@{epoch=$epoch;sourceTick=$source.tick;tick=$sample.tick;word=$deliveryIndex;bit=$bit;streamBit=$deliveryIndex*64+$bit})
            }
            $deliveryIndex++
        }
        if ($sample.channels.source -ceq 'transfer') { $words.Add($sample) }
    }
    if ($injections.Count -ne 1 -or $injections[0].epoch -ne 1 -or $injections[0].streamBit -ne 61 -or
        ($differences.streamBit -join ',') -cne '61,100,119' -or ($differences.epoch -join ',') -cne '1,1,1' -or
        $dropped -ne 2 -or $words.Count -ne $deliveryIndex) {
        throw 'The VCD does not show the expected line injection, decoded differences and reset flush.'
    }
    return [ordered]@{engine=$wave.engine;timescale=$Timescale;injections=$injections.ToArray();decodedDifferences=$differences.ToArray();
        discardedAtReset=$dropped;handshakeCounts=$ledger.counts;handshakeHolds=$ledger.holds;vcdPath=$wave.vcdPath;
        gtkwPath=$wave.gtkwPath;stimulusPath=$wave.stimulusPath;handshakeLedgerPath=$wave.handshakeLedgerPath;
        vcdSha256=$ledger.vcdSha256;rtlSha256=$ledger.rtlSha256;testInputSha256=$ledger.testInputSha256;
        reportPath=(Join-Path $Run.runDirectory 'summary.json')}
}
function Assert-Scoreboards($Run) {
    $markers = @{
        'serial64'='BASER_PAYLOAD width=64 words=48 bits=3072 flips=3 decoded_changes=9 xz_headers=14 input_stalls=43 link_stalls=43 output_stalls=43 simultaneous=32'
        'serial13'='BASER_PAYLOAD width=13 words=49 bits=637 flips=3 decoded_changes=9 xz_headers=14 input_stalls=43 link_stalls=43 output_stalls=43 simultaneous=33'
        'midstream-sync'='BASER_MIDSTREAM width=13 words=12 first=39 last=57 differences=19 recovered_at=58 bubbles=5'
    }
    foreach ($case in $Run.validation.cases) {
        $pattern = '^(?:# )?' + [regex]::Escape($markers[$case.id]) + '$'
        if (!$markers.ContainsKey($case.id) -or $case.check.status -cne 'passed' -or
            -not (Select-String -LiteralPath $case.check.simulate.stdout -Pattern $pattern -CaseSensitive -Quiet)) {
            throw "Serial scoreboard evidence differs for $($case.id)."
        }
        $markers.Remove($case.id)
    }
    if ($markers.Count) { throw 'Missing serial scoreboard evidence.' }
}

$portable = Run-Check (Join-Path $fixture 'rtlcheck.json') 'icarus'
$portableTrace = Get-TraceEvidence $portable '1ps'
Write-Data (Join-Path $root 'serial-errors.json') $portableTrace
Write-Host 'PASS VCD confirms 7 source, 6 line and 5 delivery transfers, preserved headers and two words flushed by reset'
Write-Host 'PASS Physical bit 61 produces decoded differences at bits 61, 100 and 119 with no difference after reset'
Assert-Scoreboards $portable
Write-Host 'PASS Independent 64-bit and 13-bit scoreboards preserve X/Z headers and a midstream receiver converges at bit 58'

$manifestPath = Join-Path $examples 'baser-scrambler.json'
$matrixArgs = @('-Mode','testbench','-Manifest',$manifestPath,'-OutDir',(Join-Path $root 'matrix'),'-ReuseControls','-Json')
$matrixRaw = (& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @matrixArgs) -join [Environment]::NewLine
$code = $LASTEXITCODE
$matrix = $matrixRaw | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 16 -or
    $matrix.metrics.controlsPassed -ne 16 -or $matrix.metrics.faultsAtExpectedStage -ne 14) {
    throw "Scrambler matrix failed. $($matrix.runDirectory)"
}
$onlyIndependent = 'rounds-width-to-whole-bytes','coerces-z-header'
foreach ($row in $matrix.profileComparison.rows) {
    $public = if ($row.mutationId -cin $onlyIndependent) { 'survived' } else { 'public_detected' }
    $independent = if ($row.mutationId -cin $onlyIndependent) { 'validation_only' } else { 'public_detected' }
    if ($row.outcomes.public -cne $public -or $row.outcomes.independent -cne $independent) { throw "Wrong exposure for $($row.mutationId)." }
    Write-Host "PASS $($row.mutationId)"
}

if ($Yowasp) {
    $proofInput = Copy-Fixture 'proof'
    $configPath = Join-Path $proofInput 'formal.json'
    $configuration = Read-Data $configPath
    $configuration.formal.executable = $Yowasp
    Write-Data $configPath $configuration
    $proved = (Run-Check $configPath 'proof').initial.formal
    $delay = $proved.covers | Where-Object id -CEQ 'delayed_error'
    $trace = $proved.replay.traces | Where-Object id -CEQ 'delayed_error'
    $last = (Read-Data $trace.observationsPath)[-1]
    if ($proved.status -cne 'passed' -or $proved.depth -ne 9 -or $proved.reachedCount -ne 5 -or
        $proved.reachedCoverCount -ne 3 -or $proved.replay.status -cne 'reproduced' -or
        $proved.replay.traces.Count -ne 3 -or $trace.step -ne 6 -or $trace.status -cne 'reproduced' -or
        $delay.earliest.status -cne 'verified' -or $delay.earliest.provedThroughStep -ne 5 -or
        $last.target.event -cne 'hit' -or $last.pins.error_mask -cne '0000000000000000' -or $last.pins.m_valid -cne '1') {
        throw 'The bounded proof or native replay did not verify the delayed error.'
    }
    Write-Host 'PASS Depth-9 proof checks five assertions and replays three covers, including the earliest delayed error at step 6'

    $bad = Copy-Fixture 'formal-fault'
    $mutation = (Read-Data $manifestPath).cases[0].mutations[0]
    $path = Join-Path $bad $mutation.path
    $rtl = [IO.File]::ReadAllText($path)
    if (!$rtl.Contains($mutation.before)) { throw 'Missing history-advance mutation point.' }
    [IO.File]::WriteAllText($path,$rtl.Replace($mutation.before,$mutation.after))
    $badConfig = Join-Path $bad 'formal.json'
    Write-Data $badConfig $configuration
    $failed = (Run-Check $badConfig 'red' 1).initial.formal
    $witness = $failed.replay.traces | Where-Object { $_.id -ceq 'correct_payload' -and $_.kind -ceq 'assert' }
    $last = (Read-Data $witness.observationsPath)[-1]
    if ($failed.status -cne 'failed' -or $failed.depth -ne $proved.depth -or $failed.replay.status -cne 'reproduced' -or
        $witness.status -cne 'reproduced' -or $last.target.condition -cne '0' -or $last.pins.m_valid -cne '1') {
        throw 'The stalled-history fault did not reproduce its payload assertion in native simulation.'
    }
    Write-Host 'PASS Advancing the history on valid alone violates the payload assertion and reproduces in native simulation'
} else { Write-Host 'SKIP Yosys without -Yowasp' }

if ($ModelSimBin) {
    $copy = Copy-Fixture 'modelsim'
    $configPath = Join-Path $copy 'rtlcheck.json'
    $config = Read-Data $configPath
    $config.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    Write-Data $configPath $config
    $native = Run-Check $configPath 'modelsim'
    $nativeTrace = Get-TraceEvidence $native '1fs'
    Write-Data (Join-Path $root 'serial-errors-modelsim.json') $nativeTrace
    Assert-Scoreboards $native
    Write-Host 'PASS ModelSim reproduces the accepted bit positions, timing and all independent scoreboards'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }

if ($QuartusMap) {
    $copy = Copy-Fixture 'quartus'
    $configPath = Join-Path $copy 'quartus.json'
    $config = Read-Data $configPath
    $config.synthesis.executable = $QuartusMap
    Write-Data $configPath $config
    $native = (Run-Check $configPath 'quartus').initial.netlist
    if ($native.status -cne 'passed' -or $native.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $native.check.simulate.stdout -Pattern '^BASER_SCRAMBLER_PASS checks=17 inputs=7 links=6 outputs=5 link_checks=9 output_checks=8$' -Quiet)) {
        throw 'The Quartus functional netlist did not pass the original scrambler assertions.'
    }
    Write-Host 'PASS Quartus functional netlist passes the original scrambler assertions'
} else { Write-Host 'SKIP Quartus without -QuartusMap' }
Write-Host "Evidence $root"
