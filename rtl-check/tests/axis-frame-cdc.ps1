#requires -Version 7.2
param([string]$ModelSimBin,[string]$QuartusMap,[string]$Yosys,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'axis-frame-cdc'
$config = Join-Path $fixture 'rtlcheck.json'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('axis-frame-cdc-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
function Set-Config([string]$Path,$Data) { [IO.File]::WriteAllText($Path,($Data | ConvertTo-Json -Depth 18)) }
function Run-Check([string]$Path,[string]$Name,[int]$ExpectedExit = 0) {
    $raw = & pwsh -NoProfile -File $cli check -Config $Path -Json -TimeoutSeconds 120 -OutDir (Join-Path $root $Name)
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) {
        throw "$Name returned $code. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)"
    }
    return $report
}
function Get-Row($Domain,[long]$Tick) {
    $rows = @($Domain.samples | Where-Object tick -EQ $Tick)
    if ($rows.Count -ne 1) { throw "Expected one domain sample at tick $Tick." }
    return $rows[0]
}

function Assert-DualWave($Report,[string]$Timescale,[int]$TicksPerNs) {
    $w = $Report.waveformAcceptance
    if ($Report.status -cne 'passed' -or $Report.validation.passedCount -ne 3 -or $w.status -cne 'ready' -or
        $w.timescale -cne $Timescale -or $w.randomSeeds.status -cne 'not_used' -or $w.sampleCount -ne 60 -or
        $w.vcdEdgeChecks -ne 60 -or $w.vcdValueChecks -ne 346 -or $w.handshakeCounts.ingress.transfers -ne 6 -or
        $w.handshakeCounts.egress.transfers -ne 3 -or $w.handshakeCounts.ingress.reset -ne 3 -or
        $w.handshakeCounts.egress.reset -ne 3 -or $w.handshakeHolds.ingress.held -ne 2 -or
        $w.handshakeHolds.egress.held -ne 2 -or $w.handshakeHolds.egress.resetAborts -ne 1 -or
        @($w.handshakeHolds.Values | Where-Object { $_.violations -or $_.indeterminate }).Count) {
        throw "The two-clock waveform did not certify the expected history. $($w.diagnostic) $($Report.runDirectory)"
    }
    $ledger = Read-Data $w.handshakeLedgerPath
    $s = $ledger.domains.source
    $m = $ledger.domains.sink
    if ($ledger.Contains('samples') -or $ledger.domains.Count -ne 2 -or $s.samples.Count -ne 19 -or $m.samples.Count -ne 35 -or
        $s.firstTick -ne 6*$TicksPerNs -or $m.firstTick -ne 6*$TicksPerNs -or
        $s.lastTick -ne 386*$TicksPerNs -or $m.lastTick -ne 396*$TicksPerNs -or
        $s.edge.signal -cne 'axis_frame_cdc_tb.s_clk' -or $m.edge.signal -cne 'axis_frame_cdc_tb.m_clk' -or
        $s.settings.location -cne 'source' -or $m.settings.location -cne 'sink' -or
        $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $w.vcdPath).Hash -or $ledger.rtlSha256 -cne $w.rtlSha256) {
        throw 'Clock windows or wave binding differ.'
    }
    $firstSource = Get-Row $s (16*$TicksPerNs)
    $firstSink = Get-Row $m (16*$TicksPerNs)
    $in = Get-Row $s (146*$TicksPerNs)
    $out = Get-Row $m (146*$TicksPerNs)
    $resetSource = Get-Row $s (376*$TicksPerNs)
    $resetSink = Get-Row $m (376*$TicksPerNs)
    $abort = Get-Row $m (366*$TicksPerNs)
    if ($firstSource.channels.ingress -cne 'noTransfer' -or $firstSink.channels.egress -cne 'reset' -or
        $resetSource.channels.ingress -cne 'reset' -or $resetSink.channels.egress -cne 'noTransfer' -or
        $in.channels.ingress -cne 'transfer' -or $out.channels.egress -cne 'transfer' -or
        $in.holds.ingress.status -cne 'held' -or $out.holds.egress.status -cne 'held' -or
        $in.holds.ingress.fromTick -ne 136*$TicksPerNs -or $out.holds.egress.fromTick -ne 136*$TicksPerNs -or
        $abort.holds.egress.status -cne 'reset_abort' -or $abort.holds.egress.fromTick -ne 356*$TicksPerNs) {
        throw 'Coincident transfers, their previous edges or independent resets differ.'
    }
    foreach ($point in @(
        @{ns=66;domain=$m;pins=@{m_valid='0';m_data='00110001'}},
        @{ns=146;domain=$s;pins=@{s_valid='1';s_ready='1';s_data='01000001'}},
        @{ns=146;domain=$m;pins=@{m_valid='1';m_ready='1';m_data='00110001';m_last='0'}},
        @{ns=156;domain=$m;pins=@{m_valid='1';m_data='00110010';m_last='1'}},
        @{ns=176;domain=$s;pins=@{s_last='1';s_bad='1';s_data='01000010'}},
        @{ns=276;domain=$m;pins=@{m_valid='1';m_data='01010100';m_last='1'}}
    )) {
        $row = Get-Row $point.domain ($point.ns*$TicksPerNs)
        $names = @($point.pins.Keys | ForEach-Object { "axis_frame_cdc_tb.$_" })
        $value = Read-RtlVcdTrace $w.vcdPath $names 4 $point.ns 'ns'
        foreach ($pin in $point.pins.Keys) {
            $name = "axis_frame_cdc_tb.$pin"
            if ($row.pins[$name] -cne $point.pins[$pin] -or $value.valuesBeforeFailure[$name] -cne $point.pins[$pin]) {
                throw "Wrong observed $pin at $($point.ns) ns."
            }
        }
    }
}

