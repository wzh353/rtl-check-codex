#requires -Version 7.2

$ErrorActionPreference = 'Stop'
$toolRoot = Split-Path -Parent $PSScriptRoot
$cli = Join-Path $toolRoot 'rtl-evaluate.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) "rtl-evaluation-tests-$([guid]::NewGuid().ToString('N'))"
$null = [IO.Directory]::CreateDirectory($root)
Copy-Item -LiteralPath (Join-Path $toolRoot 'examples/counter') -Destination (Join-Path $root 'counter') -Recurse
$source = Join-Path $root 'counter/counter.sv'
$config = Join-Path $root 'counter/rtlcheck.json'
$healthy = [IO.File]::ReadAllText($source).Replace("count + 8'd2", "count + 8'd1")
[IO.File]::WriteAllText($source, $healthy)
$settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
$settings.repairFiles = @('counter.sv')
[IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 7))
$manifest = Join-Path $root 'cases.json'
$outputRoot = Join-Path $root 'results'
$arithmetic = @{
    id = 'wrong-step'
    config = 'counter/rtlcheck.json'
    mutations = @(@{ path = 'counter.sv'; before = "count + 8'd1"; after = "count + 8'd2" })
    failure = @{ stage = 'simulate'; messageContains = 'expected=1 actual=2' }
}
$guard = @{
    id = 'independent-reset'
    config = 'counter/rtlcheck.json'
    mutations = @(@{ path = 'counter.sv'; before = 'posedge clk)'; after = 'posedge clk or negedge rst_n)' })
    failure = @{ stage = 'validation'; messageContains = 'independent reset check' }
}
$configBytes = (Get-FileHash -LiteralPath $config).Hash

function Invoke-EvaluationTest([object[]]$Cases, [string]$Mode, [int]$Exit, [int]$Timeout = 45, [int]$Parallelism = 1,
                               [string]$CaseIds, [switch]$ReuseControls, [switch]$Fast) {
    [IO.File]::WriteAllText($manifest, (ConvertTo-Json -InputObject @{ cases = $Cases } -Depth 8))
    $selection = if ($PSBoundParameters.ContainsKey('CaseIds')) { '-CaseId', $CaseIds }
    $reuse = @(if ($ReuseControls) { '-ReuseControls' }; if ($Fast) { '-Fast' })
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $cli -Manifest $manifest -Mode $Mode -OutDir $outputRoot -TimeoutSeconds $Timeout -Parallelism $Parallelism -Json @selection @reuse
    $code = $LASTEXITCODE
    $r = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $Exit) { throw "Expected exit $Exit, got $code. $($r.error)" }
    if ([IO.File]::ReadAllText($source) -cne $healthy -or (Get-FileHash -LiteralPath $config).Hash -cne $configBytes) {
        throw 'Evaluation modified its source fixture or configuration.'
    }
    return $r
}

