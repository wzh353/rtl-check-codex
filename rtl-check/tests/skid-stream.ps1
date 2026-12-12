#requires -Version 7.2
param([string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/WaveformAcceptance.ps1')
$examples = Join-Path $kit 'examples/evaluation'
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$root = [IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-skid-'+[guid]::NewGuid().ToString('N')))).FullName
function Read-Result([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
function Invoke-Skid([string]$Mode) {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $manifest -Mode $Mode -ReuseControls -Parallelism 2 -OutDir $root -Json
    if ($LASTEXITCODE -ne 0) { throw "Skid buffer evaluation failed: $raw" }
    ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
}
try {
    $manifest = Join-Path $root 'skid-stream.json'
    Copy-Item -LiteralPath (Join-Path $examples 'skid-stream.json') -Destination $manifest
    $project = Join-Path $root 'skid-stream'
    Copy-Item -LiteralPath (Join-Path $examples 'skid-stream') -Destination $project -Recurse
    $calibration = Invoke-Skid check
    $errors = @('beat=1 ready=1 expected=0c2 actual=15a','extra beat=2 actual=0c2 accepted_inputs=2','beat=0 ready=0 expected=131 actual=031')
    if ($calibration.metrics.faultsAtExpectedStage -ne 3 -or $calibration.metrics.controlsPassed -ne 3 -or
        ($calibration.cases.observedFailure.regression -join ',') -cne 'transfers,transfers,valid-cycles') { throw 'Incorrect calibration.' }
    for ($i=0; $i -lt 3; $i++) {
        $f = $calibration.cases[$i].observedFailure
        if ($f.message -cne $errors[$i] -or $f.assertion.file -cne 'stream_tb.sv') { throw "Missing original skid-buffer assertion for case $i." }
    }
    Write-Host 'PASS Calibrates a dropped beat, a repeated beat and a frame marker hidden only under backpressure'

    $matrix = Invoke-Skid testbench
    $expect = @('survived,public_detected,public_detected,validation_only','survived,public_detected,public_detected,validation_only','survived,survived,public_detected,validation_only')
    if ($matrix.profileComparison.cellCount -ne 12 -or $matrix.metrics.controlRuns -ne 4 -or $matrix.metrics.controlsPassed -ne 12 -or
        @($matrix.cases | Where-Object {!($_.faultSnapshotMatched -and $_.controlSnapshotMatched -and $_.faultRtlMatched -and $_.controlRtlMatched)}).Count) { throw 'Snapshot matrix incomplete.' }
    for ($i=0; $i -lt 3; $i++) {
        if (($matrix.profileComparison.rows[$i].outcomes.psbase.Values -join ',') -cne $expect[$i]) { throw "Incorrect detection row $i." }
    }
    $private = $matrix.cases | Where-Object id -CEQ 'histories.hides-stalled-last'
    $healthy = Read-Result $private.control.reportPath
    if ($private.observedFailure.validation -cne 'queue-histories' -or
        !(Select-String -LiteralPath $healthy.validation.cases[0].check.simulate.stdout -Pattern '^SKID_HISTORIES 256 STEPS 3072 FULL_RELEASES 227 REPLACEMENTS 286 STALLED_LAST 267 BLOCKED_INPUTS 255$' -Quiet)) { throw 'Independent handshake histories missing.' }
    Write-Host 'PASS Compares four monitors over the same three faults and checks all 256 traffic histories'

    $strong = $matrix.cases | Where-Object id -CEQ 'valid-cycles.hides-stalled-last'
    $r = Read-Result $strong.control.reportPath
    $wave = $r.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.sampleCount -ne 6 -or $wave.vcdEventChecks -ne 6 -or $wave.vcdDriveChecks -ne 9 -or
        $wave.case -cne 'valid-cycles' -or $wave.expectedSource -cne 'testbench' -or $wave.randomSeeds.status -cne 'not_used') { throw "Missing handshake replay: $($wave.diagnostic)" }
    $table = [IO.File]::ReadAllLines($wave.stimulusPath)
    $samples = @(Read-Result $wave.eventSamplesPath | ForEach-Object {$_})
    if ($wave.vcdSettledDifferenceSamples -ne 3 -or $samples[2].settledDifferences.'stream_tb.out_data' -cne '11000010' -or
        $samples[2].values.'stream_tb.out_data' -cne '00110001' -or $samples[0].Contains('settledDifferences') -or
        !($table -clike '*45 ns*stream_tb.out_data=49*stream_tb.out_data=194*')) { throw 'The report does not distinguish native assertion values from settled VCD pins.' }
    if (!($table -clike '*release head | 40 ns | 45 ns* | out_data=49, out_last=1 | out_data=49, out_last=1 |*') -or
        !($table -clike '*retire spill | 50 ns | 55 ns* | out_data=194, out_last=0 | out_data=194, out_last=0 |*')) { throw 'Missing original pre-update assertion samples.' }
    $selected = @('stream_tb.out_data','stream_tb.out_last')
    $vcd = Read-RtlWaveformAcceptanceVcd $wave.vcdPath $selected
    $pins = @(@{tick=45000;values=@{'stream_tb.out_data'='11000010';'stream_tb.out_last'='0'}},@{tick=55000;values=@{'stream_tb.out_data'='01011010';'stream_tb.out_last'='1'}})
    if ($wave.timescale -cne '1ps' -or (Confirm-RtlVcdRecords $wave.vcdPath $vcd $pins) -ne 4) { throw 'Waveform did not contain the newly presented beats at the same timestamps.' }
    Write-Host 'PASS Separates the word accepted on each rising edge from the next word shown by the pins at that timestamp'

    $bench = Join-Path $project 'stream_tb.sv'
    $original = [IO.File]::ReadAllText($bench)
    try {
        [IO.File]::WriteAllText($bench,$original.Replace("1: word_at=9'h0c2;", "1: word_at={1'b0,8'bzzzzxxxx};"))
        $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config (Join-Path $project 'rtlcheck.json') -OutDir $root -Json
        $mixed = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
        $w = $mixed.waveformAcceptance
        if ($LASTEXITCODE -ne 0 -or $w.status -cne 'ready' -or $w.vcdSettledDifferenceSamples -ne 3) { throw 'Four-state replay failed.' }
        $mixedSamples = Read-Result $w.eventSamplesPath
        if ($mixedSamples[2].settledDifferences.'stream_tb.out_data' -cne 'ZZZZXXXX' -or $mixedSamples[3].values.'stream_tb.out_data' -cne 'ZZZZXXXX' -or
            !(Select-String -LiteralPath $w.stimulusPath -SimpleMatch 'stream_tb.out_data=ZZZZXXXX' -Quiet)) { throw 'Lost high-impedance or unknown bits in the edge-to-settled comparison.' }
    } finally { [IO.File]::WriteAllText($bench,$original) }
    Write-Host 'PASS Preserves mixed high-impedance and unknown bits on both sides of an edge-to-settled comparison'

    if ($ModelSimBin) {
        $config = Join-Path $project 'rtlcheck.json'
        $settings = Read-Result $config
        $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
        [IO.File]::WriteAllText($config,($settings|ConvertTo-Json -Depth 18))
        $second = Invoke-Skid testbench
        for ($i=0; $i -lt 12; $i++) {
            $a=$matrix.cases[$i]; $b=$second.cases[$i]
            if ($a.id -cne $b.id -or $a.detection.outcome -cne $b.detection.outcome -or $a.observedFailure.message -cne $b.observedFailure.message -or
                $a.detection.line -ne $b.detection.line -or $a.faultRtlSha256 -cne $b.faultRtlSha256 -or (Read-Result $b.fault.reportPath).initial.engine -cne 'modelsim') {
                throw "Simulators disagree on $($a.id)."
            }
        }
        Write-Host 'PASS Reproduces all twelve verdicts, first assertion locations and faulty RTL digests in ModelSim'
    }
} finally {
    $target=[IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($target) -ceq $temp -and [IO.Path]::GetFileName($target) -cmatch '^rtl-skid-[0-9a-f]{32}$') { Remove-Item -LiteralPath $target -Recurse -Force }
}
