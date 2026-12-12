#requires -Version 7.2
param([string]$EvidenceDir,[string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$fixture = Join-Path $kit 'examples/evaluation/axis-narrow'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('axis-stream-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) {
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
}

function Invoke-StreamCapture([string]$Name, [scriptblock]$Edit) {
    $project = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $project -Recurse
    $config = Join-Path $project 'stream-waveform.json'
    $settings = Read-Data $config
    if ($Edit) { $null = & $Edit $settings $project }
    [IO.File]::WriteAllText($config,($settings | ConvertTo-Json -Depth 20))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or $run.validation.status -cne 'passed' -or $run.initial.regressionsPassed -ne 3) {
        throw "The public or independent AXI-Stream assertions failed for $Name. $($run.error) $($run.runDirectory)"
    }
    return $run.waveformAcceptance
}

$wave = Invoke-StreamCapture 'known-stream'
if ($wave.status -cne 'ready' -or $wave.sampleCount -ne 36 -or $wave.vcdValueChecks -ne 228 -or
    $wave.handshakeHolds.output.violations -or $wave.handshakeHolds.output.stalledEdges -ne 4) {
    throw "Incomplete AXI-Stream replay. $($wave.diagnostic)"
}
$ledger = Read-Data $wave.axisStreamLedgerPath
$counts = $ledger.counts
$emptyTail = $ledger.comparisons | Where-Object { $_.expected.tick -eq 115000 }
$keptZ = $ledger.comparisons | Where-Object { $_.actual['bits'] -ceq '1011ZZZZ' }
$keptX = $ledger.comparisons | Where-Object { $_.actual['bits'] -ceq 'XXXX1101' }
if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or $ledger.rtlSha256 -cne $wave.rtlSha256 -or
    $ledger.testInputSha256 -cne $wave.testInputSha256 -or $ledger.sourceLedger -cne 'handshakes.json' -or
    $counts.inputTransfers -ne 8 -or $counts.outputTransfers -ne 7 -or $counts.matchedBytes -ne 6 -or $counts.matchedEnds -ne 5 -or
    $counts.inputEmptyEnds -ne 1 -or $counts.outputEmptyEnds -ne 1 -or $counts.pendingAtEnd -or $ledger.firstDifference -or
    $emptyTail.expected.kind -cne 'end' -or $emptyTail.actual.tick -ne 135000 -or $emptyTail.status -cne 'matched' -or
    $keptZ.expected['bits'] -cne '1011ZZZZ' -or $keptX.expected['bits'] -cne 'XXXX1101' -or
    $ledger.resets.Count -ne 2 -or $ledger.resets[1].tick -ne 205000 -or $counts.discardedOnReset -ne 3 -or
    ($ledger.resets[1].discarded.kind -join ',') -cne 'byte,byte,end' -or
    ![IO.File]::ReadAllText($wave.stimulusPath).Contains('| 115 ns · 帧尾 | 135 ns · 帧尾 | matched |')) {
    throw 'The AXI-Stream ledger lost a kept byte, frame boundary, reset cancellation or snapshot binding.'
}
Write-Host 'PASS Conserves kept bytes, literal X/Z and empty TLAST through backpressure and reset'

$handshake = Read-Data $wave.handshakeLedgerPath
if ($handshake.samples.Count -ne 24 -or $handshake.samples[-1].tick -ne 245000 -or
    $handshake.samples[-1].scene -cne 'drained') { throw 'The final drain sample is missing.' }
if ($ModelSimBin) {
    $model = Invoke-StreamCapture 'modelsim-stream' {
        param($settings)
        $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    }
    if ($model.status -cne 'ready' -or $model.engine -cne 'modelsim' -or $model.timescale -cne '1fs' -or
        $model.sampleCount -ne $wave.sampleCount -or $model.vcdValueChecks -ne $wave.vcdValueChecks) {
        throw "Incomplete ModelSim stream capture. $($model.diagnostic)"
    }
    $modelRows = (Read-Data $model.handshakeLedgerPath).samples
    if ($modelRows.Count -ne $handshake.samples.Count) { throw 'The ModelSim handshake window differs in length.' }
    for ($i = 0; $i -lt $modelRows.Count; $i++) {
        $source = $handshake.samples[$i]
        $other = $modelRows[$i]
        if ($other.tick -ne (1000 * $source.tick) -or $other.scene -cne $source.scene) {
            throw "Simulator disagreement on handshake sample $i."
        }
        foreach ($pin in $source.pins.psbase.Keys) {
            if ($source.pins[$pin] -cne $other.pins[$pin]) { throw "Pin $pin differs at edge $i." }
        }
    }
    Write-Host 'PASS Matches every Icarus and ModelSim handshake edge through the final drain check'
}

$truncated = Invoke-StreamCapture 'last-check-missing' {
    param($settings,$project)
    $observer = Join-Path $project $settings.waveformAcceptance.observer
    $source = [IO.File]::ReadAllText($observer)
    $source = $source.Replace('always @(axis_stream_tb.checked) begin',
        'always @(axis_stream_tb.checked) if (axis_stream_tb.scene != "drained") begin')
    [IO.File]::WriteAllText($observer,$source)
}
if ($truncated.status -cne 'invalid_evidence' -or $truncated.axisStreamLedgerPath -or $truncated.gtkwPath -or
    $truncated.diagnostic -cne 'AXI-Stream expected 24 handshake edges but observed 23.' -or
    ![IO.File]::Exists($truncated.diagnosticVcdPath)) { throw 'A missing terminal handshake was accepted.' }
