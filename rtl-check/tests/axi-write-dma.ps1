#requires -Version 7.2
param([string]$ModelSimBin,[string]$QuartusMap,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$cli = Join-Path $kit 'rtl-check.ps1'
$auditor = Join-Path $kit 'rtl-axi-write-ledger.ps1'
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'axi-burst'
$config = Join-Path $fixture 'write-dma.json'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('write-dma-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
function Write-Data([string]$Path,$Value) { [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 20)) }
function Run-Check([string]$Config,[string]$Name) {
    $raw = & pwsh -NoProfile -File $cli check -Config $Config -TimeoutSeconds 120 -Json -OutDir (Join-Path $root $Name)
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $r.status -cne 'passed' -or $r.validation.passedCount -ne 3) {
        throw "$Name did not pass all original assertions. $($r.error) $($r.initial.diagnostic) $($r.runDirectory)"
    }
    return $r
}
function Run-Audit([string]$ReportPath,[string]$Name) {
    $raw = & pwsh -NoProfile -File $auditor -Report $ReportPath
    if ($LASTEXITCODE -ne 0) { throw "$Name could not verify the original write capture." }
    $text = $raw -join [Environment]::NewLine
    [IO.File]::WriteAllText((Join-Path $root "$Name.json"),$text)
    return $text | ConvertFrom-Json -AsHashtable
}
function Assert-Wave($Run,[string]$Timescale) {
    $w = $Run.waveformAcceptance
    if ($w.status -cne 'ready' -or $w.timescale -cne $Timescale -or $w.sampleCount -ne 44 -or
        $w.vcdEdgeChecks -ne 44 -or $w.vcdValueChecks -ne 536 -or $w.signals.Count -ne 28 -or $w.displaySignals.Count -ne 16 -or
        $w.handshakeCounts.request.transfers -ne 4 -or $w.handshakeCounts.source.transfers -ne 3 -or
        $w.handshakeCounts.address.transfers -ne 3 -or $w.handshakeCounts.data.transfers -ne 4 -or
        $w.handshakeCounts.response.transfers -ne 3 -or $w.handshakeCounts.completion.transfers -ne 4 -or
        $w.handshakeHolds.address.held -ne 2 -or $w.handshakeHolds.data.held -ne 2 -or $w.handshakeHolds.completion.held -ne 2 -or
        @($w.handshakeHolds.Values | Where-Object { $_.violations -or $_.indeterminate }).Count) {
        throw "Unexpected write DMA waveform. $($w.diagnostic) $($Run.runDirectory)"
    }
}
function Assert-Audit($Evidence,[int]$TicksPerNs) {
    if ($Evidence.status -cne 'verified' -or $Evidence.samples -ne 27 -or $Evidence.vcdValueChecks -ne 405 -or
        $Evidence.bursts.Count -ne 3 -or $Evidence.issues.Count -or $Evidence.pending.waitingForW -or
        $Evidence.pending.waitingForB -or $Evidence.pending.unpairedW) {
        throw 'The audit did not bind three completed writes to the verified VCD.'
    }
    $burst = $Evidence.bursts
    $addresses = @($burst | ForEach-Object { $_['address'] })
    if (($addresses -join ',') -cne '0xFFD,0x1000,0x202' -or ($burst.beats -join ',') -cne '1,2,1' -or
        $burst[0].firstWTick -ne 36*$TicksPerNs -or $burst[0].awTick -ne 56*$TicksPerNs -or
        $burst[0].response.tick -ne 66*$TicksPerNs -or $burst[0].response.bits -cne '10' -or
        $burst[1].awTick -ne 86*$TicksPerNs -or $burst[1].firstWTick -ne 106*$TicksPerNs -or
        $burst[1].lastWTick -ne 116*$TicksPerNs -or $burst[1].response.tick -ne 136*$TicksPerNs -or
        $burst[1].response.bits -cne '11' -or $burst[2].firstWTick -ne $burst[2].awTick -or
        $burst[2].response.bits -cne '00') {
        throw 'The audit lost AW/W ordering, the two-page split or B timing.'
    }
    $writes = @(foreach ($item in $burst) { foreach ($beat in $item.dataBeats) { $beat.enabledBytes } })
    $pairs = $writes | ForEach-Object { "$($_.address)=$($_.hex)" }
    if (($pairs -join ',') -cne '0xFFD=0x11,0xFFF=0x33,0x1000=0x44,0x1001=0x55,0x1002=0x66,0x1004=0x88,0x202=0x9A,0x203=0xBC') {
        throw 'The byte map contains a disabled lane or omits an enabled address.'
    }
}

