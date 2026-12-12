#requires -Version 7.2
param([string]$EvidenceDir,[string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/EvaluationProfiles.ps1')
$examples = Join-Path $kit 'examples/evaluation'
$manifest = Join-Path $examples 'axis-length-diagnosis.json'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('length-diagnosis-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Measure-Probes([string]$Path,[string]$Name) {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $Path -Mode testbench -ReuseControls -Parallelism 2 -TimeoutSeconds 120 -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $result.status -cne 'completed' -or $result.metrics.modelCalls -or
        $result.metrics.controlRuns -ne 4 -or $result.metrics.controlReuses -ne 12 -or $result.metrics.controlsPassed -ne 16) {
        throw "Unexpected profile calibration for $Name. $($result.error) $($result.runDirectory)"
    }
    return $result
}
$limit = 'overflows-exactly-at-limit'
$blocked = 'counts-a-blocked-source-beat'
$both = 'blocked-and-limit'
$guard = 'truncates-lane-count-before-sum'
function Confirm-Probes($Run,[string]$Unit) {
    $scale = switch ($Unit) { 'ps' { 1000 } 'ns' { 1 } default { throw "Unexpected assertion unit $Unit." } }
    $groups = $Run.profileComparison['samePublicFailures']
    if (!$groups -or $groups.Count -ne 3 -or ($groups.profileId -join ',') -cne 'original,limit,blocked' -or
        ($groups.assertion.simulationTimeUnit -join ',') -cne "$Unit,$Unit,$Unit" -or
        ($groups[0].mutationIds -join ',') -cne "$limit,$blocked,$both" -or $groups[0].assertion.simulationTime -ne 95*$Scale -or
        $groups[0].regression -cne 'combined' -or $groups[0].assertion.file -cne 'axis_frame_length_tb.sv' -or
        $groups[0].message -cnotlike '*expected length=15 overflow=0 actual length=15 overflow=1*' -or
        $groups[0].contrasts.Count -ne 2 -or $groups[1].contrasts.Count -ne 1 -or $groups[2].contrasts.Count -ne 1) {
        throw "The public assertion groups differ. $($Run.runDirectory)"
    }
    $first,$second = $groups[0].contrasts
    if ($first.profileId -cne 'limit' -or $second.profileId -cne 'blocked' -or
        ($first.publicDetected -join ',') -cne "$limit,$both" -or ($first.survived -join ',') -cne $blocked -or
        ($second.publicDetected -join ',') -cne "$blocked,$both" -or ($second.survived -join ',') -cne $limit -or
        $groups[1].assertion.simulationTime -ne 55*$Scale -or $groups[2].assertion.simulationTime -ne 55*$Scale -or
        $groups[1].contrasts[0].profileId -cne 'blocked' -or $groups[2].contrasts[0].profileId -cne 'limit' -or
        $groups[2].message -cnotlike '*expected length=3 overflow=0 actual length=6 overflow=0*') {
        throw 'The two public probes must distinguish the individual defects and their combination.'
    }
    $protected = $Run.cases | Where-Object mutationId -CEQ $guard
    if (($protected.detection.outcome -join ',') -cne 'survived,survived,survived,validation_only' -or
        $protected[-1].detection.validation -cne 'two-bit-saturation' -or
        ($groups | ConvertTo-Json -Depth 8) -match 'two-bit-saturation|Result 15|private|scoreboard_tb') {
        throw 'A private validation failure entered the public comparison.'
    }
}
$matrix = Measure-Probes $manifest 'icarus'
Confirm-Probes $matrix 'ps'
Write-Host 'PASS Distinguishes three causes of the same 95 ns failure with two 55 ns probes'
$definition = Read-Data $manifest
$profiles = $definition.testbenchProfiles
function Compare-Pair([scriptblock]$Change) {
    $subset = $matrix.cases[0..7] | ConvertTo-Json -Depth 20 | ConvertFrom-Json -AsHashtable
    & $Change $subset
    (Get-RtlProfileComparison $profiles $subset).samePublicFailures
}
foreach ($change in @(
    { param($p) $p[4].observedFailure.message = $p[4].observedFailure.message.ToUpperInvariant() },
    { param($p) $p[4].observedFailure.assertion.scope += '.other' },
    { param($p) $p[4].observedFailure.assertion.id = 'other' },
    { param($p) $p[4].observedFailure.assertion.line++ },
    { param($p) $p[4].observedFailure.assertion.simulationTime++ },
    { param($p) $p[4].observedFailure.assertion.simulationTimescale = '10ps' },
    { param($p) $p[4].observedFailure.assertion.Remove('simulationTime') },
    { param($p) $p[4].controlInputSha256 = '0' * 64 },
    { param($p) $p[4].sourceConfig += '.other' },
    { param($p) $p[4].faultRtlSha256 = $p[0].faultRtlSha256 },
    { param($p) $p[4].detection.outcome = 'inconclusive' }
)) {
    if (Compare-Pair $change) { throw "Unrelated or incomplete public failures were grouped. $change" }
}
Write-Host 'PASS Keeps distinct source snapshots, fault identities, exact messages, locations, ticks and timebases separate'
$group = Compare-Pair {
    param($p)
    $p[5].detection.outcome = 'inconclusive'
    $p[2].detection.outcome = 'validation_only'
}
if ($group.contrasts.Count -ne 0 -or $group.mutationIds.Count -ne 2) {throw 'Inconclusive or private results must not distinguish public failures.'}
Write-Host 'PASS Excludes inconclusive and validation-only cells from public contrasts'
$zero = Compare-Pair {
    param($p)
    foreach ($cell in $p[0],$p[4]) { $cell.observedFailure.assertion.simulationTime = 0 }
}
if ($zero.assertion.simulationTime -ne 0 -or $zero.contrasts.Count -ne 2) {throw 'A time-zero assertion was lost.'}
Write-Host 'PASS Preserves measured time zero and profile order'

if ($ModelSimBin) {
    $source = Join-Path $root 'axis-frame-length'
    Copy-Item -LiteralPath (Join-Path $examples 'axis-frame-length') -Destination $source -Recurse
    $config = Join-Path $source 'discriminate.json'
    $settings = Read-Data $config
    $settings.simulator = @{engine='modelsim';binDirectory=(Resolve-Path -LiteralPath $ModelSimBin).Path}
    [IO.File]::WriteAllText($config,($settings | ConvertTo-Json -Depth 20))
    $native = Join-Path $root 'axis-length-diagnosis.json'
    Copy-Item -LiteralPath $manifest -Destination $native
    $model = Measure-Probes $native 'modelsim'
    Confirm-Probes $model 'ns'
    if (($matrix.cases.detection.outcome -join ',') -cne ($model.cases.detection.outcome -join ',') -or
        ($matrix.cases.faultRtlSha256 -join ',') -cne ($model.cases.faultRtlSha256 -join ',')) {
        throw 'Simulator results or injected RTL differ.'
    }
    Write-Host 'PASS Matches all 16 outcomes with ModelSim on the same RTL'
}
Write-Host "Evidence $root"
