#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$fixture = Join-Path $kit 'examples/evaluation/ram'
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('ram-mask-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Run-Trace([string]$Name, [scriptblock]$Edit, [int]$ExpectedExit=0) {
    $copy = [IO.Directory]::CreateDirectory((Join-Path $root "$Name-input")).FullName
    foreach ($file in 'byte_ram.sv','byte_ram_wave_tb.sv','byte_ram_wave_observer.sv','byte_ram_high_byte_tb.sv') {
        Copy-Item -LiteralPath (Join-Path $fixture $file) -Destination $copy
    }
    $config = Read-Data (Join-Path $fixture 'waveform.json')
    if ($Edit) { $null = & $Edit $config }
    $path = Join-Path $copy 'waveform.json'
    [IO.File]::WriteAllText($path,($config | ConvertTo-Json -Depth 18))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Name) -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $status = if ($ExpectedExit) { 'error' } else { 'passed' }
    if ($code -ne $ExpectedExit -or $run.status -cne $status) {
        throw "$Name returned $code and $($run.status). $($run.error) $($run.initial.diagnostic) $($run.runDirectory)"
    }
    return $run
}
function Read-Ledger($Run, [string]$Scale, [int]$Matched, [int]$Unavailable) {
    $wave = $Run.waveformAcceptance
    if ($Run.validation.status -cne 'passed' -or $wave.status -cne 'ready' -or $wave.sampleCount -ne 16 -or $wave.vcdValueChecks -ne 144 -or
        $wave.vcdEdgeChecks -ne 16 -or $wave.timescale -cne $Scale) {
        throw "Missing accepted RAM byte-mask trace. $($wave.diagnostic) $($Run.runDirectory)"
    }
    $ledger = Read-Data $wave.ramTransactionLedgerPath
    $source = Read-Data $wave.handshakeLedgerPath
    if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or
        $ledger.vcdSha256 -cne $source.vcdSha256 -or $ledger.rtlSha256 -cne $wave.rtlSha256 -or
        $ledger.testInputSha256 -cne $wave.testInputSha256 -or $ledger.sampling -cne 'pre_edge' -or
        $ledger.settings.write.bitsPerLane -ne 8 -or $ledger.settings.write.mask -cne 'byte_ram_wave_tb.wr_mask') {
        throw 'RAM byte-mask evidence must be tied to its declared pin and accepted replay inputs.'
    }
    $counts = @{writes=6; uncertainWrites=2; maskedOffWrites=1; requests=9; responses=9; paired=9;
        matched=$Matched; mismatched=0; unavailable=$Unavailable}
    foreach ($key in $counts.Keys) {
        if ($ledger.counts[$key] -ne $counts[$key] -or $wave.ramTransactionCounts[$key] -ne $counts[$key]) {
            throw "$key differs from expected capture count $($counts[$key])."
        }
    }
    $pins = @{}
    foreach ($row in $source.domains.ram.samples) { $pins[[decimal]$row.tick] = $row.pins }
    foreach ($write in $ledger.writes) {
        $observed = $pins[[decimal]$write.tick]
        if ($observed.'byte_ram_wave_tb.wr_addr' -cne $write.addressBits -or
            $observed.'byte_ram_wave_tb.wr_mask' -cne $write.maskBits -or
            $observed.'byte_ram_wave_tb.wr_data' -cne $write.dataBits) {
            throw "Write tick $($write.tick) differs from its sampled pins."
        }
    }
    foreach ($tx in $ledger.transactions) {
        if ($tx.addressBits -cne $pins[[decimal]$tx.requestTick].'byte_ram_wave_tb.rd_addr' -or
            $tx.response.dataBits -cne $pins[[decimal]$tx.response.tick].'byte_ram_wave_tb.rd_data') {
            throw "Request tick $($tx.requestTick) or its response differs from the sampled pins."
        }
    }
    return $ledger
}
function Assert-WriteFirst($Run, [string]$Scale) {
    $ledger = Read-Ledger $Run $Scale 4 5
    $rows = $ledger.transactions
    $tick = @{low=(ConvertTo-RtlVcdTick 46 'ns' $Scale); high=(ConvertTo-RtlVcdTick 26 'ns' $Scale)
        collision=(ConvertTo-RtlVcdTick 66 'ns' $Scale); after=(ConvertTo-RtlVcdTick 76 'ns' $Scale)
        none=(ConvertTo-RtlVcdTick 86 'ns' $Scale); mask=(ConvertTo-RtlVcdTick 96 'ns' $Scale)
        address=(ConvertTo-RtlVcdTick 116 'ns' $Scale); xz=(ConvertTo-RtlVcdTick 146 'ns' $Scale)}
    if ($rows[0].expected.dataBits -cne '0001001010011010' -or $rows[0].expected.origin -or
        $rows[0].expected.lanes[0].lane -ne 0 -or $rows[0].expected.lanes[0].writeTick -ne $tick.low -or
        $rows[0].expected.lanes[1].lane -ne 1 -or $rows[0].expected.lanes[1].writeTick -ne $tick.high -or
        $rows[1].collision -cne 'same_address' -or $rows[1].expected.dataBits -cne '1011110010011010' -or
        $rows[1].expected.lanes[1].writeTick -ne $tick.collision -or $rows[1].expected.lanes[0].writeTick -ne $tick.low -or
        $rows[1].response.tick -ne $tick.after -or $rows[2].expected.lanes[0].writeTick -ne $tick.after) {
        throw 'Lane zero order, write-first forwarding or immutable read-request snapshot is incorrect.'
    }
    $noop = $ledger.writes | Where-Object { $_.tick -eq $tick.none }
    if ($noop.status -cne 'masked_off' -or $noop.maskBits -cne '00' -or $noop.addressBits -cne 'X0' -or
        $rows[2].collision -cne 'none' -or $rows[2].expected.dataBits -cne '1011110011011110') {
        throw 'A zero mask must preserve both byte origins and create no collision.'
    }
    if ($rows[3].expected.lanes[0].dataBits -cne '01010110' -or $rows[3].expected.lanes[0].writeTick -ne $tick.mask -or
        $rows[3].expected.lanes[1].reason -cne 'uncertain_write' -or $null -ne $rows[3].expected.lanes[1].dataBits -or
        ($rows[3].response.lanes.status -join ',') -cne 'matched,unavailable' -or
        $rows[5].collision -cne 'possible' -or $rows[5].expected.lanes[1].writeTick -ne $tick.address -or
        $rows[6].expected.lanes[0].dataBits -cne '01111000' -or $rows[6].expected.lanes[1].writeTick -ne $tick.address -or
        $rows[7].expected.lanes[1].writeTick -ne $tick.mask -or
        $rows[8].expected.lanes[1].writeTick -ne $tick.xz -or $rows[8].response.dataBits -cne '1010XZ0101010110' -or
        $rows[8].response.dataStatus -cne 'matched') {
        throw 'Uncertain mask or address lost a definite byte, or literal X/Z did not survive.'
    }
    $table = [IO.File]::ReadAllLines($Run.waveformAcceptance.stimulusPath)
    if ($table -cnotcontains '| 56 ns | 00 | 未指定 | lane 0 · 46 ns，lane 1 · 26 ns | 0001001010011010 | 66 ns | 0001001010011010 | matched |' -or
        $table -cnotcontains '| 96 ns | 00 | 未指定 | 96 ns | lane 0=01010110，lane 1=未指定 (uncertain_write) | 106 ns | 1011110001010110 | unavailable |') {
        throw 'The review table must identify distinct byte sources and unobservable expectations.'
    }
    return $ledger
}

