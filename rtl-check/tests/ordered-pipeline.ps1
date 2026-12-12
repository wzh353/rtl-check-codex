#requires -Version 7.2
param([string]$EvidenceDir, [string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$fixture = Join-Path $kit 'examples/evaluation/symmetric-fir'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('ordered-pipeline-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) {
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
}

function Invoke-FirCapture([string]$Name, [scriptblock]$Edit) {
    $project = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $project -Recurse
    $config = Join-Path $project 'rtlcheck.json'
    $settings = Read-Data $config
    if ($Edit) {
        $null = & $Edit $settings $project
        [IO.File]::WriteAllText($config, ($settings | ConvertTo-Json -Depth 20))
    }
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -TimeoutSeconds 120 -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or $run.initial.regressionsPassed -ne 4 -or
        $run.validation.status -cne 'passed' -or $run.validation.passedCount -ne 3) {
        throw "Public or independent FIR test failed for $Name. $($run.error) $($run.runDirectory)"
    }
    return $run.waveformAcceptance
}

function Confirm-FirCapture($Wave, [string]$Engine, [string]$Unit, [long]$Ticks) {
    if ($Wave.status -cne 'ready' -or $Wave.engine -cne $Engine -or $Wave.case -cne 'elastic' -or
        $Wave.timescale -cne $Unit -or $Wave.sampleCount -ne 27 -or $Wave.vcdValueChecks -ne 112 -or
        $Wave.handshakeHolds.input.violations -or $Wave.handshakeHolds.output.violations) {
        throw "FIR capture failed on $Engine. $($Wave.diagnostic)"
    }
    $ledger = Read-Data $Wave.orderedPipelineLedgerPath
    $handshakes = Read-Data $Wave.handshakeLedgerPath
    $counts = $ledger.counts
    $samples = $ledger.samples
    if ($ledger.case -cne $Wave.case -or $ledger.sampling -cne 'pre_edge' -or $ledger.sourceLedger -cne 'handshakes.json' -or
        $ledger.timescale -cne $Unit -or $ledger.rtlSha256 -cne $Wave.rtlSha256 -or $ledger.testInputSha256 -cne $Wave.testInputSha256 -or
        $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $Wave.vcdPath).Hash -or $ledger.vcdSha256 -cne $handshakes.vcdSha256 -or
        $ledger.firstTick -ne 15*$Ticks -or $ledger.lastTick -ne 175*$Ticks -or $handshakes.samples.Count -ne 17 -or
        $counts.inputTransfers -ne 8 -or $counts.outputTransfers -ne 6 -or $counts.delivered -ne 6 -or $counts.discardedOnReset -ne 2 -or
        $counts.peakInFlight -ne 2 -or $counts.stalledCycles -ne 3 -or $counts.pendingAtEnd -or $counts.unresolvedInputs -or
        $counts.unpairedOutputs -or $ledger.gaps.Count -or $samples.Count -ne 8) { throw "Incomplete FIR binding or counts on $Engine." }
    foreach ($key in $counts.psbase.Keys) {
        if ($counts[$key] -ne $Wave.orderedPipelineCounts[$key]) { throw "Published count differs on $Engine for $key." }
    }
    # Expected pin values at accepted edges, independently of the order in the exported ledger.
    $inputs = @(25,35,65,85,95,115,135,145)
    $first = @(45,75,85,$null,$null,135,155,165)
    $last = @(65,75,95,$null,$null,135,155,165)
    $values = @('11111100','00010000','00101010',$null,$null,'00000000','00000010','00000101')
    for ($i=0; $i -lt $samples.Count; $i++) {
        $record = $samples[$i]
        $edge = ($inputs[$i]-15)/10
        if ($record.Contains('firstHoldViolationTick') -or $record.index -ne $i+1 -or $record.inputTick -ne $inputs[$i]*$Ticks -or $record.inputEdge -ne $edge -or
            $record.epoch -ne (1+[int]($i -ge 5)) -or
            $record.inputPayload['fir_tb.in_sample'] -cne $handshakes.samples[$edge].pins['fir_tb.in_sample']) {
            throw "Incorrect input sample $i on $Engine."
        }
        if ($null -eq $first[$i]) {
            if ($record.status -cne 'reset' -or $record.resetTick -ne 105*$Ticks -or
                $null -ne $record.firstValidTick -or $null -ne $record.transferTick -or $null -ne $record.outputPayload) {
                throw 'Reset must flush both queued samples without charging a transfer to either.'
            }
        } elseif ($record.status -cne 'delivered' -or $record.firstValidTick -ne $first[$i]*$Ticks -or
            $record.transferTick -ne $last[$i]*$Ticks -or $record.firstValidCycles -ne ($first[$i]-$inputs[$i])/10 -or
            $record.transferCycles -ne ($last[$i]-$inputs[$i])/10 -or $record.stalledCycles -ne ($last[$i]-$first[$i])/10 -or
            $record.firstPayload['fir_tb.out_sample'] -cne $values[$i] -or $record.outputPayload['fir_tb.out_sample'] -cne $values[$i]) {
            throw "Incorrect presentation, stalls or delivery for sample $i on $Engine."
        }
    }
    $table = [IO.File]::ReadAllLines($Wave.stimulusPath)
    if ($table -cnotcontains '| 1 | 25 ns | 45 ns | 65 ns | 2 | 4 | 2 | delivered |' -or
        $table -cnotcontains '| 2 | 35 ns | 75 ns | 75 ns | 4 | 4 | 0 | delivered |' -or
        !($table -clike '*| 105 ns |*| out_sample=7 | out_sample=7 |*') -or
        !($table -clike '*| out_sample=-4 | out_sample=-4 |*') -or !($table -clike '*](ordered-pipeline.json)*')) {
        throw 'The table must distinguish output backpressure from waiting behind another sample.'
    }
    return $handshakes
}

