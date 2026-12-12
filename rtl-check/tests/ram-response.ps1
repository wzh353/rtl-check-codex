#requires -Version 7.2
param([string]$ModelSimBin,[string]$QuartusMap,[string]$GowinShell,[string]$Yowasp,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'ram-response'
$manifest = Join-Path $examples 'ram-response.json'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('ram-response-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$matrixMarker = 'RAM_RESPONSE_MATRIX requests=1288 responses=1286 flushed=2 collision=581 alias=568 full_stalls=230 holds=247 replacements=1268'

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
function Pin($Sample,[string]$Name) { $Sample.pins["ram_response_tb.$Name"] }
function Pin-UInt($Sample,[string]$Name) { [Convert]::ToUInt32((Pin $Sample $Name),2) }

function Assert-MatrixLog($Check) {
    $pattern = '^(?:# )?' + [regex]::Escape($matrixMarker) + '$'
    if ($Check.status -cne 'passed' -or !(Select-String -LiteralPath $Check.simulate.stdout -Pattern $pattern -CaseSensitive -Quiet)) {
        throw 'The independent all-address, collision, reset or backpressure checks are incomplete.'
    }
}

function Assert-WaveTrain($Run,[string]$Timescale,[string]$EvidenceName) {
    $w = $Run.waveformAcceptance
    if ($w.status -cne 'ready' -or $w.timescale -cne $Timescale -or $w.sampleCount -ne 19 -or
        $w.vcdValueChecks -ne 228 -or $w.vcdEdgeChecks -ne 19 -or $w.randomSeeds.status -cne 'not_used' -or
        $Run.validation.passedCount -ne 1 -or $w.handshakeCounts.requests.transfers -ne 8 -or
        $w.handshakeCounts.responses.transfers -ne 6 -or $w.handshakeCounts.writes.transfers -ne 5 -or
        $w.handshakeHolds.requests.held -ne 2 -or $w.handshakeHolds.responses.held -ne 2 -or
        $w.handshakeHolds.requests.violations -ne 0 -or $w.handshakeHolds.responses.violations -ne 0 -or
        $w.handshakeHolds.responses.resetAborts -ne 1) { throw "Incomplete RAM waveform. $($w.diagnostic) $($Run.runDirectory)" }
    $ledger = Read-Data $w.handshakeLedgerPath
    if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $w.vcdPath).Hash -or $ledger.rtlSha256 -cne $w.rtlSha256 -or
        $ledger.testInputSha256 -cne $w.testInputSha256 -or $ledger.samples.Count -ne 19) {
        throw 'The reader must use the accepted VCD and its actual input digests.'
    }
    $header = Read-RtlWaveformAcceptanceVcd $w.vcdPath $w.signals
    $records = @(foreach ($row in $ledger.samples) {
        @{tick=$row.tick;kind='RAM request and response word';values=$row.pins;edge=$ledger.edge}
    })
    if ((Confirm-RtlVcdRecords $w.vcdPath $header $records -TrackEdges) -ne 228) {
        throw 'The original VCD does not agree with the RAM handshake rows.'
    }

    $memory = @{}
    $pending = [Collections.Generic.Queue[object]]::new()
    $transactions = [Collections.Generic.List[object]]::new()
    $writes = [Collections.Generic.List[object]]::new()
    foreach ($row in $ledger.samples) {
        if ($row.channels.responses -ceq 'reset') {
            while ($pending.Count) { $pending.Dequeue().resetTick = $row.tick }
            continue
        }
        if ($row.channels.responses -ceq 'transfer') {
            if (!$pending.Count) { throw "Unexpected response at tick $($row.tick)." }
            $request = $pending.Dequeue()
            $request.responseTick = $row.tick
            $request.actual = Pin-UInt $row 'rsp_data'
            if ($request.tag -ne (Pin-UInt $row 'rsp_tag') -or $request.value -ne $request.actual) {
                throw "RAM response tag or word disagrees with the accepted request at tick $($row.tick)."
            }
        }
        if ($row.channels.writes -ceq 'transfer') {
            $write = [ordered]@{tick=$row.tick;address=(Pin-UInt $row 'wr_addr');value=(Pin-UInt $row 'wr_data')}
            $writes.Add($write)
            $memory[$write.address] = $write
        }
        if ($row.channels.requests -ceq 'transfer') {
            $address = Pin-UInt $row 'req_addr'
            if (!$memory.ContainsKey($address)) { throw "The data at address $address are unspecified in this trace." }
            $origin = $memory[$address]
            $request = [ordered]@{requestTick=$row.tick;tag=(Pin-UInt $row 'req_tag');address=$address;value=$origin.value;
                writeTick=$origin.tick;forwarded=($origin.tick -eq $row.tick);responseTick=$null;actual=$null;resetTick=$null}
            $transactions.Add($request)
            $pending.Enqueue($request)
        }
    }
    $plan = @(
        @{tag=1; address=0; accepted=46; write=26; retired=86; value=0x10a0},
        @{tag=2; address=511; accepted=56; write=56; retired=96; value=0x5fa2},
        @{tag=3; address=0; accepted=86; write=76; retired=106; value=0x10a1},
        @{tag=4; address=511; accepted=96; write=66; retired=116; value=0x5fb3},
        @{tag=5; address=511; accepted=116; write=66; reset=146; value=0x5fb3},
        @{tag=6; address=0; accepted=126; write=76; reset=146; value=0x10a1},
        @{tag=8; address=0; accepted=156; write=76; retired=176; value=0x10a1},
        @{tag=9; address=511; accepted=166; write=66; retired=186; value=0x5fb3}
    )
    if ($pending.Count -or $transactions.Count -ne $plan.Count -or $writes.Count -ne 5) { throw 'Incomplete RAM queue accounting.' }
    $derived = Read-Data $w.ramTransactionLedgerPath
    if ($derived.vcdSha256 -cne $ledger.vcdSha256 -or $derived.testInputSha256 -cne $w.testInputSha256 -or
        $derived.rtlSha256 -cne $w.rtlSha256 -or $derived.transactions.Count -ne 8 -or $w.ramTransactionCounts.matched -ne 6 -or
        $w.ramTransactionCounts.discarded -ne 2 -or $w.ramTransactionCounts.mismatched -ne 0) {
        throw 'The built-in RAM transaction ledger differs from the accepted trace.'
    }
    for ($i=0; $i -lt $plan.Count; $i++) {
        $expected = $plan[$i]
        $actual = $transactions[$i]
        $retired = if ($expected.ContainsKey('retired')) { ConvertTo-RtlVcdTick $expected.retired 'ns' $Timescale }
        $reset = if ($expected.ContainsKey('reset')) { ConvertTo-RtlVcdTick $expected.reset 'ns' $Timescale }
        if ($actual.requestTick -ne (ConvertTo-RtlVcdTick $expected.accepted 'ns' $Timescale) -or
            $actual.writeTick -ne (ConvertTo-RtlVcdTick $expected.write 'ns' $Timescale) -or
            $actual.tag -ne $expected.tag -or $actual.address -ne $expected.address -or $actual.value -ne $expected.value -or
            $actual.responseTick -ne $retired -or $actual.resetTick -ne $reset -or $actual.forwarded -ne ($i -eq 1)) {
            throw "Incorrect accepted-write provenance for request $i."
        }
        $row = $derived.transactions[$i]
        $expectedWord = [Convert]::ToUInt32($row.expected.dataBits,2)
        if ($row.requestTick -ne $actual.requestTick -or $row.expected.origin.tick -ne $actual.writeTick -or
            $expectedWord -ne $actual.value -or ($row.collision -ceq 'same_address') -ne $actual.forwarded) {
            throw "The built-in RAM evidence differs from request $i."
        }
        if ($retired) {
            if ($row.state -cne 'responded' -or $row.response.tick -ne $retired -or
                [Convert]::ToUInt32($row.response.dataBits,2) -ne $actual.actual -or
                $row.response.dataStatus -cne 'matched' -or $row.response.tagStatus -cne 'matched') {
                throw "The built-in RAM evidence did not pair request $i with its response."
            }
        } elseif ($row.state -cne 'discarded' -or $row.end.reason -cne 'reset' -or $row.end.tick -ne $reset -or $row.response) {
            throw "The built-in RAM evidence did not close request $i on reset."
        }
    }
    Write-Data (Join-Path $root $EvidenceName) ([ordered]@{engine=$w.engine;timescale=$Timescale;
        rtlSha256=$w.rtlSha256;testInputSha256=$w.testInputSha256;vcdSha256=$ledger.vcdSha256;vcd=$w.vcdPath;
        gtkw=$w.gtkwPath;stimulus=$w.stimulusPath;handshakes=$w.handshakeLedgerPath;
        writes=$writes.ToArray();transactions=$transactions.ToArray();report=(Join-Path $Run.runDirectory 'summary.json')})
}
function Assert-Vendor([string]$ConfigName,[string]$Executable,[string]$Block,[string]$SourceStage) {
    $vendor = [IO.Path]::GetFileNameWithoutExtension($ConfigName)
    $copy = Copy-Fixture $vendor
    $config = Join-Path $copy $ConfigName
    $j = Read-Data $config
    $j.synthesis.executable = $Executable
    Write-Data $config $j
    $run = Run-Check $config $vendor
    $fit = $run.initial.fit
    $net = $run.initial.netlist
    if ($fit.status -cne 'passed' -or $fit.ramBlocks.counts[$Block].used -ne 1 -or $net.status -cne 'passed' -or
        $net.sourceStage -cne $SourceStage -or $net.case -cne 'physical-matrix' -or
        $net.binding.instance -cne 'ram_response_scoreboard_tb.dut' -or $net.binding.source -cne $net.netlistPath -or
        $net.netlistSha256 -cne (Get-FileHash -LiteralPath $net.netlistPath).Hash -or
        $net.rtlSha256 -cne (Get-RtlInputDigest $fixture @('ram_response.sv')) -or
        $net.testInputSha256 -cne (Get-RtlInputDigest $fixture @('ram_response_scoreboard_tb.sv'))) {
        throw "$vendor did not bind one $Block and the original physical regression. $($run.runDirectory)"
    }
    if ($vendor -ceq 'quartus') {
        $ram = $fit.ramInstances.instances[0]
        if ($fit.ramInstances.status -cne 'passed' -or $fit.ramInstances.reportSha256 -cne (Get-FileHash -LiteralPath $fit.reportPath).Hash -or
            $ram.values.portADepth -ne 512 -or $ram.values.portAWidth -ne 16 -or $ram.values.portBDepth -ne 512 -or
            $ram.values.portBWidth -ne 16 -or $ram.values.mode -cne 'Simple Dual Port') {
            throw 'The native Fitter did not confirm the logical 512 by 16 simple dual-port RAM.'
        }
    }
    $primitive = if ($vendor -ceq 'quartus') { 'cycloneive_ram_block' } else { 'SDPB' }
    $clockNames = if ($vendor -ceq 'quartus') { 'clk0|clk1' } else { 'CLKA|CLKB' }
    $text = [IO.File]::ReadAllText($net.netlistPath)
    $atoms = [regex]::Matches($text,"(?ms)^\s*$primitive\s+[^\r\n]*?\((?<ports>.*?)\)\s*;")
    if ($atoms.Count -ne 1) { throw "Expected one physical $primitive instance." }
    $clocks = [regex]::Matches($atoms[0].Groups['ports'].Value,"\.(?:$clockNames)\(([^)]+)\)")
    if ($clocks.Count -ne 2 -or $clocks[0].Groups[1].Value.Trim() -cne $clocks[1].Groups[1].Value.Trim()) {
        throw "The synthesized RAM ports must use the same clock net."
    }
    Assert-MatrixLog $net.check
    Write-Host "PASS $vendor maps one $Block and reproduces the 1286 responses with the original independent scoreboard"
}

