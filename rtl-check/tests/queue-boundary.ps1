#requires -Version 7.2
param([string]$EvidenceDir, [string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$fixture = Join-Path $kit 'examples/evaluation/queue'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('queue-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
function Read-QueueData($Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }

function Invoke-QueueCapture([int]$Depth, [string]$Engine='icarus', [int]$ModelDepth=$Depth) {
    $name = "$Engine-$Depth-$ModelDepth"
    $project = Join-Path $root "$name-input"
    Copy-Item -LiteralPath $fixture -Destination $project -Recurse
    $path = Join-Path $project 'boundary.json'
    $config = Read-QueueData $path
    $config.waveformAcceptance.regression = "depth-$Depth"
    $config.waveformAcceptance.orderedPipeline.expectedEdges = 5*$Depth+9
    $config.waveformAcceptance.orderedPipeline.fifo.depth = $ModelDepth
    if ($Engine -ceq 'modelsim') {
        $config.simulator = @{engine='modelsim'; binDirectory=(Resolve-Path -LiteralPath $ModelSimBin).Path}
    }
    [IO.File]::WriteAllText($path,($config | ConvertTo-Json -Depth 20))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -TimeoutSeconds 120 -OutDir (Join-Path $root $name) -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -or $run.status -cne 'passed' -or $run.initial.regressionsPassed -ne 3 -or
        $run.validation.status -cne 'passed' -or $run.validation.passedCount -ne 1) {
        throw "Queue assertion failure for $name. $($run.runDirectory)"
    }
    $wave = $run.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.engine -cne $Engine -or $wave.case -cne "depth-$Depth" -or
        $wave.handshakeHolds.input.violations -or $wave.handshakeHolds.output.violations) {
        throw "Queue replay failed for $name. $($wave.diagnostic)"
    }
    $ledger = Read-QueueData $wave.orderedPipelineLedgerPath
    $hs = Read-QueueData $wave.handshakeLedgerPath
    $s = $ledger.fifo.summary
    $c = $ledger.counts
    if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or $ledger.vcdSha256 -cne $hs.vcdSha256 -or
        $ledger.testInputSha256 -cne $wave.testInputSha256 -or $ledger.rtlSha256 -cne $wave.rtlSha256 -or
        $ledger.fifo.edges.Count -ne 5*$Depth+9 -or $hs.samples.Count -ne $ledger.fifo.edges.Count -or $s.depth -ne $ModelDepth) {
        throw "Missing binding or edges in $name."
    }
    foreach ($key in $s.psbase.Keys) {
        if ($s[$key] -cne $wave.fifoSummary[$key]) { throw "Summary differs for $key." }
    }
    if ($Depth -eq $ModelDepth -and ($s.status -cne 'matched' -or $s.unknownEdges -or $s.mismatchEdges -or
        $s.fullReplacements -ne 2*$Depth -or $s.stalledFullEdges -ne 3 -or $s.discardedOnReset -ne $Depth -or
        $s.matchedTransfers -ne 3*$Depth+1 -or $s.matchedHeads -ne $s.checkedHeads -or $s.checkedHeads -ne 5*$Depth+2 -or
        $c.inputTransfers -ne 4*$Depth+1 -or $c.peakInFlight -ne $Depth -or $c.pendingAtEnd -or $c.unresolvedInputs)) {
        throw "FIFO accounting failure in $name."
    }
    return @{ledger=$ledger;hs=$hs;wave=$wave}
}

foreach ($depth in 1,3,5) {
    $capture = Invoke-QueueCapture $depth
    Write-Host "PASS DEPTH=$depth wraps twice, preserves last, drains and resets under backpressure"
}
$ledger = $capture.ledger
$wave = $capture.wave
$edges = $ledger.fifo.edges
$table = [IO.File]::ReadAllLines($wave.stimulusPath)
if ($wave.timescale -cne '1ps' -or $wave.sampleCount -ne 62 -or $wave.vcdValueChecks -ne 292 -or $wave.vcdEdgeChecks -ne 62 -or
    $edges[13].tick -ne 145000 -or $edges[13].headTick -ne 95000 -or $edges[13].headIndex -ne 6 -or
    $edges[13].before -ne 5 -or $edges[13].after -ne 5 -or !$edges[13].push -or !$edges[13].pop -or
    ($edges[13].fields.actual -join ',') -cne '10100101,1' -or ($edges[18].fields.actual -join ',') -cne '10100101,0' -or
    $edges[18].tick -ne 195000 -or $edges[18].headTick -ne 145000 -or $edges[18].headIndex -ne 11 -or
    $edges[30].status -cne 'reset' -or $edges[30].before -ne 5 -or $edges[30].after -ne 0 -or
    $edges[31].valid -cne '0' -or $edges[32].headIndex -ne 21 -or
    !($table -clike '*145 ns*in_data=165, in_last=0*out_data=165, out_last=1 | out_data=165, out_last=1*') -or
    !($table -clike '*315 ns*rst_n=0*out_data=224, out_last=0*') -or !($table -clike '*27 次可见队首*')) {
    throw 'Wrong old/new head, reset precedence or waveform table.'
}
Write-Host 'PASS Binds the 145 ns replacement to the 195 ns drain and the 315 ns reset to a fresh epoch'

