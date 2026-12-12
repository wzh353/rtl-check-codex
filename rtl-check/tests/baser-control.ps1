#requires -Version 7.2
param([string]$ModelSimBin,[string]$QuartusMap,[string]$Yowasp,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'baser-control'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('baser-control-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Write-Data([string]$Path,$Value) { [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 20)) }
function Copy-Fixture([string]$Name) {
    $copy = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $copy -Recurse
    return $copy
}
function Run-Check([string]$Config,[string]$Name,[int]$ExpectedExit=0) {
    $raw = & pwsh -NoProfile -File $cli check -Config $Config -OutDir (Join-Path $root $Name) -TimeoutSeconds 120 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $status = if ($ExpectedExit -eq 0) { 'passed' } else { 'failed' }
    if ($code -ne $ExpectedExit -or $result.status -cne $status) {
        throw "$Name got exit $code and status $($result.status). $($result.error) $($result.initial.diagnostic) $($result.runDirectory)"
    }
    return $result
}
function Get-Trace($Run,[string]$Timescale,[int]$Samples,[int]$Values) {
    $wave = $Run.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.timescale -cne $Timescale -or $wave.sampleCount -ne $Samples -or
        $wave.vcdValueChecks -ne $Values -or $wave.vcdEdgeChecks -ne $Samples -or $wave.randomSeeds.status -cne 'not_used') {
        throw "Incomplete acceptance waveform. $($wave.diagnostic) $($Run.runDirectory)"
    }
    $ledger = Read-Data $wave.handshakeLedgerPath
    if ($ledger.timescale -cne $Timescale -or $ledger.rtlSha256 -cne $wave.rtlSha256 -or $ledger.testInputSha256 -cne $wave.testInputSha256 -or
        (Get-FileHash -LiteralPath $wave.vcdPath).Hash -cne $ledger.vcdSha256) { throw 'Capture and input digests disagree.' }
    return @{wave=$wave;ledger=$ledger;header=(Read-RtlWaveformAcceptanceVcd $wave.vcdPath $wave.signals)}
}
function To-Bits([string]$Hex) {
    return (-join ($Hex.ToCharArray() | ForEach-Object { [Convert]::ToString([Convert]::ToInt32([string]$_,16),2).PadLeft(4,'0') }))
}
function Assert-Pins($Trace,[int]$Ns,$Expected) {
    $prefix = $Trace.wave.top
    $values = [ordered]@{}
    foreach ($pin in $Expected.Keys) { $values["$prefix.$pin"] = $Expected[$pin] }
    $record = @{tick=ConvertTo-RtlVcdTick $Ns 'ns' $Trace.wave.timescale;kind='BASE-R block sample';values=$values;edge=$Trace.ledger.edge}
    if ((Confirm-RtlVcdRecords $Trace.wave.vcdPath $Trace.header @($record) -TrackEdges) -ne $values.Count) {
        throw "The accepted VCD did not confirm all pins at $Ns ns."
    }
}
function Assert-Transfers($Trace,$Plan) {
    foreach ($channel in $Plan.Keys) {
        $events = @($Trace.ledger.samples | Where-Object { $_.channels[$channel] -ceq 'transfer' } | ForEach-Object tick)
        $ticks = @($Plan[$channel] | ForEach-Object { ConvertTo-RtlVcdTick $_ 'ns' $Trace.wave.timescale })
        if (($events -join ',') -cne ($ticks -join ',') -or $Trace.ledger.counts[$channel].indeterminate -ne 0 -or
            $Trace.ledger.holds[$channel].violations -ne 0) { throw "Unexpected $channel handshake or hold evidence." }
    }
}
function Assert-Public($Run,[string]$Timescale) {
    $t = Get-Trace $Run $Timescale 27 156
    if ($Run.validation.passedCount -ne 3 -or $t.ledger.samples.Count -ne 16 -or
        $t.ledger.lastTick -ne (ConvertTo-RtlVcdTick 166 'ns' $Timescale) -or
        $t.ledger.holds.source.held -ne 2 -or $t.ledger.holds.delivery.held -ne 2 -or $t.ledger.holds.delivery.resetAborts -ne 1) {
        throw 'The independent campaign or pending error reset evidence is incomplete.'
    }
    Assert-Transfers $t @{source=@(26,36,46,76,86,96,106,116,146);delivery=@(36,46,76,86,96,106,116,156)}
    Assert-Pins $t 36 @{m_error='000';m_bad_block='0';m_rxc='00000000';m_rxd=(To-Bits '80fefb7c0607001f')}
    Assert-Pins $t 46 @{s_header='01';s_payload=(To-Bits '000000000000001f');m_error='000';m_rxd=(To-Bits '0707070707070707')}
    foreach ($ns in 56,66,76) {
        Assert-Pins $t $ns @{m_error='010';m_bad_block='1';m_rxc='11111111';m_rxd=(To-Bits 'fefefefefefefefe')}
    }
    Assert-Pins $t 86 @{m_error='000';m_rxc='00000001';m_rxd=(To-Bits '88776655443322fb')}
    Assert-Pins $t 96 @{m_error='000';m_rxc='11111000';m_rxd=(To-Bits '07070707fd738291')}
    Assert-Pins $t 106 @{m_error='001';m_bad_block='1'}
    Assert-Pins $t 116 @{m_error='000';m_bad_block='0';m_rxc='11111111';m_rxd=(To-Bits '07070707070707fe')}
    Assert-Pins $t 126 @{m_error='100';m_bad_block='1';m_ready='0'}
    Assert-Pins $t 136 @{rst_n='0';m_valid='0';m_bad_block='0'}
    Assert-Pins $t 156 @{m_error='000';m_rxc='00010001';m_rxd=(To-Bits '3322115cccbbaa9c')}
}
function Assert-Scoreboards($Run) {
    $markers = [ordered]@{
        layouts='BASER_LAYOUTS legal=15 reserved=241 raw_data=256 checks=512'
        fields='BASER_FIELDS c=6144 o=80 padding=36 priority=4 checks=6264'
        'four-state'='BASER_FOUR_STATE rejects=10 preserves=3 checks=13'
    }
    foreach ($case in $Run.validation.cases) {
        if (!$markers.Contains($case.id) -or $case.check.status -cne 'passed') { throw "Missing acceptance for $($case.id)." }
        $pattern = '^(?:# )?' + [regex]::Escape($markers[$case.id]) + '$'
        if (-not (Select-String -LiteralPath $case.check.simulate.stdout -Pattern $pattern -CaseSensitive -Quiet)) {
            throw "Scoreboard coverage differs for $($case.id)."
        }
        $markers.Remove($case.id)
    }
    if ($markers.Count) { throw 'Missing independent scoreboard runs.' }
}
function Run-Chain([string]$Name,[string]$Engine,[string]$Timescale) {
    $project = Copy-Fixture $Name
    $scrambler = Join-Path $examples 'baser-scrambler'
    foreach ($file in 'baser_payload_codec.sv','baser_payload_loop.sv') {
        $from = Join-Path $scrambler $file
        $to = Join-Path $project $file
        Copy-Item -LiteralPath $from -Destination $to
        if ((Get-FileHash -LiteralPath $from).Hash -cne (Get-FileHash -LiteralPath $to).Hash) { throw "Changed scrambler source $file." }
    }
    $config = Join-Path $project 'chain.json'
    if ($Engine -ceq 'modelsim') {
        $settings = Read-Data $config
        $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
        Write-Data $config $settings
    }
    $run = Run-Check $config $Name
    $t = Get-Trace $run $Timescale 19 140
    if ($t.wave.engine -cne $Engine -or $t.ledger.samples.Count -ne 9 -or
        $t.ledger.holds.descrambled.held -ne 2 -or $t.ledger.holds.delivery.held -ne 2) { throw 'Missing chain handshake phases.' }
    Assert-Transfers $t @{source=@(26,36);line=@(36,46);descrambled=@(46,76);delivery=@(76,86)}
    Assert-Pins $t 36 @{link_header='01';link_payload=(To-Bits '7bfff0800000001e');wire_payload=(To-Bits '7bfff0800000001f');error_mask=(To-Bits '0000000000000001')}
    Assert-Pins $t 46 @{raw_header='01';raw_payload=(To-Bits '040000800000001f');raw_valid='1';raw_ready='1'}
    foreach ($ns in 56,66,76) {
        Assert-Pins $t $ns @{m_error='010';m_bad_block='1';m_rxc='11111111';m_rxd=(To-Bits 'fefefefefefefefe');raw_header='10';raw_payload=(To-Bits '0123456789abcd1f')}
    }
    Assert-Pins $t 86 @{m_valid='1';m_ready='1';m_error='000';m_bad_block='0';m_rxc='00000000';m_rxd=(To-Bits '0123456789abcd1f')}
}

$portable = Run-Check (Join-Path $fixture 'rtlcheck.json') 'icarus'
Assert-Public $portable '1ps'
Write-Host 'PASS Accepted VCD distinguishes raw data, poisoned control, reset discard and legal Error symbols'
Assert-Scoreboards $portable
Write-Host 'PASS Enumerates all 256 complete control types and all 256 data low bytes'
Write-Host 'PASS Sweeps every used C and O field, reserved padding bit and error priority'
Write-Host 'PASS Rejects X/Z metadata and preserves X/Z in data lanes'
Run-Chain 'chain' 'icarus' '1ps'
Write-Host 'PASS One link-bit error keeps its sync header, changes the type and produces one poisoned XGMII block'

$manifestPath = Join-Path $examples 'baser-control.json'
$matrixArgs = @('-Mode','testbench','-Manifest',$manifestPath,'-OutDir',(Join-Path $root 'matrix'),'-ReuseControls','-Json')
$raw = (& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @matrixArgs) -join [Environment]::NewLine
$code = $LASTEXITCODE
$matrix = $raw | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 16 -or
    $matrix.metrics.controlsPassed -ne 16 -or $matrix.metrics.faultsAtExpectedStage -ne 14) {
    throw "Control decoder matrix failed. $($matrix.runDirectory)"
}
$onlyIndependent = 'ignores-used-padding','coerces-raw-z'
foreach ($row in $matrix.profileComparison.rows) {
    $public = if ($row.mutationId -cin $onlyIndependent) { 'survived' } else { 'public_detected' }
    $independent = if ($row.mutationId -cin $onlyIndependent) { 'validation_only' } else { 'public_detected' }
    if ($row.outcomes.public -cne $public -or $row.outcomes.independent -cne $independent) { throw "Wrong mutation exposure for $($row.mutationId)." }
    Write-Host "PASS $($row.mutationId)"
}