$initial = Run-Trace 'icarus' $null
$masked = Assert-WriteFirst $initial '1ps'
Write-Host 'PASS Builds a write-first snapshot from separate byte writes bound to the accepted VCD'
Write-Host 'PASS A zero mask cannot collide and uncertainty is limited to possible addresses and enabled bytes'
Write-Host 'PASS The review table shows separate source ticks and retains literal X/Z'

$readFirst = Run-Trace 'read-first' {
    param($config)
    $config.waveformAcceptance.ramTransactions.readDuringWrite = 'read_first'
    $config.parameters.WRITE_FIRST = 0
    $config.validation.parameters.WRITE_FIRST = 0
}
$rows = (Read-Ledger $readFirst '1ps' 6 3).transactions
if ($rows[1].expected.dataBits -cne '0001001010011010' -or $rows[1].expected.lanes[1].writeTick -ne 26000 -or
    $rows[3].expected.dataBits -cne '1011110011011110' -or $rows[5].expected.dataBits -cne '0101011001111000') {
    throw 'A read-first response must retain the earlier word across a possible same-cycle write.'
}
Write-Host 'PASS Read-first preserves the previous word across definite and possible masked collisions'

$unspecified = Run-Trace 'unspecified' { param($config) $config.waveformAcceptance.ramTransactions.readDuringWrite = 'unspecified' }
$rows = (Read-Ledger $unspecified '1ps' 3 6).transactions
if ($rows[1].expected.lanes[1].reason -cne 'unspecified_collision' -or $rows[1].expected.lanes[0].dataBits -cne '10011010' -or
    ($rows[1].response.lanes.status -join ',') -cne 'matched,unavailable' -or
    $rows[2].response.dataStatus -cne 'matched') {
    throw 'Unspecified collision policy should suppress only the affected byte.'
}
Write-Host 'PASS Unspecified collision leaves the untouched byte independently comparable'

$editedResponse = [ordered]@{dataBits='1011110001010111'}
if ((Compare-RtlRamReadResponse $masked.transactions[3].expected $editedResponse 8) -cne 'mismatch' -or
    ($editedResponse.lanes.status -join ',') -cne 'mismatch,unavailable') {
    throw 'A missing lane expectation must not suppress a definite mismatch in the other lane.'
}
Write-Host 'PASS A definite byte mismatch takes precedence over incomplete word evidence'

$badPin = Run-Trace 'missing-mask-pin' { param($config) $config.waveformAcceptance.ramTransactions.write.mask='byte_ram_wave_tb.rd_data' } 2
if ($badPin.error -cnotmatch 'ramTransactions.write requires .* to be listed in payload' -or $badPin.initial) {
    throw 'The mask must use a pin that belongs to the write payload.'
}
$badLayout = (Run-Trace 'wrong-lane-size' { param($config) $config.waveformAcceptance.ramTransactions.write.bitsPerLane=7 }).waveformAcceptance
if ($badLayout.status -cne 'invalid_evidence' -or $badLayout.diagnostic -cne 'RAM transaction write data width must equal write mask width times bitsPerLane.' -or
    $badLayout.ramTransactionLedgerPath -or $badLayout.vcdPath -or ![IO.File]::Exists($badLayout.diagnosticVcdPath)) {
    throw 'A lane size and signal width mismatch must retain diagnostics without publishing artifacts.'
}
Write-Host 'PASS Rejects mask pins outside the write payload and inconsistent lane widths'

if ($ModelSimBin) {
    $native = Run-Trace 'modelsim' { param($config) $config.simulator=@{engine='modelsim';binDirectory=$ModelSimBin} }
    $null = Assert-WriteFirst $native '1fs'
    Write-Host 'PASS ModelSim reproduces the same byte provenance at its native timebase'
}
Write-Host "Evidence $root"
