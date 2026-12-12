#requires -Version 7.2
param([string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$fixture = Join-Path $kit 'examples/evaluation/xgmii-fcs'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('xgmii-gaps-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Run-Case([string]$Name,[string]$ConfigName,[scriptblock]$Change,[int]$ExpectedExit=0) {
    $copy = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $copy -Recurse
    $config = Join-Path $copy $ConfigName
    if ($Change) {
        $settings = Read-Data $config
        $null = & $Change $settings
        [IO.File]::WriteAllText($config,($settings | ConvertTo-Json -Depth 15))
    }
    $raw = & pwsh -NoProfile -File $cli check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 80 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $status = if ($ExpectedExit -eq 0) { 'passed' } else { 'error' }
    if ($code -ne $ExpectedExit -or $result.status -cne $status) {
        throw "$Name got exit $code and status $($result.status). $($result.error) $($result.runDirectory)"
    }
    return $result
}

function Assert-GapRun($Run,[string]$Timescale) {
    $wave = $Run.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.timescale -cne $Timescale -or
        $wave.sampleCount -ne 29 -or $wave.vcdValueChecks -ne 145 -or $wave.vcdEdgeChecks -ne 29 -or
        $wave.xgmiiCounts.frames -ne 10 -or $wave.xgmiiCounts.terminated -ne 10) {
        throw "Incomplete gap capture. $($wave.diagnostic) $($Run.runDirectory)"
    }
    $ledger = Read-Data $wave.xgmiiLedgerPath
    $wire = Read-Data $wave.handshakeLedgerPath
    $hash = (Get-FileHash -LiteralPath $wave.vcdPath).Hash
    if ($ledger.vcdSha256 -cne $hash -or $wire.vcdSha256 -cne $hash -or $ledger.rtlSha256 -cne $wave.rtlSha256 -or
        $ledger.testInputSha256 -cne $wave.testInputSha256 -or $ledger.timescale -cne $Timescale) {
        throw 'The decoded gaps and source rows must refer to the accepted VCD and inputs.'
    }
    $header = Read-RtlWaveformAcceptanceVcd $wave.vcdPath $wave.signals
    $records = @(foreach ($row in $wire.samples) {
        @{tick=$row.tick;kind='XGMII gap evidence';values=$row.pins;edge=$wire.edge}
    })
    if ((Confirm-RtlVcdRecords $wave.vcdPath $header $records -TrackEdges) -ne 145) {
        throw 'The original waveform does not agree with the raw handshake rows.'
    }
    $measurements = $ledger.interpacketGaps
    if ($measurements.units -cne 'octet_times' -or $measurements.boundary -cne 'terminate_inclusive_start_exclusive' -or
        $measurements.intervals.Count -ne 9) { throw 'The exercise should report nine adjacent frame intervals.' }
    $expectedCounts = @{measured=2;nonIdle=1;unavailable=6}
    foreach ($entry in $expectedCounts.GetEnumerator()) {
        if ($measurements.counts[$entry.Key] -ne $entry.Value -or $wave.xgmiiGapCounts[$entry.Key] -ne $entry.Value) {
            throw "The report and frame ledger disagree on $($entry.Key) gaps."
        }
    }
    $plan = @(
        @{from=36;to=56;status='measured';octets=10;idle=9},
        @{from=66;to=86;status='unavailable';reason='noTransfer';evidence=76;ready='0'},
        @{from=96;to=116;status='unavailable';reason='indeterminate';evidence=106;ready='X'},
        @{from=126;to=146;status='unavailable';reason='reset';evidence=136;ready='0'},
        @{from=156;to=176;status='unavailable';reason='unknown_control';evidence=166;lane=2;control='X';bits='00000111'},
        @{from=186;to=206;status='unavailable';reason='unknown_control_octet';evidence=196;lane=3;control='1';bits='ZZZZ0111'},
        @{from=216;to=236;status='non_idle';octets=10;idle=8;evidence=226;lane=1;control='0';bits='XXXXZZZZ'},
        @{from=246;to=256;status='unavailable';reason='unexpected_delimiter';evidence=246;lane=7;control='1';bits='11111011'},
        @{from=266;to=276;status='measured';octets=2;idle=1}
    )
    for ($i = 0; $i -lt $plan.Count; $i++) {
        $expected = $plan[$i]
        $gap = $measurements.intervals[$i]
        if ($gap.fromFrame -ne $i -or $gap.toFrame -ne $i+1 -or
            $gap.terminate.tick -ne (ConvertTo-RtlVcdTick $expected.from 'ns' $Timescale) -or $gap.terminate.lane -ne 6 -or
            $gap.start.tick -ne (ConvertTo-RtlVcdTick $expected.to 'ns' $Timescale) -or $gap.start.lane -ne 0 -or
            $gap.status -cne $expected.status -or $gap.octetTimes -ne $expected.octets -or $gap.idleOctets -ne $expected.idle) {
            throw "Wrong extent or count for gap $i."
        }
        if ($expected.status -ceq 'measured') {
            if ($gap.blockedBy -or $gap.firstNonIdle) { throw "Unexpected anomaly in pure Idle gap $i." }
            continue
        }
        $site = if ($expected.reason) { $gap.blockedBy } else { $gap.firstNonIdle }
        if (!$site -or $site['reason'] -cne $expected.reason -or
            $site.tick -ne (ConvertTo-RtlVcdTick $expected.evidence 'ns' $Timescale) -or
            $site.lane -ne $expected.lane -or $site['control'] -cne $expected.control -or $site['bits'] -cne $expected.bits) {
            throw "Wrong blocking edge or raw lane evidence for gap $i."
        }
        $row = $wire.samples | Where-Object tick -EQ $site.tick
        if ($null -eq $site.lane) {
            if ($row.channels.wire -cne $expected.reason -or $row.pins.'xgmii_gap_tb.s_ready' -cne $expected.ready) {
                throw "The gap is not bound to its reset or handshake sample at tick $($site.tick)."
            }
        } elseif ([string]$row.pins.'xgmii_gap_tb.s_rxc'[7-$site.lane] -cne $site.control -or
            $row.pins.'xgmii_gap_tb.s_rxd'.Substring(8*(7-$site.lane),8) -cne $site.bits) {
            throw "The gap is not bound to its raw VCD lane at tick $($site.tick)."
        }
    }
    $table = [IO.File]::ReadAllLines($wave.stimulusPath)
    foreach ($line in @(
        '| 36 ns lane 6 | 56 ns lane 0 | 10 | 9 | measured | 无 |',
        '| 156 ns lane 6 | 176 ns lane 0 | 未确定 | 未确定 | unavailable | 166 ns lane 2 unknown_control |',
        '| 216 ns lane 6 | 236 ns lane 0 | 10 | 8 | non_idle | 226 ns lane 1 |',
        '| 266 ns lane 6 | 276 ns lane 0 | 2 | 1 | measured | 无 |'
    )) {
        if ($table -cnotcontains $line) { throw "The published stimulus table is missing $line" }
    }
}

$configName = 'xgmii-gap-ledger.json'
$icarus = Run-Case 'icarus' $configName
Assert-GapRun $icarus '1ps'
Write-Host 'PASS Measures 10 and 2 octet times from actual Terminate to Start positions'
Write-Host 'PASS Leaves intervals unavailable across a stalled word, X ready and reset'
Write-Host 'PASS Preserves unknown control, unknown control octets and an extra Start after Terminate'
Write-Host 'PASS Counts known non-Idle bytes with X/Z data and publishes the same VCD-backed evidence'

$disabled = (Run-Case 'opt-out' $configName {
    param($config)
    $config.waveformAcceptance.xgmii.interpacketGaps = $false
}).waveformAcceptance
$decoded = Read-Data $disabled.xgmiiLedgerPath
if ($disabled.status -cne 'ready' -or $decoded.frames.Count -ne 10 -or
    $disabled.Contains('xgmiiGapCounts') -or $decoded.Contains('interpacketGaps')) {
    throw 'Explicit opt-out changed the ordinary XGMII frame ledger.'
}
Write-Host 'PASS Keeps the frame ledger usable with gap measurement disabled'

$invalid = Run-Case 'invalid-option' $configName {
    param($config)
    $config.waveformAcceptance.xgmii.interpacketGaps = 'true'
} 2
if ($invalid.error -cne 'xgmii.interpacketGaps must be a Boolean.' -or $invalid.initial -or $invalid.waveformAcceptance) {
    throw 'An invalid gap option must fail configuration validation before simulation.'
}
Write-Host 'PASS Rejects a non-Boolean gap option before replay'

$interrupted = (Run-Case 'interrupted' 'xgmii-ledger.json' {
    param($config)
    $config.waveformAcceptance.xgmii.interpacketGaps = $true
}).waveformAcceptance
$decoded = Read-Data $interrupted.xgmiiLedgerPath
$intervals = $decoded.interpacketGaps.intervals
if ($interrupted.status -cne 'ready' -or $decoded.frames.Count -ne 8 -or $interrupted.xgmiiCounts.verdictsPaired -ne 3 -or
    $intervals.Count -ne 4 -or $interrupted.xgmiiGapCounts.unavailable -ne 4 -or
    ($intervals.fromFrame -join ',') -cne '0,1,2,4' -or ($intervals.toFrame -join ',') -cne '1,2,3,5') {
    throw 'Gap pairing must use adjacent observations and a real preceding Terminate.'
}
Write-Host 'PASS Uses the named handshake domain without bridging an interrupted preceding frame'

if ($ModelSimBin) {
    $native = Run-Case 'modelsim' $configName {
        param($config)
        $config.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    }
    Assert-GapRun $native '1fs'
    Write-Host 'PASS ModelSim reports the same nine intervals at its native timebase'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }
Write-Host "Evidence $root"
