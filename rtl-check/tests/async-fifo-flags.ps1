#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
$toolkit = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolkit 'lib/Check.ps1')
if (!$Yosys) {
    try { $Yosys = Find-RtlYosys '' }
    catch { Write-Host 'SKIP Async FIFO flag tests require Yosys'; return }
}
$examples = Join-Path $toolkit 'examples/evaluation'
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$root = [IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-flags-'+[guid]::NewGuid().ToString('N')))).FullName
$project = Join-Path $root 'async-fifo-flags'
$catalog = Join-Path $root 'async-fifo-flags.json'
Copy-Item -LiteralPath (Join-Path $examples 'async-fifo-flags') -Destination $project -Recurse
Copy-Item -LiteralPath (Join-Path $examples 'async-fifo-flags.json') -Destination $catalog

function Read-Result([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Save-Config([string]$Path, $Config) { [IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Config -Depth 18)) }
function Measure-Fixture([string]$Mode, [string[]]$Selection = @()) {
    $raw = & pwsh -NoProfile -File (Join-Path $toolkit 'rtl-evaluate.ps1') -Manifest $catalog -Mode $Mode -ReuseControls -Parallelism 2 -OutDir (Join-Path $root 'evaluation') @Selection -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0) { throw "FIFO evaluation $Mode failed ($code): $($result.error) $($result.stopReason)" }
    return $result
}
try {
    $config = Join-Path $project 'rtlcheck.json'
    $settings = Read-Result $config
    $settings.cdc.executable = $Yosys
    Save-Config $config $settings
    $calibration = Measure-Fixture 'check'
    if ($calibration.metrics.controlsPassed -ne 6 -or $calibration.metrics.faultsAtExpectedStage -ne 6 -or
        $calibration.metrics.modelCalls -ne 0 -or $calibration.cases[-1].observedFailure.validation -cne 'ordered-payload') {
        throw 'Expected five public failures and one independent validation failure.'
    }
    Write-Host 'PASS Calibrates all six FIFO flag and payload faults against the same healthy public design'

    $icarus = Measure-Fixture 'testbench'
    $rows = $icarus.profileComparison.rows
    if ($icarus.profileComparison.cellCount -ne 18 -or $icarus.metrics.controlRuns -ne 3 -or $icarus.metrics.controlsPassed -ne 18 -or
        $icarus.detectionCounts.public_detected -ne 5 -or $icarus.detectionCounts.hardware_rejected -ne 2 -or
        $icarus.detectionCounts.validation_only -ne 5 -or $icarus.detectionCounts.survived -ne 6 -or
        @($icarus.cases | Where-Object {!($_.controlRtlMatched -and $_.faultRtlMatched -and $_.controlSnapshotMatched -and $_.faultSnapshotMatched)}).Count -or
        ($rows[-1].outcomes.psbase.Values -join ',') -cne 'survived,survived,validation_only') {
        throw 'Incorrect differential coverage or snapshot evidence.'
    }
    Write-Host 'PASS Measures eighteen frozen combinations and isolates the payload fault that survives the boundary regression'

    $early = $icarus.cases | Where-Object id -CEQ 'smoke.empty-reads-first-stage'
    $run = Read-Result $early.fault.reportPath
    $chains = Read-Result $run.initial.cdc.evidencePath
    $badLanes = @($chains.chains | Where-Object status -CEQ 'failed')
    $badPins = @($badLanes | ForEach-Object {$_.findings[0].pin})
    if ($run.initial.cdc.reason -cne 'chain_violation' -or $badLanes.Count -ne 3 -or
        @($badPins | Where-Object {$_.type -cne '$eq' -or $_.location.file -cne 'async_fifo4.sv'}).Count -or
        !(Select-String -LiteralPath $run.initial.simulate.stdout -SimpleMatch 'ONE_WORD A6' -Quiet)) {
        throw 'An early flag can pass smoke but must expose the first-stage comparator loads.'
    }
    Write-Host 'PASS Locates the three first-stage comparator loads after a passing single-word round trip'

    $privateCell = $icarus.cases | Where-Object id -CEQ 'histories.reads-next-address-after-wrap'
    $control = Read-Result $privateCell.control.reportPath
    $log = $control.validation.cases[0].check.simulate.stdout
    if (!(Select-String -LiteralPath $log -Pattern '^FLAG_HISTORIES 32 CHECKS 3600 COINCIDENT 1536 WRITE_WRAPS 287 READ_WRAPS 272 FULL_STALLS 667 EMPTY_STALLS 858$' -Quiet) -or
        $privateCell.observedFailure.message -cne 'payload rd=5 expected=6d actual=c4') {
        throw 'Wrong reference coverage or fifth-word assertion.'
    }
    $guard = Measure-Fixture 'repair' @('-CaseId','reads-next-address-after-wrap')
    if ($guard.metrics.guardChecksPassed -ne 1 -or $guard.metrics.modelCalls -ne 0) { throw 'Independent payload guard started a model call.' }
    Write-Host 'PASS Validates thirty-two clock histories and keeps the post-wrap failure in the independent acceptance guard'

    $waveConfig = Join-Path $project 'waveform.json'
    $record = Read-Result $waveConfig
    $record.cdc.executable = $Yosys
    Save-Config $waveConfig $record
    $export = & pwsh -NoProfile -File (Join-Path $toolkit 'rtl-check.ps1') check -Config $waveConfig -OutDir (Join-Path $root 'wave') -Json
    $exportCode = $LASTEXITCODE
    $waveReport = ($export -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $wave = $waveReport.waveformAcceptance
    if ($exportCode -ne 0 -or $waveReport.validation.status -cne 'passed' -or $wave.case -cne 'flag-waves' -or $wave.status -cne 'ready' -or
        $wave.expectedSource -cne 'testbench' -or $wave.timescale -cne '1ps' -or $wave.randomSeeds.status -cne 'not_used' -or
        $wave.sampleCount -ne 6 -or $wave.vcdValueChecks -ne 30 -or !$wave.rtlSha256 -or !$wave.testInputSha256 -or !$wave.observerSha256 -or !$wave.openCommand -or
        !(Test-Path -LiteralPath $wave.vcdPath) -or !(Test-Path -LiteralPath $wave.gtkwPath)) {
        throw "Incorrect waveform acceptance: $($wave.diagnostic)"
    }
    $table = [IO.File]::ReadAllLines($wave.stimulusPath)
    foreach ($line in '*edge 2 after writes | 17 ns | 19 ns*rempty=1 | rempty=1*',
                      '*edge 3 after writes | 20 ns | 22 ns*rempty=0 | rempty=0*',
                      '*edge 2 after read | 29 ns | 31 ns*wfull=1 | wfull=1*',
                      '*edge 3 after read | 32 ns | 34 ns*wfull=0 | wfull=0*') {
        if (!($table -clike $line)) { throw "Missing verified stimulus row: $line" }
    }
    Write-Host 'PASS Exports the two flag releases on third destination edges using six original testbench checks'

    if ($ModelSimBin) {
        $settings.simulator = @{engine='modelsim'; binDirectory=$ModelSimBin}
        Save-Config $config $settings
        $second = Measure-Fixture 'testbench'
        for ($i=0; $i -lt 18; $i++) {
            $a = $icarus.cases[$i]; $b = $second.cases[$i]
            if ($a.id -cne $b.id -or $a.detection.outcome -cne $b.detection.outcome -or $a.detection.file -cne $b.detection.file -or
                $a.detection.line -ne $b.detection.line -or $a.faultRtlSha256 -cne $b.faultRtlSha256 -or $a.controlRtlSha256 -cne $b.controlRtlSha256 -or
                (Read-Result $b.fault.reportPath).initial.engine -cne 'modelsim') {
                throw "Icarus and ModelSim disagree for $($a.id)."
            }
        }
        Write-Host 'PASS Matches every mutation verdict, RTL digest and source location independently in ModelSim'
    }
} finally {
    $target = [IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($target) -ceq $temp -and [IO.Path]::GetFileName($target) -cmatch '^rtl-flags-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $target -Recurse -Force
    }
}
