#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { Join-Path $temp ('rtl-i2s-' + [guid]::NewGuid().ToString('N')) }
if (Test-Path -LiteralPath $root) { throw "Evidence directory already exists: $root" }
$null = [IO.Directory]::CreateDirectory($root)
$source = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $root 'i2s-rx'
Copy-Item -LiteralPath (Join-Path $source 'i2s-rx') -Destination $fixture -Recurse
$manifest = Join-Path $root 'i2s-rx.json'
Copy-Item -LiteralPath (Join-Path $source 'i2s-rx.json') -Destination $manifest
$config = Join-Path $fixture 'rtlcheck.json'

function Read-Data([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
function Save-Data([string]$Path, $Data) { [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $Data -Depth 18)) }
function Run-Check {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root 'runs') -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $r.status -cne 'passed' -or $r.validation.status -cne 'passed') { throw "Design acceptance failed: $($r.error) $($r.initial.diagnostic)" }
    $r
}
function Run-Matrix {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -ReuseControls -Parallelism 2 -TimeoutSeconds 90 -OutDir (Join-Path $root 'audits') -Json
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $r.metrics.controlsPassed -ne 16 -or $r.metrics.controlRuns -ne 4 -or $r.metrics.modelCalls) { throw "Invalid matrix: $($r.error)" }
    $r
}
function Require-Invalid($Run, [string]$Pattern) {
    $wave = $Run.waveformAcceptance
    if ($wave.status -cne 'invalid_evidence' -or $wave.diagnostic -notmatch $Pattern -or $wave.i2sLedgerPath -or
        $wave.i2sCounts -or $wave.vcdPath -or $wave.gtkwPath -or $wave.stimulusPath -or !(Test-Path -LiteralPath $wave.diagnosticVcdPath)) {
        throw "Incomplete evidence was published or the diagnosis changed: $($wave.diagnostic)"
    }
}
try {
    $settings = Read-Data $config
    $good = Run-Check
    $w = $good.waveformAcceptance
    $ledger = Read-Data $w.i2sLedgerPath
    if ($w.status -cne 'ready' -or $w.sampleCount -ne 389 -or $w.vcdValueChecks -ne 1752 -or $w.vcdEdgeChecks -ne 194 -or
        $ledger.words.Count -ne 6 -or $ledger.counts.edges -ne 194 -or $ledger.counts.unknownPayloads -ne 1 -or
        $ledger.counts.left -ne 3 -or $ledger.counts.right -ne 3 -or $ledger.issues.Count -or $ledger.counts.trailingBits -or
        $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $w.vcdPath).Hash -or $ledger.rtlSha256 -cne $w.rtlSha256 -or
        $ledger.testInputSha256 -cne $w.testInputSha256 -or $ledger.timescale -cne '1ps' -or $ledger.sampling -cne 'pre_edge' -or
        $ledger.randomSeeds.values.AUDIO_SEED -cne '73' -or '+AUDIO_SEED=73' -cnotin $ledger.testParameters.simulate -or
        $ledger.sourceLocation -cne 'slots_tb.sv:25' -or $ledger.firstTick -ne 15000 -or $ledger.lastTick -ne 1945000) { throw 'Unbound or incomplete I2S capture.' }
    $word = $ledger.words[0]
    $ticks = @(0..31 | ForEach-Object { 35000 + $_ * 10000 })
    if (($word.bitTicks -join ',') -ne ($ticks -join ',') -or $word.openingTick -ne 25000 -or $word.msbTick -ne 35000 -or
        $word.lastPayloadTick -ne 265000 -or $word.closingTick -ne 345000 -or $word.payloadBits -cne '100000000000000000000001' -or
        $word.paddingBits -cne '01XZ01XZ' -or $ledger.words[2].payloadBits -cne '00000000000000000000Z0X0') { throw 'Shifted word or lost four-state bits.' }
    $table = [IO.File]::ReadAllText($w.stimulusPath)
    if (!$table.Contains('| 左 | 25 ns | 35 ns | 265 ns | 345 ns |') -or
        $table -notmatch '343 ns \| 346 ns \| rst_n=1, ws=1, sd=Z \| word_valid=1, sample_channel=0, sample=8388609 \| word_valid=1, sample_channel=0, sample=8388609') { throw 'Bus decode or original settled assertion missing from table.' }
    $logs = @($good.validation.cases | ForEach-Object { [IO.File]::ReadAllText($_.check.simulate.stdout) })
    if ($logs[0] -notmatch 'publications=259 edge_checks=8393' -or $logs[1] -notmatch 'publications=259 edge_checks=2105') { throw 'Missing independent history.' }
    Write-Host 'PASS Binds a six-word audio capture, the actual seed, four-state input bits and all 194 sampling edges to the accepted design'

    $settings.waveformAcceptance.regression = 'packed-16'
    $settings.waveformAcceptance.i2s.wordBits = 16
    $settings.waveformAcceptance.i2s.slotBits = 16
    $settings.waveformAcceptance.i2s.Remove('reset')
    $settings.waveformAcceptance.handshakes = @{location='before';channels=@{publish=@{valid='slots_tb.word_valid';ready='slots_tb.rst_n';payload=@('slots_tb.sample')}}}
    Save-Data $config $settings
    $packed = (Run-Check).waveformAcceptance
    $full = Read-Data $packed.i2sLedgerPath
    $handshakes = Read-Data $packed.handshakeLedgerPath
    if ($full.words.Count -ne 7 -or $full.words[0].payloadBits -cne '1000000000000001' -or $full.words[0].paddingBits -cne '' -or
        $full.words[0].lastPayloadTick -ne $full.words[0].closingTick -or $full.words[0].closingTick -ne 185000 -or
        $full.vcdSha256 -cne $handshakes.vcdSha256 -or $full.counts.edges -ne $handshakes.samples.Count -or $handshakes.counts.publish.transfers -ne 6) { throw 'Full-width last bit or shared evidence mismatch.' }
    Write-Host 'PASS Captures the last audio bit on the WS transition and independently tracks valid on the same edges'

    $settings = Read-Data (Join-Path $source 'i2s-rx/rtlcheck.json')
    Save-Data $config $settings
    $probe = Join-Path $fixture 'slot_observer.sv'
    $original = [IO.File]::ReadAllText($probe)
    $call = 'always @(slots_tb.before_edge) record("before");'
    [IO.File]::WriteAllText($probe, $original.Replace($call, 'always @(slots_tb.before_edge) if (slots_tb.bit_edges != 3) record("before");'))
    Require-Invalid (Run-Check) 'Missing I2S sample .*35000'
    [IO.File]::WriteAllText($probe, $original.Replace($call, 'always @(slots_tb.before_edge) begin record("before"); record("before"); end'))
    Require-Invalid (Run-Check) 'Duplicate I2S sample at tick'
    [IO.File]::WriteAllText($probe, $original)
    $settings.waveformAcceptance.i2s.serialData = 'slots_tb.sample'
    Save-Data $config $settings
    Require-Invalid (Run-Check) 'distinct scalar VCD signal'
    Write-Host 'PASS Withholds decoded artifacts on a missing bit clock, a duplicate observer row or a vector SD pin'

    $settings = Read-Data (Join-Path $source 'i2s-rx/rtlcheck.json')
    Save-Data $config $settings
    $i2s = $settings.waveformAcceptance.i2s
    $edge = $settings.waveformAcceptance.locations.before.vcdSampleEdge
    foreach ($change in @(@{slotBits=23}, @{wordBits=0}, @{slotBits=3.5}, @{location='after'}, @{serialData='slots_tb.bclk'},
                           @{wordSelect='slots_tb.sd'}, @{reset=@{signal='slots_tb.rst_n';active='0'}})) {
        $bad = @{} + $i2s
        foreach ($key in $change.Keys) { $bad[$key] = $change[$key] }
        $rejected = $false
        try { $null = Read-RtlI2sSettings $bad @{before=$edge} $settings.waveformAcceptance.signals } catch { $rejected = $true }
        if (!$rejected) { throw "Bad I2S setting accepted: $($change | ConvertTo-Json -Compress)" }
    }
    Write-Host 'PASS Rejects mixed sampling sites, invalid bit lengths, repeated pins and nonnumeric reset levels'

    $nativePath = Join-Path $root 'falling.vcd'
    $rawVcd = @'
