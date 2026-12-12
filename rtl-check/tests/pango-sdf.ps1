#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (-not $PdsShell) {
    $PdsShell = (Get-Command pds_shell -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $tool = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($tool) { $ModelSimBin = Split-Path -Parent $tool.Source }
}
if (-not $PdsShell -or -not $ModelSimBin) { Write-Host 'SKIP Pango SDF integration requires PDS and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$ExpectedCode) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 10))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 85 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedCode) { throw "$Name returned $code. $($report.error) $($report.runDirectory)" }
    return $report
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pds-sdf-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$priorPath = $env:PATH
try {
    $env:PATH = ((Split-Path -Parent $PdsShell), $ModelSimBin, $priorPath) -join [IO.Path]::PathSeparator
    $example = Join-Path $kit 'examples/evaluation/mes50hp'
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath $example -Destination $project -Recurse
    $config = Join-Path $project 'pango-sdf.json'
    $settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable

    $settled = Invoke-Case 'settled' 0
    $gate = $settled.initial.netlist
    $sdf = $gate.sdf
    if ($gate.timingAnnotation -cne 'sdf' -or $gate.sourceStage -cne 'post_route' -or $sdf.status -cne 'applied' -or
        $sdf.design -cne 'mes50hp_blink' -or $sdf.corner -cne 'slow' -or $sdf.timescale -cne '1ps' -or
        $sdf.instance -cne 'blink_timing_tb.dut' -or $gate.binding.instance -cne $sdf.instance -or
        $sdf.selection -cne 'maximum' -or $gate.parameterBinding.status -cne 'matched' -or $settled.validation.status -cne 'passed' -or
        $settled.initial.timing.status -cne 'passed' -or $settled.initial.fit.board.matchedPinCount -ne 3 -or
        $gate.process.stdout -cne $settled.initial.fit.process.stdout -or $sdf.log -cne $gate.check.simulate.stdout -or
        (Get-FileHash -LiteralPath $sdf.path).Hash -cne $sdf.sha256 -or (Get-FileHash -LiteralPath $gate.exportedSdfPath).Hash -cne $sdf.sha256 -or
        (Get-FileHash -LiteralPath $gate.netlistPath).Hash -cne $gate.netlistSha256 -or
        '/blink_timing_tb/dut=../pds-timing.sdf' -cnotin $gate.check.simulate.arguments -or
        '-g/blink_timing_tb/SAMPLE_NS=15' -cnotin $gate.check.simulate.arguments -or
        -not (Select-String -LiteralPath $gate.exportedPath -SimpleMatch '$sdf_annotate' -Quiet) -or
        (Select-String -LiteralPath $gate.netlistPath -SimpleMatch '$sdf_annotate' -Quiet) -or
        -not (Select-String -LiteralPath $sdf.log -SimpleMatch 'PANGO_SDF_PASS samples=18 offset=15 ns' -Quiet)) {
        throw 'The timed pass did not bind the same routed artifacts, DUT and public parameters.'
    }
    if (-not [IO.File]::Exists($sdf.coverageReport) -or $sdf.unannotated.checks -lt 1 -or
        'vsim-8756' -cnotin $sdf.diagnostics.code) { throw 'Missing native annotation coverage and primitive warnings.' }
    Write-Host 'PASS Applies the same PDS route to the chosen DUT and retains ModelSim annotation coverage'

    $signals = $settings.waveform.signals
    $wave = $gate.waveform
    $trace = Read-RtlVcdTrace $wave.path $signals 24 165 'ns'
    $led = 'blink_timing_tb.led'
    $expected = 'blink_timing_tb.expected_led'
    $transition = $trace.signalTransitions[$led][-1].tick
    if ($wave.status -cne 'captured' -or $wave.timescale -cne '1fs' -or -not [IO.File]::Exists($wave.gtkwPath) -or
        -not $wave.openCommand -or $trace.values[$led] -cne '1' -or $trace.values[$expected] -cne '1' -or
        $transition -le 151000000 -or $transition -ge 165000000 -or
        $trace.signalTransitions[$expected][-1].tick -ne 150000000) {
        throw 'The timed VCD did not show the LED settling in the measured window.'
    }
    Write-Host 'PASS Captures the actual output delay in the same SDF simulation and exports a GTKWave view'

    $timed = $settings.synthesis.netlistSimulation
    $timed.sdfCorners = @('fast','slow')
    $timed.parallelism = 2
    $paired = Invoke-Case 'parallel-parameters' 0
    $corners = $paired.initial.netlist.cornerRuns
    if ($paired.initial.netlist.sdfExecution.effectiveParallelism -ne 2 -or ($corners.requestedCorner -join ',') -cne 'fast,slow' -or
        ($corners.parameterBinding.status -join ',') -cne 'matched,matched' -or $paired.validation.status -cne 'passed') {
        throw 'PDS parameter binding must survive both parallel native corner simulations.'
    }
    $values = @($gate.parameterBinding.values | Where-Object name -CEQ 'COUNTER_BITS')
    foreach ($corner in $corners) {
        $parameter = @($corner.parameterBinding.values | Where-Object name -CEQ 'COUNTER_BITS')
        if ($values.Count -ne 1 -or $parameter.Count -ne 1 -or
            $values[0].synthesized.bits -cne $parameter[0].synthesized.bits -or
            $values[0].rtl.bits -cne $parameter[0].rtl.bits -or $values[0].replay.bits -cne $parameter[0].replay.bits -or
            $corner.testInputSha256 -cne $gate.testInputSha256 -or $corner.synthesisInputSha256 -cne $gate.synthesisInputSha256) {
            throw 'Concurrent replays changed the signed parameter evidence or original synthesis and test inputs.'
        }
    }
    $timed.Remove('sdfCorners')
    $timed.Remove('parallelism')
    Write-Host 'PASS Reproduces the same elaborated PDS parameter in two independent concurrent replay libraries'

    $settings.parameters.SAMPLE_NS = 1
    $early = Invoke-Case 'early' 1
    $failure = $early.initial.netlist
    $diagnostic = $failure.check.firstError
    if ($early.initial.simulate.exitCode -ne 0 -or $failure.check.simulate.exitCode -ne 0 -or $early.validation -or
        $failure.sdf.status -cne 'applied' -or $failure.reason -cne 'netlist_simulation_failed' -or
        $diagnostic.simulationTime -ne 151 -or $diagnostic.simulationTimeUnit -cne 'ns' -or
        -not $diagnostic.fromTestbench -or $diagnostic.inputFile -cne 'blink_timing_tb.sv' -or
        $failure.waveform.trace.failureTick -ne 151000000 -or $failure.waveform.trace.values[$led] -cne '0' -or
        $failure.waveform.trace.values[$expected] -cne '1') { throw 'The early original assertion did not survive SDF replay.' }
    Write-Host 'PASS Rejects the 151 ns public assertion despite ModelSim returning exit code zero'

    $settings.synthesis.netlistSimulation.Remove('timingAnnotation')
    $functional = Invoke-Case 'functional' 0
    if ($functional.initial.netlist.timingAnnotation -cne 'none' -or $functional.initial.netlist.sdf -or
        $functional.initial.netlist.synthesisInputSha256 -cne $failure.synthesisInputSha256 -or
        $functional.initial.netlist.testInputSha256 -cne $failure.testInputSha256 -or
        '-g/blink_timing_tb/SAMPLE_NS=1' -cnotin $functional.initial.netlist.check.simulate.arguments) {
        throw 'The unannotated comparison used different logic or test inputs.'
    }
    Write-Host 'PASS Keeps the original unannotated gate flow and confirms the early test is timing-sensitive'

    $run = Read-RtlProject $config
    Initialize-RtlModelSimTools $run.Simulator
    $fault = Join-Path $root 'wrong-sdf'
    $work = Join-Path $fault 'work'
    Copy-RtlInputs $run $project $work -Files $run.Testbenches
    [IO.File]::Copy($gate.netlistPath, (Join-Path $work 'timing-bound.vo'))
    $run.Sources = @('timing-bound.vo')
    $run.SimulationSources = @(foreach ($model in $gate.libraries) {
        [IO.File]::Copy($model.path, (Join-Path $work $model.name))
        $model.name
    })
    $run.Parameters.SAMPLE_NS = 15
    $run.Waveform = $null
    $run.InspectInstance = $sdf.instance
    $wrong = Join-Path $fault 'wrong.sdf'
    $locator = [regex]::new('(?m)^(\s*\( INSTANCE )[^\r\n]+')
    $mutated = $locator.Replace([IO.File]::ReadAllText($sdf.path), '${1}missing_route_cell )', 1)
    [IO.File]::WriteAllText($wrong, $mutated)
    $run.SdfAnnotation = @{ instance=$sdf.instance; file='../wrong.sdf'; report='../sdf-report.txt' }
    $check = Invoke-RtlSimulationCheck $run $work $fault '' '' 45 $project
    $reject = @{status='passed';sdf=@{status='pending';instance=$sdf.instance;path=$wrong}}
    Confirm-RtlPangoSdfAnnotation $reject $check $fault
    if ($reject.status -cne 'error' -or $reject.reason -cne 'netlist_sdf_annotation_error' -or $reject.sdf.status -cne 'failed' -or
        $check.simulate -or -not ($reject.sdf.diagnostics | Where-Object { $_.code -ceq 'vsim-SDF-3250' -and $_.text -match 'missing_route_cell' })) {
        throw 'Wrong SDF instance did not fail before the public testbench.'
    }
    Write-Host 'PASS Rejects a real unresolved SDF cell as an annotation error before running assertions'

    $spoofed = Join-Path $fault 'wrong-scope.log'
    $text = [IO.File]::ReadAllText($sdf.log).Replace('to instance "blink_timing_tb.dut"', 'to instance "blink_timing_tb.other"')
    [IO.File]::WriteAllText($spoofed, $text)
    $observed = @{} + $gate.check
    $observed.simulate = @{} + $gate.check.simulate
    $observed.simulate.stdout = $spoofed
    $rejectScope = @{ status='passed'; sdf=@{ status='pending'; instance=$sdf.instance; path=$sdf.path } }
    Confirm-RtlPangoSdfAnnotation $rejectScope $observed $fault
    if ($rejectScope.reason -cne 'netlist_sdf_annotation_error') { throw 'A success banner for the wrong DUT qualified the timing report.' }
    Write-Host 'PASS Requires native confirmation of the requested instance even when the transcript reports successful annotation'

    $optional = Join-Path $fault 'optional-wave'
    $null = [IO.Directory]::CreateDirectory($optional)
    $validSdf = Join-Path $fault 'valid.sdf'
    [IO.File]::Copy($sdf.path, $validSdf)
    $run.SdfAnnotation = @{ instance=$sdf.instance; file='../valid.sdf'; report='../optional-wave/sdf-report.txt' }
    $run.Waveform = @{ signals=@('blink_timing_tb.missing_waveform_signal'); maxEvents=12 }
    $run.NativeVcd = '../optional-wave/timing.vcd'
    $check = Invoke-RtlSimulationCheck $run $work $optional '' '' 45 $project
    $diagnosticWave = @{status='passed';sdf=@{status='pending';instance=$sdf.instance;path=$validSdf}}
    Confirm-RtlPangoSdfAnnotation $diagnosticWave $check $optional
    Add-RtlPangoSdfWaveform $diagnosticWave $check $run.Waveform $optional
    if ($check.status -cne 'passed' -or $diagnosticWave.sdf.status -cne 'applied' -or
        $diagnosticWave.waveform.status -ceq 'captured') { throw 'An unavailable optional waveform changed timed acceptance.' }
    Write-Host 'PASS Preserves the original SDF assertion result when a requested waveform signal is absent'

    if ($EvidenceDir) {
        $receipt = @{settled=Join-Path $settled.runDirectory 'summary.json';early=Join-Path $early.runDirectory 'summary.json';
            functional=Join-Path $functional.runDirectory 'summary.json';wrongSdf=$reject.sdf.log;wrongScope=$spoofed;transitionFs=$transition;
            coverage=$sdf.coverageReport;vcd=$gate.waveform.path;gtkw=$gate.waveform.gtkwPath}
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'),(ConvertTo-Json -InputObject $receipt -Depth 7))
        Write-Host "Evidence in $root"
    }
}
finally {
    $env:PATH = $priorPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Apds-sdf-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