$portable = Run-Check $config 'portable'
Assert-DualWave $portable '1ps' 1000
Write-Host 'PASS One Icarus replay verifies both clock windows, including coincident transfers and staggered resets'

$configInput = Join-Path $root 'config-input'
Copy-Item -LiteralPath $fixture -Destination $configInput -Recurse
$testConfig = Join-Path $configInput 'rtlcheck.json'
$configData = Read-Data $testConfig
foreach ($edit in @('mixed','duplicate','unknown')) {
    $settings = Read-Data $config
    $handshakes = $settings.waveformAcceptance.handshakes
    switch ($edit) {
        'mixed' {$handshakes.location='source'; $expected='replaces location, reset and channels'}
        'duplicate' {
            $handshakes.domains.source.channels.egress=$handshakes.domains.sink.channels.egress
            $expected='declared in more than one domain'
        }
        'unknown' {$handshakes.domains.source.location='absent'; $expected='handshakes.location'}
    }
    Set-Config $testConfig $settings
    $invalid = Run-Check $testConfig "bad-$edit" 2
    if ($invalid.error -notlike "*$expected*") { throw "Wrong error for $edit. $($invalid.error)" }
}
Set-Config $testConfig $configData
Write-Host 'PASS Rejects mixed schema, ambiguous channel names and unknown assertion sites'

$observer = Join-Path $configInput 'axis_frame_cdc_observer.sv'
$original = [IO.File]::ReadAllText($observer)
$needle = 'always @(axis_frame_cdc_tb.source_checked)'
$omitted = $original.Replace($needle, ($needle + [Environment]::NewLine + '        if (axis_frame_cdc_tb.scene != "Source leaves reset first")'))
if ($omitted -ceq $original) { throw 'Missing source observation anchor.' }
[IO.File]::WriteAllText($observer,$omitted)
$missing = Run-Check $testConfig 'missing-coincident-source'
if ($missing.status -cne 'passed' -or $missing.validation.passedCount -ne 3 -or
    $missing.waveformAcceptance.status -cne 'invalid_evidence' -or
    $missing.waveformAcceptance.diagnostic -notmatch "Missing handshake domain 'source' sample.*16000" -or
    $missing.waveformAcceptance.handshakeLedgerPath) {
    throw "The coincident sink sample hid a missing source sample. $($missing.waveformAcceptance.diagnostic)"
}
[IO.File]::WriteAllText($observer,$original)
Write-Host 'PASS Withholds the ledger when only the other domain logs a shared timestamp'

$expectedMarkers = @(
    'AXIS_FRAME_CDC_SCOREBOARD_PASS width=8 depth=2 frames=13 dropped=19 words=19 source_stalls=91 sink_stalls=17 coincident=51',
    'AXIS_FRAME_CDC_SCOREBOARD_PASS width=8 depth=4 frames=18 dropped=14 words=45 source_stalls=39 sink_stalls=24 coincident=66',
    'AXIS_FRAME_CDC_SCOREBOARD_PASS width=13 depth=8 frames=20 dropped=12 words=77 source_stalls=119 sink_stalls=34 coincident=52'
)
$actualMarkers = @($portable.validation.cases | ForEach-Object {
    (Select-String -LiteralPath $_.check.simulate.stdout -Pattern '^AXIS_FRAME_CDC_SCOREBOARD_PASS ').Line
})
if (($actualMarkers -join [char]10) -cne ($expectedMarkers -join [char]10)) { throw 'Unexpected independent scoreboard histories.' }
Write-Host 'PASS Independent scoreboards verify 51 delivered frames, 45 discarded frames and 141 delivered words'