$portable = Run-Check (Join-Path $fixture 'rtlcheck.json') 'icarus'
Assert-WaveTrain $portable '1ps' 'transactions.json'
Write-Host 'PASS The VCD attributes all eight reads to accepted writes and distinguishes six responses from two reset discards'
Assert-MatrixLog $portable.validation.cases[0].check
Write-Host 'PASS Independent scoreboard covers all 512 words and same-address and cross-bank writes under stalls'
if ($ModelSimBin) {
    $copy = Copy-Fixture 'modelsim'
    $config = Join-Path $copy 'rtlcheck.json'
    $settings = Read-Data $config
    $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    Write-Data $config $settings
    $native = Run-Check $config 'modelsim'
    Assert-WaveTrain $native '1fs' 'transactions-modelsim.json'
    Assert-MatrixLog $native.validation.cases[0].check
    Write-Host 'PASS ModelSim reproduces the accepted writes and queue results at its native timebase'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }

$matrixArgs = @('-Mode','testbench','-Manifest',$manifest,'-OutDir',(Join-Path $root 'matrix'),'-ReuseControls','-Json')
$raw = (& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @matrixArgs) -join [Environment]::NewLine
$code = $LASTEXITCODE
$matrix = $raw | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 14 -or
    $matrix.metrics.controlsPassed -ne 14 -or $matrix.metrics.faultsAtExpectedStage -ne 12) {
    throw "RAM mutation matrix failed. $($matrix.runDirectory)"
}
$privateOnly = 'aliases-address-high-bit','drops-different-address-write'
foreach ($row in $matrix.profileComparison.rows) {
    $public = if ($row.mutationId -cin $privateOnly) { 'survived' } else { 'public_detected' }
    $independent = if ($row.mutationId -cin $privateOnly) { 'validation_only' } else { 'public_detected' }
    if ($row.outcomes.public -cne $public -or $row.outcomes.independent -cne $independent) { throw "Wrong outcome for $($row.mutationId)." }
    Write-Host "PASS $($row.mutationId)"
}

