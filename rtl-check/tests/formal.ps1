#requires -Version 7.2

param([string]$Yosys)

$ErrorActionPreference = 'Stop'
$toolkit = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolkit 'lib/Check.ps1')
if (-not $Yosys) {
    try { $Yosys = Find-RtlYosys '' }
    catch {
        Write-Host 'SKIP Yosys formal tests. Provide -Yosys or add a supported Yosys to PATH.'
        exit 0
    }
}
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
$root = [IO.Directory]::CreateDirectory((Join-Path $tempRoot "rtl-formal-tests-$([guid]::NewGuid().ToString('N'))")).FullName
$cli = Join-Path $toolkit 'rtl-check.ps1'
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$fixture = Join-Path $toolkit 'examples/evaluation/elastic'
$project = Join-Path $root 'elastic'
Copy-Item -LiteralPath $fixture -Destination $project -Recurse
$config = Join-Path $project 'bounded.json'
$settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
$settings.formal.executable = $Yosys
$harness = Join-Path $project 'elastic_formal.sv'
$harnessSource = [IO.File]::ReadAllText($harness)
$out = Join-Path $root 'runs'

function Invoke-FormalGate([int]$ExpectedExit) {
    [IO.File]::WriteAllText($config, ($settings | ConvertTo-Json -Depth 10))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $cli check -Config $config -OutDir $out -TimeoutSeconds 45 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "Expected formal exit $ExpectedExit, got $code. $($report.error)" }
    return $report
}

try {
    $good = Invoke-FormalGate 0
    $proof = $good.initial.formal
    if ($good.initial.stage -cne 'formal' -or $good.validation.status -cne 'passed' -or
        $proof.depth -ne 6 -or -not $proof.assumptionsFeasible -or $proof.assumptionCount -ne 2 -or
        $proof.properties.Count -ne 3 -or $proof.reachedCount -ne 3 -or $proof.counterexamplePath) {
        throw 'Expected a bounded proof, feasible assumptions, and a reachable enable for every assertion.'
    }
    Write-Host 'PASS Checks the original self-tests, formal properties, and independent validation'

    $manifest = Join-Path $root 'formal.json'
    Copy-Item -LiteralPath (Join-Path $toolkit 'examples/evaluation/formal.json') -Destination $manifest
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $evaluate -Manifest $manifest -Mode check -ReuseControls -Parallelism 2 -OutDir $out -Json
    $code = $LASTEXITCODE
    $cases = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $cases.metrics.faultsAtExpectedStage -ne 2 -or $cases.metrics.modelCalls -ne 0) {
        throw "Expected both mutants to pass RTL simulation and fail specific formal properties. $($cases.error)"
    }
    $expected = @{ 'clips-all-ones-payload' = 'accepted_word'; 'drops-last-on-all-ones-stall' = 'stalled_word' }
    foreach ($case in $cases.cases) {
        $report = Get-Content -LiteralPath $case.fault.reportPath -Raw | ConvertFrom-Json -AsHashtable
        $failure = $report.initial.formal
        if ($report.initial.simulate.exitCode -ne 0 -or $report.initial.regressionsPassed -ne 2 -or $report.validation -or
            $failure.violations[0].id -cne $expected[$case.id] -or $failure.violations[0].file -cne 'elastic_formal.sv' -or
            -not [IO.File]::Exists($failure.counterexamplePath) -or -not [IO.File]::Exists($failure.stepsPath)) {
            throw "Missing simulation or formal witness evidence for $($case.id)."
        }
    }
    Write-Host 'PASS Finds different rare payload failures with real counterexamples and source locations'

    $settings.formal.depth = 2
    $shallow = Invoke-FormalGate 2
    if ($shallow.initial.formal.reason -cne 'assertion_not_reached' -or
        $shallow.initial.formal.reachedCount -ge $shallow.initial.formal.properties.Count -or $shallow.validation) {
        throw 'A bound that never enables some assertions must not produce a passing verdict.'
    }
    Write-Host 'PASS Rejects an otherwise successful but unexercised bounded proof'
    $settings.formal.depth = 6

    [IO.File]::WriteAllText($harness, $harnessSource.Replace('assume (!rst_n);', 'assume (!rst_n && rst_n);'))
    $contradiction = Invoke-FormalGate 2
    if ($contradiction.initial.formal.reason -cne 'inconsistent_assumptions' -or
        $contradiction.initial.formal.assumptionsFeasible -ne $false) {
        throw 'Contradictory assumptions must prevent bounded acceptance.'
    }
    Write-Host 'PASS Requires a feasible sequence under the declared assumptions'

    [IO.File]::WriteAllText($harness, $harnessSource.Replace('posedge clk', 'negedge clk'))
    $oppositeEdges = Invoke-FormalGate 2
    if ($oppositeEdges.initial.formal.reason -cne 'unsupported_clock') {
        throw 'Opposite-edge state must be rejected before simultaneous-step SAT checking.'
    }
    Write-Host 'PASS Rejects incompatible clock semantics before proof'

    [IO.File]::WriteAllText($harness, $harnessSource.Replace('assert (', 'assume ('))
    $none = Invoke-FormalGate 2
    if ($none.initial.formal.reason -cne 'no_assertions') { throw 'A model without assertions must not pass.' }
    Write-Host 'PASS Requires actual elaborated assertions'
    [IO.File]::WriteAllText($harness, $harnessSource)

    $raw = & ([Environment]::ProcessPath) -NoProfile -File $evaluate -Manifest $manifest -Mode testbench -CaseId 'clips-all-ones-payload' -OutDir $out -Json
    $code = $LASTEXITCODE
    $audit = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $audit.detectionCounts.formal_rejected -ne 1 -or $audit.cases[0].detection.suite -cne 'formal') {
        throw 'Testbench measurement must attribute a formal-only detection to the formal stage.'
    }
    Write-Host 'PASS Attributes a formal-only detection separately in the testbench audit'

    $settings.formal.sources = @('formal sources/elastic properties.sv')
    $settings.includeDirs = @('proof_includes')
    $settings.supportFiles = @('proof_includes/proof_values.svh')
    $null = [IO.Directory]::CreateDirectory((Join-Path $project 'formal sources'))
    $null = [IO.Directory]::CreateDirectory((Join-Path $project 'proof_includes'))
    $withInclude = '`include "proof_values.svh"' + [Environment]::NewLine +
        $harnessSource.Replace('assert (!out_valid);', 'assert (out_valid == `RESET_VALID);')
    [IO.File]::WriteAllText((Join-Path $project $settings.formal.sources[0]), $withInclude)
    [IO.File]::WriteAllText((Join-Path $project $settings.supportFiles[0]), '`define RESET_VALID 0')
    $spaced = Invoke-FormalGate 0
    if ($spaced.initial.formal.properties.Count -ne 3 -or $spaced.initial.formal.reachedCount -ne 3) {
        throw 'Expected Yosys to read the quoted formal filename and the declared include directory.'
    }
    Write-Host 'PASS Preserves the header search path and space-containing formal source paths'

    $null = [IO.Directory]::CreateDirectory((Join-Path $project 'proof includes'))
    $settings.includeDirs = @('proof includes')
    $badInclude = Invoke-FormalGate 2
    if ($badInclude.initial -or $badInclude.error -notmatch 'unquoted include directory') {
        throw 'Unsupported Yosys include arguments must be diagnosed before verification.'
    }
    Write-Host 'PASS Diagnoses include paths that Yosys cannot pass through its script parser'
}
finally {
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempRoot -and [IO.Path]::GetFileName($resolved) -match '^rtl-formal-tests-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
Write-Host '9 formal tests passed.'
