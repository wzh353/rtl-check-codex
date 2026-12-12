#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$fixture = Join-Path $kit 'examples/evaluation/ram-no-change'
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('ram-no-change-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Run-Trace([string]$Name, [scriptblock]$Edit) {
    $copy = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $copy -Recurse
    $path = Join-Path $copy 'rtlcheck.json'
    if ($Edit) {
        $config = Read-Data $path
        $null = & $Edit $config
        [IO.File]::WriteAllText($path,($config | ConvertTo-Json -Depth 18))
    }
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Name) -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or $run.validation.status -cne 'passed' -or
        ![IO.File]::ReadAllText($run.validation.simulate.stdout).Contains('NO_CHANGE_MATRIX_PASS checks=144')) {
        throw "$Name returned $code and $($run.status). $($run.error) $($run.initial.diagnostic) $($run.runDirectory)"
    }
    return $run
}
function Read-Capture($Run, [string]$Scale, [int]$Matched, [int]$Mismatched, [int]$Unavailable) {
    $wave = $Run.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.sampleCount -ne 25 -or $wave.vcdValueChecks -ne 225 -or
        $wave.vcdEdgeChecks -ne 25 -or $wave.timescale -cne $Scale -or $wave.randomSeeds.status -cne 'not_used') {
        throw "Missing accepted no-change capture. $($wave.diagnostic) $($Run.runDirectory)"
    }
    $ledger = Read-Data $wave.ramTransactionLedgerPath
    $source = Read-Data $wave.handshakeLedgerPath
    if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or $ledger.vcdSha256 -cne $source.vcdSha256 -or
        $ledger.rtlSha256 -cne $wave.rtlSha256 -or $ledger.testInputSha256 -cne $wave.testInputSha256 -or
        $ledger.sampling -cne 'pre_edge' -or $ledger.settings.readDuringWrite -cne 'no_change') {
        throw 'No-change capture is not tied to its accepted waveform and inputs.'
    }
    $counts = @{writes=8; uncertainWrites=2; maskedOffWrites=1; requests=16; responses=16; paired=16;
        matched=$Matched; mismatched=$Mismatched; unavailable=$Unavailable; heldCaptures=7; uncertainCaptures=2}
    foreach ($key in $counts.Keys) {
        if ($ledger.counts[$key] -ne $counts[$key] -or $wave.ramTransactionCounts[$key] -ne $counts[$key]) {
            throw "$key differs from the expected value $($counts[$key])."
        }
    }
    $samplesByTick = @{}
    foreach ($sample in $source.domains.ram.samples) { $samplesByTick[[decimal]$sample.tick] = $sample }
    foreach ($tx in $ledger.transactions) {
        $request = $samplesByTick[[decimal]$tx.requestTick]
        $response = $samplesByTick[[decimal]$tx.response.tick]
        if ($request.channels.requests -cne 'transfer' -or $tx.addressBits -cne $request.pins.'ram_no_change_tb.rd_addr' -or
            $response.channels.responses -cne 'transfer' -or $tx.response.dataBits -cne $response.pins.'ram_no_change_tb.rsp_data') {
            throw "The transaction at $($tx.requestTick) differs from the sampled pins."
        }
    }
    return $ledger
}
function Assert-Directed($Run,[string]$Scale) {
    $ledger = Read-Capture $Run $Scale 13 0 3
    $rows = $ledger.transactions
    $ns = ConvertTo-RtlVcdTick 1 'ns' $Scale
    $hold = $rows[3]
    if ($rows[0].capture.source.kind -cne 'reset' -or $rows[0].capture.source.tick / $ns -ne 16 -or
        $rows[0].expected.dataBits -cne '0101101010100101' -or $rows[1].capture.source.tick / $ns -ne 16 -or
        $hold.capture.action -cne 'held' -or $hold.requestTick / $ns -ne 66 -or $hold.addressBits -cne '01' -or
        $hold.capture.source.addressBits -cne '00' -or $hold.capture.source.tick / $ns -ne 56 -or
        $hold.expected.origin.tick / $ns -ne 26 -or $hold.expected.dataBits -cne '0001001000110100' -or
        $rows[2].response.tick / $ns -ne 86 -or $hold.response.tick / $ns -ne 96 -or
        $rows[4].capture.source.tick / $ns -ne 56 -or $rows[4].response.dataBits -cne $hold.response.dataBits -or
        $rows[5].expected.dataBits -cne '0001001010111011' -or $rows[6].collision -cne 'none' -or
        $rows[6].expected.dataBits -cne '1010101100110100') {
        throw 'A whole output hold must use the previous capture, even when that read has not delivered.'
    }
    $agree = $rows[7]
    $partial = $rows[8]
    if ($agree.capture.action -cne 'uncertain' -or $agree.capture.priorSource.tick / $ns -ne 96 -or
        $agree.expected.dataBits -cne '1010101100110100' -or $agree.response.dataStatus -cne 'matched' -or
        $partial.expected.lanes[0].reason -cne 'possible_collision' -or $null -ne $partial.expected.lanes[0].dataBits -or
        $partial.expected.lanes[0].alternatives.heldBits -cne '00110100' -or
        $partial.expected.lanes[0].alternatives.storedBits -cne '11001100' -or
        $partial.expected.lanes[1].dataBits -cne '10101011' -or $null -ne $partial.expected.lanes[1].writeTick -or
        ($partial.response.lanes.status -join ',') -cne 'unavailable,matched' -or
        $rows[9].capture.source.kind -cne 'uncertain_read' -or $rows[9].capture.source.tick / $ns -ne 116 -or
        $rows[9].response.dataStatus -cne 'unavailable' -or $rows[11].capture.source.tick / $ns -ne 136) {
        throw 'Possible hold must compare only agreeing lanes and retain incomplete capture evidence.'
    }
    if ($rows[13].capture.source.kind -cne 'reset' -or $rows[13].capture.source.tick / $ns -ne 196 -or
        $rows[13].expected.dataBits -cne '0101101010100101' -or $rows[14].expected.dataBits -cne '1100001111010100' -or
        $rows[15].expected.lanes[0].writeTick / $ns -ne 26 -or $rows[15].expected.lanes[1].reason -cne 'uncertain_write') {
        throw 'The reset output and retained RAM contents must have separate provenance.'
    }
    $lines = [IO.File]::ReadAllLines($Run.waveformAcceptance.stimulusPath)
    if ($lines -cnotcontains '| 66 ns | 01 | 未指定 | 26 ns | 0001001000110100 | 96 ns | 0001001000110100 | matched | 保持 56 ns 的读捕获，地址 00 |') {
        throw 'The review table must show the capture source separately from the response sample and write.'
    }
    return $ledger
}

