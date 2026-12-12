#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$examples = Join-Path $kit 'examples/evaluation'
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('ram-mixed-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Run-Trace([string]$Name, [switch]$WideWrite, [scriptblock]$Edit) {
    $relativeConfig = if ($WideWrite) { 'mixed-width-ram-narrow-read.json' } else { 'mixed-width-ram/provenance.json' }
    $inputPath = Join-Path $examples $relativeConfig
    $inputRoot = Split-Path -Parent $inputPath
    $config = Read-Data $inputPath
    if ($Edit) { $null = & $Edit $config }
    $copy = [IO.Directory]::CreateDirectory((Join-Path $root "$Name-input")).FullName
    $inputs = $config.sources + $config.testbenches + $config.validation.testbenches + $config.waveformAcceptance.observer
    if ($config['specification']) { $inputs += $config.specification }
    foreach ($file in $inputs) {
        $destination = Join-Path $copy $file
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $destination))
        Copy-Item -LiteralPath (Join-Path $inputRoot $file) -Destination $destination
    }
    $path = Join-Path $copy 'trace.json'
    [IO.File]::WriteAllText($path,($config | ConvertTo-Json -Depth 18))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Name) -TimeoutSeconds 120 -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or $run.validation.status -cne 'passed') {
        throw "$Name returned $code and $($run.status). $($run.error) $($run.initial.diagnostic) $($run.runDirectory)"
    }
    return $run
}

function Read-Capture($Run, [string]$Scale, [int]$Samples) {
    $wave = $Run.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.sampleCount -ne $Samples -or $wave.vcdValueChecks -ne 9 * $Samples -or
        $wave.vcdEdgeChecks -ne $Samples -or $wave.timescale -cne $Scale -or $wave.randomSeeds.status -cne 'not_used') {
        throw "Missing accepted mixed-width trace. $($wave.diagnostic) $($Run.runDirectory)"
    }
    $ledger = Read-Data $wave.ramTransactionLedgerPath
    $source = Read-Data $wave.handshakeLedgerPath
    if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or $ledger.vcdSha256 -cne $source.vcdSha256 -or
        $ledger.rtlSha256 -cne $wave.rtlSha256 -or $ledger.testInputSha256 -cne $wave.testInputSha256 -or
        $ledger.sampling -cne 'pre_edge' -or $ledger.layout.wordAddressWidth -ne 6) {
        throw 'Mixed-width ledger does not identify the accepted replay or word address width.'
    }
    foreach ($key in $ledger.counts.Keys) {
        if ($ledger.counts[$key] -ne $wave.ramTransactionCounts[$key]) { throw "Report count $key differs from the ledger." }
    }
    $samplesByTick = @{}
    foreach ($sample in $source.domains.ram.samples) { $samplesByTick[[decimal]$sample.tick] = $sample }
    foreach ($write in $ledger.writes) {
        $pins = $samplesByTick[[decimal]$write.tick].pins
        if ($pins.'mixed_width_ram_trace_tb.wr_addr' -cne $write.addressBits -or
            $pins.'mixed_width_ram_trace_tb.wr_data' -cne $write.dataBits -or
            ($write.Contains('maskBits') -and $pins.'mixed_width_ram_trace_tb.wr_mask' -cne $write.maskBits)) {
            throw "Write tick $($write.tick) differs from the captured pins."
        }
    }
    return $ledger
}

