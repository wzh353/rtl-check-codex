#requires -Version 7.2
param([string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$fixture = Join-Path $kit 'examples/evaluation/xgmii-fcs'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('xgmii-ledger-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Run-Ledger([string]$Name,[scriptblock]$Edit,[int]$ExpectedExit=0) {
    $copy = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $copy -Recurse
    $config = Join-Path $copy 'xgmii-ledger.json'
    if ($Edit) {
        $settings = Read-Data $config
        $null = & $Edit $settings
        [IO.File]::WriteAllText($config,($settings | ConvertTo-Json -Depth 20))
    }
    $raw = & pwsh -NoProfile -File $cli check -Config $config -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $status = if ($ExpectedExit -eq 0) { 'passed' } else { 'error' }
    if ($code -ne $ExpectedExit -or $result.status -cne $status) {
        throw "$Name got exit $code and status $($result.status). $($result.error) $($result.waveformAcceptance.diagnostic)"
    }
    return $result
}
function Assert-EdgeEvidence($Run,[string]$Timescale) {
    $w = $Run.waveformAcceptance
    if ($w.status -cne 'ready' -or $w.timescale -cne $Timescale -or $w.sampleCount -ne 27 -or
        $w.vcdEdgeChecks -ne 27 -or $w.vcdValueChecks -ne 189 -or !$w.xgmiiLedgerPath) {
        throw "Expected complete XGMII waveform evidence. $($w.diagnostic)"
    }
    $l = Read-Data $w.xgmiiLedgerPath
    $h = Read-Data $w.handshakeLedgerPath
    $expected = [ordered]@{frames=8;terminated=4;interrupted=4;matched=2;mismatch=0;indeterminate=2;unavailable=4;
        formatIssues=1;verdictsPaired=3;verdictsUnmatched=3}
    foreach ($name in $expected.Keys) {
        if ($l.counts[$name] -ne $expected[$name] -or $w.xgmiiCounts[$name] -ne $expected[$name]) {
            throw "Wrong reported XGMII count for $name."
        }
    }
    if ($l.schemaVersion -ne 1 -or $l.settings.domain -cne 'rx' -or $l.sampling -cne 'pre_edge' -or
        $l.vcdSha256 -cne (Get-FileHash -LiteralPath $w.vcdPath).Hash -or $l.vcdSha256 -cne $h.vcdSha256 -or
        $l.testInputSha256 -cne $w.testInputSha256 -or $l.rtlSha256 -cne $w.rtlSha256 -or $l.timescale -cne $Timescale -or
        $l.edge.signal -cne 'xgmii_ledger_tb.clk' -or !$h.domains.Contains('rx') -or
        $l.firstTick -ne (ConvertTo-RtlVcdTick 16 'ns' $Timescale) -or
        $l.lastTick -ne (ConvertTo-RtlVcdTick 276 'ns' $Timescale) -or
        -not (Select-String -LiteralPath $w.stimulusPath -Pattern '\]\(xgmii-frames.json\)' -Quiet)) {
        throw 'The XGMII report does not bind to its accepted trace, named domain and artifacts.'
    }
    $f = $l.frames
    if ($f.Count -ne 8 -or $f[0].fcs.received -cne 'b6cc4292' -or $f[0].fcs.computed -cne 'b6cc4292' -or
        $f[0].bodyOctets -ne 2 -or $f[0].end.lane -ne 6 -or $f[0].verdict.reason -cne 'reset' -or
        $f[0].epoch -eq $f[1].epoch -or $f[1].verdict.state -cne 'observed' -or $f[2].verdict.state -cne 'observed' -or
        $f[1].verdict.tick -ne (ConvertTo-RtlVcdTick 86 'ns' $Timescale) -or $f[2].verdict.tick -ne (ConvertTo-RtlVcdTick 116 'ns' $Timescale)) {
        throw 'The verdict queue did not restart at the observed reset.'
    }
    if ($f[1].fcs.bytes[0].bits -cne 'ZZZZ0010' -or $null -ne $f[1].fcs.bytes[0].hex -or $null -ne $f[1].fcs.received -or
        $f[1].fcs.computed -cne 'b6cc4292' -or $f[2].fcs.received -cne 'b6cc4292' -or $null -ne $f[2].fcs.computed -or
        $f[1].verdict.values['xgmii_ledger_tb.m_error'] -cne '101' -or $f[2].verdict.values['xgmii_ledger_tb.m_error'] -cne '101') {
        throw 'The X/Z FCS and body cases lost their known and unknown fields.'
    }
    $expectedUnpaired = @(146,176,226 | ForEach-Object { ConvertTo-RtlVcdTick $_ 'ns' $Timescale })
    if ($f[3].end.kind -cne 'unknown_control' -or $f[5].end.kind -cne 'unknown_transfer' -or
        $f[4].fcs.status -cne 'matched' -or $f[4].verdict.reason -cne 'indeterminate' -or
        $l.uncertainLanes.Count -ne 1 -or $l.uncertainLanes[0].lane -ne 2 -or
        $l.uncertainLanes[0].tick -ne (ConvertTo-RtlVcdTick 136 'ns' $Timescale) -or
        $l.uncertainLanes[0].control -cne 'X' -or $l.uncertainLanes[0].bits -cne '10010010' -or
        $l.uncertainEdges.Count -ne 1 -or $l.uncertainEdges[0].tick -ne (ConvertTo-RtlVcdTick 206 'ns' $Timescale) -or
        $l.uncertainEdges[0].pins['xgmii_ledger_tb.s_ready'] -cne 'X' -or
        ($l.unpairedVerdicts.tick -join ',') -cne ($expectedUnpaired -join ',') -or
        ($l.unpairedVerdicts.reason -join ',') -cne 'indeterminate,indeterminate,indeterminate') {
        throw 'Uncertain wire evidence was joined to a later verdict.'
    }
    if ($f[6].end.kind -cne 'aborted_idle' -or $f[6].end.lane -ne 2 -or
        ($f[6].issues.kind -join ',') -cne 'short_preamble,idle_in_frame' -or
        $f[6].verdict.tick -ne (ConvertTo-RtlVcdTick 256 'ns' $Timescale) -or
        $f[6].verdict.values['xgmii_ledger_tb.m_error'] -cne '010' -or
        $f[7].start.lane -ne 4 -or $f[7].end.kind -cne 'window_end' -or $null -ne $f[7].end.lane -or
        $f[7].preambleOctets -ne 3 -or $f[7].fcs.status -cne 'unavailable') {
        throw 'The recorded abort or partial final frame fabricated a normal Terminate.'
    }
}

$portable = Run-Ledger 'icarus'
Assert-EdgeEvidence $portable '1ps'
Write-Host 'PASS Accepted named-domain XGMII report and evidence share the native VCD digest'
Write-Host 'PASS Observed reset clears a pending verdict and reanchors later deliveries'
Write-Host 'PASS Preserves unknown wire FCS bits and separately preserves known computed or received FCS'
Write-Host 'PASS Uncertain control or transfer stops positional pairing until a later reset'
Write-Host 'PASS Early Idle and an unfinished observation window carry distinct boundaries'

$off = (Run-Ledger 'disabled' { param($config) $config.waveformAcceptance.Remove('xgmii') }).waveformAcceptance
if ($off.status -cne 'ready' -or !$off.handshakeLedgerPath -or $off.Contains('xgmiiLedgerPath') -or
    (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $off.vcdPath) 'xgmii-frames.json'))) {
    throw 'XGMII evidence must be opt-in.'
}
Write-Host 'PASS Waveform acceptance without XGMII still produces the ordinary capture and handshake ledger'