if ($Yowasp) {
    $formalInput = Copy-Fixture 'proof'
    $config = Join-Path $formalInput 'formal.json'
    $settings = Read-Data $config
    $settings.formal.executable = $Yowasp
    Write-Data $config $settings
    $formal = (Run-Check $config 'proof').initial.formal
    $cover = $formal.covers | Where-Object id -CEQ 'alias_while_stalled'
    $trace = $formal.replay.traces | Where-Object id -CEQ 'alias_while_stalled'
    $observed = (Read-Data $trace.observationsPath)[-1]
    if ($formal.status -cne 'passed' -or $formal.depth -ne 6 -or $formal.reachedCount -ne 7 -or $formal.reachedCoverCount -ne 2 -or
        $formal.replay.status -cne 'reproduced' -or $cover.earliest.step -ne 3 -or $cover.earliest.provedThroughStep -ne 2 -or
        $trace.status -cne 'reproduced' -or $trace.step -ne 3 -or $observed.target.event -cne 'hit' -or
        $observed.pins.m_error -cne '010' -or $observed.pins.m_ready -cne '0') {
        throw 'The bounded proof or earliest replay of a stalled malformed block differs.'
    }
    Write-Host 'PASS Bounded proof checks seven properties and reproduces the earliest stalled type alias at step three'

    $redInput = Copy-Fixture 'red'
    $mutation = (Read-Data $manifestPath).cases[0].mutations[0]
    $path = Join-Path $redInput $mutation.path
    $source = [IO.File]::ReadAllText($path)
    if (!$source.Contains($mutation.before)) { throw 'Missing type-prefix mutation.' }
    [IO.File]::WriteAllText($path,$source.Replace($mutation.before,$mutation.after))
    $redConfig = Join-Path $redInput 'formal.json'
    Write-Data $redConfig $settings
    $red = (Run-Check $redConfig 'red' 1).initial.formal
    $refutation = $red.replay.traces | Where-Object { $_.kind -ceq 'assert' -and $_.id -ceq 'rejected_type' }
    $observed = (Read-Data $refutation.observationsPath)[-1]
    if ($red.status -cne 'failed' -or $red.depth -ne $formal.depth -or $refutation.status -cne 'reproduced' -or
        $observed.target.condition -cne '0' -or $observed.pins.m_error -ceq '010') {
        throw 'The type-prefix mutation did not reproduce its refutation in Icarus.'
    }
    Write-Host 'PASS Type prefix matching violates the reserved-type assertion and the counterexample replays'
} else { Write-Host 'SKIP Yosys without -Yowasp' }