$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -ReuseControls -Json `
    -Manifest (Join-Path $examples 'axis-frame-cdc.json') -OutDir (Join-Path $root 'matrix')
$code = $LASTEXITCODE
$matrix = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 14 -or
    $matrix.metrics.controlsPassed -ne 14 -or $matrix.metrics.faultsAtExpectedStage -ne 11) {
    throw "Unexpected mutation outcomes. $($matrix.error) $($matrix.runDirectory)"
}
foreach ($public in ($matrix.cases | Where-Object profileId -CEQ 'public')) {
    $id = $public.mutationId
    $independent = $matrix.cases | Where-Object id -CEQ "independent.$id"
    if (-not ($public.controlRtlMatched -and $public.faultRtlMatched -and
              $independent.controlRtlMatched -and $independent.faultRtlMatched) -or
        $public.faultRtlSha256 -cne $independent.faultRtlSha256) {
        throw "Public and independent profiles did not check the same fault for $id."
    }
    $failure = $public.expectedFailure
    if ($failure.stage -ceq 'validation') {
        if ($public.detection.outcome -cne 'survived' -or $independent.detection.outcome -cne 'validation_only' -or
            $independent.observedFailure.validation -cne 'depth-two-slow-sink' -or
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
    $native = Read-Data $config
    $native.simulator = @{engine='modelsim'; binDirectory=(Resolve-Path -LiteralPath $ModelSimBin).Path}
    Set-Config $testConfig $native
    $result = Run-Check $testConfig 'modelsim'
    Assert-DualWave $result '1fs' 1000000
    Write-Host 'PASS ModelSim reproduces both original clock histories at femtosecond VCD precision'
}

if ($QuartusMap) {
    $native = Read-Data $config
    $native.synthesis = @{
        engine='quartus'; executable=(Resolve-Path -LiteralPath $QuartusMap).Path; top='axis_frame_cdc'
        family='Cyclone IV E'; device='EP4CE115F29C7'
        netlistSimulation=@{instance='axis_frame_cdc_tb.dut'; libraries=@('altera_primitives.v','cycloneive_atoms.v')}
    }
    Set-Config $testConfig $native
    $result = Run-Check $testConfig 'quartus'
    if ($result.initial.netlist.status -cne 'passed' -or $result.initial.netlist.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $result.initial.netlist.check.simulate.stdout -Pattern '^AXIS_FRAME_CDC_PASS source=19 sink=35 data=6$' -Quiet)) {
        throw "The Quartus function netlist did not reproduce the original assertions. $($result.runDirectory)"
    }
    Write-Host 'PASS Quartus functional netlist passes both-clock frame assertions'
}

if ($Yosys) {
    $structural = Read-Data $config
    $chains = @(
        @{id='commit'; source='commit_toggle'; sourceClock='s_clk'; destination='commit_sync'; destinationClock='m_clk'; stages=2}
        @{id='ack'; source='commit_ack'; sourceClock='m_clk'; destination='ack_sync'; destinationClock='s_clk'; stages=2}
        foreach ($bit in 0..2) {
            @{id="read_$bit"; source="read_gray[$bit]"; sourceClock='m_clk'; destination="read_sync[$bit]"; destinationClock='s_clk'; stages=2}
        }
    )
    $structural.cdc = @{top='axis_frame_cdc'; executable=(Resolve-Path -LiteralPath $Yosys).Path; chains=$chains}
    Set-Config $testConfig $structural
    $result = Run-Check $testConfig 'structural'
    $cdc = $result.initial.cdc
    if ($cdc.status -cne 'passed' -or $cdc.chains.Count -ne 5) {
        throw "Yosys did not verify the commit, acknowledgement and Gray synchronizer paths. $($cdc.diagnostic)"
    }
    Write-Host 'PASS Yosys checks the five listed two-stage Gray and commit handshake paths'
}

Write-Host "Evidence $root"
