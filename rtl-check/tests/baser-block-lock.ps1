#requires -Version 7.2
param([string]$ModelSimBin,[string]$QuartusMap,[string]$Yowasp,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'baser-block-lock'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('baser-lock-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Write-Data([string]$Path,$Value) { [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 25)) }
function Copy-Fixture([string]$Name) {
    $copy = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $copy -Recurse
    return $copy
}
function Run-Check([string]$Config,[string]$Name,[int]$ExpectedExit=0) {
    $raw = & pwsh -NoProfile -File $cli check -Config $Config -OutDir (Join-Path $root $Name) -TimeoutSeconds 120 -Json
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $status = if ($ExpectedExit -eq 0) { 'passed' } else { 'failed' }
    if ($code -ne $ExpectedExit -or $r.status -cne $status) {
        throw "$Name got exit $code and status $($r.status). $($r.error) $($r.initial.diagnostic) $($r.runDirectory)"
    }
    return $r
}
function Get-AcceptedTrace($Run,[string]$Timescale) {
    $w = $Run.waveformAcceptance
    if ($Run.validation.passedCount -ne 3 -or $w.status -cne 'ready' -or $w.timescale -cne $Timescale -or
        $w.sampleCount -ne 51 -or $w.vcdValueChecks -ne 357 -or $w.vcdEdgeChecks -ne 51 -or
        $w.handshakeCounts.headers.transfers -ne 44 -or $w.handshakeCounts.slide.transfers -ne 2 -or
        $w.handshakeCounts.deliver.transfers -ne 12 -or $w.handshakeHolds.slide.held -ne 4 -or
        $w.handshakeHolds.slide.violations -or $w.randomSeeds.status -cne 'not_used') {
        throw "The accepted capture is incomplete. $($w.diagnostic) $($Run.runDirectory)"
    }
    $capture = Read-Data $w.handshakeLedgerPath
    if ($capture.vcdSha256 -cne (Get-FileHash -LiteralPath $w.vcdPath).Hash) { throw 'The ledger does not match the VCD.' }
    $capture.vcdPath = $w.vcdPath
    $capture.header = Read-RtlWaveformAcceptanceVcd $w.vcdPath $w.signals
    return $capture
}
function Assert-Pins($Capture,[int]$Ns,$Expected) {
    $tick = ConvertTo-RtlVcdTick $Ns 'ns' $Capture.timescale
    $values = [ordered]@{}
    foreach ($field in $Expected.Keys) {
        $values["baser_block_lock_tb.$field"] = $Expected[$field]
    }
    $record = @{tick=$tick;kind='Block sync sample';values=$values;edge=$Capture.edge}
    if ((Confirm-RtlVcdRecords $Capture.vcdPath $Capture.header @($record) -TrackEdges) -ne $values.Count) {
        throw "Incomplete VCD evidence at $Ns ns."
    }
}
function Assert-FirstSlip($Capture) {
    Assert-Pins $Capture 16 @{rx_valid='0';rx_header='00';slip_valid='0'}
    Assert-Pins $Capture 36 @{rx_valid='1';rx_header='01';slip_valid='1';slip_ready='0'}
    Assert-Pins $Capture 56 @{slip_valid='1';slip_ready='1'}
    Assert-Pins $Capture 66 @{rx_valid='1';rx_header='00';slip_valid='0';block_lock='0'}
    Assert-Pins $Capture 76 @{rx_valid='0';slip_valid='0';block_lock='0'}
    Assert-Pins $Capture 166 @{rx_header='10';block_lock='0';block_valid='0'}
    Assert-Pins $Capture 176 @{block_lock='1';block_valid='1';slip_valid='0'}
}
function Assert-Boundary($Capture) {
    Assert-Pins $Capture 256 @{rx_header='00';block_lock='1';block_valid='0'}
    Assert-Pins $Capture 266 @{rx_header='11';block_lock='1';block_valid='0'}
    Assert-Pins $Capture 276 @{rx_header='10';block_lock='1';block_valid='1'}
    Assert-Pins $Capture 336 @{rx_header='11';block_lock='1';block_valid='0';slip_valid='0'}
    Assert-Pins $Capture 346 @{rx_header='01';block_lock='0';block_valid='0';slip_valid='1';slip_ready='0'}
    Assert-Pins $Capture 366 @{slip_valid='1';slip_ready='1';block_lock='0'}
    Assert-Pins $Capture 466 @{block_lock='0';block_valid='0'}
    Assert-Pins $Capture 476 @{block_lock='1';block_valid='1'}
}

$portable = Run-Check (Join-Path $fixture 'rtlcheck.json') 'icarus'
$capture = Get-AcceptedTrace $portable '1ps'
Assert-FirstSlip $capture
Write-Host 'PASS Slip backpressure, two guard clocks and an idle RX bubble preserve the acquisition count'
Assert-Boundary $capture
Write-Host 'PASS Separates tracking windows, loses lock on the tail sample and reacquires before delivery resumes'

$scoreboards = [ordered]@{
    'standard64'='window=64 limit=16 settle=2 random_payload=1 seed=3a1bf275'
    'odd-window'='window=11 limit=4 settle=3 random_payload=0 seed=00000000'
    'zero-guard'='window=7 limit=1 settle=0 random_payload=0 seed=00000000'
}
foreach ($case in $portable.validation.cases) {
    $pattern = '^BASER_SERIAL ' + $scoreboards[$case.id] + ' phases=66 slips=2211 recovery_slips=66 tail_losses=1 retained=1 '
    if (!$scoreboards.Contains($case.id) -or $case.check.status -cne 'passed' -or
        -not (Select-String -LiteralPath $case.check.simulate.stdout -Pattern $pattern -Quiet)) {
        throw "Serial campaign evidence differs for $($case.id)."
    }
}
Write-Host 'PASS Reconstructs 66 physical start phases on each of three configurations and recovers after controlled corruption'

$matrixArgs = @('-Mode','testbench','-Manifest',(Join-Path $examples 'baser-block-lock.json'),'-OutDir',(Join-Path $root 'matrix'),'-ReuseControls','-Json')
$matrixRaw = (& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @matrixArgs) -join [Environment]::NewLine
$code = $LASTEXITCODE
$matrix = $matrixRaw | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.profileComparison.cellCount -ne 16 -or $matrix.metrics.controlsPassed -ne 16 -or
    $matrix.metrics.faultsAtExpectedStage -ne 14) { throw "Block sync matrix failed. $($matrix.runDirectory)" }
$onlyIndependent = 'accepts-z-as-a-header','truncates-standard-error-count'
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
    $boundary = $proved.covers | Where-Object id -CEQ 'boundary_slip'
    $trace = $proved.replay.traces | Where-Object id -CEQ 'boundary_slip'
    $lockAgain = $proved.replay.traces | Where-Object id -CEQ 'relock_after_tail'
    $last = (Read-Data $trace.observationsPath)[-1]
    $relocked = (Read-Data $lockAgain.observationsPath)[-1]
    if ($proved.status -cne 'passed' -or $proved.depth -ne 18 -or $proved.reachedCount -ne 3 -or $proved.reachedCoverCount -ne 3 -or
        $proved.replay.status -cne 'reproduced' -or $trace.step -ne 10 -or $trace.status -cne 'reproduced' -or
        $boundary.earliest.status -cne 'verified' -or $boundary.earliest.provedThroughStep -ne 9 -or
        $last.target.event -cne 'hit' -or $last.pins.block_lock -cne '0' -or $last.pins.slip_valid -cne '1' -or
        $lockAgain.status -cne 'reproduced' -or $relocked.pins.block_lock -cne '1' -or $relocked.pins.block_valid -cne '1') {
        throw 'The independent formal model did not prove and replay the expected window-tail loss and recovery.'
    }
    Write-Host 'PASS Bounded proof checks three assertions and replays all covers including earliest window-tail loss at step 10'

    $bad = Copy-Fixture 'formal-fault'
    $path = Join-Path $bad 'baser_block_sync.sv'
    $rtl = [IO.File]::ReadAllText($path)
    $before = "invalid_count == ERROR_BITS'(INVALID_LIMIT-1))"
    if (!$rtl.Contains($before)) { throw 'Missing formal threshold mutation point.' }
    $fault = $rtl.Replace($before,"invalid_count == ERROR_BITS'(INVALID_LIMIT-1) && sample_count != SAMPLE_BITS'(BLOCK_WINDOW-1))")
    [IO.File]::WriteAllText($path,$fault)
    $configuration.formal.Remove('requiredCovers')
    $configuration.formal.Remove('earliestCovers')
    $configuration.formal.depth = 9
    $badConfig = Join-Path $bad 'formal.json'
    Write-Data $badConfig $configuration
    $prefix = (Run-Check $badConfig 'red-prefix').initial.formal
    $configuration.formal.depth = 10
    Write-Data $badConfig $configuration
    $failed = (Run-Check $badConfig 'red-boundary' 1).initial.formal
    $witness = $failed.replay.traces | Where-Object id -CEQ 'correct_lock'
    $last = (Read-Data $witness.observationsPath)[-1]
    if ($prefix.status -cne 'passed' -or $prefix.depth -ne 9 -or $prefix.reachedCount -ne 3 -or
        $failed.status -cne 'failed' -or $failed.depth -ne 10 -or $witness.status -cne 'reproduced' -or
        $witness.kind -cne 'assert' -or $witness.step -ne 10 -or $last.target.condition -cne '0' -or
        $last.pins.block_lock -cne '1' -or $last.pins.slip_valid -cne '0') {
        throw 'The broken threshold must pass through step 9 and fail at step 10 with a matching native replay.'
    }
    Write-Host 'PASS The threshold fault has no failure through step 9 and reproduces its first failed assertion at step 10'
} else { Write-Host 'SKIP Yosys without -Yowasp' }