try {
    $excluded = @{ id = 'unavailable-vendor-case'; config = 'not-installed/vendor.json' }
    $selected = Invoke-EvaluationTest @($arithmetic, $excluded, $guard) 'check' 0 `
        -CaseIds 'INDEPENDENT-RESET, wrong-step, wrong-step'
    $calibrationReport = [IO.File]::ReadAllText($selected.calibrationReport) | ConvertFrom-Json -AsHashtable
    if (($selected.cases.id -join ',') -cne 'wrong-step,independent-reset' -or
        ($selected.settings.caseIds -join ',') -cne 'wrong-step,independent-reset' -or
        $selected.metrics.totalCases -ne 2 -or $selected.metrics.controlsPassed -ne 2 -or
        $selected.metrics.faultsAtExpectedStage -ne 2 -or $calibrationReport.cases.Count -ne 4 -or
        $selected.metrics.modelCalls -ne 0) {
        throw 'Selection must preserve manifest order and calibrate only the chosen cases.'
    }
    Write-Host 'PASS Calibrates a selected subset without resolving unselected vendor configurations'

    $missing = Invoke-EvaluationTest @($arithmetic, $excluded) 'check' 2 -CaseIds 'wrong-step,unknown-case'
    if ($missing.runDirectory -or $missing.metrics.modelCalls -or $missing.error -notmatch "Unknown evaluation case id 'unknown-case'") {
        throw 'An unknown selection must fail before starting any case.'
    }
    Write-Host 'PASS Rejects an unknown selected case before creating run artifacts'

    $hold = @{ id = 'missed-hold'; config = 'counter/rtlcheck.json'; mutations = @(@{
        path = 'counter.sv'; before = 'else if (en)'; after = "else if (en || count == 8'd127)"
    }) }
    $syntax = @{ id = 'syntax'; config = $hold.config; mutations = @(@{ path = 'counter.sv'; before = "count + 8'd1"; after = 'count +' }) }
    $audit = Invoke-EvaluationTest @($arithmetic, $guard, $hold, $syntax) 'testbench' 0 -Parallelism 3
    if ($audit.status -ne 'completed' -or $audit.metrics.modelCalls -ne 0 -or $audit.metrics.controlsPassed -ne 4 -or
        ($audit.cases.detection.outcome -join ',') -cne 'public_detected,validation_only,survived,compile_rejected' -or
        $audit.detectionCounts.survived -ne 1 -or $audit.detectionCounts.public_detected -ne 1 -or
        $audit.cases[0].detection.file -ne 'counter_tb.sv' -or $audit.cases[0].detection.line -lt 1 -or
        $audit.cases[1].detection.file -ne 'counter_validation_tb.sv') {
        throw 'Testbench measurements must separate public and holdout detections, surviving edits and compile rejections.'
    }
    $missingExpectation = Invoke-EvaluationTest @($hold) 'check' 2
    if ($missingExpectation.error -notmatch 'expected failure stage') { throw 'Calibration still requires its expected failure.' }
    Write-Host 'PASS Measures which test caught each mutation using both measured snapshots'

    $noMarker = @{ id = 'early-finish'; config = $hold.config; mutations = @(@{ path = 'counter.sv'; before = 'endmodule'; after = 'initial #1 $finish; endmodule' }) }
    $rtlFatal = @{ id = 'dut-fatal'; config = $hold.config; mutations = @(@{ path = 'counter.sv'; before = 'endmodule'; after = 'initial #1 $fatal(1, "DUT error"); endmodule' }) }
    $compileOnly = @{ id = 'compile-only'; config = 'counter/compile-only.json'; mutations = $hold.mutations }
    [IO.File]::WriteAllText((Join-Path $root $compileOnly.config), '{"top":"counter","sources":["counter.sv"]}')
    $unmeasured = Invoke-EvaluationTest @($noMarker, $rtlFatal, $compileOnly) 'testbench' 1 -Parallelism 3
    if ($unmeasured.status -ne 'inconclusive' -or $unmeasured.detectionCounts.inconclusive -ne 3 -or
        $unmeasured.detectionCounts.public_detected -ne 0 -or $unmeasured.detectionCounts.survived -ne 0) {
        throw 'Early exit, a DUT-originated fatal and compile-only checks cannot qualify as measured testbench outcomes.'
    }
    Write-Host 'PASS Excludes missing test evidence and DUT-originated errors from testbench detections'

    $printedMismatch = @{
        id = 'printed-mismatch'
        config = $hold.config
        mutations = @(@{
            path = 'counter.sv'; before = 'endmodule'
            after = 'initial begin #1; $display("expected=1 actual=2"); $finish; end endmodule'
        })
        failure = $arithmetic.failure
    }
    $falseMatch = Invoke-EvaluationTest @($printedMismatch) 'check' 1
    $failure = $falseMatch.cases[0].observedFailure
    if ($falseMatch.metrics.faultsAtExpectedStage -ne 0 -or $failure.message -notmatch '^Simulation ended without the success line:' -or
        $failure.message -match 'expected=1 actual=2' -or $failure.assertion) {
        throw 'A printed phrase must remain distinct from the simulation failure diagnostic.'
    }
    Write-Host 'PASS Matches simulation expectations against the failure diagnostic without matching ordinary transcript lines'

    $boundStep = $arithmetic.Clone()
    $boundStep.failure = @{ stage = 'simulate'; messageContains = 'expected=1 actual=2'; assertion = @{ file = 'counter_tb.sv'; line = 23 } }
    $boundGuard = $guard.Clone()
    $boundGuard.failure = $guard.failure.Clone()
    $boundGuard.failure.assertion = @{ file = 'counter_validation_tb.sv' }
    $bound = Invoke-EvaluationTest @($boundStep, $boundGuard) 'check' 0 -Parallelism 2
    $first = $bound.cases[0].observedFailure.assertion
    if ($bound.metrics.faultsAtExpectedStage -ne 2 -or $first.file -cne 'counter_tb.sv' -or $first.line -ne 23 -or
        $first.simulationTime -ne 36000 -or $bound.cases[1].observedFailure.assertion.file -cne 'counter_validation_tb.sv') {
        throw 'The declared public and independent assertion locations must match the actual simulation evidence.'
    }
    Write-Host 'PASS Binds calibration to the declared testbench assertion and records its source and time'

    $wrongLine = $boundStep.Clone()
    $wrongLine.id = 'wrong-assertion-line'
    $wrongLine.failure = $boundStep.failure.Clone()
    $wrongLine.failure.assertion = @{ file = 'counter_tb.sv'; line = 22 }
    $rtlFatal.failure = @{ stage = 'simulate'; messageContains = 'DUT error'; assertion = @{ file = 'counter_tb.sv' } }
    $unbound = Invoke-EvaluationTest @($wrongLine, $rtlFatal) 'repair' 1 -Parallelism 2
    if ($unbound.metrics.faultsAtExpectedStage -ne 0 -or $unbound.metrics.modelCalls -ne 0 -or $unbound.repairReport -or
        $unbound.cases[0].observedFailure.assertion.line -ne 23 -or $unbound.cases[1].observedFailure.assertion -or
        $unbound.cases[1].observedFailure.message -cne 'DUT error') {
        throw 'An incorrect assertion line or a DUT-originated fatal must fail calibration before repair.'
    }
    $wrongLine.failure.assertion.line = 22.5
    $badAssertion = Invoke-EvaluationTest @($wrongLine) 'check' 2
    if ($badAssertion.runDirectory -or $badAssertion.error -notmatch 'assertion\.line') { throw 'Expected a configuration error for a fractional line.' }
    Write-Host 'PASS Rejects incorrect assertion locations and failures from the RTL before spending a model call'

    $withRegression = @{
        top = 'counter'; sources = @('counter.sv'); regressions = @(@{
            id = 'exercise'; top = 'counter_tb'; testbenches = @('counter_tb.sv'); defines = @('REGRESSION_ONLY')
        })
    }
    $path = 'counter/regression-only.json'
    [IO.File]::WriteAllText((Join-Path $root $path), (ConvertTo-Json $withRegression -Depth 7))
    $lateCompile = @{ id = 'regression-compile'; config = $path; mutations = @(@{
        path = 'counter.sv'; before = 'endmodule'; after = "``ifdef REGRESSION_ONLY`nmissing_cell child();`n``endif`nendmodule"
    }) }
    $lateFailure = @{ id = 'regression-detected'; config = $path; mutations = $arithmetic.mutations
        failure = @{ stage = 'regression'; regression = 'exercise'; assertion = @{ file = 'counter_tb.sv' } } }
    $latePass = @{ id = 'regression-survived'; config = $path; mutations = $hold.mutations }
    $late = Invoke-EvaluationTest @($lateCompile, $lateFailure, $latePass) 'testbench' 0 -Parallelism 3
    if (($late.cases.detection.outcome -join ',') -cne 'compile_rejected,public_detected,survived' -or
        $late.cases[0].detection.stage -ne 'compile' -or $late.cases[1].detection.stage -ne 'simulate' -or
        $late.cases[1].detection.regression -ne 'exercise' -or $late.metrics.faultsAtExpectedStage -ne 1 -or
        $late.cases[1].observedFailure.assertion.file -cne 'counter_tb.sv') {
        throw 'A compile-only primary must preserve the actual regression name, nested stage, and simulation evidence.'
    }
    Write-Host 'PASS Attributes nested compile and simulation results to the actual public regression'

    [IO.File]::WriteAllText((Join-Path $root 'counter/broken-control.sv'), $healthy.Replace("count + 8'd1", "count + 8'd2"))
    $brokenControl = @{ id = 'bad-control'; config = 'counter/bad-control.json'; mutations = @(@{
        path = 'broken-control.sv'; before = "count + 8'd2"; after = "count + 8'd1"
    }) }
    [IO.File]::WriteAllText((Join-Path $root $brokenControl.config), '{"top":"counter_tb","sources":["broken-control.sv"],"testbenches":["counter_tb.sv"]}')
    $badControlResult = Invoke-EvaluationTest @($brokenControl) 'testbench' 1
    if ($badControlResult.metrics.controlsPassed -ne 0 -or $badControlResult.cases[0].detection.reason -ne 'control_failed' -or
        $badControlResult.detectionCounts.inconclusive -ne 1) { throw 'A failing healthy control invalidates the measurement.' }
    Write-Host 'PASS Excludes a mutation whose control fails its original tests'

    $calibration = Invoke-EvaluationTest @($arithmetic, $guard) 'check' 0 -Parallelism 3
    $batchCalibration = [IO.File]::ReadAllText($calibration.calibrationReport) | ConvertFrom-Json -AsHashtable
    if ($calibration.metrics.controlsPassed -ne 2 -or $calibration.metrics.faultsAtExpectedStage -ne 2 -or
        $calibration.metrics.modelCalls -ne 0 -or $calibration.cases[1].observedFailure.stage -ne 'validation' -or
        $batchCalibration.settings.parallelism -ne 3 -or
        ($batchCalibration.cases.id -join ',') -cne 'control-0,fault-0,control-1,fault-1' -or
        $calibration.cases[0].controlInputSha256 -eq $calibration.cases[0].faultInputSha256 -or
        $false -in $calibration.cases.controlSnapshotMatched -or $false -in $calibration.cases.faultSnapshotMatched -or
        -not [IO.File]::Exists((Join-Path $calibration.runDirectory 'summary.json'))) {
        throw 'Parallel calibration must check the actual snapshot pairs without invoking Codex.'
    }
    Write-Host 'PASS Calibrates controls and injected failures in parallel without modifying fixtures'

    $reused = Invoke-EvaluationTest @($arithmetic, $guard) 'check' 0 -ReuseControls -Parallelism 3
    $reusedBatch = [IO.File]::ReadAllText($reused.calibrationReport) | ConvertFrom-Json -AsHashtable
    if (-not $reused.settings.reuseControls -or $reused.metrics.controlRuns -ne 1 -or $reused.metrics.controlReuses -ne 1 -or
        $reused.metrics.controlsPassed -ne 2 -or $reused.metrics.faultsAtExpectedStage -ne 2 -or
        ($reusedBatch.cases.id -join ',') -cne 'control-0,fault-0,fault-1' -or
        $reused.cases[1].controlReusedFrom -cne $arithmetic.id -or
        $reused.cases[0].control.reportPath -cne $reused.cases[1].control.reportPath -or
        $reused.cases[0].fault.reportPath -ceq $reused.cases[1].fault.reportPath -or
        $false -in $reused.cases.controlSnapshotMatched -or $false -in $reused.cases.faultSnapshotMatched) {
        throw 'A shared passing control must retain independent fault runs and per-case snapshot evidence.'
    }
    Write-Host 'PASS Reuses one passing control for identical snapshots and keeps fault runs separate'

    Copy-Item -LiteralPath (Join-Path $root 'counter') -Destination (Join-Path $root 'other-counter') -Recurse
    $otherProject = $arithmetic.Clone()
    $otherProject.id = 'other-project'
    $otherProject.config = 'other-counter/rtlcheck.json'
    $distinct = Invoke-EvaluationTest @($arithmetic, $otherProject) 'check' 0 -ReuseControls -Parallelism 3
    if ($distinct.cases[0].controlInputSha256 -cne $distinct.cases[1].controlInputSha256 -or
        $distinct.metrics.controlRuns -ne 2 -or $distinct.metrics.controlReuses -ne 0 -or
        $distinct.cases[0].control.reportPath -ceq $distinct.cases[1].control.reportPath) {
        throw 'Byte-identical controls from different configurations need independent runs.'
    }
    Write-Host 'PASS Keeps controls separate for distinct original projects with identical bytes'

    $otherBadControl = $brokenControl.Clone()
    $otherBadControl.id = 'another-bad-control'
    $failedShared = Invoke-EvaluationTest @($brokenControl, $otherBadControl) 'testbench' 1 -ReuseControls -Parallelism 3
    if ($failedShared.metrics.controlRuns -ne 1 -or $failedShared.metrics.controlsPassed -ne 0 -or
        $failedShared.metrics.modelCalls -ne 0 -or $failedShared.detectionCounts.inconclusive -ne 2 -or
        ($failedShared.cases.detection.reason -join ',') -cne 'control_failed,control_failed') {
        throw 'A failed shared control must invalidate all its dependent fault measurements.'
    }
    Write-Host 'PASS Marks each case inconclusive when its shared control fails'

    $staleManifest = Join-Path $root 'stale.json'
    [IO.File]::WriteAllText($staleManifest, (ConvertTo-Json -InputObject @{ cases = @(@{
        id = 'stale-input'
        config = $calibration.cases[0].controlConfig
        inputSha256 = $calibration.cases[0].faultInputSha256
    }) } -Depth 6))
    $batch = Join-Path $toolRoot 'rtl-batch.ps1'
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $batch -Manifest $staleManifest -Mode repair -OutDir $outputRoot -Json
    $staleExit = $LASTEXITCODE
    $stale = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($staleExit -ne 2 -or $stale.cases[0].error -notmatch 'Input snapshot digest mismatch' -or
        $stale.metrics.modelCalls -ne 0 -or $stale.cases[0].baselineStage) {
        throw 'A batch case with a stale input digest must stop before any check or model call.'
    }
    Write-Host 'PASS Rejects a changed batch input before launching the repair workflow'

    $guardOnly = Invoke-EvaluationTest @($excluded, $guard) 'repair' 0 -Parallelism 2 -CaseIds $guard.id -Fast
    $guardCalibration = [IO.File]::ReadAllText($guardOnly.calibrationReport) | ConvertFrom-Json -AsHashtable
    $guardRepair = [IO.File]::ReadAllText($guardOnly.repairReport) | ConvertFrom-Json -AsHashtable
    if ($guardOnly.metrics.guardChecksPassed -ne 1 -or $guardOnly.metrics.modelCalls -ne 0 -or
        $guardOnly.cases[0].repair.status -ne 'failed' -or $guardOnly.cases[0].repair.stopReason -ne 'validation_failed' -or
        $guardCalibration.settings.parallelism -ne 2 -or $guardRepair.settings.parallelism -ne 1 -or
        $guardOnly.settings.requestedServiceTier -cne 'priority' -or $guardRepair.settings.requestedServiceTier -cne 'priority' -or
        $guardCalibration.settings.Contains('requestedServiceTier') -or
        (Get-Content -Raw -LiteralPath $guardOnly.cases[0].repair.reportPath | ConvertFrom-Json).requestedServiceTier -cne 'priority' -or
        -not $guardOnly.cases[0].repairSnapshotMatched) {
        throw 'A holdout-only defect must stay rejected during serial repair after parallel calibration.'
    }
    Write-Host 'PASS Uses serial repair after parallel calibration and honors the independent validation guard'

    $arithmetic.failure.stage = 'compile'
    $unexpected = Invoke-EvaluationTest @($arithmetic) 'repair' 1
    if ($unexpected.stopReason -ne 'calibration_failed' -or $unexpected.metrics.faultsAtExpectedStage -ne 0 -or
        $unexpected.metrics.modelCalls -ne 0 -or $unexpected.cases[0].repair -or
        $unexpected.cases[0].observedFailure.stage -ne 'simulate') {
        throw 'A calibration mismatch must stop before Codex and report the measured failure.'
    }
    Write-Host 'PASS Stops before repair when the injected failure reaches the wrong gate'

    $arithmetic.mutations[0].before = 'text absent from design'
    $invalid = Invoke-EvaluationTest @($arithmetic) 'check' 2
    if ($invalid.error -notmatch "was not found|exactly once") { throw 'Expected an actionable mutation error.' }
    Write-Host 'PASS Rejects an invalid mutation with the healthy fixture intact'

    $hang = @{
        id = 'timeout'
        config = 'counter/rtlcheck.json'
        mutations = @(@{
            path = 'counter.sv'
            before = 'endmodule'
            after = "    initial begin #1; forever #0; end`nendmodule"
        })
        failure = @{ stage = 'simulate' }
    }
    $timed = Invoke-EvaluationTest @($hang) 'check' 1 3 -Parallelism 2
    if ($timed.metrics.faultsAtExpectedStage -ne 0 -or -not $timed.cases[0].observedFailure.timedOut) {
        throw 'A simulation timeout must be visible without counting as a calibrated design failure.'
    }
    Write-Host 'PASS Distinguishes an EDA timeout from a deliberately injected defect'
    $timedAudit = Invoke-EvaluationTest @($hang) 'testbench' 1 3 -Parallelism 2
    if ($timedAudit.cases[0].detection.reason -ne 'timeout' -or $timedAudit.detectionCounts.inconclusive -ne 1) {
        throw 'A timed-out simulator must not receive credit for detecting a mutation.'
    }
    Write-Host 'PASS Excludes timed-out mutation simulations even with the correct expected stage'

    $scopeConfig = Join-Path $root 'counter/scope.json'
    [IO.File]::WriteAllText((Join-Path $root 'counter/other.v'), 'module other; endmodule')
    $scope = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
    $scope.sources += 'other.v'
    $scope.repairFiles = @('other.v')
    [IO.File]::WriteAllText($scopeConfig, (ConvertTo-Json -InputObject $scope -Depth 7))
    $outside = @{
        id = 'out-of-scope'
        config = 'counter/scope.json'
        mutations = @(@{ path = 'counter.sv'; before = "count + 8'd1"; after = "count + 8'd2" })
        failure = @{ stage = 'compile' }
    }
    $blocked = Invoke-EvaluationTest @($outside) 'repair' 2
    if ($blocked.metrics.modelCalls -ne 0 -or $blocked.error -notmatch 'repairFiles') {
        throw 'The evaluator must not spend on faults outside the configured repair scope.'
    }
    Write-Host 'PASS Requires authorized repair targets for the injected files'

    $private = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
    $null = [IO.Directory]::CreateDirectory((Join-Path $root 'counter/private-include'))
    $private.validation.includeDirs = @('private-include')
    [IO.File]::WriteAllText((Join-Path $root 'counter/includes.json'), (ConvertTo-Json -InputObject $private -Depth 7))
    $guard.config = 'counter/includes.json'
    $relocated = Invoke-EvaluationTest @($guard) 'check' 0
    if ($relocated.metrics.controlsPassed -ne 1 -or $relocated.metrics.faultsAtExpectedStage -ne 1) {
        throw 'Empty include directories defined only by a suite must survive relocation.'
    }
    Write-Host 'PASS Preserves suite-local include directories in the evaluation replicas'

    $ramCases = Join-Path $toolRoot 'examples/evaluation/ram-validation.json'
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $cli -Manifest $ramCases -Mode check -OutDir $outputRoot -ReuseControls -Parallelism 2 -Json
    $exitCode = $LASTEXITCODE
    $ram = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($exitCode -ne 0 -or $ram.metrics.faultsAtExpectedStage -ne 3 -or $ram.metrics.controlRuns -ne 1 -or
        $ram.metrics.modelCalls -ne 0 -or ($ram.cases[0..1].observedFailure.validation -join ',') -cne 'top-byte-write-first,top-byte-read-first') {
        throw "Named validation failure calibration failed. Exit $exitCode. $($ram.error)"
    }
    $control = Get-Content -LiteralPath $ram.cases[0].control.reportPath -Raw | ConvertFrom-Json -AsHashtable
    $forward = Get-Content -LiteralPath $ram.cases[0].fault.reportPath -Raw | ConvertFrom-Json -AsHashtable
    $masked = Get-Content -LiteralPath $ram.cases[1].fault.reportPath -Raw | ConvertFrom-Json -AsHashtable
    if ($control.validation.status -ne 'passed' -or $control.validation.configuredCount -ne 3 -or
        $control.validation.passedCount -ne 3 -or ($control.validation.cases.id -join ',') -cne 'address-bounds,top-byte-write-first,top-byte-read-first' -or
        $forward.initial.regressionsPassed -ne 3 -or $forward.validation.passedCount -ne 1 -or $forward.validation.cases.Count -ne 2 -or
        $masked.initial.regressionsPassed -ne 3 -or $masked.validation.passedCount -ne 2 -or $masked.validation.cases.Count -ne 3 -or
        $masked.validation.failedCase -cne 'top-byte-read-first' -or
        $masked.validation.cases[2].check.firstError.inputFile -cne 'byte_ram_high_byte_tb.sv') {
        throw 'Named validation must keep ordered case results and stop at the first actual failing test.'
    }
    Write-Host 'PASS Calibrates exact named independent RAM failures after successful public regressions'

    $raw = & ([Environment]::ProcessPath) -NoProfile -File $cli -Manifest $ramCases -Mode testbench -CaseId 'drops-fifth-masked-byte' -OutDir $outputRoot -Json
    $exitCode = $LASTEXITCODE
    $audit = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    $detection = $audit.cases[0].detection
    if ($exitCode -ne 0 -or $detection.outcome -cne 'validation_only' -or $detection.validation -cne 'top-byte-read-first' -or
        $detection.file -cne 'byte_ram_high_byte_tb.sv' -or $audit.metrics.modelCalls -ne 0) {
        throw 'The audit must retain the detecting named holdout and its assertion location.'
    }
    Write-Host 'PASS Attributes a testbench-only detection to the actual independent case'
}
finally {
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempRoot -and [IO.Path]::GetFileName($resolved) -match '^rtl-evaluation-tests-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
Write-Host '23 evaluation tests passed.'