if ($ModelSimBin) {
    $second = Invoke-QueueCapture 5 'modelsim'
    if ($second.wave.timescale -cne '1fs') { throw 'Unexpected ModelSim resolution.' }
    for ($i=0; $i -lt $edges.Count; $i++) {
        $other = $second.ledger.fifo.edges[$i]
        $other.tick /= 1000
        if ($other.Contains('headTick')) { $other.headTick /= 1000 }
        foreach ($key in $edges[$i].psbase.Keys) {
            if ($key -cin 'tick','headTick') {
                if ($edges[$i][$key] -ne $other[$key]) { throw "Time mismatch at edge $i." }
            } elseif (($edges[$i][$key]|ConvertTo-Json -Compress) -cne ($other[$key]|ConvertTo-Json -Compress)) {
                throw "Cross-engine FIFO mismatch at edge $i for $key."
            }
        }
    }
    Write-Host 'PASS Icarus and ModelSim agree on each pre-edge queue comparison and transfer time'
}
$bad = Invoke-QueueCapture 5 'icarus' 4
$first = $bad.ledger.fifo.edges[5]
if ($bad.wave.fifoSummary.status -cne 'mismatch' -or $first.tick -ne 65000 -or $null -ne $first.after -or
    $first.reasons[0] -cne 'wrong_input_ready' -or $bad.ledger.fifo.edges[6].reasons[0] -cne 'awaiting_reset' -or
    !(Get-Content $bad.wave.stimulusPath | Select-String -SimpleMatch '65 ns，wrong_input_ready')) {
    throw 'Incorrect depth must report lost tracking without changing assertion acceptance.'
}
Write-Host 'PASS Reports overflow under the wrong depth without changing public or independent verdicts'

# Faults here exercise the diagnostic in memory. Never edit the testbench, VCD or ledger.
function Measure-Queue([scriptblock]$Edit) {
    $hs = Read-QueueData $wave.handshakeLedgerPath
    $vars = @{}
    foreach ($pin in $hs.samples[0].pins.psbase.Keys) { $vars[$pin] = @{width=$hs.samples[0].pins[$pin].Length} }
    & $Edit $hs.samples $vars
    return Read-RtlFifoWindow $ledger.settings @{settings=$hs.settings; rows=$hs.samples; variables=$vars}
}
$stall = Measure-Queue { param($rows) $rows[6].pins['queue_boundary_tb.out_last']='1' }
if ($stall.summary.status -cne 'mismatch' -or $stall.summary.mismatchEdges -ne 1 -or
    $stall.edges[6].reasons[0] -cne 'payload_mismatch/queue_boundary_tb.out_last' -or $stall.edges[6].pop -or
    $stall.edges[6].headTick -ne 25000 -or $stall.edges[8].status -cne 'matched' -or
    !((Format-RtlFifoWindow $stall 0.001) -clike '*out_last 预期 0，实测 1*')) { throw 'Stalled sideband escaped comparison.' }
Write-Host 'PASS Detects a changed last bit during a stall even when it recovers before delivery'

$unknown = Measure-Queue { param($rows)
    $rows[8].pins['queue_boundary_tb.in_data']='1Z100X01'
    $rows[13].pins['queue_boundary_tb.out_data']='1Z100X01'
}
$conflict = Measure-Queue { param($rows) $rows[13].pins['queue_boundary_tb.out_data']='0Z100X01' }
if ($unknown.summary.status -cne 'inconclusive' -or $unknown.summary.unknownEdges -ne 1 -or
    $unknown.edges[13].fields[0].expected -cne '1Z100X01' -or $unknown.summary.matchedTransfers -ne 15 -or
    $unknown.edges[14].status -cne 'matched' -or $conflict.summary.status -cne 'mismatch') {
    throw 'X/Z must not count as matching data or mask a known incorrect bit.'
}
Write-Host 'PASS Keeps X/Z inconclusive while giving a known differing bit priority'