$original = Run-Trace 'icarus' $null
$null = Assert-Directed $original '1ps'
Write-Host 'PASS Holds the earlier read capture across masked collisions before that read response retires'
Write-Host 'PASS Preserves agreeing lanes across a possible collision and carries ambiguity through a later hold'
Write-Host 'PASS Separates read output reset from retained RAM contents and reports the capture source'

$unseeded = Run-Trace 'without-output-reset' { param($config) $config.waveformAcceptance.ramTransactions.Remove('readResetBits') }
$unknown = (Read-Capture $unseeded '1ps' 10 0 6).transactions
if ($unknown[0].expected.reason -cne 'reset_output_unspecified' -or $unknown[1].expected.reason -cne 'reset_output_unspecified' -or
    $unknown[13].expected.reason -cne 'reset_output_unspecified' -or $unknown[0].response.dataBits -cne '0101101010100101' -or
    $unknown[0].response.dataStatus -cne 'unavailable' -or $unknown[3].response.dataStatus -cne 'matched') {
    throw 'An observed reset value must not teach the expected model without a declared value.'
}
$wrong = Run-Trace 'wrong-output-reset' { param($config) $config.waveformAcceptance.ramTransactions.readResetBits='0000000000000000' }
$mismatch = (Read-Capture $wrong '1ps' 10 3 3).transactions
if ($mismatch[0].response.dataStatus -cne 'mismatch' -or $mismatch[1].response.dataStatus -cne 'mismatch' -or
    $mismatch[13].response.dataStatus -cne 'mismatch' -or $mismatch[1].expected.dataBits -cne '0000000000000000') {
    throw 'Changing the reference value must produce diagnostics without changing the original assertions.'
}
Write-Host 'PASS Takes reset expectations from the declaration and leaves the independent assertions authoritative'

$badWidth = (Run-Trace 'wrong-reset-width' { param($config) $config.waveformAcceptance.ramTransactions.readResetBits='10100101' }).waveformAcceptance
if ($badWidth.status -cne 'invalid_evidence' -or
    $badWidth.diagnostic -cne 'RAM transaction readResetBits must match the response data width.' -or
    $badWidth.ramTransactionLedgerPath -or $badWidth.vcdPath -or ![IO.File]::Exists($badWidth.diagnosticVcdPath)) {
    throw 'Width error must preserve diagnostic replay without publishing an accepted ledger.'
}
Write-Host 'PASS Rejects a reset value width that differs from the captured read port'

$fine = Run-Trace 'finer-lanes' {
    param($config)
    $config.waveformAcceptance.ramTransactions.addressing=@{bitsPerLane=4}
}
$fineLedger = Read-Capture $fine '1ps' 13 0 3
if ($fineLedger.layout.lanesPerMaskBit -ne 2 -or $fineLedger.transactions[0].expected.lanes.Count -ne 4 -or
    ($fineLedger.transactions[8].response.lanes.status -join ',') -cne 'unavailable,unavailable,matched,matched') {
    throw 'Output hold must also support grouped mask bits and narrower evidence lanes.'
}
Write-Host 'PASS Preserves output reset and agreement across finer-grained lanes'

$arguments = @('-Mode','testbench','-ReuseControls','-Manifest',(Join-Path $kit 'examples/evaluation/ram-no-change.json'),
    '-OutDir',(Join-Path $root 'matrix'),'-Json')
$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @arguments
$code = $LASTEXITCODE
$matrix = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.cases.Count -ne 2 -or
    ($matrix.cases.detection.outcome -join ',') -cne 'public_detected,public_detected' -or
    ($matrix.cases.observedFailure.assertion.simulationTime -join ',') -cne '56000,126000') {
    throw "The no-change exercise did not distinguish two different faulty capture policies. $($matrix.runDirectory)"
}
Write-Host 'PASS Detects read-first substitution and an incorrect hold on a zero write mask'

if ($ModelSimBin) {
    $native = Run-Trace 'modelsim' { param($config) $config.simulator=@{engine='modelsim'; binDirectory=$ModelSimBin} }
    $null = Assert-Directed $native '1fs'
    Write-Host 'PASS ModelSim reproduces output hold provenance with native simulation timestamps'
}
Write-Host "Evidence $root"
