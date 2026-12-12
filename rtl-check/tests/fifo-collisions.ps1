#requires -Version 7.2
param([string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
$toolkit = Split-Path -Parent $PSScriptRoot
$examples = Join-Path $toolkit 'examples/evaluation'
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$root = [IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-collisions-'+[guid]::NewGuid().ToString('N')))).FullName

function Read-Result([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
function Invoke-Practice([string]$Mode) {
    $json = & pwsh -NoProfile -File (Join-Path $toolkit 'rtl-evaluate.ps1') -Manifest $manifest -Mode $Mode -ReuseControls -Parallelism 2 -OutDir $root -Json
    if ($LASTEXITCODE -ne 0) { throw "FIFO $Mode failed: $json" }
    ($json -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
}

try {
    $project = Join-Path $root 'async-fifo-flags'
    $manifest = Join-Path $root 'async-fifo-collisions.json'
    Copy-Item -LiteralPath (Join-Path $examples 'async-fifo-collisions.json') -Destination $manifest
    Copy-Item -LiteralPath (Join-Path $examples 'async-fifo-flags') -Destination $project -Recurse
    $config = Join-Path $project 'collisions.json'
    $calibration = Invoke-Practice check
    $messages = @('full head expected=11 actual=ee','empty hold expected=a4 actual=e7')
    for ($i=0; $i -lt 2; $i++) {
        $case = $calibration.cases[$i]
        if ($case.observedFailure.regression -cne 'write-first' -or $case.observedFailure.message -cne $messages[$i] -or
            $case.observedFailure.assertion.file -cne 'fifo_collision_tb.sv' -or !$case.observedFailure.assertion.line) {
            throw "Incorrect blocked transfer diagnostic: $($case.observedFailure | ConvertTo-Json -Compress)"
        }
    }
    Write-Host 'PASS Finds both blocked-transfer faults at the original write-first readback assertions'

    $expected = @('survived,public_detected,survived,survived,validation_only','survived,public_detected,survived,public_detected,validation_only')
    $matrix = Invoke-Practice testbench
    if ($matrix.profileComparison.cellCount -ne 10 -or $matrix.metrics.controlRuns -ne 5 -or $matrix.metrics.controlsPassed -ne 10 -or
        $matrix.metrics.modelCalls -ne 0 -or @($matrix.cases | Where-Object {!($_.controlSnapshotMatched -and $_.faultSnapshotMatched -and $_.controlRtlMatched -and $_.faultRtlMatched)}).Count) {
        throw 'Expected ten independently classified frozen cases from five controls.'
    }
    for ($i=0; $i -lt 2; $i++) {
        if (($matrix.profileComparison.rows[$i].outcomes.psbase.Values -join ',') -cne $expected[$i]) { throw "Unexpected mutation outcomes for row $i." }
    }
    $sameEdge = $matrix.cases | Where-Object id -CEQ 'different-history.updates-output-while-empty'
    $holdout = $matrix.cases | Where-Object id -CEQ 'histories.updates-output-while-empty'
    $control = Read-Result $holdout.control.reportPath
    if ($sameEdge.observedFailure.message -cne 'empty hold expected=a4 actual=31' -or
        $holdout.observedFailure.validation -cne 'ordered-payload' -or
        !(Select-String -LiteralPath $control.validation.cases[0].check.simulate.stdout -SimpleMatch 'FLAG_HISTORIES 32 CHECKS 3600' -Quiet)) {
        throw 'Missing stale-slot readback or independent queue evidence.'
    }
    Write-Host 'PASS Separates coincident and ordered clocks, same and distinct stale words, and the independent queue'

    $case = $matrix.cases | Where-Object id -CEQ 'write-first.updates-output-while-empty'
    $report = Read-Result $case.control.reportPath
    $wave = $report.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.case -cne 'write-first' -or $wave.sampleCount -ne 3 -or
        $wave.vcdValueChecks -ne 15 -or $wave.vcdEventChecks -ne 3 -or $wave.vcdDriveChecks -ne 3 -or
        $wave.expectedSource -cne 'testbench' -or $wave.timescale -cne '1ps' -or
        $wave.randomSeeds.status -cne 'not_used' -or !(Test-Path -LiteralPath $wave.gtkwPath) -or !(Test-Path -LiteralPath $wave.vcdPath)) {
        throw "Incomplete collision replay: $($wave | ConvertTo-Json -Compress -Depth 3)"
    }
    $table = [IO.File]::ReadAllLines($wave.stimulusPath)
    foreach ($row in '*full head | 16 ns | 20 ns* | rdata=17 | rdata=17 |*',
                     '*empty hold | 57 ns | 61 ns* | rdata=164 | rdata=164 |*',
                     '*accepted read | 68 ns | 70 ns* | rdata=231 | rdata=231 |*') {
        if (!($table -clike $row)) { throw "Missing replay row $row" }
    }
    Write-Host 'PASS Replays three original payload assertions against the frozen write-first stimulus and VCD'

    if ($ModelSimBin) {
        $settings = Read-Result $config
        $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
        [IO.File]::WriteAllText($config,($settings | ConvertTo-Json -Depth 18))
        $second = Invoke-Practice testbench
        for ($i=0; $i -lt 10; $i++) {
            $a = $matrix.cases[$i]; $b = $second.cases[$i]
            if ($a.id -cne $b.id -or $a.detection.outcome -cne $b.detection.outcome -or $a.detection.file -cne $b.detection.file -or
                $a.detection.line -ne $b.detection.line -or $a.observedFailure.message -cne $b.observedFailure.message -or
                $a.controlRtlSha256 -cne $b.controlRtlSha256 -or $a.faultRtlSha256 -cne $b.faultRtlSha256 -or
                (Read-Result $b.fault.reportPath).initial.engine -cne 'modelsim') { throw "Simulators disagree for $($a.id)." }
        }
        Write-Host 'PASS Reproduces all ten verdicts, payload diagnostics and RTL snapshots in ModelSim'
    }
} finally {
    $target = [IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($target) -ceq $temp -and [IO.Path]::GetFileName($target) -cmatch '^rtl-collisions-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $target -Recurse -Force
    }
}