if ($ModelSimBin) {
    $copy = Copy-Fixture 'modelsim'
    $config = Join-Path $copy 'rtlcheck.json'
    $settings = Read-Data $config
    $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    Write-Data $config $settings
    $native = Run-Check $config 'modelsim'
    Assert-Public $native '1fs'
    Assert-Scoreboards $native
    Run-Chain 'chain-modelsim' 'modelsim' '1fs'
    Write-Host 'PASS ModelSim reproduces the full decoder and chain waveforms and all independent cases'
} else { Write-Host 'SKIP ModelSim without -ModelSimBin' }

if ($QuartusMap) {
    $copy = Copy-Fixture 'quartus'
    $config = Join-Path $copy 'quartus.json'
    $settings = Read-Data $config
    $settings.synthesis.executable = $QuartusMap
    Write-Data $config $settings
    $netlist = (Run-Check $config 'quartus').initial.netlist
    if ($netlist.status -cne 'passed' -or $netlist.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $netlist.check.simulate.stdout -Pattern '^BASER_CONTROL_PASS steps=16 inputs=9 outputs=8 words=11$' -CaseSensitive -Quiet)) {
        throw 'The Quartus functional netlist did not pass the original assertions.'
    }
    Write-Host 'PASS Quartus functional netlist reproduces decoder flow and original symbol assertions'
} else { Write-Host 'SKIP Quartus without -QuartusMap' }
Write-Host "Evidence $root"