$wave = Invoke-FirCapture 'icarus'
$data = Confirm-FirCapture $wave 'icarus' '1ps' 1000
Write-Host 'PASS Binds FIR acceptance, presentation, delivery and reset to the original VCD and signed checks'
if ($ModelSimBin) {
    $native = Invoke-FirCapture 'modelsim' {
        param($config)
        $config.simulator = @{engine='modelsim'; binDirectory=(Resolve-Path -LiteralPath $ModelSimBin).Path}
    }
    $second = Confirm-FirCapture $native 'modelsim' '1fs' 1000000
    for ($i=0; $i -lt $data.samples.Count; $i++) {
        $a = $data.samples[$i]
        $b = $second.samples[$i]
        if ($b.scene -cne $a.scene -or $b.tick -ne 1000*$a.tick) { throw "Timeline mismatch on FIR edge $i." }
        foreach ($pin in $a.pins.psbase.Keys) {
            if ($b.pins[$pin] -cne $a.pins[$pin]) { throw "Signal $pin differs on FIR edge $i." }
        }
    }
    Write-Host 'PASS Matches every sampled pin and all eight latency records in ModelSim and Icarus'
}

$truncated = Invoke-FirCapture 'missing-last' {
    param($config,$project)
    $observer = Join-Path $project $config.waveformAcceptance.observer
    $source = [IO.File]::ReadAllText($observer)
    [IO.File]::WriteAllText($observer, $source.Replace('always @(fir_tb.checked) begin','always @(fir_tb.checked) if (fir_tb.edges < 16) begin'))
}
if ($truncated.status -cne 'invalid_evidence' -or $truncated.orderedPipelineLedgerPath -or $truncated.orderedPipelineCounts -or
    $truncated.gtkwPath -or $truncated.diagnostic -cne 'Ordered pipeline expected 17 handshake edges but observed 16.' -or
    ![IO.File]::Exists($truncated.diagnosticVcdPath)) { throw "An omitted final control edge lost its diagnostic. $($truncated.diagnostic)" }
Write-Host 'PASS Retains a diagnostic VCD when the observer drops the last drain edge'

$legacy = Invoke-FirCapture 'no-pipeline' { param($config) $config.waveformAcceptance.Remove('orderedPipeline') }
if ($legacy.status -cne 'ready' -or $legacy.Contains('orderedPipelineLedgerPath') -or $legacy.Contains('orderedPipelineCounts') -or
    (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $legacy.stimulusPath) 'ordered-pipeline.json')) -or
    [IO.File]::ReadAllText($legacy.stimulusPath).Contains('ordered-pipeline.json')) { throw 'Unexpected evidence on a handshake-only replay.' }