$narrow = (Run-Ledger 'wrong-width' {
    param($config)
    $x = $config.waveformAcceptance.xgmii
    $original = $x.data
    $x.data = $x.control
    $x.control = $original
}).waveformAcceptance
if ($narrow.status -cne 'invalid_evidence' -or $narrow.diagnostic -cnotmatch 'XGMII requires 64-bit data and 8-bit control' -or
    $narrow.xgmiiLedgerPath -or $narrow.vcdPath -or -not [IO.File]::Exists($narrow.diagnosticVcdPath)) {
    throw 'Wrong XGMII pin widths must stop publication and preserve the diagnostic VCD.'
}
Write-Host 'PASS Rejects wrong native XGMII widths before publishing accepted artifacts'

$badConfig = Run-Ledger 'cross-domain' {
    param($config)
    $domains = $config.waveformAcceptance.handshakes.domains
    $source = $domains.rx
    $domains.other = @{location=$source.location;reset=$source.reset;channels=@{results=$source.channels.results}}
    $source.channels.Remove('results')
} 2
if ($badConfig.error -cnotmatch 'xgmii.verdictChannel must name a distinct channel with payload in the same handshake domain' -or
    $badConfig.initial -or $badConfig.waveformAcceptance) { throw 'Cross-domain pairing must be rejected before simulation.' }
Write-Host 'PASS Cross-domain verdict pairing is rejected at configuration time'

$wireOnly = (Run-Ledger 'wire-only' { param($config) $config.waveformAcceptance.xgmii.Remove('verdictChannel') }).waveformAcceptance
$wireTrace = Read-Data $wireOnly.xgmiiLedgerPath
$noReset = (Run-Ledger 'no-observed-reset' { param($config) $config.waveformAcceptance.handshakes.domains.rx.Remove('reset') }).waveformAcceptance
$unanchoredTrace = Read-Data $noReset.xgmiiLedgerPath
if ($wireOnly.status -cne 'ready' -or $wireTrace.counts.frames -ne 8 -or $wireTrace.counts.verdictsPaired -ne 0 -or
    @($wireTrace.frames | Where-Object { $_.Contains('verdict') }).Count -or $noReset.status -cne 'ready' -or
    $unanchoredTrace.counts.verdictsPaired -ne 0 -or $unanchoredTrace.unpairedVerdicts[0].reason -cne 'before_observed_reset') {
    throw 'Wire-only capture or the unanchored verdict case invented positional associations.'
}
Write-Host 'PASS Wire-only capture and capture without an observed reset keep verdict attribution explicit'

if ($ModelSimBin) {
    $native = Run-Ledger 'modelsim' { param($config) $config.simulator = @{engine='modelsim'; binDirectory=$ModelSimBin} }
    Assert-EdgeEvidence $native '1fs'
    Write-Host 'PASS ModelSim reproduces X/Z, aborts and verdict associations on its native timebase'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }
Write-Host "Evidence $root"
