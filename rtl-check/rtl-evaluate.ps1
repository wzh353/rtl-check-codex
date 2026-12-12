#requires -Version 7.2

<#
.SYNOPSIS
Calibrates local RTL cases against a healthy control and injected defect, then optionally measures repairs.
.PARAMETER Mode
Use testbench to measure which verification step detects each mutation. A failure expectation is optional in this mode.
Optional manifest testbenchProfiles compare selected public regressions and validation suites on the same frozen mutation.
.PARAMETER CaseId
Select evaluation case IDs. Accepts an array or a comma-separated list. Runs the selected cases in manifest order.
.PARAMETER Parallelism
Maximum concurrent checker processes during calibration, from 1 to 8. Defaults to 1. Repair measurement runs serially.
.PARAMETER ReuseControls
Run an identical healthy snapshot of the same source configuration once per evaluation. Every fault still gets its own check.
#>
[CmdletBinding(PositionalBinding = $false)]
param (
    [Parameter(Mandatory)][string]$Manifest,
    [string[]]$CaseId = @(),
    [ValidateSet('check', 'repair', 'testbench')][string]$Mode = 'check',
    [ValidateRange(1, 8)][int]$Parallelism = 1,
    [switch]$ReuseControls,
    [ValidateRange(1, 10)][int]$MaxAttempts = 3,
    [ValidateRange(1, 3600)][int]$TimeoutSeconds = 45,
    [ValidateRange(1, 3600)][int]$CodexTimeoutSeconds = 240,
    [string]$Model,
    [switch]$Fast,
    [string]$OutDir,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
. (Join-Path $PSScriptRoot 'lib/Environment.ps1')
Initialize-RtlToolPath
. (Join-Path $PSScriptRoot 'lib/Check.ps1')
. (Join-Path $PSScriptRoot 'lib/Repair.ps1')
. (Join-Path $PSScriptRoot 'lib/Equivalence.ps1')
. (Join-Path $PSScriptRoot 'lib/EvaluationProfiles.ps1')

function Read-RtlEvaluationCases([string]$Path, $Definition, [string]$Mode, [string[]]$Selection) {
    if ($Definition -isnot [System.Collections.IDictionary] -or
        $Definition['cases'] -isnot [array] -or $Definition['cases'].Count -eq 0) {
        throw 'An evaluation manifest needs a nonempty cases array.'
    }
    $root = [IO.Path]::GetDirectoryName($Path)
    $idPattern = '\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z'
    $selected = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in $Selection) {
        foreach ($value in $item.Split(',')) {
            $id = $value.Trim()
            if ($id -cnotmatch $idPattern) { throw "Invalid -CaseId value '$id'." }
            $null = $selected.Add($id)
        }
    }
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($case in $Definition['cases']) {
        if ($case -isnot [System.Collections.IDictionary] -or $case['id'] -isnot [string] -or
            $case['id'] -cnotmatch $idPattern) {
            throw 'Every evaluation case needs a valid case id.'
        }
        if (-not $ids.Add($case['id'])) { throw "Duplicate evaluation case id '$($case['id'])'." }
        if ($selected.Count -and -not $selected.Contains($case['id'])) { continue }
        if ($case['mutations'] -isnot [array] -or $case['mutations'].Count -eq 0) {
            throw "Case '$($case['id'])' must specify a nonempty mutations array."
        }
        $failure = $case['failure']
        if ($Mode -ne 'testbench' -or $case.Contains('failure')) {
            if ($failure -isnot [System.Collections.IDictionary] -or $failure['stage'] -isnot [string] -or
                $failure['stage'] -cnotin @('lint', 'compile', 'simulate', 'regression', 'cdc', 'synthesize', 'fit', 'timing', 'netlist', 'formal', 'validation')) {
                throw "Case '$($case['id'])' must name its expected failure stage."
            }
            foreach ($key in $failure.Keys) {
                if ($key -ceq 'stage') { continue }
                if ($key -ceq 'code' -and ($failure[$key] -is [int] -or $failure[$key] -is [long])) { continue }
                if ($key -ceq 'code' -and $failure.stage -ceq 'lint' -and $failure[$key] -is [string] -and
                    $failure[$key] -cmatch '\A[A-Z][A-Z0-9_]*\z') { continue }
                if ($key -cin @('regression', 'reason', 'messageContains') -and $failure[$key] -is [string] -and
                    -not [string]::IsNullOrWhiteSpace($failure[$key])) { continue }
                if ($key -ceq 'validation' -and $failure.stage -ceq 'validation' -and $failure[$key] -is [string] -and
                    $failure[$key] -cmatch '\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z') { continue }
                if ($key -ceq 'assertion' -and $failure.stage -cin @('simulate', 'regression', 'netlist', 'validation', 'formal')) {
                    $assertion = $failure[$key]
                    if ($assertion -isnot [System.Collections.IDictionary] -or $assertion['file'] -isnot [string] -or
                        [string]::IsNullOrWhiteSpace($assertion['file']) -or ($assertion.Keys | Where-Object { $_ -cnotin @('file', 'line') })) {
                        throw "Case '$($case['id'])' needs an assertion.file and may specify assertion.line."
                    }
                    if ($assertion.Contains('line') -and (($assertion.line -isnot [int] -and $assertion.line -isnot [long]) -or
                        $assertion.line -lt 1 -or $assertion.line -gt [int]::MaxValue)) {
                        throw "Case '$($case['id'])' needs a positive integer assertion.line."
                    }
                    continue
                }
                throw "Invalid failure expectation '$key' in case '$($case['id'])'."
            }
        }
        $config = Resolve-RtlProjectItem $root $case['config']
        $recipe = @{
            id = $case['id']
            config = Join-Path $root $config
            mutations = $case['mutations']
            failure = $failure
        }
        if ($Mode -eq 'testbench' -and $case.Contains('equivalence')) {
            $recipe.equivalence = Read-RtlEquivalenceSettings $case['equivalence'] ([IO.Path]::GetDirectoryName($recipe.config))
        }
        $recipe
    }
    foreach ($id in $selected) {
        if (-not $ids.Contains($id)) { throw "Unknown evaluation case id '$id'." }
    }
}

