#requires -Version 7.2
param([string]$GowinShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (-not $GowinShell) {
    $GowinShell = (Get-Command gw_sh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $GowinShell -or -not $ModelSimBin) { Write-Host 'SKIP Gowin SDF requires gw_sh and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$ExpectedExit) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 12))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 85 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('gowin-sdf-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$priorPath = $env:PATH
try {
    $env:PATH = ((Split-Path -Parent $GowinShell), $ModelSimBin, $priorPath) -join [IO.Path]::PathSeparator
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/gowin-ddr') -Destination $project -Recurse
    $config = Join-Path $project 'sdf.json'
    $settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
    $settings.synthesis.executable = $GowinShell
    $settings.simulator.binDirectory = $ModelSimBin
    $timed = $settings.synthesis.netlistSimulation
    $timed.Remove('parallelism')
    $pass = Invoke-Case 'all-selections' 0
    $runs = $pass.initial.netlist.selectionRuns
    if (($runs.requestedSelection -join ',') -cne 'minimum,typical,maximum' -or ($runs.status -join ',') -cne 'passed,passed,passed' -or
        ($runs.sdf.actualSelection -join ',') -cne 'minimum,typical,maximum' -or $pass.validation.status -cne 'passed' -or
        @($runs.sdf.sha256 | Sort-Object -Unique).Count -ne 1 -or @($runs.netlistSha256 | Sort-Object -Unique).Count -ne 1 -or
        @($runs.testInputSha256 | Sort-Object -Unique).Count -ne 1 -or @($runs.synthesisInputSha256 | Sort-Object -Unique).Count -ne 1 -or
        @($runs.process.stdout | Sort-Object -Unique).Count -ne 1 -or
        @(Select-String -LiteralPath $runs[0].process.stdout -SimpleMatch 'Placement and routing completed').Count -ne 1) {
        throw 'The three results did not bind one timed Gowin layout and the same test case before the independent suite.'
    }
    Write-Host 'PASS Replays the same Gowin layout at minimum, typical and maximum delays before independent acceptance'

    $values = @{minimum='0.038';typical='0.041';maximum='0.045'}
    $display = @('edges_timed_tb.clk', 'edges_timed_tb.valid', 'edges_timed_tb.rising_data[1:0]',
        'edges_timed_tb.falling_data[1:0]', 'edges_timed_tb.tx[1]', 'edges_timed_tb.tx[0]', 'edges_timed_tb.expected_tx[1:0]')
    foreach ($run in $runs) {
        $audit = Get-Content -Raw -LiteralPath $run.sdf.coverage.path | ConvertFrom-Json -AsHashtable
        if ($run.sdf.status -cne 'applied' -or $run.sdf.design -cne 'ddr_tx' -or $run.sdf.timescale -cne '1ns' -or
            $run.sdf.part -cne $settings.synthesis.device -or -not $run.sdf.process -or
            $run.sdf.sha256 -cne (Get-FileHash -LiteralPath $run.exportedSdfPath).Hash -or
            $run.netlistSha256 -cne (Get-FileHash -LiteralPath $run.exportedPath).Hash -or
            $run.binding.instance -cne 'edges_timed_tb.dut' -or $run.sdf.runtime.status -cne 'passed' -or
            $run.libraries[0].name -cne 'prim_tsim.v' -or $run.waveform.status -cne 'captured' -or
            (([IO.File]::ReadAllLines($run.waveform.gtkwPath) | Select-Object -Skip 3) -join ',') -cne ($display -join ',') -or
            $audit.requiredSetupHold[0].records.Count -ne 2 -or
            $audit.requiredSetupHold[0].records[0].selectedSetup -cne $values[$run.requestedSelection] -or
            -not (Select-String -LiteralPath $run.sdf.log -SimpleMatch "Reading $($run.requestedSelection) timing" -Quiet) -or
            -not (Select-String -LiteralPath $run.sdf.log -SimpleMatch 'GOWIN_SDF_EDGES seed=41 extra=13 compared=34 sample=16' -Quiet)) {
            throw "Missing same-run timed model, selected SDF value, public sample or GTKWave signals at $($run.requestedSelection)."
        }
    }
    Write-Host 'PASS Records the timed model, selected values, 34 seeded assertions and exact GTKWave signal names'

    $settings.parameters.SAMPLE_NS = 10
    $timed.parallelism = 3
    $timed.sdfSelections = @('typical','maximum','minimum')
    $early = Invoke-Case 'early' 1
    $typ, $max, $min = $early.initial.netlist.selectionRuns
    if ($early.initial.simulate.exitCode -ne 0 -or $early.validation -or
        $early.initial.netlist.reason -cne 'netlist_simulation_failed' -or
        $early.initial.netlist.sdf.selection -cne 'maximum' -or $min.status -cne 'passed' -or $typ.status -cne 'passed' -or
        $max.status -cne 'failed' -or $max.firstError.simulationTime -ne 110 -or
        $max.firstError.simulationTimeUnit -cne 'ns' -or
        $max.firstError.message -cne 'Rising half frame=2 expected=01 actual=00' -or
        $max.waveform.trace.values['edges_timed_tb.tx'] -cne '00' -or
        $max.waveform.trace.values['edges_timed_tb.expected_tx'] -cne '01') {
        throw 'The original early assertion in the maximum replay did not prevent independent acceptance.'
    }
    Write-Host 'PASS Selects the 110 ns maximum-delay assertion after minimum and typical replays pass'

    $execution = $early.initial.netlist.sdfExecution
    $windows = $execution.runs
    if ($execution.parallelism -ne 3 -or $execution.effectiveParallelism -ne 3 -or
        ($early.initial.netlist.selectionRuns.requestedSelection -join ',') -cne 'typical,maximum,minimum' -or
        ($windows.name -join ',') -cne 'typical,maximum,minimum' -or
        ($windows.startMs | Measure-Object -Maximum).Maximum -ge ($windows.endMs | Measure-Object -Minimum).Minimum -or
        @($early.initial.netlist.selectionRuns.check.compile.workingDirectory | Sort-Object -Unique).Count -ne 3 -or
        @($early.initial.netlist.selectionRuns.waveform.path | Sort-Object -Unique).Count -ne 3) {
        throw 'All three native delay selections must overlap, retain requested order and keep isolated libraries and waveforms.'
    }
    Write-Host 'PASS Runs three separate ModelSim work libraries concurrently and publishes in requested order'

    $settings.parameters.SAMPLE_NS = 16
    $timed.parallelism = 2
    $limited = Invoke-Case 'two-at-a-time' 0
    $execution = $limited.initial.netlist.sdfExecution
    $concurrent = foreach ($start in $execution.runs.startMs) {
        @($execution.runs | Where-Object { $_.startMs -le $start -and $_.endMs -gt $start }).Count
    }
    if ($execution.effectiveParallelism -ne 2 -or ($concurrent | Measure-Object -Maximum).Maximum -ne 2 -or
        $limited.initial.netlist.selectionRuns.Count -ne 3 -or $limited.validation.status -cne 'passed') {
        throw 'The two-worker limit must run all three requested selections with at most two overlapping replays.'
    }
    Write-Host 'PASS Honors a two-worker limit across three native selections before independent validation'

    $timed.Remove('parallelism')
    $timed.Remove('sdfSelections')
    $default = Invoke-Case 'default-maximum' 0
    if ($default.initial.netlist['selectionRuns'] -or $default.initial.netlist.sdf.selection -cne 'maximum' -or
        $default.validation.status -cne 'passed') { throw 'The default must use a single maximum-delay replay.' }
    Write-Host 'PASS Defaults to maximum timing when no explicit Gowin selections are present'

    $copy = Join-Path $root 'foreign-part.sdf'
    $native = [IO.File]::ReadAllText($runs[0].exportedSdfPath)
    [IO.File]::WriteAllText($copy, $native.Replace('GW1NR-LV9QN88PC6/I5','GW1NR-LV9QN88PC5/I4'))
    $message = try { $null = Read-RtlGowinSdfHeader $copy 'ddr_tx' $settings.synthesis.device } catch { $_.Exception.Message }
    if ($message -notmatch 'Gowin SDF header.*GW1NR-LV9QN88PC6/I5') { throw 'The mismatched routed SDF part was accepted.' }
    Write-Host 'PASS Rejects a routed SDF naming the wrong target part'

    $missing = Join-Path $root 'missing-minimum.sdf'
    $edited = $native.Replace('(0.038:0.041:0.045)', '(:0.041:0.045)')
    if ($edited -ceq $native) { throw 'The exported SDF fixture no longer contains the expected timing triplet.' }
    [IO.File]::WriteAllText($missing, $edited)
    $evidence = @{} + $runs[0].sdf
    $evidence.path = $missing
    $evidence.sha256 = (Get-FileHash -LiteralPath $missing).Hash
    $oneMin = Get-RtlPangoSdfCoverageAudit $evidence $timed.sdfCoverage
    $evidence.selection = 'maximum'
    $oneMax = Get-RtlPangoSdfCoverageAudit $evidence $timed.sdfCoverage
    if ($oneMin.status -cne 'failed' -or $oneMax.status -cne 'passed') {
        throw 'A missing minimum timing limit must not be certified by a present maximum limit.'
    }
    Write-Host 'PASS Checks the requested numeric member when another triplet member is present'

    $wrong = @{sdf=(@{} + $runs[0].sdf); status='passed'; process=$runs[0].process}
    $wrong.sdf.selection = 'maximum'
    $nativeLogs = Split-Path -Parent $runs[0].sdf.log
    Confirm-RtlSdfAnnotation $wrong $runs[0].check $nativeLogs
    if ($wrong.reason -cne 'netlist_sdf_annotation_error' -or $wrong.sdf.status -cne 'failed' -or
        $wrong.sdf.actualSelection -cne 'minimum') {
        throw 'The log for a different SDF delay selection was accepted.'
    }
    Write-Host 'PASS Rejects a simulator log that applied a different delay selection'

    foreach ($entry in @(
        @{timingAnnotation='sdf';sdfSelections=@('minimum','minimum')},
        @{timingAnnotation='sdf';sdfSelections=@('typ')},
        @{timingAnnotation='sdf';sdfSelections='maximum'},
        @{timingAnnotation='none';sdfSelections=@('minimum')},
        @{timingAnnotation='sdf';sdfSelections=@()}
    )) {
        $message = try { $null = Read-RtlNetlistSimulationSettings @{Synthesis=@{engine='gowin'}} $entry } catch { $_.Exception.Message }
        if ($message -notmatch 'sdfSelections') { throw 'Accepted invalid Gowin delay selections.' }
    }
    Write-Host 'PASS Validates unique Gowin delay selections and requires SDF timing'

    foreach ($entry in @(@{timingAnnotation='sdf';parallelism=0}, @{timingAnnotation='sdf';parallelism=4},
        @{timingAnnotation='sdf';parallelism=1.5}, @{timingAnnotation='sdf';parallelism=$true}, @{timingAnnotation='none';parallelism=2})) {
        $message = try { $null = Read-RtlNetlistSimulationSettings @{Synthesis=@{engine='gowin'}} $entry } catch { $_.Exception.Message }
        if ($message -notmatch 'parallelism') { throw 'Accepted an invalid SDF replay concurrency limit.' }
    }
    Write-Host 'PASS Validates integer SDF concurrency bounds before tool launch'

    if ($EvidenceDir) {
        $evidence = [ordered]@{good=(Join-Path $pass.runDirectory 'summary.json');early=(Join-Path $early.runDirectory 'summary.json')
            default=(Join-Path $default.runDirectory 'summary.json')}
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $evidence))
        Write-Host "Evidence in $root"
    }
} finally {
    $env:PATH = $priorPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Agowin-sdf-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
