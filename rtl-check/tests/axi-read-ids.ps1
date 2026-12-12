#requires -Version 7.2
param([string]$ModelSimBin,[string]$QuartusMap,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Waveform.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$tool = Join-Path $kit 'rtl-axi-read-ledger.ps1'
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'axi-read-ids'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('read-ids-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Write-Data([string]$Path,$Value) { [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 25)) }
function Copy-Fixture([string]$Name) {
    $path = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $path -Recurse
    return $path
}
function Run-Check([string]$Config,[string]$Name,[int]$Cases=2,[switch]$Netlist) {
    $raw = & pwsh -NoProfile -File $cli check -Config $Config -OutDir (Join-Path $root $Name) -TimeoutSeconds 120 -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or
        (!$Netlist -and ($run.validation.passedCount -ne $Cases -or $run.waveformAcceptance.status -cne 'ready'))) {
        throw "$Name failed. $($run.error) $($run.initial.diagnostic) $($run.waveformAcceptance.diagnostic) $($run.runDirectory)"
    }
    return $run
}
function Run-Audit($Run,[string]$Name,[switch]$StartsIdle) {
    $arguments = @('-Report',(Join-Path $Run.runDirectory 'summary.json'))
    if ($StartsIdle) { $arguments += '-StartsIdle' }
    $raw = & pwsh -NoProfile -File $tool @arguments
    if ($LASTEXITCODE -ne 0) { throw "$Name could not audit the real capture." }
    $text = $raw -join [Environment]::NewLine
    [IO.File]::WriteAllText((Join-Path $root "$Name.json"),$text)
    return $text | ConvertFrom-Json -AsHashtable
}
function Change-Text([string]$Source,[string]$Before,[string]$After) {
    if (!$Source.Contains($Before)) { throw "Cannot create replay fixture. Missing $Before" }
    return $Source.Replace($Before,$After)
}
function Assert-ReadTrace($Audit) {
    if ($Audit.status -cne 'verified' -or $Audit.idWidth -ne 2 -or $Audit.vcdValueChecks -ne 308 -or
        $Audit.samples -ne 22 -or $Audit.bursts.Count -ne 7 -or $Audit.pending.waitingForR -ne 0 -or @($Audit.issues).Count) {
        throw 'Incomplete or invalid AXI read evidence.'
    }
    $scale = ConvertTo-RtlVcdTick 1 ns $Audit.timescale
    $timeline = @(foreach ($burst in $Audit.bursts) {
        foreach ($beat in $burst.dataBeats) {
            if ($beat.idBits -cne $burst.idBits -or $beat.last -cne $beat.expectedLast) { throw 'Wrong RID or RLAST pairing.' }
            @{tick=$beat.tick;row="$($beat.tick/$scale):$($burst.address):$($beat.address):$($beat.idBits):$($beat.last):$($beat.response)"}
        }
    })
    $order = ($timeline | Sort-Object { $_.tick } | ForEach-Object row) -join ','
    if ($order -cne '56:0x101:0x101:10:0:00,66:0x158:0x158:11:1:01,76:0x12E:0x12E:01:0:10,96:0x101:0x104:10:0:00,106:0x12E:0x130:01:1:11,116:0x101:0x108:10:1:00,126:0x144:0x144:10:0:00,136:0x144:0x148:10:1:00,206:0x270:0x270:00:1:11') {
        throw "The read ledger assigned an interleaved beat to the wrong request. $order"
    }
    if ($Audit.bursts[0].dataBeats[0].firstValidTick -ne 36*$scale -or
        $Audit.bursts[0].dataBeats[1].firstValidTick -ne 86*$scale) {
        throw 'The ledger did not retain the first presentation across R backpressure.'
    }
    $first = ($Audit.bursts[0].dataBeats[0].readBytes | ForEach-Object { "$($_.lane):$($_.address)=$($_.hex)" }) -join ','
    $narrow = ($Audit.bursts[1].dataBeats[1].readBytes | ForEach-Object { "$($_.lane):$($_.address)=$($_.hex)" }) -join ','
    if ($first -cne '1:0x101=0x5B,2:0x102=0x9E,3:0x103=0xC3' -or $narrow -cne '0:0x130=0x27,1:0x131=0x5B') {
        throw 'The read ledger included inactive lanes or reconstructed an incorrect narrow beat.'
    }
    $aborted = @($Audit.bursts | Where-Object status -CEQ 'reset_aborted' | ForEach-Object { "$($_.idBits)=$($_.address)" })
    if ($Audit.resets[1].tick -ne 176*$scale -or $Audit.resets[1].waitingForR -ne 2 -or
        ($aborted -join ',') -cne '00=0x220,01=0x264' -or $Audit.bursts[-1].dataBeats[0].tick -ne 206*$scale) {
        throw 'Reset did not isolate the old ID 0 from its reuse.'
    }
}

$portable = Run-Check (Join-Path $fixture 'rtlcheck.json') 'icarus'
$wave = $portable.waveformAcceptance
if ($wave.timescale -cne '1ps' -or $wave.vcdValueChecks -ne 272 -or $wave.sampleCount -ne 35 -or
    $wave.handshakeHolds.response.held -ne 3 -or $wave.handshakeHolds.response.resetAborts -ne 1) {
    throw 'The read waveform did not cover the expected sampled assertions.'
}
Assert-ReadTrace (Run-Audit $portable 'read-ledger')
Write-Host 'PASS Associates each R beat by RID through interleaving and two outstanding requests with the same ID'
Write-Host 'PASS Derives unaligned and narrow read bytes from the correct lanes, including beats with error responses'
Write-Host 'PASS Distinguishes a held R beat from its handshake and isolates ID reuse after reset'

$edited = Read-Data (Join-Path $portable.runDirectory 'summary.json')
$ledger = Read-Data $wave.handshakeLedgerPath
$sample = $ledger.samples | Where-Object tick -EQ 156000
if ($sample.channels.address -cne 'transfer') { throw 'Expected an actual AR handshake in the omitted sample.' }
$ledger.samples = @($ledger.samples | Where-Object tick -NE 156000)
$edited.waveformAcceptance.vcdSampleEdges.control.sampleCount--
$edited.waveformAcceptance.handshakeLedgerPath = Join-Path $root 'shortened-handshakes.json'
$editedPath = Join-Path $root 'shortened-report.json'
Write-Data $edited.waveformAcceptance.handshakeLedgerPath $ledger
Write-Data $editedPath $edited
$log = Join-Path $root 'missing-edge.log'
& pwsh -NoProfile -File $tool -Report $editedPath *> $log
if ($LASTEXITCODE -eq 0 -or -not (Select-String -LiteralPath $log -Pattern 'Missing AXI handshake sample.*156000' -Quiet)) {
    throw 'The original VCD must reject an omitted AR clock edge.'
}
Write-Host 'PASS An omitted inner clock edge is rejected even when the JSON sample counts agree'

function Run-Override([string]$Name,[string]$Rid="2'd2",[string]$Data="32'hc39e5b17",[string]$Last="1'b0",[int]$Start=0) {
    $copy = Copy-Fixture $Name
    $path = Join-Path $copy 'axi_read_ids_tb.sv'
    $source = [IO.File]::ReadAllText($path)
    $probe = @"
wire [1:0] raw_rid;
    wire [31:0] raw_rdata;
    wire raw_rlast;
    logic inject_read=0;
    axi_read_id_scheduler dut(.rid(raw_rid),.rdata(raw_rdata),.rlast(raw_rlast),.*);
    assign rid=inject_read ? $Rid : raw_rid;
    assign rdata=inject_read ? $Data : raw_rdata;
    assign rlast=inject_read ? $Last : raw_rlast;
"@
    $source = Change-Text $source 'axi_read_id_scheduler dut(.*);' $probe.TrimEnd()
    $names = 'First ID 2 beat is held while a second ID 2 is accepted','First ID 2 beat stays held while ID 3 is accepted',
        'Accept the first ID 2 beat with the address table full'
    $controls = "2'b11","2'b11","2'b01"
    for ($index=$Start; $index -lt $names.Count; $index++) {
        $line = 'tick("{0}",{1},{{2''d2,32''hc39e5b17,2''d0,1''b0}});' -f $names[$index],$controls[$index]
        $change = 'tick("{0}",{1},{{{2},{3},2''d0,{4}}});' -f $names[$index],$controls[$index],$Rid,$Data,$Last
        if ($index -eq $Start) { $change = 'inject_read=1; ' + $change }
        $source = Change-Text $source $line $change
    }
    $source = Change-Text $source 'tick("Switch from ID 2 to ID 3' 'inject_read=0; tick("Switch from ID 2 to ID 3'
    [IO.File]::WriteAllText($path,$source)
    return Run-Audit (Run-Check (Join-Path $copy 'rtlcheck.json') $Name) "$Name-ledger"
}
$badLast = Run-Override 'early-last' -Last "1'b1"
if ($badLast.status -cne 'violation' -or $badLast.issues.Count -ne 1 -or $badLast.issues[0].kind -cne 'rlast_mismatch' -or
    $badLast.issues[0].tick -ne 56000 -or $badLast.issues[0].expected -cne '0' -or $badLast.issues[0].observed -cne '1' -or
    $badLast.bursts[0].dataBeats[2].tick -ne 116000 -or $badLast.bursts[2].dataBeats[0].tick -ne 126000) {
    throw 'A wrong RLAST must be reported without losing ARLEN-based attribution for later R beats.'
}
Write-Host 'PASS Finds early RLAST while keeping subsequent beats assigned by ARLEN'

$changed = Run-Override 'changed-rid' -Rid "2'd1" -Start 1
$change = $changed.issues[0]
if ($changed.status -cne 'violation' -or $change.kind -cne 'r_payload_changed_before_handshake' -or
    $change.firstValidTick -ne 36000 -or $change.tick -ne 46000 -or $change.changes.rid.before -cne '10' -or
    $change.changes.rid.after -cne '01' -or $changed.bursts[0].dataBeats.Count -or $changed.bursts[1].dataBeats.Count -or
    $changed.bursts[0].status -cne 'unresolved_at_reset' -or $changed.resets[1].attributionKnown -ne $false -or
    $changed.bursts[-1].dataBeats[0].tick -ne 206000) {
    throw 'Changing RID while stalled makes the sampled transfer unassignable until reset.'
}
Write-Host 'PASS Refuses ownership when a stalled RID changes, even when both IDs have accepted ARs'

$unknown = Run-Override 'unknown-rid' -Rid "2'bxz"
if ($unknown.status -cne 'inconclusive' -or $unknown.issues[0].kind -cne 'unknown_rid' -or
    $unknown.issues[0].tick -ne 36000 -or $unknown.issues[0].idBits -cne 'XZ' -or
    $unknown.bursts[0].status -cne 'unresolved_at_reset' -or $unknown.resets[1].attributionKnown -ne $false -or
    $unknown.bursts[0].dataBeats.Count -or $unknown.bursts[-1].dataBeats[0].tick -ne 206000) {
    throw 'X/Z in RID must be kept as evidence of ambiguous ownership.'
}
$raw = Run-Override 'four-state-data' -Data "32'b110000111001111010xz0101zzxx0011"
$byte = $raw.bursts[0].dataBeats[0].readBytes[0]
if ($raw.status -cne 'verified' -or $byte.address -cne '0x101' -or $byte.bits -cne '10XZ0101' -or $null -ne $byte.hex -or
    $raw.bursts[0].dataBeats[0].data -cne '110000111001111010XZ0101ZZXX0011') {
    throw 'Only the active byte must appear in the address map, with its exact four-state bits.'
}
Write-Host 'PASS Preserves all four-state data bits and an unknown RID without guessing addresses'

$earlyInput = Copy-Fixture 'early-r'
$path = Join-Path $earlyInput 'axi_read_ids_tb.sv'
$source = [IO.File]::ReadAllText($path)
$injection = @'
wire native_valid, native_last;
    wire [1:0] native_id, native_resp;
    wire [31:0] native_data;
    logic inject_early=0;
    axi_read_id_scheduler dut(.rvalid(native_valid),.rlast(native_last),.rid(native_id),.rresp(native_resp),.rdata(native_data),.*);
    assign rvalid=inject_early || native_valid;
    assign rid=inject_early ? 2'd2 : native_id;
    assign rresp=inject_early ? 2'd0 : native_resp;
    assign rdata=inject_early ? 32'hc39e5b17 : native_data;
    assign rlast=inject_early ? 1'b0 : native_last;
'@
$source = Change-Text $source 'axi_read_id_scheduler dut(.*);' $injection.TrimEnd()
$source = Change-Text $source 'tick("Accept the first ID 2 with a partial first beat",2''b10);' 'inject_early=1; tick("Accept the first ID 2 with a partial first beat",2''b11,{2''d2,32''hc39e5b17,2''d0,1''b0});'
$source = Change-Text $source 'tick("Accept the narrow ID 1 burst",2''b10);' 'tick("Accept the narrow ID 1 burst",2''b11,{2''d2,32''hc39e5b17,2''d0,1''b0});'
$source = Change-Text $source 'tick("First ID 2 beat is held' 'inject_early=0; tick("First ID 2 beat is held'
[IO.File]::WriteAllText($path,$source)
$config = Join-Path $earlyInput 'rtlcheck.json'
$earlyConfig = Read-Data $config
$earlyConfig.passMarker = $earlyConfig.passMarker.Replace('observations=13','observations=15')
Write-Data $config $earlyConfig
$early = Run-Audit (Run-Check $config 'early-r') 'early-r-ledger'
if ($early.status -cne 'violation' -or $early.issues[0].kind -cne 'rvalid_before_matching_ar' -or
    $early.issues[0].tick -ne 16000 -or $early.issues[0].idBits -cne '10' -or
    $early.bursts[0].dataBeats[0].firstValidTick -ne 16000 -or $early.bursts[0].dataBeats[0].tick -ne 56000) {
    throw 'AR on the same clock edge cannot legitimize an already offered R response.'
}
Write-Host 'PASS Flags an R offer visible before its matching AR, including AR on the same sampled edge'

$legacy = Run-Audit (Run-Check (Join-Path $examples 'axi-burst/read-dma.json') 'legacy-read' -Cases 3) 'legacy-ledger' -StartsIdle
if ($legacy.Contains('idWidth') -or $legacy.status -cne 'violation' -or $legacy.bursts.Count -ne 5 -or
    ($legacy.issues.kind -join ',') -cne 'rlast_mismatch,rlast_mismatch' -or ($legacy.issues.tick -join ',') -cne '275000,345000') {
    throw 'The existing single-ID test must expose both intentional RLAST violations.'
}
Write-Host 'PASS The single-ID read DMA replay exposes both intentional RLAST errors without changing RTL acceptance'

$patterns = [ordered]@{
    'depth2-two-ids'='^READ_IDS_SCOREBOARD depth=2 ids=2 addresses=43 beats=420 completed=43 interleaved=102 same_id_overlap=14 narrow=28 errors=298 ar_stalls=588 r_stalls=224 max256=1$'
    'depth5-eight-ids'='^READ_IDS_SCOREBOARD depth=5 ids=8 addresses=57 beats=476 completed=57 interleaved=207 same_id_overlap=9 narrow=37 errors=334 ar_stalls=637 r_stalls=250 max256=1$'
}
foreach ($case in $portable.validation.cases) {
    if (!$patterns.Contains($case.id) -or -not (Select-String -LiteralPath $case.check.simulate.stdout -Pattern $patterns[$case.id] -Quiet)) {
        throw "Independent read scoreboard evidence differs for $($case.id)."
    }
}
Write-Host 'PASS Independent scoreboards cover 100 requests and 896 R beats including both 256-beat bursts'

$arguments = @('-Mode','testbench','-Manifest',(Join-Path $examples 'axi-read-ids.json'),'-OutDir',(Join-Path $root 'matrix'),'-ReuseControls','-Json')
$rawMatrix = (& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @arguments) -join [Environment]::NewLine
$code = $LASTEXITCODE
$matrix = $rawMatrix | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.profileComparison.cellCount -ne 16 -or $matrix.metrics.controlsPassed -ne 16 -or
    $matrix.metrics.faultsAtExpectedStage -ne 13) { throw "Mutation matrix failed. $($matrix.runDirectory)" }