function New-RtlEvaluationPair($Case, [string]$Root, [int]$Ordinal, [string]$Mode) {
    $project = Read-RtlProject $Case.config
    if ($Case.failure -and $Case.failure['validation']) {
        $validationIds = @(foreach ($suite in $project.Validation) { $suite['Id'] })
        if ($Case.failure.validation -cnotin $validationIds) {
            throw "Case '$($Case.id)' names an undeclared validation id '$($Case.failure.validation)'."
        }
    }
    if ($Case.failure -and $Case.failure['assertion']) {
        $assertion = $Case.failure.assertion
        $assertion.file = Resolve-RtlProjectItem $project.Root $assertion.file
    }
    $repairTargets = if ($Mode -eq 'repair') { @(Get-RtlRepairTargets $project '') }
    $folder = Join-Path $Root ('{0:D3}-{1}' -f $Ordinal, $Case.id)
    $control = Join-Path $folder 'control'
    $fault = Join-Path $folder 'fault'
    Copy-RtlProjectBaseline $project $control

    # Relocating the snapshot must preserve the meaning of configured tool paths.
    $config = [Text.Encoding]::UTF8.GetString($project.ConfigBytes).TrimStart([char]0xFEFF) | ConvertFrom-Json -AsHashtable
    if ($project.Synthesis -and $project.Synthesis.executable) { $config['synthesis']['executable'] = $project.Synthesis.executable }
    if ($project['Formal'] -and $project.Formal.executable) { $config['formal']['executable'] = $project.Formal.executable }
    if ($project['Cdc'] -and $project.Cdc.executable) { $config['cdc']['executable'] = $project.Cdc.executable }
    foreach ($suite in (@($config) + @($config['regressions']) + @($config['validation']))) {
        if ($suite -and $suite['simulator'] -and $suite['simulator']['binDirectory']) {
            $suite['simulator']['binDirectory'] = [IO.Path]::GetFullPath($suite['simulator']['binDirectory'], $project.Root)
        }
    }
    $controlConfig = Join-Path $control $project.ConfigName
    Write-RtlSnapshotBytes $controlConfig ([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $config -Depth 100)))
    Copy-RtlInputs $project $control $fault -WithValidation
    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $current = [ordered]@{}
    $edits = @(foreach ($mutation in $Case.mutations) {
        if ($mutation -isnot [System.Collections.IDictionary] -or $mutation['path'] -isnot [string] -or
            [string]::IsNullOrWhiteSpace($mutation['path'])) { throw "Case '$($Case.id)' needs a path on every mutation." }
        $target = @(Get-RtlRepairTargets $project $mutation['path'])[0]
        if ($Mode -eq 'repair' -and $Case.failure.stage -ne 'validation' -and $target -cnotin $repairTargets) {
            throw "Injected file '$target' is outside repairFiles for case '$($Case.id)'."
        }
        if (-not $current.Contains($target)) {
            $current[$target] = $encoding.GetString([IO.File]::ReadAllBytes((Join-Path $control $target)))
        }
        @{ path = $target; before = $mutation['before']; after = $mutation['after'] }
    })
    $updated = Update-RtlSources $current $edits
    foreach ($path in $updated.Keys) { Write-RtlSnapshotBytes (Join-Path $fault $path) ($encoding.GetBytes($updated[$path])) }
    $files = @(Get-RtlBaselineFiles $project)
    $pair = [ordered]@{
        id = $Case.id
        sourceConfig = $Case.config
        controlConfig = $controlConfig
        faultConfig = Join-Path $fault $project.ConfigName
        expectedFailure = $Case.failure
        inputFiles = $files
        controlInputSha256 = Get-RtlInputDigest $control $files
        faultInputSha256 = Get-RtlInputDigest $fault $files
        controlReusedFrom = $null
        controlSnapshotMatched = $null
        faultSnapshotMatched = $null
        control = $null
        fault = $null
        observedFailure = $null
        repair = $null
        repairSnapshotMatched = $null
        repairBaselineMatched = $null
    }
    if ($Case.Contains('equivalence')) { $pair.equivalence = $Case.equivalence }
    return $pair
}