$portable = Run-Check $config 'portable'
Assert-Wave $portable '1ps'
Write-Host 'PASS The Icarus waveform checks 28 pins, including W before AW and stalled payloads'
$portableReport = Join-Path $portable.runDirectory 'summary.json'
$proof = Run-Audit $portableReport 'verified-write-ledger'
Assert-Audit $proof 1000
Write-Host 'PASS Recomputes both AW/W issue orders, the B responses and eight enabled byte addresses from the VCD'

$forged = Read-Data $portableReport
$altered = Read-Data $forged.waveformAcceptance.handshakeLedgerPath
$altered.samples[3].pins.'axi_write_dma_tb.wstrb'='1111'
$alteredPath = Join-Path $root 'tampered-handshake.json'
Write-Data $alteredPath $altered
$forged.waveformAcceptance.handshakeLedgerPath = $alteredPath
$forgedPath = Join-Path $root 'tampered-report.json'
Write-Data $forgedPath $forged
$log = Join-Path $root 'tampered-audit.log'
& pwsh -NoProfile -File $auditor -Report $forgedPath *> $log
if ($LASTEXITCODE -eq 0 -or -not (Select-String -LiteralPath $log -Pattern 'differs from the VCD' -Quiet)) {
    throw 'The audit trusted an edited WSTRB record without observing the original waveform.'
}
Write-Host 'PASS Rejects a modified strobe even when the ledger still names the original VCD digest'

$negativeRoot = Join-Path $root 'early-b-input'
Copy-Item -LiteralPath $fixture -Destination $negativeRoot -Recurse
$negativeConfig = Join-Path $negativeRoot 'write-dma.json'
$tb = Join-Path $negativeRoot 'axi_write_dma_tb.sv'
$source = [IO.File]::ReadAllText($tb)
$changed = $source.Replace('s_valid=0; wready=0;','s_valid=0; wready=0; bvalid=1; bresp=2;')
$changed = $changed.Replace("32'h44332211","32'b0100010010xz01100010001000010001").Replace("32'h33221100","32'b10xz0110001000100001000100000000")
if ($changed -ceq $source -or $changed -notlike '*bvalid=1; bresp=2;*') { throw 'Missing early response or four-state injection.' }
[IO.File]::WriteAllText($tb,$changed)
$negative = Run-Check $negativeConfig 'early-b'
if ($negative.waveformAcceptance.status -cne 'ready') { throw 'The negative audit requires a real accepted waveform.' }
$negativeProof = Run-Audit (Join-Path $negative.runDirectory 'summary.json') 'early-b-ledger'
$early = @($negativeProof.issues | Where-Object kind -CEQ 'bvalid_before_completed_aw_and_w')
$byte = $negativeProof.bursts[0].dataBeats[0].enabledBytes | Where-Object address -CEQ '0xFFF'
if ($negativeProof.status -cne 'violation' -or $early.Count -ne 1 -or $early[0].tick -ne 46000 -or
    $negativeProof.bursts[0].response.firstValidTick -ne 46000 -or $negativeProof.bursts[0].response.tick -ne 66000 -or
    $byte.bits -cne '10XZ0110' -or $null -ne $byte.hex) {
    throw 'The verified waveform lost early BVALID or converted an enabled X/Z byte.'
}
Write-Host 'PASS Flags the first illegal BVALID presentation separately from its eventual handshake and preserves X/Z'