$onlyIndependent = 'word-stride-for-narrow','shortens-256-read','hard-coded-ar-depth'
foreach ($row in $matrix.profileComparison.rows) {
    $public = if ($row.mutationId -cin $onlyIndependent) { 'survived' } else { 'public_detected' }
    $independent = if ($row.mutationId -cin $onlyIndependent) { 'validation_only' } else { 'public_detected' }
    if ($row.outcomes.public -cne $public -or $row.outcomes.independent -cne $independent) {
        throw "Unexpected mutation outcome for $($row.mutationId)."
    }
    Write-Host "PASS $($row.mutationId)"
}

if ($ModelSimBin) {
    $copy = Copy-Fixture 'modelsim'
    $config = Join-Path $copy 'rtlcheck.json'
    $settings = Read-Data $config
    $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    Write-Data $config $settings
    $native = Run-Check $config 'modelsim'
    if ($native.waveformAcceptance.timescale -cne '1fs' -or $native.waveformAcceptance.vcdValueChecks -ne 272) {
        throw 'ModelSim did not verify the same values and assertion markers.'
    }
    Assert-ReadTrace (Run-Audit $native 'modelsim-ledger')
    Write-Host 'PASS ModelSim verifies the same per-ID trace and active read bytes'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }

if ($QuartusMap) {
    $copy = Copy-Fixture 'quartus'
    $config = Join-Path $copy 'quartus.json'
    $settings = Read-Data $config
    $settings.synthesis.executable = $QuartusMap
    Write-Data $config $settings
    $native = Run-Check $config 'quartus' -Netlist
    if ($native.initial.netlist.status -cne 'passed' -or $native.initial.netlist.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $native.initial.netlist.check.simulate.stdout -Pattern '^AXI_READ_IDS_PASS controls=22 addresses=7 observations=13 transfers=9$' -Quiet)) {
        throw 'The Quartus functional netlist did not pass the original read-response assertions.'
    }
    Write-Host 'PASS Quartus functional netlist passes the original interleaving assertions'
} else { Write-Host 'SKIP Quartus without -QuartusMap' }
Write-Host "Evidence $root"