if ($ModelSimBin) {
    $copy = Copy-Fixture 'modelsim'
    $configPath = Join-Path $copy 'rtlcheck.json'
    $config = Read-Data $configPath
    $config.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    Write-Data $configPath $config
    $native = Run-Check $configPath 'modelsim'
    $capture = Get-AcceptedTrace $native '1fs'
    Assert-FirstSlip $capture
    Assert-Boundary $capture
    Write-Host 'PASS ModelSim reproduces all phase transitions and independent serial campaigns'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }

if ($QuartusMap) {
    $copy = Copy-Fixture 'quartus'
    $configPath = Join-Path $copy 'quartus.json'
    $config = Read-Data $configPath
    $config.synthesis.executable = $QuartusMap
    Write-Data $configPath $config
    $native = (Run-Check $configPath 'quartus').initial.netlist
    if ($native.status -cne 'passed' -or $native.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $native.check.simulate.stdout -Pattern '^BASER_BLOCK_LOCK_PASS checks=51 slips=2 blocks=12$' -Quiet)) {
        throw 'Quartus functional netlist did not pass the original assertions.'
    }
    Write-Host 'PASS Quartus functional netlist passes the original block-lock and slip assertions'
} else { Write-Host 'SKIP Quartus without -QuartusMap' }
Write-Host "Evidence $root"