$timescale 1ns $end
$scope module wiretap $end
$var wire 1 ! sck $end
$var wire 1 w ws $end
$var wire 1 d sd $end
$var wire 1 r reset $end
$upscope $end
$enddefinitions $end
#0
1!
1w
0d
1r
#5
0!
#7
0r
#10
1!
#15
0!
#20
1!
0w
#25
0!
#30
1!
1d
#35
0!
0d
#40
1!
zd
#45
0!
#50
1!
xd
#55
0!
#60
1!
1w
0d
#65
0!
#70
1!
#75
0!
'@
    [IO.File]::WriteAllText($nativePath, $rawVcd)
    $bus = @{location='pin';wordSelect='wiretap.ws';serialData='wiretap.sd';wordBits=3;slotBits=4;reset=@{signal='wiretap.reset';active=1}}
    $falling = @{signal='wiretap.sck';edge='negedge'}
    $header = Read-RtlWaveformAcceptanceVcd $nativePath @('wiretap.sck','wiretap.ws','wiretap.sd','wiretap.reset')
    $sites = @(0..7 | ForEach-Object { @{sampleTick=(5+10*$_);site='pin'} })
    $records = @($sites | ForEach-Object { @{tick=$_.sampleTick;edge=$falling;values=@{};kind='Sample'} })
    $window = New-RtlI2sWindow $bus $falling @{samples=$sites} $header
    $null = Confirm-RtlVcdRecords $nativePath $header $records -TrackEdges -I2sWindow $window
    if ($window.words.Count -ne 1 -or $window.words[0].payloadBits -cne '1ZX' -or $window.words[0].paddingBits -cne '0' -or
        $window.counts.resetEdges -ne 1 -or $window.counts.trailingBits -ne 1) { throw 'Wrong falling-edge or active-high reset evidence.' }
    [IO.File]::WriteAllText($nativePath, $rawVcd.Replace('#40', ('1d' + [Environment]::NewLine + '#40')))
    $window = New-RtlI2sWindow $bus $falling @{samples=$sites} $header
    $errorText = ''
    try { $null = Confirm-RtlVcdRecords $nativePath $header $records -TrackEdges -I2sWindow $window } catch { $errorText = $_.Exception.Message }
    if ($errorText -notmatch "Multiple VCD changes on 'wiretap.sd' at I2S tick 35") { throw "Unresolved data transition was accepted: $errorText" }
    Write-Host 'PASS Uses the falling-edge input before a simultaneous SD change and rejects ambiguous repeated changes'

    $tb = Join-Path $fixture 'slots_tb.sv'
    $originalTb = [IO.File]::ReadAllText($tb)
    $start = 'if (words!=4+RANDOM_WORDS) $fatal(1,"Incomplete word sweep");'
    # The first six words are complete. These additional pins exercise re-alignment at the end of the same sampled window.
    $extra = @'
        cell_bit(1,0,0,0,0,0,"partial");
        cell_bit(1,1,1,0,0,0,"short");
        repeat (33) cell_bit(1,1,1,0,0,0,"too long");
        cell_bit(1,0,0,0,0,0,"long boundary");
        cell_bit(1,0,1,0,0,0,"partial");
        cell_bit(0,0,0,0,0,0,"reset");
        cell_bit(1,1,0,0,0,0,"reacquire");
        cell_bit(1,0,1,0,0,0,"open");
        cell_bit(1,0,1,0,0,0,"partial");
        cell_bit(1,1'bx,1,0,0,0,"unknown WS");
        cell_bit(1,1,0,0,0,0,"reacquire");
        cell_bit(1,0,0,0,0,0,"open");
        cell_bit(1,0,1,0,0,0,"trailing");
        cell_bit(1,0,1,0,0,0,"trailing");
'@
    [IO.File]::WriteAllText($tb, $originalTb.Replace($start, $extra + [Environment]::NewLine + $start))
    $irregularWave = (Run-Check).waveformAcceptance
    $irregular = Read-Data $irregularWave.i2sLedgerPath
    if ($irregular.counts.words -ne 6 -or $irregular.counts.interruptedSlots -ne 2 -or $irregular.counts.trailingBits -ne 2 -or
        $irregular.counts.resetEdges -ne 1 -or $irregular.counts.unknownControlEdges -ne 1 -or $irregular.counts.lengthMismatches -ne 2 -or
        ($irregular.issues.reason -join ',') -cne 'slot_length,slot_length,reset,unknown_control' -or
        ($irregular.issues.observedBits -join ',') -cne '2,34,1,1') { throw 'Incomplete, interrupted or wrong-length slots were counted as words.' }
    [IO.File]::WriteAllText($tb, $originalTb)
    Write-Host 'PASS Reports two malformed lengths, a mid-slot reset, unknown WS and an unclosed suffix without publishing invented samples'

    $matrix = Run-Matrix
    $rows = $matrix.profileComparison.rows
    for ($i = 0; $i -lt 4; $i++) {
        $row = $rows[$i].outcomes
        $packedDetects = $i -in 0,2
        $paddedDetects = $i -ne 3
        if ($row.silence -cne 'survived' -or $row.recovery -cne 'validation_only' -or
            ($row.packed -ceq 'public_detected') -ne $packedDetects -or ($row.packed -ceq 'survived') -eq $packedDetects -or
            ($row.padded -ceq 'public_detected') -ne $paddedDetects -or ($row.padded -ceq 'survived') -eq $paddedDetects) { throw "Wrong mutation/profile classification at row $i." }
    }
    Write-Host 'PASS Compares four verification profiles on phase, discarded padding, channel allocation and malformed slot mutations'
    if ($ModelSimBin) {
        $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
        Save-Data $config $settings
        $other = Run-Matrix
        for ($i = 0; $i -lt $matrix.cases.Count; $i++) {
            $a = $matrix.cases[$i]
            $b = $other.cases[$i]
            if ($a.id -cne $b.id -or $a.faultRtlSha256 -cne $b.faultRtlSha256 -or $a.detection.outcome -cne $b.detection.outcome -or
                $a.observedFailure.message -cne $b.observedFailure.message -or (Read-Data $b.fault.reportPath).initial.engine -cne 'modelsim') { throw "ModelSim disagreed on $($a.id)." }
        }
        Write-Host 'PASS Reproduces all sixteen classifications and original failure messages in native ModelSim'
    }
    if ($EvidenceDir) {
        Save-Data (Join-Path $root 'results.json') ([ordered]@{report=(Join-Path $good.runDirectory 'summary.json');wave=$w;
            irregular=$irregularWave.i2sLedgerPath;matrix=$matrix.profileComparison; packed=$packed.i2sLedgerPath})
    }
} finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root).TrimEnd('/','\') -ceq $temp.TrimEnd('/','\') -and
        (Split-Path -Leaf $root) -cmatch '^rtl-i2s-[0-9a-f]{32}$') { Remove-Item -LiteralPath $root -Recurse -Force }
}
