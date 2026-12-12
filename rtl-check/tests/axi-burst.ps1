#requires -Version 7.2
param([string]$Yosys, [string]$QuartusMap, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'axi-burst'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('axi-burst-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Report([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }

function Invoke-Check([string]$Config, [string]$Name) {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Config -Json -TimeoutSeconds 120 `
        -OutDir (Join-Path $root $Name)
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $report.status -cne 'passed') {
        throw "$Name failed. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)"
    }
    $report
}

$public = Invoke-Check (Join-Path $fixture 'rtlcheck.json') 'portable'
$wave = $public.waveformAcceptance
if ($wave.status -cne 'ready' -or $wave.sampleCount -ne 24 -or $wave.vcdValueChecks -ne 168 -or
    $wave.vcdEdgeChecks -ne 24 -or $wave.timescale -cne '1ps' -or $wave.randomSeeds.status -cne 'not_used' -or
    $wave.handshakeCounts.request.transfers -ne 6 -or $wave.handshakeCounts.ar.transfers -ne 6 -or
    $wave.handshakeHolds.ar.stalledEdges -ne 2 -or $wave.handshakeHolds.ar.held -ne 2 -or
    $wave.handshakeHolds.ar.violations -ne 0 -or $wave.handshakeHolds.ar.pending -cne 'none' -or
    -not [IO.File]::Exists($wave.gtkwPath)) {
    throw "The aligned sample window differs. $($wave.diagnostic) $($public.runDirectory)"
}
$ledger = Read-Report $wave.handshakeLedgerPath
$sampleColumns = [ordered]@{ araddr=32; arlen=8; ar_payload_bytes=13; arready=1 }
$pins = @($sampleColumns.Keys | ForEach-Object { "axi_burst_tb.$_" })
foreach ($point in @(
    @{ns=25; values=@{araddr=4093; arlen=0; ar_payload_bytes=3; arready=0}},
    @{ns=35; values=@{araddr=4093; arlen=0; ar_payload_bytes=3; arready=0}},
    @{ns=45; values=@{araddr=4093; arlen=0; ar_payload_bytes=3; arready=1}},
    @{ns=55; values=@{araddr=4096; arlen=1; ar_payload_bytes=5; arready=1}},
    @{ns=75; values=@{araddr=6144; arlen=255; ar_payload_bytes=1024; arready=1}}
)) {
    $record = @($ledger.samples | Where-Object tick -EQ (1000 * $point.ns))
    $trace = Read-RtlVcdTrace $wave.vcdPath $pins 4 $point.ns 'ns'
    if ($record.Count -ne 1) { throw "No unique ledger sample at $($point.ns) ns." }
    foreach ($pin in $sampleColumns.Keys) {
        $signal = "axi_burst_tb.$pin"
        $expected = [Convert]::ToString([long]$point.values[$pin], 2).PadLeft($sampleColumns[$pin], '0')
        if ($record[0].pins[$signal] -cne $expected -or $trace.valuesBeforeFailure[$signal] -cne $expected) {
            throw "VCD or ledger $pin differs at $($point.ns) ns."
        }
    }
}
$checks = 1
Write-Host 'PASS Pre-edge samples show the split page, stalled AR and full 256-beat burst'

if ($public.validation.status -cne 'passed' -or $public.validation.passedCount -ne 3) {
    throw 'The independent AXI scoreboard did not pass all three configurations.'
}
foreach ($v in $public.validation.cases) {
    $expected = switch ($v.id) {
        'short-burst-and-offset' { 'AXI_BURST_SCOREBOARD_PASS bytes=4 max=3 descriptors=19 transfers=5858 comparisons=7811' }
        'wide-bus-page' { 'AXI_BURST_SCOREBOARD_PASS bytes=128 max=256 descriptors=19 transfers=95 comparisons=127' }
        'byte-bus' { 'AXI_BURST_SCOREBOARD_PASS bytes=1 max=256 descriptors=19 transfers=301 comparisons=402' }
    }
    $log = [IO.File]::ReadAllLines($v.check.simulate.stdout)
    if (-not $expected -or $log -cnotcontains $expected) { throw "Unexpected independent scoreboard results for $($v.id)." }
}
$checks++
Write-Host 'PASS Independent beat-by-beat scoreboard checks three bus widths and 65,535 useful bytes'

$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -ReuseControls -Json `
    -Manifest (Join-Path $examples 'axi-burst.json') -OutDir (Join-Path $root 'mutations')
$code = $LASTEXITCODE
$matrix = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 10) {
    throw "AXI mutation matrix failed. $($matrix.error) $($matrix.runDirectory)"
}
$publicFaults = $matrix.cases | Where-Object profileId -CEQ 'public'
foreach ($publicFault in $publicFaults) {
    $id = $publicFault.mutationId
    $independent = $matrix.cases | Where-Object id -CEQ "independent.$id"
    if (-not ($publicFault.controlRtlMatched -and $independent.controlRtlMatched -and
              $publicFault.faultRtlMatched -and $independent.faultRtlMatched) -or
        $publicFault.faultRtlSha256 -cne $independent.faultRtlSha256) {
        throw "The two profiles did not share the RTL mutation for $id."
    }
    if ($id -ceq 'ignores-first-beat-offset-at-burst-limit') {
        if ($publicFault.detection.outcome -cne 'survived' -or $independent.detection.outcome -cne 'validation_only' -or
            $independent.observedFailure.validation -cne 'short-burst-and-offset' -or
            $independent.observedFailure.message -cne 'Scoreboard ready=0 expected addr=00002103 len=2 bytes=9 actual addr=00002103 len=3 bytes=12') {
            throw 'The independent test did not catch the overlong unaligned burst.'
        }
    } elseif ($publicFault.detection.outcome -cne 'public_detected' -or $independent.detection.outcome -cne 'public_detected' -or
        $publicFault.observedFailure.stage -cne 'simulate' -or $publicFault.observedFailure.message -notlike "*$($publicFault.expectedFailure.messageContains)*") {
        throw "Wrong detection for $id."
    }
    $checks++
    Write-Host "PASS $id"
}

if ($Yosys) {
    $project = [IO.Directory]::CreateDirectory((Join-Path $root 'formal-input')).FullName
    Copy-Item -LiteralPath $fixture -Destination $project -Recurse
    $formalManifest = Join-Path $project 'axi-burst-formal.json'
    [IO.File]::Copy((Join-Path $examples 'axi-burst-formal.json'),$formalManifest)
    $config = Join-Path $project 'axi-burst/formal.json'
    $settings = Read-Report $config
    $settings.formal.executable = (Resolve-Path -LiteralPath $Yosys).Path
    [IO.File]::WriteAllText($config, ($settings | ConvertTo-Json -Depth 16))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $formalManifest -Mode check `
        -OutDir (Join-Path $root 'formal') -TimeoutSeconds 180 -Json
    $code = $LASTEXITCODE
    $evaluation = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $evaluation.metrics.controlsPassed -ne 1 -or $evaluation.metrics.faultsAtExpectedStage -ne 1) {
        throw "Formal calibration failed. $($evaluation.error) $($evaluation.runDirectory)"
    }
    $case = $evaluation.cases[0]
    $proof = (Read-Report $case.control.reportPath).initial.formal
    $fault = (Read-Report $case.fault.reportPath).initial.formal
    if ($proof.status -cne 'passed' -or $proof.depth -ne 7 -or $proof.reachedCoverCount -ne 3 -or
        $proof.asyncReset.status -cne 'modeled' -or $fault.reason -cne 'assertion_failed' -or
        $fault.replay.status -cne 'reproduced') {
        throw "Expected seven checked steps, three witnesses and native replay of the cross-page fault. $($case.fault.reportPath)"
    }
    $checks++
    Write-Host 'PASS Bounded AXI properties, three reachable cover scenarios and native replay of the page fault'
}

if ($QuartusMap) {
    $project = Join-Path $root 'quartus-input'
    Copy-Item -LiteralPath $fixture -Destination $project -Recurse
    $config = Join-Path $project 'quartus.json'
    $settings = Read-Report $config
    $settings.synthesis.executable = (Resolve-Path -LiteralPath $QuartusMap).Path
    [IO.File]::WriteAllText($config, ($settings | ConvertTo-Json -Depth 16))
    $native = Invoke-Check $config 'quartus'
    $netlist = $native.initial.netlist
    if ($native.initial.synthesis.status -cne 'passed' -or $native.validation.passedCount -ne 3 -or
        $netlist.status -cne 'passed' -or $netlist.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $netlist.check.simulate.stdout -Pattern 'AXI_BURST_PASS requests=6 address_checks=8' -Quiet)) {
        throw "Quartus netlist did not replay the original testbench. $($native.runDirectory)"
    }
    $checks++
    Write-Host 'PASS Quartus functional netlist replays the directed address test'
}
Write-Host "All $checks AXI burst checks passed."
Write-Host "Evidence $root"
