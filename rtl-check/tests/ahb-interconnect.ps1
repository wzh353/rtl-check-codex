#requires -Version 7.2
param([string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('ahb-interconnect-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$fixture = Join-Path $kit 'examples/evaluation/ahb-interconnect'
$project = Join-Path $root 'project'
Copy-Item -LiteralPath $fixture -Destination $project -Recurse
$config = Join-Path $project 'rtlcheck.json'
$hashes = Get-FileHash -LiteralPath @((Get-ChildItem -LiteralPath $fixture -File).FullName)

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Save-Config([string]$Name, $Settings, [string]$Directory = $project) {
    $path = Join-Path $Directory "$Name.json"
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $Settings -Depth 16))
    $path
}
function Invoke-Check([string]$Name, [string]$ConfigPath, [string]$WaveStatus = 'ready') {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $ConfigPath -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $report = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $report.status -cne 'passed' -or $report.validation.status -cne 'passed' -or
        $report.waveformAcceptance.status -cne $WaveStatus) {
        throw "$Name returned $code with $($report.status) and $($report.waveformAcceptance.status). $($report.error) $($report.waveformAcceptance.diagnostic) $($report.runDirectory)"
    }
    $report
}
function Get-Withdrawal($Ledger) {
    ($Ledger.samples | Where-Object tick -eq 35000).holds.address
}

$healthy = Invoke-Check 'healthy' $config
$wave = $healthy.waveformAcceptance
$ledger = Read-Data $wave.handshakeLedgerPath
$event = Get-Withdrawal $ledger
$before = $ledger.samples | Where-Object tick -eq 25000
$after = $ledger.samples | Where-Object tick -eq 35000
$stats = $ledger.holds.address
$transfers = @($ledger.samples | Where-Object { $_.channels.address -ceq 'transfer' })
$correctHistory = '^AHB_SWITCH_HISTORY accepted=7 first_errors=5 complete_errors=4$'
if ($ledger.timescale -cne '1ps' -or $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or
    $stats.stalledEdges -ne 3 -or $stats.cancellations -ne 1 -or $stats.held -ne 2 -or $stats.violations -ne 0 -or
    ($transfers.tick -join ',') -cne '15000,45000,75000' -or $event.status -cne 'cancelled' -or $event.fromTick -ne 25000 -or
    $before.pins.'ahb_switch_tb.HREADY' -cne '0' -or $before.pins.'ahb_switch_tb.HRESP' -cne '1' -or
    $after.pins.'ahb_switch_tb.HREADY' -cne '1' -or $after.pins.'ahb_switch_tb.HTRANS' -cne '00' -or
    $event.cancellation.stalled.value -cne '1' -or $event.cancellation.withdrawal.value -cne '1' -or
    -not (Select-String -LiteralPath $healthy.validation.cases[0].check.simulate.stdout -Pattern $correctHistory -Quiet) -or
    -not (Select-String -LiteralPath $wave.stimulusPath -Pattern '确认撤销 1 次' -SimpleMatch -Quiet)) {
    throw "The waveform needs one ERROR cancellation, two ordinary holds and three accepted addresses. $root"
}
Write-Host 'PASS AHB-Lite records the legal 25 to 35 ns cancellation while checking ordinary backpressure.'

$comparison = [ordered]@{}
foreach ($name in 'legacy','wrong-stalled-edge','wrong-withdrawal-value') {
    $settings = Read-Data $config
    $channel = $settings.waveformAcceptance.handshakes.channels.address
    switch -CaseSensitive ($name) {
        'legacy' { $channel.Remove('holdCancellation') }
        'wrong-stalled-edge' { $channel.holdCancellation.stalled.signal = 'ahb_switch_tb.HREADY' }
        'wrong-withdrawal-value' { $channel.holdCancellation.withdrawal.active = 0 }
    }
    $report = Invoke-Check $name (Save-Config $name $settings)
    $data = Read-Data $report.waveformAcceptance.handshakeLedgerPath
    $withdraw = Get-Withdrawal $data
    $hold = $data.holds.address
    if ($withdraw.status -cne 'violation' -or $withdraw.reason -cne 'valid_dropped' -or $hold.violations -ne 1 -or $hold.held -ne 2 -or
        ($name -ceq 'legacy' -and ($hold.Contains('cancellations') -or $withdraw.Contains('cancellation'))) -or
        ($name -ceq 'wrong-stalled-edge' -and $withdraw.cancellation.stalled.value -cne '0') -or
        ($name -ceq 'wrong-withdrawal-value' -and $withdraw.cancellation.withdrawal.value -cne '1')) {
        throw "$name must keep reporting the 25 to 35 ns drop as a violation. $root"
    }
    $comparison[$name] = $report.waveformAcceptance.handshakeLedgerPath
}
Write-Host 'PASS Strict holds and the two cancellation predicates use their own sampled edges.'