$outReady = Measure-Queue { param($rows)
    $rows[6].pins['queue_boundary_tb.out_ready']='X'
    $rows[6].channels.output='indeterminate'
}
$inReady = Measure-Queue { param($rows)
    $rows[6].pins['queue_boundary_tb.in_ready']='Z'
    $rows[6].channels.input='indeterminate'
}
if (($outReady.edges[6].reasons -join ',') -cne 'unknown_output_ready,indeterminate_handshake' -or
    $outReady.edges[6].ready -cne '0' -or $outReady.edges[6].expectedReady -cne 'X' -or
    ($inReady.edges[6].reasons -join ',') -cne 'unknown_input_ready,indeterminate_handshake' -or
    $inReady.edges[6].ready -cne 'Z' -or $inReady.edges[6].expectedReady -cne '0') {
    throw 'Confused an unknown predicted ready with an unknown observed ready.'
}
Write-Host 'PASS Distinguishes unknown downstream ready from an undriven input ready'

$held = Measure-Queue { param($rows)
    $rows[6].pins['queue_boundary_tb.out_valid']='Z'
    $rows[7].pins['queue_boundary_tb.out_last']='1'
}
if ($held.summary.status -cne 'mismatch' -or $held.summary.unknownEdges -ne 1 -or $held.summary.mismatchEdges -ne 1 -or
    $held.edges[6].status -cne 'inconclusive' -or $held.edges[6].after -ne 5 -or $held.edges[7].headTick -ne 25000 -or
    $held.edges[7].reasons[0] -cne 'payload_mismatch/queue_boundary_tb.out_last' -or $held.edges[8].headIndex -ne 1) {
    throw 'Unknown valid during a definite stall hid a later known mismatch.'
}
Write-Host 'PASS Preserves ownership on definite no-transfer even if valid is Z'

foreach ($kind in 'empty','withdrawn','reset','transfer','start') {
    $lost = Measure-Queue { param($rows)
        switch ($kind) {
            empty { $rows[1].pins['queue_boundary_tb.out_valid']='1'; $rows[1].channels.output='transfer' }
            withdrawn { $rows[6].pins['queue_boundary_tb.out_valid']='0' }
            reset { $rows[6].pins['queue_boundary_tb.rst_n']='Z' }
            transfer { $rows[8].pins['queue_boundary_tb.in_valid']='X'; $rows[8].channels.input='indeterminate' }
            start { $rows[0].pins['queue_boundary_tb.rst_n']='1'; $rows[0].channels.input='noTransfer'; $rows[0].channels.output='noTransfer' }
        }
    }
    $expected = if ($kind -cin 'empty','withdrawn') { 'mismatch' } else { 'inconclusive' }
    if ($lost.summary.status -cne $expected -or $lost.edges[9].reasons[0] -cne 'awaiting_reset' -or
        $null -ne $lost.edges[9].before -or $lost.edges[32].status -cne 'matched' -or $lost.edges[32].headIndex -ne $ledger.samples.Count-[int]($kind -ceq 'transfer')) {
        throw "Unreliable tracking across $kind."
    }
}
Write-Host 'PASS No bypass, phantom delivery or silent re-synchronization before reset'

foreach ($edit in @(
    {param($f) $f.depth=0}, {param($f) $f.depth=$true}, {param($f) $f.depth=1.5}, {param($f) $f.depth='5'},
    {param($f) $f.other=1}, {param($f) $f.fields=@()}, {param($f) $f.fields=@($f.fields[0])},
    {param($f) $f.fields[0].input=$f.fields[1].input}, {param($f) $f.fields[1].output=$f.fields[0].output},
    {param($f) $f.fields[0].input=$f.fields[0].input.ToUpperInvariant()},
    {param($f,$ch) $ch.input.holdWhileStalled=$false}, {param($f,$ch) $ch.input.payloadMasks=@{mask=1}},
    {param($f,$ch) $ch.output.payloadChangeWhen=@{flag=1}}, {param($f,$ch) $ch.input.holdCancellation=@{rule=1}}
)) {
    $cfg = (Read-QueueData $wave.orderedPipelineLedgerPath).settings
    $domain = (Read-QueueData $wave.handshakeLedgerPath).settings
    & $edit $cfg.fifo $domain.channels
    try {
        $null = Read-RtlOrderedPipelineSettings $cfg @{domains=@{default=$domain}}
        throw 'Malformed FIFO configuration accepted.'
    } catch { if ($_.Exception.Message -cnotlike 'orderedPipeline.fifo*') { throw } }
}
try {
    $null = Measure-Queue {param($rows,$vars) $vars['queue_boundary_tb.out_last'].width=2}
    throw 'Incompatible FIFO pin widths accepted.'
} catch { if ($_.Exception.Message -cnotlike 'FIFO payload width mismatch*') { throw } }
Write-Host 'PASS Rejects invalid depths, ambiguous field mappings, masks, cancellation and unequal pin widths'
Write-Host "Evidence $root"