Write-Host 'PASS Keeps a diagnostic VCD for an observer missing the final drain check'

$capture = Read-RtlWaveformAcceptanceVcd $wave.vcdPath $wave.signals
$window = @{settings=$handshake.settings; rows=$handshake.samples; variables=$capture.variables}
$row = $window.rows | Where-Object tick -EQ 135000
$row.channels.output = 'noTransfer'
$row.pins['axis_stream_tb.m_valid'] = '0'
$omitted = Read-RtlAxisStreamWindow $ledger.settings $window
if ($omitted.firstDifference.status -cne 'mismatched' -or $omitted.firstDifference.expected.kind -cne 'end' -or
    $omitted.firstDifference.expected.tick -ne 115000 -or $omitted.firstDifference.actual.kind -cne 'byte' -or
    $omitted.firstDifference.actual.tick -ne 155000 -or $omitted.firstDifference.actual.bits -cne '1011ZZZZ') {
    throw 'A dropped empty TLAST must be reported before the next packet byte.'
}
Write-Host 'PASS Locates a missing zero-byte TLAST at the first following output byte'

$window.rows = (Read-Data $wave.handshakeLedgerPath).samples
$row = $window.rows | Where-Object tick -EQ 75000
$row.pins['axis_stream_tb.s_keep'] = '0X'
$uncertain = Read-RtlAxisStreamWindow $ledger.settings $window
if ($uncertain.counts.indeterminateEdges -ne 1 -or $uncertain.indeterminate[0].reason -cne 'indeterminate_keep_or_last' -or
    $uncertain.indeterminate[0].inputBeat.keep -cne '0X' -or $uncertain.counts.unpairedOutputTransfers -ne 4 -or
    $uncertain.counts.matchedBytes -ne 3 -or $uncertain.counts.matchedEnds -ne 2 -or $uncertain.comparisons[-1].epoch -ne 2) {
    throw 'Unknown TKEEP must suspend correspondence until the next observed reset.'
}
Write-Host 'PASS Retains uncertain TKEEP and resumes byte pairing after the following reset'

$window.rows = (Read-Data $wave.handshakeLedgerPath).samples
$sourceRow = $window.rows | Where-Object tick -EQ 75000
$sinkRow = $window.rows | Where-Object tick -EQ 85000
foreach ($pin in 'm_valid','m_keep','m_last','m_data') {
    $sourceRow.pins["axis_stream_tb.$pin"] = $sinkRow.pins["axis_stream_tb.$pin"]
}
$sourceRow.channels.output = 'transfer'
$window.rows = @($window.rows[0],$sourceRow)
$ledger.settings.Remove('expectedEdges')
$passThrough = Read-RtlAxisStreamWindow $ledger.settings $window
if ($passThrough.counts.matchedBytes -ne 1 -or $passThrough.counts.matchedEnds -ne 1 -or
    $passThrough.comparisons[0].expected.tick -ne $passThrough.comparisons[0].actual.tick) {
    throw 'Input and output accepted on the same edge must compare in order.'
}
$window.rows = @($sourceRow)
$unanchored = Read-RtlAxisStreamWindow $ledger.settings $window
if ($unanchored.counts.matchedBytes -or $unanchored.counts.unpairedInputTransfers -ne 1 -or
    $unanchored.counts.unpairedOutputTransfers -ne 1 -or $unanchored.indeterminate[0].reason -cne 'before_observed_reset') {
    throw 'An unanchored capture must retain unpaired transfers.'
}
Write-Host 'PASS Handles same-edge transfers and requires observed reset evidence for alignment'

$window.rows = (Read-Data $wave.handshakeLedgerPath).samples
$output = $window.rows | Where-Object tick -EQ 235000
$output.pins['axis_stream_tb.m_last'] = '0'
$pendingEnd = Read-RtlAxisStreamWindow $ledger.settings $window
if ($pendingEnd.firstDifference -or $pendingEnd.counts.pendingAtEnd -ne 1 -or
    $pendingEnd.pending[0].kind -cne 'end' -or $pendingEnd.pending[0].tick -ne 225000) {
    throw 'A trailing end must remain pending until delivery or reset.'
}
$window.rows = @($window.rows[0], $output)
$extra = Read-RtlAxisStreamWindow $ledger.settings $window
if ($extra.counts.unexpected -ne 1 -or $extra.firstDifference.expected -or
    $extra.firstDifference.actual.bits -cne 'XXXX1101') { throw 'An extra output must preserve its actual value.' }
Write-Host 'PASS Distinguishes pending frame ends from extra output bytes'

$bad = Invoke-StreamCapture 'wrong-last-width' {
    param($settings)
    $settings.waveformAcceptance.axisStream.input.Remove('keep')
    $settings.waveformAcceptance.axisStream.input.last = 'axis_stream_tb.s_keep'
}
if ($bad.status -cne 'invalid_evidence' -or
    $bad.diagnostic -cne 'axisStream.input requires whole data bytes, a keep bit per byte and a scalar last.' -or
    $bad.axisStreamLedgerPath -or $bad.vcdPath -or ![IO.File]::Exists($bad.diagnosticVcdPath)) {
    throw 'An incompatible packet selector must retain diagnostic VCD without an accepted stream ledger.'
}
Write-Host 'PASS Verifies AXI-Stream signal widths before publishing the conservation ledger'
Write-Host "Evidence $root"
