#requires -Version 7.2
param([string]$ModelSimBin, [string]$QuartusMap, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Waveform.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$auditTool = Join-Path $kit 'rtl-axi-write-ledger.ps1'
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'axi-write-ids'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('write-ids-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Write-Data([string]$Path,$Value) { [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 25)) }
function Run-Check([string]$Config,[string]$Name,[switch]$Netlist) {
    $raw = & pwsh -NoProfile -File $cli check -Config $Config -OutDir (Join-Path $root $Name) -TimeoutSeconds 120 -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or
        (!$Netlist -and ($run.validation.passedCount -ne 2 -or $run.waveformAcceptance.status -cne 'ready'))) {
        throw "$Name failed. $($run.error) $($run.initial.diagnostic) $($run.waveformAcceptance.diagnostic) $($run.runDirectory)"
    }
    return $run
}
function Run-Audit($Run,[string]$Name,[string]$Mapping) {
    $arguments = @('-Report',(Join-Path $Run.runDirectory 'summary.json'))
    if ($Mapping) { $arguments += @('-PinMap',$Mapping) }
    $raw = & pwsh -NoProfile -File $auditTool @arguments
    if ($LASTEXITCODE -ne 0) { throw "$Name could not audit the accepted replay." }
    $text = $raw -join [Environment]::NewLine
    [IO.File]::WriteAllText((Join-Path $root "$Name.json"),$text)
    return $text | ConvertFrom-Json -AsHashtable
}
function Assert-Reorder($Proof) {
    if ($Proof.status -cne 'verified' -or $Proof.idWidth -ne 2 -or $Proof.vcdValueChecks -ne 391 -or
        $Proof.samples -ne 23 -or $Proof.bursts.Count -ne 8 -or @($Proof.issues).Count -or
        $Proof.pending.waitingForW -or $Proof.pending.waitingForB -or $Proof.pending.unpairedW) {
        throw 'The AXI write ledger did not verify the complete ID trace.'
    }
    $ticksPerNs = ConvertTo-RtlVcdTick 1 ns $Proof.timescale
    $transferOrder = $Proof.bursts | Where-Object status -CEQ 'responded' | Sort-Object { $_.response.tick }
    $tuples = @($transferOrder | ForEach-Object {
        $b = $_.response
        if ($_.idBits -cne $b.idBits) { throw 'Paired AWID and BID differ.' }
        "$($_.address):$($_.idBits):$($_.awTick / $ticksPerNs):$($_.firstWTick / $ticksPerNs):$($_.lastWTick / $ticksPerNs):$($b.firstValidTick / $ticksPerNs):$($b.tick / $ticksPerNs):$($b.bits)"
    })
    if (($tuples -join ',') -cne '0x1C0:11:26:16:16:46:76:11,0x104:01:46:56:56:86:96:00,0x144:01:56:66:66:106:106:01,0x180:10:36:36:46:116:116:10,0x244:00:196:196:196:216:216:01') {
        throw "Unexpected AW/W pairing or BID order. $($tuples -join ',')"
    }
    $bytes = $Proof.bursts[1].dataBeats[1].enabledBytes
    if ($Proof.bursts[1].dataBeats[1].strobe -cne '0101' -or
        (($bytes | ForEach-Object { "$($_.address)=$($_.hex)" }) -join ',') -cne '0x184=0x77,0x186=0xAD') {
        throw 'Reordered responses must preserve the original W byte attribution.'
    }
    $reset = $Proof.resets[1]
    $aborted = @($Proof.bursts | Where-Object status -CEQ 'reset_aborted' | ForEach-Object { "$($_.idBits)=$($_.address)" })
    if ($Proof.resets.Count -ne 2 -or $reset.tick -ne 186*$ticksPerNs -or $reset.waitingForW -ne 1 -or $reset.waitingForB -ne 2 -or
        ($aborted -join ',') -cne '00=0x200,10=0x284,01=0x24C') {
        throw 'Reset must flush every ID queue and the waiting AW.'
    }
}
function Copy-Fixture([string]$Name) {
    $path = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $path -Recurse
    return $path
}
function Change-Text([string]$Text,[string]$Before,[string]$After) {
    if (!$Text.Contains($Before)) { throw "Cannot create the replay fixture. Missing $Before" }
    return $Text.Replace($Before,$After)
}

$portable = Run-Check (Join-Path $fixture 'rtlcheck.json') 'icarus'
if ($portable.waveformAcceptance.timescale -cne '1ps' -or $portable.waveformAcceptance.sampleCount -ne 33 -or
    $portable.waveformAcceptance.vcdValueChecks -ne 365 -or $portable.waveformAcceptance.handshakeHolds.response.held -ne 4 -or
    $portable.waveformAcceptance.handshakeHolds.response.resetAborts -ne 1 -or
    $portable.waveformAcceptance.handshakeHolds.response.violations) {
    throw 'The public capture does not have the expected control and response assertions.'
}
$positive = Run-Audit $portable 'write-ids-ledger'
Assert-Reorder $positive
Write-Host 'PASS W follows AW issue order, while the B trace follows BID and preserves FIFO order within an ID'
Write-Host 'PASS Reset cancels two completed writes and one incomplete address before ID 0 is reused'

$mainReport = Join-Path $portable.runDirectory 'summary.json'
$sourceLedger = $portable.waveformAcceptance.handshakeLedgerPath
$reportCopy = Join-Path $root 'test-report.json'
$ledgerCopy = Join-Path $root 'test-handshake.json'
$testReport = Read-Data $mainReport
$testReport.waveformAcceptance.handshakeLedgerPath = $ledgerCopy
Write-Data $reportCopy $testReport
$edited = Read-Data $sourceLedger
($edited.samples | Where-Object tick -EQ 96000).pins['axi_write_ids_tb.bid'] = '10'
Write-Data $ledgerCopy $edited
$log = Join-Path $root 'changed-bid.log'
& pwsh -NoProfile -File $auditTool -Report $reportCopy *> $log
if ($LASTEXITCODE -eq 0 -or -not (Select-String -LiteralPath $log -Pattern 'axi_write_ids_tb.bid.+differs from the VCD' -Quiet)) {
    throw 'The audit accepted an ID record that disagrees with the VCD.'
}
Write-Host 'PASS Changing a BID only in the handshake log is rejected against the original VCD'

$edited = Read-Data $sourceLedger
$edited.settings.channels.response.payload = @('axi_write_ids_tb.bresp')
Write-Data $ledgerCopy $edited
$log = Join-Path $root 'missing-bid.log'
& pwsh -NoProfile -File $auditTool -Report $reportCopy *> $log
if ($LASTEXITCODE -eq 0 -or -not (Select-String -LiteralPath $log -Pattern 'Capture both AWID and BID' -Quiet)) {
    throw 'A report capturing AWID alone cannot fall back to an implicit ID.'
}
Write-Host 'PASS A missing BID refuses the ambiguous mapping'

$renamed = Copy-Fixture 'renamed'
foreach ($file in 'axi_write_ids_tb.sv','axi_write_ids_observer.sv','rtlcheck.json') {
    $path = Join-Path $renamed $file
    $source = [IO.File]::ReadAllText($path) -creplace '\bawid\b','write_tag' -creplace '\bbid\b','response_tag'
    if ($file -ceq 'axi_write_ids_tb.sv') {
        $source = Change-Text $source 'axi_write_id_scheduler dut(.*);' 'axi_write_id_scheduler dut(.awid(write_tag),.bid(response_tag),.*);'
    }
    [IO.File]::WriteAllText($path,$source)
}
$mapping = Join-Path $renamed 'pins.json'
Write-Data $mapping @{awid='axi_write_ids_tb.write_tag';bid='axi_write_ids_tb.response_tag'}
$renamedRun = Run-Check (Join-Path $renamed 'rtlcheck.json') 'mapped'
Assert-Reorder (Run-Audit $renamedRun 'mapped-ledger' $mapping)
Write-Host 'PASS Custom AWID and BID names are bound to the captured channel payloads'

function Run-Injection([string]$Name,[int]$Start,[string]$IdBits) {
    $copy = Copy-Fixture $Name
    $tbPath = Join-Path $copy 'axi_write_ids_tb.sv'
    $source = [IO.File]::ReadAllText($tbPath)
    $probe = @'
wire [1:0] native_bid;
    logic inject_bid=0;
    logic [1:0] injected=0;
    axi_write_id_scheduler dut(.bid(native_bid),.*);
    assign bid=inject_bid ? injected : native_bid;
'@
    $source = Change-Text $source 'axi_write_id_scheduler dut(.*);' $probe.TrimEnd()
    $scenes = 'Hold the offered ID 3 while finishing ID 2','Queue a second ID 1 while finishing the first',
        'Finish the second ID 1 while the first offer stalls','Accept ID 3 after three stalled cycles'
    for ($index=$Start; $index -lt $scenes.Count; $index++) {
        $line = 'tick("{0}",3''b111,4''b{1});' -f $scenes[$index], '1111'
        $replacement = 'tick("{0}",3''b111,4''b{1}11);' -f $scenes[$index], $IdBits
        if ($index -eq $Start) { $replacement = "inject_bid=1; injected=2'b$IdBits; " + $replacement }
        $source = Change-Text $source $line $replacement
    }
    $source = Change-Text $source 'tick("First ID 1 bypasses' 'inject_bid=0; tick("First ID 1 bypasses'
    [IO.File]::WriteAllText($tbPath,$source)
    return Run-Audit (Run-Check (Join-Path $copy 'rtlcheck.json') $Name) "$Name-ledger"
}

$early = Run-Injection 'early-id' 0 '10'
$issue = $early.issues[0]
if ($early.status -cne 'violation' -or $issue.kind -cne 'bvalid_before_completed_aw_and_w' -or $issue.tick -ne 46000 -or
    $issue.idBits -cne '10' -or ($issue.eligibleIds -join ',') -cne '11' -or $early.bursts[1].response.tick -ne 76000) {
    throw 'BID 2 must be rejected at first presentation even with ID 3 ready and the ID 2 final beat on this edge.'
}
Write-Host 'PASS An early BID is flagged even when another ID is ready and the matching WLAST transfers on that edge'

$changed = Run-Injection 'changed-id' 2 '10'
$issue = $changed.issues[0]
if ($changed.status -cne 'violation' -or $issue.kind -cne 'b_payload_changed_before_handshake' -or
    $issue.firstValidTick -ne 46000 -or $issue.tick -ne 66000 -or $issue.expectedIdBits -cne '11' -or $issue.observedIdBits -cne '10' -or
    $changed.bursts[0].response -or $changed.bursts[1].response -or $changed.bursts[-1].response.tick -ne 216000 -or
    $changed.bursts[0].status -cne 'unresolved_at_reset' -or $changed.resets[1].attributionKnown -ne $false) {
    throw 'A changed BID during a stall must not be assigned to either transaction, and reset must permit recovery.'
}
Write-Host 'PASS A BID change during B backpressure remains unassigned through handshake and recovers at reset'

$unknownB = Run-Injection 'unknown-bid' 0 'xz'
if ($unknownB.status -cne 'inconclusive' -or $unknownB.issues[0].kind -cne 'unknown_bid' -or
    $unknownB.issues[0].tick -ne 46000 -or $unknownB.issues[0].idBits -cne 'XZ' -or
    $unknownB.bursts[0].response -or $unknownB.bursts[-1].response.tick -ne 216000) {
    throw 'An unknown BID must preserve X/Z and leave ownership unassigned until a reset.'
}
$unknownInput = Copy-Fixture 'unknown-awid'
$path = Join-Path $unknownInput 'axi_write_ids_tb.sv'
$source = [IO.File]::ReadAllText($path)
$binding = "wire [1:0] known_awid=(awid===2'bxz) ? 2'd3 : awid;" + [Environment]::NewLine + '    axi_write_id_scheduler dut(.awid(known_awid),.*);'
$source = Change-Text $source 'axi_write_id_scheduler dut(.*);' $binding
$source = Change-Text $source 'awid=3; awaddr=' "awid=2'bxz; awaddr="
[IO.File]::WriteAllText($path,$source)
$unknownA = Run-Audit (Run-Check (Join-Path $unknownInput 'rtlcheck.json') 'unknown-awid') 'unknown-awid-ledger'
if ($unknownA.status -cne 'inconclusive' -or $unknownA.issues[0].kind -cne 'unknown_awid' -or
    $unknownA.issues[0].tick -ne 26000 -or $unknownA.issues[0].idBits -cne 'XZ' -or $unknownA.bursts.Count -ne 1 -or
    $unknownA.bursts[0].address -cne '0x244' -or $unknownA.bursts[0].response.tick -ne 216000) {
    throw 'An unknown AWID must preserve X/Z and stop assigning transactions up to the next reset.'
}
Write-Host 'PASS X/Z on either ID is preserved and the audit does not guess an owner'

$patterns = [ordered]@{
    'depth2-two-ids' = '^WRITE_IDS_SCOREBOARD depth=2 ids=2 addresses=49 beats=122 responses=49 reordered=2 same_id_overlap=17 early_w=6 b_stalls=69 aw_stalls=102 w_stalls=33 concurrent=34$'
    'depth5-eight-ids' = '^WRITE_IDS_SCOREBOARD depth=5 ids=8 addresses=57 beats=142 responses=57 reordered=10 same_id_overlap=3 early_w=16 b_stalls=64 aw_stalls=85 w_stalls=15 concurrent=40$'
}
foreach ($case in $portable.validation.cases) {
    if (!$patterns.Contains($case.id) -or -not (Select-String -LiteralPath $case.check.simulate.stdout -Pattern $patterns[$case.id] -Quiet)) {
        throw "Independent evidence changed for $($case.id)."
    }
}
Write-Host 'PASS Independent scoreboards verify 106 writes, 264 W beats, 12 cross-ID bypasses and both queue capacities'

$matrixArgs = @('-Mode','testbench','-Manifest',(Join-Path $examples 'axi-write-ids.json'),'-OutDir',(Join-Path $root 'matrix'),'-ReuseControls','-Json')
$mutation = (& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @matrixArgs) -join [Environment]::NewLine
$code = $LASTEXITCODE
$matrix = ConvertFrom-Json -InputObject $mutation -AsHashtable
if ($code -ne 0 -or $matrix.profileComparison.cellCount -ne 14 -or $matrix.metrics.controlsPassed -ne 14 -or
    $matrix.metrics.faultsAtExpectedStage -ne 12) {
    throw "The mutation matrix failed. $($matrix.runDirectory)"
}
$expectedResults = [ordered]@{
    'global-response-fifo'='public_detected'; 'take-newest-equal-id'='public_detected'; 'select-before-w'='public_detected';
    'replace-stalled-b'='public_detected'; 'discard-w-before-aw'='public_detected'; 'hard-coded-aw-depth'='validation_only';
    'hard-coded-w-depth'='validation_only'
}
foreach ($row in $matrix.profileComparison.rows) {
    $expect = $expectedResults[$row.mutationId]
    $public = if ($expect -ceq 'validation_only') { 'survived' } else { $expect }
    if ($row.outcomes.public -cne $public -or $row.outcomes.independent -cne $expect) {
        throw "Wrong result for $($row.mutationId) in $($matrix.runDirectory)."
    }
    Write-Host "PASS $($row.mutationId)"
}

if ($ModelSimBin) {
    $native = Copy-Fixture 'modelsim'
    $nativeConfig = Join-Path $native 'rtlcheck.json'
    $model = Read-Data $nativeConfig
    $model.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    Write-Data $nativeConfig $model
    $nativeRun = Run-Check $nativeConfig 'modelsim'
    if ($nativeRun.waveformAcceptance.timescale -cne '1fs' -or $nativeRun.waveformAcceptance.vcdValueChecks -ne 365) {
        throw 'Unexpected ModelSim capture timebase or sample value checks.'
    }
    Assert-Reorder (Run-Audit $nativeRun 'modelsim-ledger')
    Write-Host 'PASS ModelSim independently repeats the accepted AW, W and BID attribution'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }

if ($QuartusMap) {
    $native = Copy-Fixture 'quartus'
    $nativeConfig = Join-Path $native 'quartus.json'
    $synthesis = Read-Data $nativeConfig
    $synthesis.synthesis.executable = $QuartusMap
    Write-Data $nativeConfig $synthesis
    $netlist = Run-Check $nativeConfig 'quartus' -Netlist
    if ($netlist.initial.netlist.status -cne 'passed' -or $netlist.initial.netlist.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $netlist.initial.netlist.check.simulate.stdout -Pattern '^AXI_WRITE_IDS_PASS controls=23 addresses=8 beats=8 b_checks=10 responses=5$' -Quiet)) {
        throw 'Quartus functional netlist did not pass the original AXI write response assertions.'
    }
    Write-Host 'PASS Quartus functional netlist reproduces the original write-response behavior'
} else { Write-Host 'SKIP Quartus without -QuartusMap' }
Write-Host "Evidence $root"