$markers = @(
    'WRITE_DMA_SCOREBOARD_PASS width=4 max=3 descriptors=19 positions=1991 enabled=1586 aw=180 w=510 b=180 aw_first=90 w_first=103 stalls=751 zero=8 xz=1 max256=0',
    'WRITE_DMA_SCOREBOARD_PASS width=8 max=5 descriptors=19 positions=1991 enabled=1586 aw=72 w=261 b=72 aw_first=35 w_first=44 stalls=254 zero=4 xz=1 max256=0',
    'WRITE_DMA_SCOREBOARD_PASS width=4 max=256 descriptors=19 positions=1991 enabled=1586 aw=34 w=510 b=34 aw_first=17 w_first=18 stalls=134 zero=8 xz=1 max256=1'
)
$observed = @($portable.validation.cases | ForEach-Object {
    (Select-String -LiteralPath $_.check.simulate.stdout -Pattern '^WRITE_DMA_SCOREBOARD_PASS ').Line
})
if (($markers -join [char]10) -cne ($observed -join [char]10)) { throw 'Unexpected independent scoreboard histories.' }
Write-Host 'PASS Three independent scoreboards verify 5,973 positions, 4,758 enabled bytes and a full 256-beat burst'

$manifest = Join-Path $examples 'axi-write-dma.json'
$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -ReuseControls -Parallelism 2 -Json `
    -Manifest $manifest -OutDir (Join-Path $root 'matrix')
$code = $LASTEXITCODE
$matrix = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 18 -or
    $matrix.metrics.controlsPassed -ne 18 -or $matrix.metrics.faultsAtExpectedStage -ne 15) {
    throw "Unexpected mutation outcomes. $($matrix.error) $($matrix.runDirectory)"
}
foreach ($public in ($matrix.cases | Where-Object profileId -CEQ 'public')) {
    $id = $public.mutationId
    $independent = $matrix.cases | Where-Object id -CEQ "independent.$id"
    if (-not ($public.controlRtlMatched -and $public.faultRtlMatched -and
              $independent.controlRtlMatched -and $independent.faultRtlMatched) -or
        $public.faultRtlSha256 -cne $independent.faultRtlSha256) {
        throw "Public and independent profiles checked different RTL for $id."
    }
    $failure = $public.expectedFailure
    if ($failure.stage -ceq 'validation') {
        if ($public.detection.outcome -cne 'survived' -or $independent.detection.outcome -cne 'validation_only' -or
            $independent.observedFailure.validation -cne $failure.validation -or
            -not $independent.observedFailure.message.Contains($failure.messageContains)) {
            throw "Independent validation missed the intended failure for $id."
        }
    } elseif ($public.detection.outcome -cne 'public_detected' -or $independent.detection.outcome -cne 'public_detected' -or
        $public.observedFailure.stage -cne 'simulate' -or -not $public.observedFailure.message.Contains($failure.messageContains)) {
        throw "Expected public testbench failure for $id."
    }
    Write-Host "PASS $id"
}

if ($ModelSimBin) {
    $msRoot = Join-Path $root 'modelsim-input'
    Copy-Item -LiteralPath $fixture -Destination $msRoot -Recurse
    $msPath = Join-Path $msRoot 'write-dma.json'
    $cfg = Read-Data $msPath
    $cfg.simulator = @{engine='modelsim';binDirectory=(Resolve-Path -LiteralPath $ModelSimBin).Path}
    Write-Data $msPath $cfg
    $ms = Run-Check $msPath 'modelsim'
    Assert-Wave $ms '1fs'
    Assert-Audit (Run-Audit (Join-Path $ms.runDirectory 'summary.json') 'modelsim-write-ledger') 1000000
    Write-Host 'PASS ModelSim independently reproduces the same AXI write and byte evidence'
}

if ($QuartusMap) {
    $nativeRoot = Join-Path $root 'quartus-input'
    Copy-Item -LiteralPath $fixture -Destination $nativeRoot -Recurse
    $nativePath = Join-Path $nativeRoot 'write-dma-quartus.json'
    $cfg = Read-Data $nativePath
    $cfg.synthesis.executable = (Resolve-Path -LiteralPath $QuartusMap).Path
    Write-Data $nativePath $cfg
    $native = Run-Check $nativePath 'quartus'
    if ($native.initial.netlist.status -cne 'passed' -or $native.initial.netlist.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $native.initial.netlist.check.simulate.stdout -Pattern '^AXI_WRITE_DMA_PASS controls=27 addresses=5 data=6 status=6$' -Quiet)) {
        throw "The Quartus functional netlist did not reproduce the original assertions. $($native.runDirectory)"
    }
    Write-Host 'PASS The Quartus functional netlist passes all original write and response scenarios'
}
Write-Host "Evidence $root"