function Invoke-RtlEvaluationBatch([array]$Cases, [string]$Path, [string]$BatchMode) {
    $manifestPath = Join-Path $Path 'cases.json'
    $null = [IO.Directory]::CreateDirectory($Path)
    [IO.File]::WriteAllText($manifestPath, (ConvertTo-Json -InputObject @{ cases = $Cases } -Depth 8))
    $batch = Join-Path $PSScriptRoot 'rtl-batch.ps1'
    $arguments = @{
        Manifest = $manifestPath; Mode = $BatchMode; OutDir = $Path
        MaxAttempts = $MaxAttempts; TimeoutSeconds = $TimeoutSeconds
        CodexTimeoutSeconds = $CodexTimeoutSeconds; Model = $Model; Json = $true
    }
    if ($BatchMode -eq 'check') { $arguments['Parallelism'] = $Parallelism }
    if ($Fast -and $BatchMode -eq 'repair') { $arguments['Fast'] = $true }
    $raw = & $batch @arguments
    $result = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($result['error'] -or $result['cases'].Count -ne $Cases.Count) {
        throw "Evaluation batch could not produce one result per case. $($result['error'])"
    }
    return $result
}

function Read-RtlEvaluationReport($Record) {
    if ($Record.reportPath) { [IO.File]::ReadAllText($Record.reportPath) | ConvertFrom-Json -AsHashtable }
}

function Test-RtlEvaluationSnapshot($Report, [string[]]$Files, [string]$Digest) {
    if (-not $Report -or -not $Report['runDirectory'] -or -not $Digest) { return $false }
    return (Get-RtlInputDigest (Join-Path $Report['runDirectory'] 'baseline') $Files) -ceq $Digest
}

function Get-RtlTestbenchAssertion($FirstError) {
    if (-not ($FirstError -and $FirstError['fromTestbench'] -and $FirstError['inputFile'] -and
        $FirstError['line'] -gt 0 -and ($null -ne $FirstError['simulationTime'] -or
            ($FirstError['severity'] -cin @('UVM_ERROR','UVM_FATAL') -and $FirstError['timeText'])))) { return }

    $location = @{ file = $FirstError.inputFile; line = $FirstError.line; simulationTime = $FirstError.simulationTime
        simulationTimeUnit = $FirstError['simulationTimeUnit']; scope = $FirstError['scope'] }
    if ($FirstError['simulationTimescale']) { $location.simulationTimescale = $FirstError.simulationTimescale }
    if ($FirstError['severity']) {
        $location.severity = $FirstError.severity
        $location.id = $FirstError.id
        $location.timeText = $FirstError.timeText
    }
    return $location
}

function Get-RtlFailedValidationCheck($Validation) {
    if ($Validation['failedCase']) { return $Validation.cases[-1].check }
    return $Validation
}