foreach ($unknown in 'X','Z') {
    $directory = Join-Path $root "monitor-$unknown"
    Copy-Item -LiteralPath $fixture -Destination $directory -Recurse
    $tbPath = Join-Path $directory 'ahb_switch_tb.sv'
    $tb = [IO.File]::ReadAllText($tbPath)
    $line = 'wire address_idle=HTRANS == IDLE;'
    if (-not $tb.Contains($line)) { throw 'The scratch monitor input could not be found.' }
    $marker = "wire address_idle=HRESP && !HREADY ? 1'b$($unknown.ToLowerInvariant()) : (HTRANS == IDLE);"
    [IO.File]::WriteAllText($tbPath, $tb.Replace($line, $marker))
    $settings = Read-Data $config
    $rule = $settings.waveformAcceptance.handshakes.channels.address.holdCancellation
    $rule.stalled.signal = 'ahb_switch_tb.address_idle'
    $report = Invoke-Check "unknown-$unknown" (Save-Config "unknown-$unknown" $settings $directory)
    $data = Read-Data $report.waveformAcceptance.handshakeLedgerPath
    $withdraw = Get-Withdrawal $data
    if ($withdraw.status -cne 'indeterminate' -or $withdraw.reason -cne 'unknown_hold_cancellation' -or
        $withdraw.cancellation.stalled.value -cne $unknown -or $withdraw.cancellation.withdrawal.value -cne '1' -or
        $data.holds.address.indeterminate -ne 1 -or $data.holds.address.violations -ne 0 -or $data.holds.address.cancellations -ne 0) {
        throw "The $unknown pin must leave the withdrawal indeterminate. $root"
    }
    $comparison["unknown-$unknown"] = $report.waveformAcceptance.handshakeLedgerPath
}
Write-Host 'PASS AHB-Lite cancellation reports retain X and Z on the stalled edge.'

$settings = Read-Data $config
$settings.waveformAcceptance.handshakes.channels.address.holdCancellation.stalled.signal = 'ahb_switch_tb.HTRANS'
$invalid = Invoke-Check 'nonscalar' (Save-Config 'nonscalar' $settings) 'invalid_evidence'
if ($invalid.waveformAcceptance.diagnostic -cnotlike "*'ahb_switch_tb.HTRANS' must be scalar*" -or $invalid.waveformAcceptance.vcdPath) {
    throw 'A two-bit cancellation signal cannot yield a trusted waveform.'
}
Write-Host 'PASS A vector cannot be used to accept a scalar hold cancellation.'

$manifest = Join-Path $kit 'examples/evaluation/ahb-interconnect.json'
$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -ReuseControls `
    -Parallelism 3 -OutDir (Join-Path $root 'matrix') -Json
$code = $LASTEXITCODE
$matrix = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
$expected = [ordered]@{
    'mux-uses-next-address'='survived,public_detected,public_detected,validation_only'
    'ready-on-first-error'='survived,survived,public_detected,validation_only'
    'drops-next-after-error'='survived,survived,survived,validation_only'
    'captures-target-during-wait'='survived,public_detected,public_detected,validation_only'
    'starts-transfer-on-busy'='survived,survived,survived,validation_only'
    'forwards-wrong-slave-error'='survived,survived,survived,validation_only'
}
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 24 -or
    $matrix.metrics.controlsPassed -ne 24 -or $matrix.profileComparison.rows.Count -ne $expected.Count) {
    throw "The AHB-Lite matrix must check six mutations against four profiles. $root"
}
foreach ($row in $matrix.profileComparison.rows) {
    if (($row.outcomes.psbase.Values -join ',') -cne $expected[$row.mutationId]) { throw "Unexpected detection for $($row.mutationId)." }
}
$assertions = [ordered]@{
    'turnover.mux-uses-next-address'=25000
    'turnover.captures-target-during-wait'=35000
    'cancel.ready-on-first-error'=25000
    'independent.drops-next-after-error'=45000
    'independent.starts-transfer-on-busy'=75000
    'independent.forwards-wrong-slave-error'=45000
}
foreach ($entry in $assertions.GetEnumerator()) {
    $cell = $matrix.cases | Where-Object id -CEQ $entry.Key
    $assertion = $cell.detection.assertion
    if ($assertion.simulationTime -ne $entry.Value -or $assertion.simulationTimeUnit -cne 'ps' -or $assertion.simulationTimescale -cne '1ps') {
        throw "Missing native time for $($entry.Key)."
    }
}
foreach ($file in $hashes) {
    if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash) { throw "A fixture input changed at $($file.Path)." }
}
Write-Host 'PASS Four profiles attribute six interconnect faults to their public or independent assertions.'

$result = [ordered]@{healthy=Join-Path $healthy.runDirectory 'summary.json';matrix=Join-Path $matrix.runDirectory 'summary.json';
    table=$wave.stimulusPath;vcd=$wave.vcdPath;gtkw=$wave.gtkwPath;openCommand=$wave.openCommand;ledger=$wave.handshakeLedgerPath;
    cancellation=$event;hold=$stats;comparison=$comparison;scalarRejection=Join-Path $invalid.runDirectory 'summary.json';
    validator=$healthy.validation.cases[0].check.simulate.stdout}
[IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $result -Depth 12))
Write-Host "Evidence $root"