Write-Host 'PASS Leaves the legacy handshake-only export unchanged'

# Exercise boundary cases in memory without modifying any captured evidence.
$settings = @{domain='default';input='input';output='output'}
function Measure-Rows([object[]]$Rows) {
    Read-RtlOrderedPipelineWindow $settings @{settings=$data.settings;rows=$Rows}
}
function Get-Edge([int]$Tick, [string]$InputState='noTransfer', [string]$OutputState='noTransfer',
                  [string]$Valid='0', [string]$Reset='0') {
    return @{tick=$Tick; channels=@{input=$InputState;output=$OutputState}
        pins=@{'fir_tb.rst'=$Reset;'fir_tb.out_valid'=$Valid;'fir_tb.in_sample'='01XZ0011';'fir_tb.out_sample'='Z000X101'}}
}
$reset = Get-Edge 0 'reset' 'reset' '0' '1'
$same = Get-Edge 7 'transfer' 'transfer' '1'
$flow = Measure-Rows @($reset,$same)
$word = $flow.samples[0]
if ($flow.counts.delivered -ne 1 -or $flow.counts.peakInFlight -ne 0 -or $word.firstValidCycles -ne 0 -or
    $word.transferCycles -ne 0 -or $word.transferTick -ne 7 -or $word.inputPayload['fir_tb.in_sample'] -cne '01XZ0011' -or
    $word.outputPayload['fir_tb.out_sample'] -cne 'Z000X101') { throw 'Same-edge transfer or X/Z payload was lost.' }
Write-Host 'PASS Preserves zero-cycle delivery and literal four-state payloads'

$unanchored = Measure-Rows @((Get-Edge 1),$same)
$orphan = Measure-Rows @($reset,(Get-Edge 3 'noTransfer' 'transfer' '1'),$same)
if ($unanchored.gaps[0].reason -cne 'before_observed_reset' -or $unanchored.counts.delivered -or
    $unanchored.counts.unresolvedInputs -ne 1 -or $unanchored.counts.unpairedOutputs -ne 1 -or
    $orphan.gaps[0].reason -cne 'output_without_input' -or $orphan.counts.unpairedOutputs -ne 2 -or
    $orphan.counts.unresolvedInputs -ne 1 -or $orphan.counts.delivered) { throw 'An unanchored or extra output became a trusted match.' }
Write-Host 'PASS Refuses to infer a starting queue from idle pins or an orphan output'

$blocked = Get-Edge 1 'transfer' 'noTransfer' '1'
$next = Get-Edge 2 'transfer' 'noTransfer' '1'
$pending = Measure-Rows @($reset,$blocked,$next)
if ($pending.counts.pendingAtEnd -ne 2 -or $pending.counts.stalledCycles -ne 2 -or
    $pending.samples[0].firstValidTick -ne 1 -or $null -ne $pending.samples[0].transferTick -or
    $null -ne $pending.samples[1].firstValidTick -or $pending.samples[1].status -cne 'pending') { throw 'Unfinished words were retired early.' }
$flushed = Measure-Rows @($reset,$blocked,$next,(Get-Edge 3 'reset' 'reset' '1' '1'),(Get-Edge 4 'reset' 'reset' '0' '1'),$same)
if ($flushed.counts.discardedOnReset -ne 2 -or $flushed.samples[0].firstValidTick -ne 1 -or
    ($flushed.samples.status -join ',') -cne 'reset,reset,delivered' -or $flushed.samples[2].epoch -ne 2) {
    throw 'A multi-cycle reset must flush both words and begin one new epoch.'
}
Write-Host 'PASS Distinguishes a stalled head, an unseen tail and a reset during a stall'