function Get-RtlObservedFailure($Report) {
    if (-not $Report) { return }
    $check = $Report['initial']
    $validationId = $null
    $stage = if ($check -and $check['status'] -eq 'failed') { $check['stage'] }
    elseif ($Report['stopReason'] -eq 'validation_failed' -and $Report['attempts'].Count -eq 0) {
        $validationId = $Report.validation['failedCase']
        $check = Get-RtlFailedValidationCheck $Report.validation
        'validation'
    }
    if (-not $stage) { return }
    $regression = $check['failedRegression']
    if ($regression) { $check = $check.regressions[-1].check }
    $step = switch ($stage) {
        'lint' { $check['lint'] }
        'synthesize' { $check['synthesis'] }
        'fit' { $check['fit'] }
        'timing' { $check['timing'] }
        'netlist' { $check['netlist'] }
        'formal' { $check['formal'] }
        'cdc' { $check['cdc'] }
    }
    $first = $check['firstError']
    $memory = $check['memoryLoadFailure']
    $message = if ($memory) { $memory.text }
    elseif ($first) { $first['message'] }
    elseif ($check['stage'] -eq 'simulate') { ($check['diagnostic'] -split '\r?\n', 2)[0] }
    else { $check['diagnostic'] }
    $assertion = if (-not $memory) { Get-RtlTestbenchAssertion $first }
    if (-not $assertion -and $stage -ceq 'formal' -and $step.reason -ceq 'assertion_failed' -and $step.violations.Count) {
        $violation = $step.violations[0]
        if ($violation.file -and $violation.line) {
            $assertion = @{file=$violation.file; line=$violation.line; id=$violation.id; step=$violation.step}
        }
    }
    return @{
        stage = $stage
        timedOut = [bool]$check['timedOut']
        regression = $regression
        validation = $validationId
        reason = if ($memory) { 'memory_load_failed' } elseif ($step) { $step['reason'] }
        code = if ($first) { $first['code'] }
        message = $message
        assertion = $assertion
    }
}

function Test-RtlExpectedFailure($Expected, $Observed) {
    if (-not $Expected -or -not $Observed -or $Observed.timedOut) { return $false }
    foreach ($key in $Expected.Keys) {
        if ($key -ceq 'messageContains') {
            if (-not ([string]$Observed.message).Contains($Expected[$key], [StringComparison]::Ordinal)) { return $false }
        } elseif ($key -ceq 'assertion') {
            if (-not $Observed.assertion) { return $false }
            foreach ($field in $Expected.assertion.Keys) {
                if ($Expected.assertion[$field] -cne $Observed.assertion[$field]) { return $false }
            }
        } elseif ($Expected[$key] -cne $Observed[$key]) { return $false }
    }
    return $true
}

function Get-RtlTestbenchDetection($Case, $Report) {
    $result = [ordered]@{
        outcome = 'inconclusive'; suite = $null; regression = $null; validation = $null; stage = $null
        file = $null; line = $null; reason = $null
    }
    if ($Case.control.status -ne 'passed') {
        $result.reason = 'control_failed'
        return $result
    }
    if ($Case.fault.status -eq 'error' -or -not $Report) {
        $result.reason = 'tool_error'
        return $result
    }
    if (-not ($Case.controlSnapshotMatched -and $Case.faultSnapshotMatched)) {
        $result.reason = 'snapshot_mismatch'
        return $result
    }
    if ($Case.Contains('profileId') -and !($Case.controlRtlMatched -and $Case.faultRtlMatched)) {
        $result.reason = 'rtl_snapshot_mismatch'
        return $result
    }

    $check = $Report['initial']
    if ($Report['status'] -eq 'passed') {
        $simulated = $check['simulate'] -or ($check.regressions | Where-Object { $_.check['simulate'] } | Select-Object -First 1)
        if ($simulated) { $result.outcome = 'survived' } else { $result.reason = 'no_simulation' }
        return $result
    }
    $result.suite = 'primary'
    if ($Report['stopReason'] -eq 'validation_failed') {
        $result.suite = 'validation'
        $result.validation = $Report.validation['failedCase']
        $check = Get-RtlFailedValidationCheck $Report.validation
    } elseif ($check['failedRegression']) {
        $result.suite = 'regression'
        $result.regression = $check.failedRegression
        $check = $check.regressions[-1].check
    }
    $result.stage = $check.stage
    $first = $check['firstError']
    if ($first) { $result.file = $first['inputFile']; $result.line = $first['line'] }
    if ($check.timedOut) { $result.reason = 'timeout' }
    elseif ($check['memoryLoadFailure']) { $result.reason = 'memory_load_failed' }
    elseif ($check.stage -eq 'compile' -and $first) { $result.outcome = 'compile_rejected' }
    elseif ($check.stage -eq 'formal' -and $check.formal.reason -eq 'assertion_failed') {
        $result.suite = 'formal'
        $result.outcome = 'formal_rejected'
    }
    elseif ($check.stage -in @('lint', 'cdc', 'synthesize', 'fit', 'timing', 'netlist')) {
        $result.suite = $null
        $result.outcome = 'hardware_rejected'
    }
    elseif ($check.stage -eq 'simulate' -and ($assertion = Get-RtlTestbenchAssertion $first)) {
        $result.outcome = if ($result.suite -eq 'validation') { 'validation_only' } else { 'public_detected' }
        $result.assertion = $assertion
    } else { $result.reason = 'no_located_testbench_error' }
    return $result
}

