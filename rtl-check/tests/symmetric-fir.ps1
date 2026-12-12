#requires -Version 7.2
param([string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
$kit = Split-Path -Parent $PSScriptRoot
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'symmetric-fir'
$manifest = Join-Path $examples 'symmetric-fir.json'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('symmetric-fir-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Invoke-FirCheck([string]$Name) {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config (Join-Path $fixture "$Name.json") -OutDir (Join-Path $root $Name) -TimeoutSeconds 240 -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or $run.initial.engine -cne 'icarus' -or $run.attempts.Count) {
        throw "Unexpected FIR run for $Name. $($run.error) $($run.runDirectory)"
    }
    return $run
}

function Confirm-FirScoreboard($Check, [int]$Width, [string]$Counters) {
    $summary = @(Select-String -LiteralPath $Check.simulate.stdout -Pattern '^FIR_REF ' | ForEach-Object Line)
    if ($Check.status -cne 'passed' -or $Check.compile.arguments -cnotcontains "-Pfir_reference_tb.WIDTH=$Width" -or
        $summary.Count -ne 1 -or $summary[0] -cne "FIR_REF width=$Width $Counters") {
        throw "FIR coverage differed for width $Width. $($Check.simulate.stdout)"
    }
}

$run = Invoke-FirCheck 'rtlcheck'
if ($run.initial.regressionsPassed -ne 4 -or $run.validation.status -cne 'passed' -or $run.validation.passedCount -ne 3) {
    throw "Missing a public regression or independent FIR scoreboard. $($run.runDirectory)"
}
$coverage = @(
    @{width=4; seed=3167; counters='windows=0 accepted=1460 retired=1454 discarded=6 stalls=475 gaps=215 clip=1/5 half=42/40'},
    @{width=8; seed=137; counters='windows=0 accepted=1437 retired=1431 discarded=6 stalls=500 gaps=220 clip=3/2 half=49/24'},
    @{width=12; seed=9511; counters='windows=0 accepted=1468 retired=1462 discarded=6 stalls=471 gaps=209 clip=3/4 half=37/33'}
)
foreach ($entry in $coverage) {
    $result = $run.validation.cases | Where-Object id -CEQ "width-$($entry.width)"
    if (!$result -or $result.check.simulate.arguments -cnotcontains "+FIR_SEED=$($entry.seed)") {
        throw "Missing width or seed. $($entry.width) $($entry.seed)"
    }
    Confirm-FirScoreboard $result.check $entry.width $entry.counters
}
Write-Host 'PASS Reproduces seeded 4-, 8- and 12-bit convolution checks with signed ties, clipping, stalls and reset'

$all = Invoke-FirCheck 'exhaustive'
if ($all.initial.compile.arguments -cnotcontains '-Pfir_reference_tb.EXHAUST=1') { throw 'Missing exhaustive parameter.' }
Confirm-FirScoreboard $all.initial 4 'windows=1048576 accepted=1048580 retired=1048580 discarded=0 stalls=0 gaps=3 clip=1612/1382 half=29492/36044'
Write-Host 'PASS Visits all 1,048,576 four-bit five-sample windows exactly once and drains every answer'

$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -ReuseControls -Parallelism 3 -TimeoutSeconds 120 -OutDir (Join-Path $root 'matrix') -Json
$code = $LASTEXITCODE
$audit = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
$metrics = $audit.metrics
$matrix = $audit.profileComparison
$profiles = @('impulse','full-scale','ties','elastic','independent')
if ($code -ne 0 -or $audit.status -cne 'completed' -or $metrics.controlsPassed -ne 40 -or
    $metrics.controlRuns -ne 5 -or $metrics.controlReuses -ne 35 -or $metrics.modelCalls -or $metrics.errors -or
    $matrix.mutationCount -ne 8 -or $matrix.cellCount -ne 40 -or $metrics.faultsAtExpectedStage -ne 8 -or
    ($matrix.profiles.id -join ',') -cne ($profiles -join ',') -or
    @($audit.cases.controlRtlSha256 | Select-Object -Unique).Count -ne 1 -or
    @($audit.cases.faultRtlSha256 | Select-Object -Unique).Count -ne 8) {
    throw "Unexpected FIR profile comparison. $($audit.error) $($audit.runDirectory)"
}
foreach ($cell in $audit.cases) {
    if (!$cell.controlSnapshotMatched -or !$cell.faultSnapshotMatched -or !$cell.controlRtlMatched -or !$cell.faultRtlMatched) {
        throw "Mismatched calibration snapshot for $($cell.id)."
    }
}
Write-Host 'PASS Calibrates eight distinct faulty RTL snapshots against the same healthy RTL in 40 profile cells'

# First failing assertion in ns by profile. A zero means the defect survived the whole profile.
$firstFailureNs = [ordered]@{
    'center-off-by-one'  = @(65,65,65,85,84)
    'narrow-pair'        = @(0,85,0,0,104)
    'late-clip'          = @(0,85,0,0,104)
    'tie-to-positive'    = @(0,0,145,0,34)
    'shift-on-stall'     = @(0,0,0,75,464)
    'insert-idle-sample' = @(0,0,0,105,214)
    'pair-and-rounding'  = @(0,85,145,0,34)
    'fixed-accumulator'  = @(0,0,0,0,74)
}
$publicLine = (Select-String -LiteralPath (Join-Path $fixture 'fir_tb.sv') -SimpleMatch -Pattern '$fatal(1,"FIR output ').LineNumber
$privateLine = (Select-String -LiteralPath (Join-Path $fixture 'fir_reference_tb.sv') -SimpleMatch -Pattern '$fatal(1,"Reference FIR width=').LineNumber
foreach ($id in $firstFailureNs.Keys) {
    $cells = @($audit.cases | Where-Object mutationId -CEQ $id)
    if (($cells.profileId -join ',') -cne ($profiles -join ',') -or @($cells.faultRtlSha256 | Select-Object -Unique).Count -ne 1) {
        throw "Profile ordering or RTL mismatch for $id."
    }
    for ($i=0; $i -lt $profiles.Count; $i++) {
        $d = $cells[$i].detection
        $ns = $firstFailureNs[$id][$i]
        if (!$ns) {
            if ($d.outcome -cne 'survived') { throw "Unexpected detection in $($cells[$i].id)." }
            continue
        }
        $a = $d.assertion
        if ($d.stage -cne 'simulate' -or $a.simulationTimeUnit -cne 'ps' -or $a.simulationTime -ne 1000*$ns) {
            throw "Unexpected assertion time in $($cells[$i].id)."
        }
        if ($profiles[$i] -ceq 'independent') {
            $suite = if ($id -ceq 'fixed-accumulator') { 'width-12' } else { 'width-4' }
            if ($d.outcome -cne 'validation_only' -or $d.validation -cne $suite -or
                $a.file -cne 'fir_reference_tb.sv' -or $a.line -ne $privateLine -or $a.scope -cne 'fir_reference_tb.tick') {
                throw "Wrong independent failure site for $id."
            }
        } elseif ($d.outcome -cne 'public_detected' -or $d.regression -cne $profiles[$i] -or
            $a.file -cne 'fir_tb.sv' -or $a.line -ne $publicLine -or $a.scope -cne 'fir_tb.step') {
            throw "Wrong public failure site in $($cells[$i].id)."
        }
    }
}
Write-Host 'PASS Locates every detected defect at the measured assertion, including the independent 12-bit failure at 74 ns'

$groups = $matrix.samePublicFailures
if ($groups.Count -ne 2 -or ($groups.profileId -join ',') -cne 'full-scale,ties' -or
    $groups[0].message -cne 'FIR output stream expected=127 actual=95' -or
    $groups[1].message -cne 'FIR output stream expected=-2 actual=-1') { throw 'Unexpected public failure groups.' }
foreach ($group in $groups) {
    $single,$contrast = if ($group.profileId -ceq 'full-scale') { 'narrow-pair','ties' } else { 'tie-to-positive','full-scale' }
    if (($group.mutationIds -join ',') -cne "$single,pair-and-rounding" -or $group.contrasts.Count -ne 1 -or
        $group.contrasts[0].profileId -cne $contrast -or ($group.contrasts[0].publicDetected -join ',') -cne 'pair-and-rounding' -or
        ($group.contrasts[0].survived -join ',') -cne $single) { throw "Unexpected contrast for $single." }
}
Write-Host 'PASS Separates narrow pre-addition and incorrect rounding from their combined defect using complementary public tests'
Write-Host "Evidence $root"