function Assert-WideRead($Run,[string]$Scale) {
    $ledger = Read-Capture $Run $Scale 16
    $rows = $ledger.transactions
    $ns = ConvertTo-RtlVcdTick 1 'ns' $Scale
    $origins = @($rows[0].expected.lanes | ForEach-Object { $_.writeTick / $ns })
    if ($ledger.layout.writeLanes -ne 1 -or $ledger.layout.readLanes -ne 4 -or $ledger.layout.writeSelectorWidth -ne 2 -or
        $ledger.counts.paired -ne 7 -or $ledger.counts.matched -ne 3 -or $ledger.counts.unavailable -ne 4 -or
        $rows[0].expected.dataBits -cne '01000100001100110010001000010001' -or ($origins -join ',') -cne '26,36,46,56' -or
        $rows[1].requestTick / $ns -ne 76 -or $rows[1].response.tick / $ns -ne 86 -or
        $rows[1].response.dataBits -cne '01000100101001010010001000010001' -or $rows[1].collision -cne 'same_address' -or
        $rows[1].expected.lanes[2].writeTick / $ns -ne 76 -or $rows[1].expected.lanes[2].writeLane -ne 0 -or
        $rows[1].expected.lanes[1].writeTick / $ns -ne 36 -or $rows[2].expected.lanes[1].writeTick / $ns -ne 86) {
        throw 'The wide read did not assemble a stable four-byte snapshot with one forwarded byte.'
    }
    $excluded = $ledger.writes | Where-Object { $_.tick / $ns -eq 106 }
    if ($rows[2].collision -cne 'none' -or $rows[3].collision -cne 'none' -or
        $excluded.addressBits -cne '10000000' -or $excluded.wordAddressBits -cne '100000' -or $excluded.selectorBits -cne '00' -or
        $rows[3].expected.lanes[1].dataBits -cne '11110010' -or
        ($rows[4].response.lanes.status -join ',') -cne 'unavailable,matched,unavailable,matched' -or
        ($rows[5].response.lanes.status -join ',') -cne 'unavailable,matched,unavailable,unavailable' -or
        $rows[5].expected.lanes[3].writeTick / $ns -ne 136 -or $rows[6].expected.lanes[0].dataBits -cne '11001101' -or
        $rows[6].expected.lanes[0].writeTick / $ns -ne 106) {
        throw 'High address bits and indeterminate byte selectors must constrain the possibly overwritten cells.'
    }
    return $ledger
}

function Assert-NarrowRead($Run,[string]$Scale) {
    $ledger = Read-Capture $Run $Scale 13
    $rows = $ledger.transactions
    $ns = ConvertTo-RtlVcdTick 1 'ns' $Scale
    $selected = $rows[2].expected.lanes[0]
    if ($ledger.layout.writeLanes -ne 4 -or $ledger.layout.readLanes -ne 1 -or $ledger.layout.readSelectorWidth -ne 2 -or
        $ledger.counts.paired -ne 10 -or $ledger.counts.matched -ne 7 -or $ledger.counts.unavailable -ne 3 -or
        $rows[1].expected.dataBits -cne '00110011' -or $rows[1].collision -cne 'none' -or
        $rows[2].wordAddressBits -cne '000001' -or $rows[2].selectorBits -cne '10' -or $rows[2].collision -cne 'same_address' -or
        $rows[2].response.dataBits -cne '01000101' -or $selected.wordLane -ne 2 -or $selected.writeLane -ne 2 -or
        $selected.writeTick / $ns -ne 56 -or $rows[4].collision -cne 'none' -or $rows[4].expected.lanes[0].writeTick / $ns -ne 46 -or
        $rows[5].expected.reason -cne 'uncertain_write' -or $rows[5].response.dataBits -cne '11000100' -or
        $rows[7].collision -cne 'same_address' -or $rows[7].expected.dataBits -cne '01010100' -or
        $rows[8].expected.lanes[0].writeTick / $ns -ne 106 -or $rows[9].expected.reason -cne 'no_known_value') {
        throw 'The narrow read must route exactly the selected byte and ignore writes to other lanes.'
    }
    $lines = [IO.File]::ReadAllLines($Run.waveformAcceptance.stimulusPath)
    if ($lines -cnotcontains '| 56 ns | 00000110 (字 000001，低位 10) | 未指定 | 读 lane 0 · 56 ns 写 lane 2 | 01000101 | 66 ns | 01000101 | matched |') {
        throw 'The review table must identify the narrow selector and the actual write lane.'
    }
    return $ledger
}