$watch = [Diagnostics.Stopwatch]::StartNew()
$metrics = [ordered]@{
    totalCases = 0; controlRuns = 0; controlReuses = 0; controlsPassed = 0; faultsAtExpectedStage = 0; repairableCases = 0
    repaired = 0; guardChecksPassed = 0; modelCalls = 0; repairRounds = 0; errors = 0; elapsedMs = 0
}
$summary = [ordered]@{
    schemaVersion = 1; mode = $Mode; manifestPath = $null; runDirectory = $null; status = 'error'
    stopReason = $null; error = $null; calibrationReport = $null; repairReport = $null
    settings = @{
        model = $Model
        maxAttempts = $MaxAttempts
        timeoutSeconds = $TimeoutSeconds
        codexTimeoutSeconds = $CodexTimeoutSeconds
        calibrationParallelism = $Parallelism
        reuseControls = [bool]$ReuseControls
    }
    metrics = $metrics; cases = @()
}
if ($Mode -eq 'testbench') {
    $summary.detectionCounts = New-RtlDetectionCounts
}
$exitCode = 2
try {
    if ($Fast) {
        if ($Mode -ne 'repair') { throw '-Fast is an option for repair mode.' }
        $summary.settings.requestedServiceTier = 'priority'
    }
    $summary.manifestPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Manifest)
    $manifestData = [IO.File]::ReadAllText($summary.manifestPath) | ConvertFrom-Json -AsHashtable
    $recipes = @(Read-RtlEvaluationCases $summary.manifestPath $manifestData $Mode $CaseId)
    $profiles = @(if ($Mode -eq 'testbench') { Read-RtlTestbenchProfiles $manifestData })
    if ($CaseId.Count) { $summary.settings.caseIds = @($recipes.id) }
    $metrics.totalCases = $recipes.Count
    if ($Mode -ne 'testbench') { $metrics.repairableCases = @($recipes | Where-Object { $_.failure.stage -ne 'validation' }).Count }
    $output = if ($OutDir) { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir) }
    else { Join-Path ([IO.Path]::GetDirectoryName($summary.manifestPath)) '.rtlcheck-evaluation' }
    $runId = "$(Get-Date -Format 'yyyyMMdd-HHmmss')-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $summary.runDirectory = Join-Path $output $runId
    $inputs = Join-Path $summary.runDirectory 'inputs'
    $comparisonBases = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $summary.cases = @(for ($index = 0; $index -lt $recipes.Count; $index++) {
        $pair = New-RtlEvaluationPair $recipes[$index] $inputs ($index + 1) $Mode
        if (!$profiles.Count) { $pair; continue }
        if ($comparisonBases.ContainsKey($pair.sourceConfig) -and $comparisonBases[$pair.sourceConfig] -cne $pair.controlInputSha256) {
            throw "Project inputs changed between comparison cases using '$($pair.sourceConfig)'."
        }
        $comparisonBases[$pair.sourceConfig]=$pair.controlInputSha256
        New-RtlProfilePairs $pair $profiles
    })
    $metrics.totalCases = $summary.cases.Count
    if ($summary.cases | Where-Object { $_.Contains('equivalence') }) {
        $summary.equivalenceCounts = [ordered]@{
            equivalent = 0; bounded_equivalent = 0; inductive_equivalent = 0; different = 0
            inconclusive = 0; error = 0; skipped = 0
        }
    }
    if ($summary.cases | Where-Object { $_['equivalence'] -and $_.equivalence['replay'] }) {
        $summary.replayCounts = [ordered]@{ reproduced = 0; diverged = 0; error = 0; skipped = 0 }
    }
    if ($summary.cases | Where-Object { $_['equivalence'] -and $_.equivalence['requiredCoverage'] -and $_.equivalence.requiredCoverage['replay'] }) {
        $summary.coverageReplayCounts = [ordered]@{ reproduced = 0; diverged = 0; error = 0; skipped = 0 }
    }

    $controlNames = [string[]]::new($summary.cases.Count)
    $priorControls = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    $checks = @(for ($index = 0; $index -lt $summary.cases.Count; $index++) {
        $case = $summary.cases[$index]
        $key = if ($ReuseControls -and $case.controlInputSha256) { "$($case.sourceConfig)`n$($case.controlInputSha256)" }
        $origin = 0
        if ($key -and $priorControls.TryGetValue($key, [ref]$origin)) {
            $controlNames[$index] = $controlNames[$origin]
            $case.controlReusedFrom = $summary.cases[$origin].id
            $metrics.controlReuses++
        } else {
            $controlNames[$index] = "control-$index"
            if ($key) { $priorControls.Add($key, $index) }
            $metrics.controlRuns++
            @{ id = $controlNames[$index]; config = $case.controlConfig; inputSha256 = $case.controlInputSha256 }
        }
        @{ id = "fault-$index"; config = $case.faultConfig; inputSha256 = $case.faultInputSha256 }
    })
    if (-not $Json) { Write-Host "Checking $($metrics.controlRuns) healthy snapshots and $($metrics.totalCases) fault snapshots..." }
    $calibration = Invoke-RtlEvaluationBatch $checks (Join-Path $summary.runDirectory 'calibration') 'check'
    $summary.calibrationReport = Join-Path $calibration.runDirectory 'summary.json'
    $metrics.errors = $calibration.metrics.errors
    $resultsById = @{}
    foreach ($result in $calibration.cases) { $resultsById[$result.id] = $result }
    for ($index = 0; $index -lt $summary.cases.Count; $index++) {
        $case = $summary.cases[$index]
        $case.control = $resultsById[$controlNames[$index]]
        $case.fault = $resultsById["fault-$index"]
        $controlReport = Read-RtlEvaluationReport $case.control
        $faultReport = Read-RtlEvaluationReport $case.fault
        $case.controlSnapshotMatched = Test-RtlEvaluationSnapshot $controlReport $case.inputFiles $case.controlInputSha256
        $case.faultSnapshotMatched = Test-RtlEvaluationSnapshot $faultReport $case.inputFiles $case.faultInputSha256
        if ($profiles.Count) {
            $case.controlRtlMatched = Test-RtlEvaluationSnapshot $controlReport $case.rtlFiles $case.controlRtlSha256
            $case.faultRtlMatched = Test-RtlEvaluationSnapshot $faultReport $case.rtlFiles $case.faultRtlSha256
        }
        if ($case.control.status -eq 'passed' -and $case.controlSnapshotMatched -and (!$profiles.Count -or $case.controlRtlMatched)) { $metrics.controlsPassed++ }
        $case.observedFailure = Get-RtlObservedFailure $faultReport
        if ($Mode -eq 'testbench') {
            $case.detection = Get-RtlTestbenchDetection $case $faultReport
            $summary.detectionCounts[$case.detection.outcome]++
            if ($case.Contains('equivalence')) {
                $coverage = $case.equivalence['requiredCoverage']
                if ($case.detection.outcome -ceq 'survived') {
                    $directory = Join-Path $summary.runDirectory (Join-Path 'equivalence' ("{0:D3}-{1}" -f ($index + 1), $case.id))
                    if (-not $Json) { Write-Host "Comparing RTL outputs for $($case.id)..." }
                    Invoke-RtlEquivalenceAudit $case $controlReport $faultReport $directory $TimeoutSeconds
                    $engines = if ($case.equivalence['replaySimulators']) { $case.equivalence.replaySimulators.engine -join ', ' } else { 'Icarus' }
                    if ($case.equivalence['replay'] -and $case.equivalence.outcome -ceq 'different') {
                        if (-not $Json) { Write-Host "Replaying the counterexample for $($case.id) with $engines..." }
                        Invoke-RtlEquivalenceReplay $case $directory $TimeoutSeconds
                    }
                    if ($coverage -and $coverage['replay'] -and $case.equivalence.outcome -cne 'error') {
                        if (-not $Json -and $coverage.targets.status -ccontains 'reached') { Write-Host "Replaying coverage for $($case.id) with $engines..." }
                        Invoke-RtlRequiredCoverageReplay $case $directory $TimeoutSeconds
                    }
                }
                $summary.equivalenceCounts[$case.equivalence.outcome]++
                if ($case.equivalence.outcome -ceq 'error') { $metrics.errors++ }
                if ($case.equivalence['shortestWitness'] -and $case.equivalence.shortestWitness.status -ceq 'error') { $metrics.errors++ }
                if ($case.equivalence['replay']) {
                    $summary.replayCounts[$case.equivalence.replay.status]++
                    if ($case.equivalence.replay.status -ceq 'error') { $metrics.errors++ }
                }
                if ($coverage -and $coverage['replay']) {
                    foreach ($target in $coverage.targets) {
                        $summary.coverageReplayCounts[$target.replay.status]++
                        if ($target.replay.status -ceq 'error') { $metrics.errors++ }
                    }
                }
            }
        }
        if ($case.fault.status -eq 'failed' -and $case.faultSnapshotMatched -and
            (Test-RtlExpectedFailure $case.expectedFailure $case.observedFailure)) {
            $metrics.faultsAtExpectedStage++
        }
    }
    if ($Mode -eq 'testbench') {
        if ($profiles.Count) { $summary.profileComparison = Get-RtlProfileComparison $profiles $summary.cases }
        if ($metrics.errors) { $summary.stopReason = 'tool_error' }
        elseif ($summary['replayCounts'] -and $summary.replayCounts.diverged) {
            $summary.status = 'inconclusive'; $summary.stopReason = 'replay_diverged'; $exitCode = 1
        }
        elseif ($summary['coverageReplayCounts'] -and $summary.coverageReplayCounts.diverged) {
            $summary.status = 'inconclusive'; $summary.stopReason = 'coverage_replay_diverged'; $exitCode = 1
        }
        elseif ($summary.detectionCounts.inconclusive -or ($summary['equivalenceCounts'] -and $summary.equivalenceCounts.inconclusive)) {
            $summary.status = 'inconclusive'; $exitCode = 1
        }
        else { $summary.status = 'completed'; $exitCode = 0 }
    } elseif ($metrics.errors -or $metrics.controlsPassed -ne $metrics.totalCases -or $metrics.faultsAtExpectedStage -ne $metrics.totalCases) {
        $summary.stopReason = 'calibration_failed'
        if (-not $metrics.errors) { $summary.status = 'failed'; $exitCode = 1 }
    } elseif ($Mode -eq 'check') {
        $summary.status = 'passed'
        $exitCode = 0
    } else {
        foreach ($case in $summary.cases) {
            $faultRoot = [IO.Path]::GetDirectoryName($case.faultConfig)
            if ((Get-RtlInputDigest $faultRoot $case.inputFiles) -cne $case.faultInputSha256) {
                $summary.stopReason = 'fault_input_changed'
                throw "Calibrated fault input changed before repair for case '$($case.id)'."
            }
        }
        if (-not $Json) { Write-Host "Measuring repairs on $($metrics.repairableCases) calibrated faults..." }
        $repairs = @($summary.cases | ForEach-Object { @{ id = $_.id; config = $_.faultConfig; inputSha256 = $_.faultInputSha256 } })
        $measured = Invoke-RtlEvaluationBatch $repairs (Join-Path $summary.runDirectory 'repair') 'repair'
        $summary.repairReport = Join-Path $measured.runDirectory 'summary.json'
        $metrics.errors += $measured.metrics.errors
        $metrics.modelCalls = $measured.metrics.modelCalls
        $metrics.repairRounds = $measured.metrics.repairRounds
        for ($index = 0; $index -lt $summary.cases.Count; $index++) {
            $case = $summary.cases[$index]
            $case.repair = $measured.cases[$index]
            $repairReport = Read-RtlEvaluationReport $case.repair
            $case.repairSnapshotMatched = Test-RtlEvaluationSnapshot $repairReport $case.inputFiles $case.faultInputSha256
            $case.repairBaselineMatched = Test-RtlExpectedFailure $case.expectedFailure (Get-RtlObservedFailure $repairReport)
            if (-not $case.repairSnapshotMatched -or -not $case.repairBaselineMatched -or $repairReport['applied']) { continue }
            if ($case.expectedFailure.stage -eq 'validation') {
                if ($case.repair.status -eq 'failed' -and $case.repair.stopReason -eq 'validation_failed' -and $case.repair.modelCalls -eq 0) {
                    $metrics.guardChecksPassed++
                }
            } elseif ($case.repair.status -eq 'repaired' -and $repairReport['candidateFiles'].Count -gt 0) {
                $missing = @($repairReport['candidateFiles'] | Where-Object { -not [IO.File]::Exists($_.candidatePath) })
                if (-not $missing.Count) { $metrics.repaired++ }
            }
        }
        if (-not $metrics.errors) {
            $passed = $metrics.repaired + $metrics.guardChecksPassed -eq $metrics.totalCases
            $summary.status = if ($passed) { 'passed' } else { 'failed' }
            $exitCode = if ($passed) { 0 } else { 1 }
        }
    }
}
catch {
    $summary.error = $_.Exception.Message
}
finally { Close-RtlIcarusInstalls }
$metrics.elapsedMs = $watch.ElapsedMilliseconds
$jsonReport = ConvertTo-Json -InputObject $summary -Depth 13
if ($summary.runDirectory -and [IO.Directory]::Exists($summary.runDirectory)) {
    try { [IO.File]::WriteAllText((Join-Path $summary.runDirectory 'summary.json'), $jsonReport + "`n") }
    catch {
        $summary.status = 'error'
        $summary.error = "Could not save the evaluation report. $($_.Exception.Message)"
        $exitCode = 2
        $jsonReport = ConvertTo-Json -InputObject $summary -Depth 13
    }
}
if ($Json) { Write-Output $jsonReport }
else {
    Write-Host "Evaluation $($summary.status)"
    Write-Host "Passing controls $($metrics.controlsPassed)/$($metrics.totalCases)"
    if ($ReuseControls) { Write-Host "Control runs $($metrics.controlRuns), reuses $($metrics.controlReuses)" }
    if ($Mode -eq 'testbench') {
        if ($summary['profileComparison']) {
            $matrix=$summary.profileComparison
            $names=@($matrix.profiles | ForEach-Object {$_.id})
            Write-Host "$($matrix.mutationCount) mutations, $($matrix.profileCount) testbench profiles"
            Write-Host ((@('Mutation')+$names) -join ' | ')
            foreach ($row in $matrix.rows) {
                $outcomes=@(foreach ($name in $names) { $row.outcomes[$name] })
                Write-Host ((@($row.mutationId)+$outcomes) -join ' | ')
            }
            foreach ($group in $matrix.samePublicFailures) {
                $a = $group.assertion
                Write-Host "Same public failure in $($group.profileId) at $($a.file):$($a.line) for $($group.mutationIds -join ', ')"
                foreach ($probe in $group.contrasts) {
                    Write-Host "  $($probe.profileId) | detected $($probe.publicDetected -join ', ') | survived $($probe.survived -join ', ')"
                }
            }
        }
        foreach ($case in $summary.cases) {
            if ($case['detection']) {
                $detection = $case.detection
                $location = if ($detection.file) { "$($detection.file):$($detection.line)" }
                $assertion = $detection['assertion']
                $when = if ($assertion -and $null -ne $assertion.simulationTime) {
                    if ($assertion['simulationTimeUnit']) { "$($assertion.simulationTime) $($assertion.simulationTimeUnit)" }
                    elseif ($assertion['simulationTimescale']) { "$($assertion.simulationTime) ticks at $($assertion.simulationTimescale)" }
                }
                $comparison = if ($case.Contains('equivalence')) {
                    "equivalence=$($case.equivalence.outcome)"
                    if ($case.equivalence['induction']) { "induction=$($case.equivalence.induction.outcome)" }
                    if ($case.equivalence['outputGuards']) {
                        $guards = $case.equivalence.outputGuards
                        $pairs = @(foreach ($port in $guards.Keys) { "$port=$($guards[$port])" })
                        "outputGuards[$($pairs -join ', ')]"
                    }
                    if ($case.equivalence['inputHolds']) {
                        $channels = $case.equivalence.inputHolds | ForEach-Object { "$($_.valid)/$($_.ready)" }
                        "inputHolds[$($channels -join ', ')]"
                    }
                    if ($case.equivalence['shortestWitness']) {
                        $shortest = $case.equivalence.shortestWitness
                        "shortestWitness=$($shortest.status)"
                        if ($shortest.step) { "earliestStep=$($shortest.step)" }
                        $shortest.diagnostic
                    }
                    if ($case.equivalence['replay']) {
                        "replay=$($case.equivalence.replay.status)"
                        $case.equivalence.replay.diagnostic
                    }
                    $case.equivalence.reason
                    $case.equivalence.diagnostic
                }
                $details = (@($case.id, $detection.outcome, $detection.regression, $detection.validation,
                        $location, $when, $detection.reason) + $comparison) | Where-Object { $_ }
                Write-Host ($details -join '  ')
            }
        }
    } else { Write-Host "Calibrated faults $($metrics.faultsAtExpectedStage)/$($metrics.totalCases)" }
    if ($summary.repairReport) {
        Write-Host "Verified repairs $($metrics.repaired)/$($metrics.repairableCases)"
        Write-Host "Independent guards passed $($metrics.guardChecksPassed)"
    } elseif ($Mode -eq 'repair') {
        Write-Host 'Repair measurement was skipped.'
    }
    if ($summary.error) { [Console]::Error.WriteLine($summary.error) }
    if ($summary.runDirectory) { Write-Host "Reports: $($summary.runDirectory)" }
}
exit $exitCode
