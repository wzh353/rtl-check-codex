#requires -Version 7.2
param([string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$fixture = Join-Path $kit 'examples/evaluation/ram-response'
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('ram-transactions-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Run-Trace([string]$Name,[scriptblock]$Edit,[int]$ExpectedExit=0) {
    $copy = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $copy -Recurse
    $path = Join-Path $copy 'provenance.json'
    if ($Edit) {
        $config = Read-Data $path
        $null = & $Edit $config
        [IO.File]::WriteAllText($path,($config | ConvertTo-Json -Depth 18))
    }
    $raw = & pwsh -NoProfile -File $cli check -Config $path -OutDir (Join-Path $root $Name) -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $status = if ($ExpectedExit -eq 0) { 'passed' } else { 'error' }
    if ($code -ne $ExpectedExit -or $run.status -cne $status) {
        throw "$Name returned $code and $($run.status). $($run.error) $($run.initial.diagnostic) $($run.runDirectory)"
    }
    return $run
}
function Read-Capture($Run,[string]$Scale) {
    $wave = $Run.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.timescale -cne $Scale -or $wave.sampleCount -ne 38 -or
        $wave.vcdValueChecks -ne 380 -or $wave.vcdEdgeChecks -ne 38) {
        throw "Missing accepted RAM trace. $($wave.diagnostic) $($Run.runDirectory)"
    }
    $ledger = Read-Data $wave.ramTransactionLedgerPath
    $source = Read-Data $wave.handshakeLedgerPath
    $hash = (Get-FileHash -LiteralPath $wave.vcdPath).Hash
    if ($ledger.vcdSha256 -cne $hash -or $source.vcdSha256 -cne $hash -or $ledger.timescale -cne $Scale -or
        $ledger.testInputSha256 -cne $wave.testInputSha256 -or $ledger.rtlSha256 -cne $wave.rtlSha256 -or
        $ledger.settings.domain -cne 'ram' -or $ledger.sourceLedger -cne 'handshakes.json' -or $ledger.sampling -cne 'pre_edge') {
        throw 'RAM provenance must point to the accepted waveform, inputs and handshake domain.'
    }
    return $ledger
}
function Assert-Counts($Run,$Ledger,$Expected) {
    foreach ($key in $Expected.Keys) {
        if ($Ledger.counts[$key] -ne $Expected[$key] -or $Run.waveformAcceptance.ramTransactionCounts[$key] -ne $Expected[$key]) {
            throw "RAM report and ledger disagree on $key. $($Run.runDirectory)"
        }
    }
}

function Assert-Directed($Run,[string]$Timescale) {
    $ledger = Read-Capture $Run $Timescale
    $wave = $Run.waveformAcceptance
    Assert-Counts $Run $ledger @{
        writes=7;uncertainWrites=2;requests=14;responses=11;paired=9;matched=5;mismatched=1;unavailable=3;
        discarded=0;unpairedRequests=4;unpairedResponses=2;pendingAtEnd=1
    }
    $source = (Read-Data $wave.handshakeLedgerPath).domains.ram
    $header = Read-RtlWaveformAcceptanceVcd $wave.vcdPath $wave.signals
    $records = @(foreach ($row in $source.samples) {
        @{tick=$row.tick;kind='RAM transactions';values=$row.pins;edge=$source.edge}
    })
    if ((Confirm-RtlVcdRecords $wave.vcdPath $header $records -TrackEdges) -ne 456) {
        throw 'The raw RAM write, request and response evidence differs from the VCD.'
    }
    $byTick = @{}
    foreach ($row in $source.samples) { $byTick[[decimal]$row.tick] = $row }
    foreach ($tx in $ledger.transactions) {
        $atRequest = $byTick[[decimal]$tx.requestTick]
        if ($atRequest.channels.requests -cne 'transfer' -or $atRequest.pins.'ram_provenance_tb.req_addr' -cne $tx.addressBits -or
            $atRequest.pins.'ram_provenance_tb.req_tag' -cne $tx.tagBits) { throw "Wrong request evidence at tick $($tx.requestTick)." }
        if ($tx.response) {
            $atResponse = $byTick[[decimal]$tx.response.tick]
            if ($atResponse.channels.responses -cne 'transfer' -or $atResponse.pins.'ram_provenance_tb.rsp_data' -cne $tx.response.dataBits -or
                $atResponse.pins.'ram_provenance_tb.rsp_tag' -cne $tx.response.tagBits) { throw "Wrong response evidence at tick $($tx.response.tick)." }
        }
        if ($tx.expected.origin) {
            $origin = $tx.expected.origin
            $atWrite = $byTick[[decimal]$origin.tick]
            if ($atWrite.channels.writes -cne $origin.transfer -or $atWrite.pins.'ram_provenance_tb.wr_addr' -cne $origin.addressBits -or
                $atWrite.pins.'ram_provenance_tb.wr_data' -cne $origin.dataBits) { throw "Wrong write evidence at tick $($origin.tick)." }
        }
    }
    $rows = $ledger.transactions
    $fourState = $rows[0]
    if ($fourState.expected.dataBits -cne '1010XZ01' -or $fourState.response.dataBits -cne '1010XZ01' -or
        $fourState.response.dataStatus -cne 'matched' -or $fourState.expected.origin.tick -ne (ConvertTo-RtlVcdTick 56 'ns' $Timescale)) {
        throw 'X and Z at a known word address must retain their distinct bit values.'
    }
    if ($rows[1].expected.origin.tick -ne (ConvertTo-RtlVcdTick 46 'ns' $Timescale) -or $rows[1].expected.dataBits -cne '00110011' -or
        $rows[2].expected.origin.addressBits -cne 'X1' -or $rows[2].expected.reason -cne 'uncertain_write' -or
        $null -ne $rows[2].expected.dataBits -or $rows[4].expected.origin.transfer -cne 'indeterminate' -or
        $rows[4].response.dataStatus -cne 'unavailable' -or $rows[4].expected.origin.tick -ne (ConvertTo-RtlVcdTick 126 'ns' $Timescale) -or
        $rows[12].addressBits -cne 'X0' -or $rows[12].expected.reason -cne 'unknown_read_address' -or $rows[12].response.dataBits -cne 'XXXXXXXX') {
        throw 'Uncertain writes must affect compatible addresses and preserve known disjoint writes.'
    }
    if ($rows[5].collision -cne 'same_address' -or $rows[5].expected.origin.tick -ne (ConvertTo-RtlVcdTick 166 'ns' $Timescale) -or
        $rows[5].expected.dataBits -cne '01100110' -or $rows[5].response.tick -ne (ConvertTo-RtlVcdTick 186 'ns' $Timescale) -or
        $rows[6].response.tick -ne (ConvertTo-RtlVcdTick 216 'ns' $Timescale) -or $rows[6].response.dataStatus -cne 'matched' -or
        $rows[7].end.reason -cne 'uncertain_request' -or $rows[7].end.tick -ne $rows[6].response.tick -or
        $rows[8].state -cne 'unpaired' -or $rows[9].response.tagStatus -cne 'mismatch' -or $rows[9].response.dataStatus -cne 'matched' -or
        $rows[9].expected.origin.tick -ne (ConvertTo-RtlVcdTick 176 'ns' $Timescale) -or
        $rows[10].end.reason -cne 'unknown_reset' -or $rows[11].end.reason -cne 'uncertain_response' -or
        $rows[13].state -cne 'pending_at_end' -or $rows[13].end.tick -ne (ConvertTo-RtlVcdTick 386 'ns' $Timescale) -or
        ($ledger.unpairedResponses.reason -join ',') -cne 'uncertain_request,uncertain_response') {
        throw 'RAM response ordering, snapshot, reset or end-of-window evidence differs.'
    }
    $table = [IO.File]::ReadAllLines($wave.stimulusPath)
    foreach ($line in @(
        '| 66 ns | 11 | 001 | 56 ns | 1010XZ01 | 86 ns | 1010XZ01 | matched |',
        '| 106 ns | 01 | 011 | 96 ns | 未指定 (uncertain_write) | 126 ns | 00100010 | unavailable |',
        '| 166 ns | 00 | 110 | 166 ns | 01100110 | 186 ns | 01100110 | matched |',
        '| 246 ns | 00 | 111 | 176 ns | 01110111 | 266 ns | 01110111 | matched，标签失配 |'
    )) {
        if ($table -cnotcontains $line) { throw "The generated stimulus table is missing $line" }
    }
}

$initial = Run-Trace 'icarus' $null
Assert-Directed $initial '1ps'
Write-Host 'PASS Preserves exact X and Z bits on known-address writes and responses'
Write-Host 'PASS Invalidates only compatible addresses on uncertain writes and records the original pins'
Write-Host 'PASS Pairs the definite response before losing ordering and recovers after an observed reset'

$readFirst = Run-Trace 'read-first' { param($config) $config.waveformAcceptance.ramTransactions.readDuringWrite='read_first' }
$ledger = Read-Capture $readFirst '1ps'
Assert-Counts $readFirst $ledger @{matched=4;mismatched=2;unavailable=3}
if ($ledger.transactions[5].expected.origin.tick -ne 26000 -or $ledger.transactions[5].expected.dataBits -cne '00010001' -or
    $ledger.transactions[5].response.dataBits -cne '01100110' -or $ledger.transactions[5].response.dataStatus -cne 'mismatch') {
    throw 'Read-first must compare with the older accepted write while preserving the actual response and original test outcome.'
}
$unspecified = Run-Trace 'unspecified' { param($config) $config.waveformAcceptance.ramTransactions.readDuringWrite='unspecified' }
$ledger = Read-Capture $unspecified '1ps'
Assert-Counts $unspecified $ledger @{matched=4;mismatched=1;unavailable=4}
if ($ledger.transactions[5].expected.reason -cne 'unspecified_collision' -or $null -ne $ledger.transactions[5].expected.dataBits -or
    $ledger.transactions[5].response.dataStatus -cne 'unavailable') { throw 'An unspecified collision must leave the expected data unassigned.' }
Write-Host 'PASS Supports read-first, write-first and unspecified collision diagnostics'

$forget = Run-Trace 'forget-memory' {
    param($config)
    $config.waveformAcceptance.ramTransactions.retainMemoryOnReset=$false
}
$ledger = Read-Capture $forget '1ps'
if ($ledger.transactions[9].expected.reason -cne 'no_known_value' -or $null -ne $ledger.transactions[9].expected.origin -or
    $ledger.transactions[9].response.tagStatus -cne 'mismatch' -or $ledger.transactions[9].response.dataStatus -cne 'unavailable' -or
    $ledger.transactions[13].expected.reason -cne 'no_known_value') { throw 'A reset which invalidates memory knowledge must not erase tag evidence.' }
Write-Host 'PASS Respects the reset memory policy while independently checking tags'

$tags = Run-Trace 'without-tags' {
    param($config)
    $config.waveformAcceptance.ramTransactions.request.Remove('tag')
    $config.waveformAcceptance.ramTransactions.response.Remove('tag')
}
$ledger = Read-Capture $tags '1ps'
Assert-Counts $tags $ledger @{matched=6;mismatched=0;unavailable=3}
if ($ledger.transactions[9].response.tagStatus -cne 'not_configured' -or $null -ne $ledger.transactions[9].response.tagBits) {
    throw 'Optional tags should be omitted together.'
}
Write-Host 'PASS Supports complete in-order data pairing without optional tag pins'

$unanchored = Run-Trace 'without-reset' { param($config) $config.waveformAcceptance.handshakes.domains.ram.Remove('reset') }
$ledger = Read-Capture $unanchored '1ps'
Assert-Counts $unanchored $ledger @{paired=0;unpairedRequests=14;unpairedResponses=11;pendingAtEnd=0}
if ($ledger.transactions[0].end.reason -cne 'before_observed_reset' -or
    $ledger.unpairedResponses[0].reason -cne 'before_observed_reset') {
    throw 'RAM pairing requires an observed reset anchor.'
}
Write-Host 'PASS Preserves unpaired requests and responses before an observed reset'

$invalid = Run-Trace 'cross-domain' {
    param($config)
    $domains = $config.waveformAcceptance.handshakes.domains
    $port = $domains.ram
    $domains.other = @{location=$port.location;reset=$port.reset;channels=@{responses=$port.channels.responses}}
    $port.channels.Remove('responses')
} 2
if ($invalid.error -cne 'ramTransactions channels must be in one configured handshake domain.' -or $invalid.initial -or
    $invalid.waveformAcceptance) { throw 'Cross-domain RAM settings must fail before simulation.' }
Write-Host 'PASS Rejects cross-domain RAM channel binding'

$width = (Run-Trace 'wrong-width' {
    param($config)
    $config.waveformAcceptance.ramTransactions.response.data='ram_provenance_tb.rsp_tag'
}).waveformAcceptance
if ($width.status -cne 'invalid_evidence' -or
    $width.diagnostic -cne 'RAM transaction address, data and tag pairs must have matching VCD widths.' -or
    $width.ramTransactionLedgerPath -or $width.vcdPath -or ![IO.File]::Exists($width.diagnosticVcdPath)) {
    throw 'A width mismatch must retain diagnostic evidence and publish no RAM ledger.'
}
Write-Host 'PASS Rejects mismatched VCD widths without publishing a RAM ledger'

$off = (Run-Trace 'opt-out' { param($config) $config.waveformAcceptance.Remove('ramTransactions') }).waveformAcceptance
if ($off.status -cne 'ready' -or $off.Contains('ramTransactionLedgerPath') -or
    [IO.File]::Exists((Join-Path (Split-Path -Parent $off.vcdPath) 'ram-transactions.json'))) {
    throw 'Ordinary waveform capture must work with RAM transactions omitted.'
}
Write-Host 'PASS Keeps accepted waveform and handshakes available with RAM export omitted'

if ($ModelSimBin) {
    $native = Run-Trace 'modelsim' { param($config) $config.simulator=@{engine='modelsim';binDirectory=$ModelSimBin} }
    Assert-Directed $native '1fs'
    Write-Host 'PASS ModelSim reproduces the same raw and derived RAM evidence at its native timebase'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }
Write-Host "Evidence $root"