$forward = Run-Trace 'wide-read'
$null = Assert-WideRead $forward '1ps'
Write-Host 'PASS Narrow writes assemble a wide read with four source timestamps and frozen forwarding'
Write-Host 'PASS Mixed-width aliases use the full word address and isolate uncertain subword bits'

$reverse = Run-Trace 'wide-write' -WideWrite
$null = Assert-NarrowRead $reverse '1ps'
Write-Host 'PASS The narrow response selects the correct write lane and ignores unrelated mask bits'

$readFirst = Run-Trace 'read-first-policy' -Edit { param($config) $config.waveformAcceptance.ramTransactions.readDuringWrite='read_first' }
$unspecified = Run-Trace 'unspecified-policy' -Edit { param($config) $config.waveformAcceptance.ramTransactions.readDuringWrite='unspecified' }
$old = (Read-Capture $readFirst '1ps' 16).transactions[1]
$part = (Read-Capture $unspecified '1ps' 16).transactions[1]
if ($old.expected.dataBits -cne '01000100001100110010001000010001' -or $old.response.dataStatus -cne 'mismatch' -or
    ($old.response.lanes.status -join ',') -cne 'matched,matched,mismatch,matched' -or
    $part.expected.lanes[2].reason -cne 'unspecified_collision' -or
    ($part.response.lanes.status -join ',') -cne 'matched,matched,unavailable,matched') {
    throw 'Collision policy must affect only the physical overlap and leave original assertions authoritative.'
}
Write-Host 'PASS Read-first and unspecified policies compare only affected lanes and do not alter assertion results'

$grouped = Run-Trace 'grouped-mask' -WideWrite -Edit { param($config) $config.waveformAcceptance.ramTransactions.addressing.bitsPerLane=4 }
$granular = Read-Capture $grouped '1ps' 13
$selected = $granular.transactions[2].expected.lanes
if ($granular.layout.lanesPerMaskBit -ne 2 -or ($selected.wordLane -join ',') -cne '4,5' -or
    ($selected.writeLane -join ',') -cne '4,5' -or ($selected.dataBits -join ',') -cne '0101,0100' -or
    $granular.transactions[2].response.dataStatus -cne 'matched' -or $granular.transactions[1].collision -cne 'none') {
    throw 'A mask bit must cover the correct contiguous sublanes when address units are finer.'
}
Write-Host 'PASS Each mask bit covers whole contiguous sublanes at finer evidence granularity'

$without = (Run-Trace 'without-layout' -Edit { param($config) $config.waveformAcceptance.ramTransactions.Remove('addressing') }).waveformAcceptance
$wrong = (Run-Trace 'wrong-address-width' -Edit {
    param($config)
    $wrongPin = 'mixed_width_ram_trace_tb.wr_addr'
    $config.waveformAcceptance.ramTransactions.request.address = $wrongPin
    $config.waveformAcceptance.handshakes.domains.ram.channels.requests.payload += $wrongPin
}).waveformAcceptance
if ($without.status -cne 'invalid_evidence' -or $without.diagnostic -cnotmatch 'must have matching VCD widths' -or
    $wrong.status -cne 'invalid_evidence' -or $wrong.diagnostic -cnotmatch 'narrow port address to add the lane selector bits' -or
    $wrong.ramTransactionLedgerPath -or $wrong.vcdPath -or ![IO.File]::Exists($wrong.diagnosticVcdPath)) {
    throw 'An incompatible mixed-width geometry must not publish a RAM ledger.'
}
Write-Host 'PASS Rejects undeclared or inconsistent geometry while preserving the diagnostic waveform'

if ($ModelSimBin) {
    $setEngine = { param($config) $config.simulator=@{engine='modelsim';binDirectory=$ModelSimBin} }
    $null = Assert-WideRead (Run-Trace 'modelsim-wide-read' -Edit $setEngine) '1fs'
    $null = Assert-NarrowRead (Run-Trace 'modelsim-wide-write' -WideWrite -Edit $setEngine) '1fs'
    Write-Host 'PASS ModelSim reproduces both port directions with its native timestamps'
}
Write-Host "Evidence $root"
