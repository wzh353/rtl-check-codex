#requires -Version 7.2
[CmdletBinding()]
param([string]$Yosys)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$timer = [Diagnostics.Stopwatch]::StartNew()
$repo = Split-Path -Parent $PSScriptRoot
$kit = Join-Path $repo 'rtl-check'
. (Join-Path $kit 'lib/Environment.ps1')
Initialize-RtlToolPath
if (!$Yosys) {
    $Yosys = if (Get-Command yosys -CommandType Application -ErrorAction SilentlyContinue) { 'yosys' } else { 'yowasp-yosys' }
}
$examples = Join-Path $kit 'examples/evaluation'
function Resolve-FastTool([string]$Name) {
    $path = (Get-Command -Name $Name -CommandType Application | Select-Object -First 1).Source
    Write-Host "Using $path"
    return $path
}
$null = Resolve-FastTool 'iverilog'
$null = Resolve-FastTool 'vvp'
$yosysPath = Resolve-FastTool $Yosys
$out = [IO.Directory]::CreateDirectory((Join-Path $repo ('tmp/fast-' + [guid]::NewGuid().ToString('N')))).FullName
Write-Host "Results in $out"

function Invoke-FastEvaluation([string]$Manifest, [string]$Mode, [int]$Cases, [int]$Controls) {
    $raw = & ([Environment]::ProcessPath) -NoProfile -File "$kit/rtl-evaluate.ps1" -Manifest $Manifest -Mode $Mode -ReuseControls -Parallelism 2 -OutDir $out -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -Depth 100 -AsHashtable
    $m = $report.metrics
    if ($code -ne 0 -or $m.totalCases -ne $Cases -or $m.controlRuns -ne $Controls -or
        $m.controlsPassed -ne $Cases -or $m.errors -ne 0 -or $m.modelCalls -ne 0) {
        $report.cases | Select-Object id, control, fault, equivalence | ConvertTo-Json -Depth 6 | Out-Host
        throw "Unexpected $Mode result (exit $code, status $($report.status)). $($report.error)"
    }
    return $report
}

$portable = Invoke-FastEvaluation "$examples/portable.json" check 4 2
if ($portable.status -cne 'passed' -or $portable.metrics.faultsAtExpectedStage -ne 4) {
    throw 'Expected all four portable mutations to fail at their specified stages.'
}
foreach ($case in $portable.cases) {
    Write-Host "PASS $($case.id) detected at $($case.expectedFailure.stage)"
}

# Supply a native executable to the existing add-carry recipes without modifying the checkout.
Copy-Item -LiteralPath "$examples/add-carry" -Destination "$out/add-carry" -Recurse
$recipes = Get-Content -LiteralPath "$examples/equivalence.json" -Raw | ConvertFrom-Json -AsHashtable
foreach ($recipe in $recipes.cases) { $recipe.equivalence.executable = $yosysPath }
$manifest = Join-Path $out 'equivalence.json'
$recipes | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $manifest -Encoding utf8
$audit = Invoke-FastEvaluation $manifest testbench 2 1
$same, $different = $audit.cases
if ($audit.status -cne 'completed' -or $audit.detectionCounts.survived -ne 2 -or
    $same.id -cne 'swapped-addends' -or $same.equivalence.outcome -cne 'equivalent' -or
    $different.id -cne 'missed-first-carry' -or $different.equivalence.outcome -cne 'different') {
    throw 'Expected Yosys to prove swapped addends equivalent and distinguish the missed carry.'
}
$proof = $different.equivalence
$vector = $proof.vector
if (![IO.File]::Exists($proof.witnessPath) -or ![IO.File]::Exists($proof.counterexamplePath) -or
    ([Convert]::ToInt32($vector.inputs.left, 2) + [Convert]::ToInt32($vector.inputs.right, 2)) -ne 16 -or
    $vector.controlOutputs.carry -cne '1' -or $vector.faultOutputs.carry -cne '0') {
    throw 'Missing or invalid Yosys counterexample for the first carry.'
}
Write-Host 'PASS Yosys proved swapped addends equivalent'
Write-Host 'PASS Yosys produced a missed-carry witness with sum 16'

& ([Environment]::ProcessPath) -NoProfile -File "$kit/tests/waveform-acceptance.ps1" | Tee-Object -Variable log | Out-Host
$code = $LASTEXITCODE
$expected = if ($IsWindows) { 13 } else { 12 }
$passed = @($log -cmatch '^PASS ').Count
if ($code -ne 0 -or $passed -ne $expected -or $log -match '^SKIP\b') {
    throw "Waveform acceptance failed (exit $code, passed $passed/$expected)."
}
Write-Host "Fast regression passed. 3 healthy runs, 4 calibrated faults, 2 Yosys comparisons, $passed waveform checks, 0 skipped. Elapsed $([int]$timer.Elapsed.TotalSeconds)s."
