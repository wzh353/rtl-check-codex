#requires -Version 7.2
param([string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('ahb-retarget-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$fixture = Join-Path $kit 'examples/evaluation/ahb-interconnect'
$project = Join-Path $root 'project'
Copy-Item -LiteralPath $fixture -Destination $project -Recurse
$config = Join-Path $project 'retarget.json'
$hashes = Get-FileHash -LiteralPath @((Get-ChildItem -LiteralPath $fixture -File).FullName)
$address = 'ahb_retarget_tb.HADDR'
$trans = 'ahb_retarget_tb.HTRANS'
$right = 'ahb_retarget_tb.right_offer'

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Run-Check([string]$Name, $Settings, [string]$Directory = $project, [int]$Exit = 0, [string]$Wave = 'ready') {
    $path = $config
    if ($Settings) {
        $path = Join-Path $Directory "$Name.json"
        [IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $Settings -Depth 18))
    }
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $report = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $Exit -or ($code -eq 0 -and ($report.status -cne 'passed' -or $report.waveformAcceptance.status -cne $Wave))) {
        throw "$Name returned $code and $($report.waveformAcceptance.status). $($report.error) $($report.initial.diagnostic) $($report.waveformAcceptance.diagnostic)"
    }
    $report
}
function Read-Ledger($Report) { Read-Data $Report.waveformAcceptance.handshakeLedgerPath }
function Get-ClosingEdge($Ledger) { $Ledger.samples | Where-Object tick -eq 35000 }
function New-ScratchBench([string]$Name, [System.Collections.IDictionary]$Edits) {
    $directory = Join-Path $root "fixture-$Name"
    Copy-Item -LiteralPath $fixture -Destination $directory -Recurse
    $bench = Join-Path $directory 'ahb_retarget_tb.sv'
    $text = [IO.File]::ReadAllText($bench)
    foreach ($entry in $Edits.GetEnumerator()) {
        if ([regex]::Matches($text,[regex]::Escape($entry.Key)).Count -ne 1) { throw "Scratch stimulus changed at $($entry.Key)." }
        $text = $text.Replace($entry.Key,$entry.Value)
    }
    [IO.File]::WriteAllText($bench,$text)
    $directory
}

$healthy = Run-Check 'healthy' $null
$wave = $healthy.waveformAcceptance
$ledger = Read-Ledger $healthy
$event = (Get-ClosingEdge $ledger).holds.address
$stats = $ledger.holds.address
$accepted = @($ledger.samples | Where-Object { $_.channels.address -ceq 'transfer' })
$cancelled = $ledger.samples | Where-Object { $_.holds.address.status -ceq 'cancelled' }
if ($healthy.validation.passedCount -ne 2 -or $ledger.timescale -cne '1ps' -or
    $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or
    $stats.stalledEdges -ne 4 -or $stats.allowedPayloadChangeEdges -ne 1 -or $stats.held -ne 2 -or
    $stats.violations -ne 0 -or $stats.indeterminate -ne 0 -or $stats.cancellations -ne 1 -or
    ($accepted.tick -join ',') -cne '15000,35000,65000,75000' -or
    $accepted[1].pins[$address] -cne '010100' -or $event.status -cne 'payload_change_allowed' -or $event.fromTick -ne 25000 -or
    $event.allowedChanges[$address].before -cne '000100' -or $event.allowedChanges[$address].after -cne '010100' -or
    $event.allowedChanges[$address].condition.signal -cne 'ahb_retarget_tb.HRESP' -or $event.allowedChanges[$address].condition.value -cne '1' -or
    $cancelled.tick -ne 95000 -or $cancelled.holds.address.fromTick -ne 85000 -or
    -not (Select-String -LiteralPath $wave.stimulusPath -Pattern '在 1 个采样沿观察到允许的载荷变化' -SimpleMatch -Quiet)) {
    throw "The same replay must show accepted retargeting, ordinary address holds and a withdrawal. $root"
}
Write-Host 'PASS AHB-Lite retargets the response at the last ERROR edge and preserves ordinary holds and cancellation.'

$strict = Read-Data $config
[void]$strict.waveformAcceptance.handshakes.channels.address.Remove('payloadChangeWhen')
$strictRun = Run-Check 'strict' $strict
$strictLedger = Read-Ledger $strictRun
$wrong = Read-Data $config
$wrong.waveformAcceptance.handshakes.channels.address.payloadChangeWhen[$address].signal = $right
$wrongRun = Run-Check 'wrong-previous-edge' $wrong
$wrongLedger = Read-Ledger $wrongRun
$wrongEdge = Get-ClosingEdge $wrongLedger
if ($strictLedger.holds.address.firstViolation.tick -ne 35000 -or $strictLedger.holds.address.violations -ne 1 -or
    $strictLedger.holds.address.Contains('allowedPayloadChangeEdges') -or
    $wrongEdge.holds.address.status -cne 'violation' -or $wrongEdge.holds.address.changes[$address].condition.value -cne '0' -or
    $wrongEdge.pins[$right] -cne '1' -or $wrongLedger.holds.address.allowedPayloadChangeEdges -ne 0) {
    throw 'Strict monitoring and the stalled-edge condition must reject the same changed address.'
}
Write-Host 'PASS An allowance uses the previous stalled edge and is opt-in for each field.'

$firstError = 'wire right_offer=HSEL[1];'
$finalError = 'step("last ERROR retargets to right", ''h14, NONSEQ,'
$differentTrans = 'step("last ERROR retargets to right", ''h14, 2''b11,'
$unknownLogs = [ordered]@{}
foreach ($marker in 'X','Z') {
    $edits = @{$firstError="wire right_offer=HRESP && !HREADY ? 1'b$($marker.ToLowerInvariant()) : HSEL[1];"}
    $directory = New-ScratchBench "unknown-$marker" $edits
    $permitted = Read-Data $config
    $permitted.waveformAcceptance.handshakes.channels.address.payloadChangeWhen[$address].signal = $right
    $run = Run-Check "unknown-$marker" $permitted $directory
    $captured = Read-Ledger $run
    $sample = (Get-ClosingEdge $captured).holds.address
    if ($sample.status -cne 'indeterminate' -or $sample.reason -cne 'unknown_payload_change_condition' -or
        $sample.uncertainChanges[$address].condition.value -cne $marker -or
        $captured.holds.address.indeterminate -ne 1 -or $captured.holds.address.allowedPayloadChangeEdges -ne 0) {
        throw "The $marker condition must be retained without crediting the address change."
    }
    $unknownLogs[$marker] = $run.waveformAcceptance.handshakeLedgerPath
}
$bothDir = New-ScratchBench 'unknown-with-violation' @{
    $firstError="wire right_offer=HRESP && !HREADY ? 1'bx : HSEL[1];";$finalError=$differentTrans
}
$both = Run-Check 'unknown-with-violation' $permitted $bothDir
$sample = (Get-ClosingEdge (Read-Ledger $both)).holds.address
if ($sample.status -cne 'violation' -or $sample.changes[$trans].after -cne '11' -or $sample.uncertainChanges[$address].condition.value -cne 'X') {
    throw 'An uncertain authorization cannot hide a definite change on another field.'
}
Write-Host 'PASS X/Z conditions remain indeterminate and concurrent definite changes remain visible.'

$mixedDir = New-ScratchBench 'mixed' @{$finalError=$differentTrans}
$mixed = Run-Check 'mixed' (Read-Data $config) $mixedDir
$sample = (Get-ClosingEdge (Read-Ledger $mixed)).holds.address
if ($sample.status -cne 'violation' -or $sample.changes[$trans].before -cne '10' -or $sample.changes[$trans].after -cne '11' -or
    $sample.changes.Contains($address) -or $sample.allowedChanges[$address].condition.value -cne '1' -or
    $mixed.waveformAcceptance.handshakeHolds.address.allowedPayloadChangeEdges -ne 1) {
    throw 'A permitted address change must preserve the other field violation on the same edge.'
}
$ordinaryDir = New-ScratchBench 'ordinary' @{
    'step("replacement right wait 2",      ''h04'='step("replacement right wait 2",      ''h08';
    'step("read right and accept left",    ''h04'='step("read right and accept left",    ''h08'
}
$ordinary = Run-Check 'ordinary' (Read-Data $config) $ordinaryDir
$ordinaryStats = $ordinary.waveformAcceptance.handshakeHolds.address
if ($ordinaryStats.violations -ne 1 -or $ordinaryStats.allowedPayloadChangeEdges -ne 1 -or
    $ordinaryStats.firstViolation.fromTick -ne 45000 -or $ordinaryStats.firstViolation.tick -ne 55000 -or
    $ordinaryStats.firstViolation.changes[$address].condition.value -cne '0') { throw 'An ordinary stalled address change was missed.' }
Write-Host 'PASS The error allowance preserves ordinary waits and other payload requirements.'

$unlisted = Read-Data $config
$unlisted.waveformAcceptance.handshakes.channels.address.payloadChangeWhen = @{'ahb_retarget_tb.HSEL'=@{signal='ahb_retarget_tb.HRESP';active=1}}
$bad = Run-Check 'unlisted' $unlisted -Exit 2
if ($bad.error -cnotlike "*'ahb_retarget_tb.HSEL' to be listed in payload*") { throw 'An unlisted field must be rejected.' }
$vector = Read-Data $config
$vector.waveformAcceptance.handshakes.channels.address.payloadChangeWhen[$address].signal = $trans
$bad = Run-Check 'vector-predicate' $vector -Wave 'invalid_evidence'
if ($bad.waveformAcceptance.diagnostic -cnotlike "*'ahb_retarget_tb.HTRANS' must be scalar*" -or $bad.waveformAcceptance.vcdPath) {
    throw 'A vector condition must not receive a trusted waveform.'
}
Write-Host 'PASS The configuration enforces selected payloads and scalar conditions.'

$maskDir = Join-Path $root 'mask-fixture'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/axis-keep-hold') -Destination $maskDir -Recurse
$maskConfig = Read-Data (Join-Path $maskDir 'rtlcheck.json')
$dataPin = 'hold_word_tb.out_data'
$keepPin = 'hold_word_tb.out_keep'
$maskConfig.waveformAcceptance.handshakes.channels.output.payloadChangeWhen = @{$dataPin=@{signal='hold_word_tb.out_valid';active=1}}
$maskLogs = @(foreach ($mode in 0,1,2) {
    $maskConfig.parameters = @{MODE=$mode}
    $run = Run-Check "mask-$mode" $maskConfig $maskDir
    $l = Read-Ledger $run
    $e = $l.samples[1].holds.output
    if (($mode -eq 0 -and ($e.status -cne 'held' -or $l.holds.output.allowedPayloadChangeEdges -ne 0)) -or
        ($mode -eq 1 -and ($e.status -cne 'payload_change_allowed' -or ($e.allowedChanges[$dataPin].lanes -join ',') -cne '0' -or
            $e.maskStates[$dataPin].comparedLanes -cne '01' -or $l.holds.output.allowedPayloadChangeEdges -ne 2)) -or
        ($mode -eq 2 -and ($e.status -cne 'violation' -or -not $e.changes.Contains($keepPin)))) {
        throw "The masked hold classification changed in mode $mode."
    }
    $run.waveformAcceptance.handshakeLedgerPath
})
Write-Host 'PASS Payload allowances preserve lane masks and the mask signal own hold check.'

$manifest = Join-Path $kit 'examples/evaluation/ahb-retarget.json'
$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -ReuseControls `
    -Parallelism 2 -OutDir (Join-Path $root 'matrix') -Json
$code = $LASTEXITCODE
$matrix = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
$public = $matrix.cases | Where-Object id -CEQ 'public.freezes-first-error-offer'
$missed = $matrix.cases | Where-Object id -CEQ 'public.freezes-reverse-error-offer'
$reverse = $matrix.cases | Where-Object id -CEQ 'independent.freezes-reverse-error-offer'
if ($code -ne 0 -or $matrix.profileComparison.cellCount -ne 4 -or $matrix.metrics.controlsPassed -ne 4 -or
    $public.detection.outcome -cne 'public_detected' -or $public.detection.assertion.line -ne 37 -or
    $public.detection.assertion.simulationTime -ne 45000 -or $public.detection.assertion.simulationTimeUnit -cne 'ps' -or
    $missed.detection.outcome -cne 'survived' -or $reverse.detection.outcome -cne 'validation_only' -or
    $reverse.detection.validation -cne 'reverse-retarget' -or $reverse.detection.assertion.line -ne 35 -or
    $reverse.detection.assertion.simulationTime -ne 45000 -or $reverse.detection.assertion.simulationTimeUnit -cne 'ps') {
    throw 'The reverse direction must catch the specialized stale-target fault independently.'
}
foreach ($file in $hashes) {
    if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash) { throw "A fixture input changed at $($file.Path)." }
}
Write-Host 'PASS The two rerouting defects reach their public and independent assertions at 45 ns.'

$proof = [ordered]@{healthy=Join-Path $healthy.runDirectory 'summary.json';table=$wave.stimulusPath;ledger=$wave.handshakeLedgerPath;
    vcd=$wave.vcdPath;gtkw=$wave.gtkwPath;openCommand=$wave.openCommand;accepted=$accepted.tick;held=$stats;retarget=$event;
    strict=$strictRun.waveformAcceptance.handshakeLedgerPath;unknown=$unknownLogs;mixed=$mixed.waveformAcceptance.handshakeLedgerPath;
    ordinary=$ordinary.waveformAcceptance.handshakeLedgerPath;masked=$maskLogs;matrix=Join-Path $matrix.runDirectory 'summary.json';
    public=$public.detection;reverse=$reverse.detection}
[IO.File]::WriteAllText((Join-Path $root 'evidence.json'),(ConvertTo-Json -InputObject $proof -Depth 13))
Write-Host "Evidence $root"