# A hold failure keeps the handshake time but must flag the affected token, even on its release edge.
$release = Get-Edge 3 'noTransfer' 'transfer' '1'
$release.pins['fir_tb.out_sample'] = '10101010'
$release.holds = @{output=@{status='violation';reason='payload_changed'}}
$badWord = Measure-Rows @($reset,$blocked,$next,$release)
if ($badWord.samples[0].firstHoldViolationTick -ne 3 -or $badWord.samples[0].transferTick -ne 3 -or
    $badWord.samples[0].firstPayload['fir_tb.out_sample'] -cne 'Z000X101' -or
    $badWord.samples[0].outputPayload['fir_tb.out_sample'] -cne '10101010' -or $badWord.samples[1].Contains('firstHoldViolationTick')) {
    throw 'The changed output must stay associated with the oldest token.'
}
$next.holds = @{output=@{status='violation';reason='payload_changed'}}
$next.pins['fir_tb.out_sample'] = '01010101'
$changedTwice = Measure-Rows @($reset,$blocked,$next,$release)
if ($changedTwice.samples[0].firstHoldViolationTick -ne 2 -or
    !((Format-RtlOrderedPipeline $changedTwice 1) -clike '*样本 1 在 2 ns*')) { throw 'The first hold violation was overwritten.' }
Write-Host 'PASS Flags the first stalled payload violation without moving the delivery time'

foreach ($fault in @(
    @{reason='unknown_reset';row=Get-Edge 3 'noTransfer' 'noTransfer' '0' 'X'},
    @{reason='unknown_output_valid';row=Get-Edge 3 'noTransfer' 'noTransfer' 'Z'},
    @{reason='indeterminate_handshake';row=Get-Edge 3 'indeterminate' 'noTransfer' '1'},
    @{reason='indeterminate_handshake';row=Get-Edge 3 'noTransfer' 'indeterminate' '1'},
    @{reason='valid_withdrawn';row=Get-Edge 3}
)) {
    $result = Measure-Rows @($reset,$blocked,$next,$fault.row,(Get-Edge 4 'transfer' 'transfer' '1'),(Get-Edge 5 'reset' 'reset' '0' '1'),$same)
    if ($result.gaps[0].reason -cne $fault.reason -or $result.counts.unresolvedInputs -ne 3 -or
        $result.counts.unpairedOutputs -ne 1 -or $result.counts.delivered -ne 1 -or $result.samples[0].lostTick -ne 3 -or
        $result.samples[0].lossReason -cne $fault.reason -or $result.samples[2].lossReason -cne 'awaiting_reset' -or
        ($result.samples.status -join ',') -cne 'unresolved,unresolved,unresolved,delivered' -or $result.samples[-1].epoch -ne 2) {
        throw "Unreliable pairing survived $($fault.reason)."
    }
}
Write-Host 'PASS Suspends pairing on ambiguous controls or withdrawn valid until an observed reset'

foreach ($bad in @(
    @{domain='default';input='input';output='input'},
    @{domain='missing';input='input';output='output'},
    @{domain='default';input='ghost';output='output'},
    @{domain='default';input='input';output='output';other=1}
) + @(foreach ($size in 0,-1,1.5,$true,'17',2147483648L) { $settings + @{expectedEdges=$size} })) {
    $caught = $false
    try { $null = Read-RtlOrderedPipelineSettings $bad @{domains=@{default=$data.settings}} }
    catch { if ($_.Exception.Message -cnotlike 'orderedPipeline*') { throw }; $caught = $true }
    if (!$caught) { throw 'Invalid orderedPipeline selector or edge count accepted.' }
}
foreach ($option in 'reset','holdWhileStalled','holdCancellation') {
    $domain = (Read-Data $wave.handshakeLedgerPath).settings
    if ($option -ceq 'reset') { $domain.Remove('reset') }
    elseif ($option -ceq 'holdWhileStalled') { $domain.channels.output.holdWhileStalled=$false }
    else { $domain.channels.output.holdCancellation=@{stalled=@{};withdrawal=@{}} }
    $caught = $false
    try { $null = Read-RtlOrderedPipelineSettings $settings @{domains=@{default=$domain}} }
    catch { if ($_.Exception.Message -cnotlike 'orderedPipeline*') { throw }; $caught = $true }
    if (!$caught) { throw "Invalid pipeline contract accepted for $option." }
}
Write-Host 'PASS Rejects invalid selectors, reset and hold contracts, and malformed clock counts'
Write-Host "Evidence $root"