if ($Yowasp) {
    $copy = Copy-Fixture 'proof'
    $config = Join-Path $copy 'formal.json'
    $settings = Read-Data $config
    $settings.formal.executable = $Yowasp
    Write-Data $config $settings
    $formal = (Run-Check $config 'proof').initial.formal
    $target = $formal.replay.traces | Where-Object id -CEQ 'forwarded_while_stalled'
    $earliest = ($formal.covers | Where-Object id -CEQ 'forwarded_while_stalled').earliest
    $point = (Read-Data $target.observationsPath)[-1]
    if ($formal.status -cne 'passed' -or $formal.depth -ne 9 -or $formal.reachedCount -ne 4 -or $formal.reachedCoverCount -ne 3 -or
        $formal.replay.status -cne 'reproduced' -or $target.status -cne 'reproduced' -or $earliest.step -ne 4 -or
        $earliest.provedThroughStep -ne 3 -or $point.step -ne 4 -or $point.target.condition -cne '1' -or
        $point.pins.rsp_ready -cne '0' -or $point.pins.rsp_valid -cne '1' -or $point.pins.wr_data -ceq $point.pins.rsp_data) {
        throw 'The bounded RAM queue proof or earliest native forwarded response differs.'
    }
    Write-Host 'PASS Nine-step proof reaches four assertions and replays the earliest stalled forwarded result at step four'

    $redCopy = Copy-Fixture 'red-formal'
    $mutation = (Read-Data $manifest).cases[0].mutations[0]
    $file = Join-Path $redCopy $mutation.path
    $rtl = [IO.File]::ReadAllText($file)
    if (!$rtl.Contains($mutation.before)) { throw 'The formal mutation must select the original forwarded value.' }
    [IO.File]::WriteAllText($file,$rtl.Replace($mutation.before,$mutation.after))
    $badConfig = Join-Path $redCopy 'formal.json'
    $settings.formal.Remove('requiredCovers')
    $settings.formal.Remove('earliestCovers')
    Write-Data $badConfig $settings
    $bad = (Run-Check $badConfig 'red-formal' 1).initial.formal
    $witness = $bad.replay.traces | Where-Object { $_.kind -ceq 'assert' -and $_.id -ceq 'response_matches' }
    $point = (Read-Data $witness.observationsPath)[-1]
    if ($bad.status -cne 'failed' -or $bad.depth -ne $formal.depth -or $witness.status -cne 'reproduced' -or
        $point.target.condition -cne '0' -or $point.pins.rsp_valid -cne '1') { throw 'The live-write data refutation did not replay.' }
    Write-Host 'PASS Yosys refutes the live-write shortcut and Icarus reproduces the response mismatch'
} else { Write-Host 'SKIP Yosys without -Yowasp' }

if ($QuartusMap) { Assert-Vendor 'quartus.json' $QuartusMap 'M9K' 'quartus_eda' }
else { Write-Host 'SKIP Quartus without -QuartusMap' }
if ($GowinShell) { Assert-Vendor 'gowin.json' $GowinShell 'BSRAM' 'post_route' }
else { Write-Host 'SKIP Gowin without -GowinShell' }
Write-Host "Evidence $root"
