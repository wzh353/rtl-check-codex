#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (-not $PdsShell) {
    $PdsShell = (Get-Command pds_shell -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $PdsShell -or -not $ModelSimBin) { Write-Host 'SKIP Pango bus timing requires PDS and ModelSim.'; exit 0 }

function Read-Run([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pds-output-skew-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$priorPath = $env:PATH
try {
    $env:PATH = ((Split-Path -Parent $PdsShell), $ModelSimBin, $priorPath) -join [IO.Path]::PathSeparator
    $manifest = Join-Path $kit 'examples/evaluation/pango-output-skew.json'
    $source = Join-Path $kit 'examples/evaluation/pango-led-bus'
    $settings = Read-Run (Join-Path $source 'rtlcheck.json')
    $group = $settings.synthesis.timing.outputBusSkew[0]
    $clocks = (Read-RtlTimingLimits $settings.synthesis.timing).clocks
    $wildcard = $group.Clone()
    $wildcard.ports = @('led[0]', 'led[*]')
    $duplicate = $group.Clone()
    $duplicate.ports = @('led[0]', 'led[0]')
    $wrongClock = $group.Clone()
    $wrongClock.clock = 'BOARD_CLK'
    $unspecifiedEdge = $group.Clone()
    $unspecifiedEdge.Remove('clockEdge')
    foreach ($invalid in @($wildcard, $duplicate, $wrongClock, $unspecifiedEdge)) {
        $message = try { $null = Read-RtlPangoOutputBusSkewLimits @($invalid) $clocks } catch { $_.Exception.Message }
        if ($message -notmatch 'synthesis.timing.outputBusSkew') { throw 'Invalid output bus scope was accepted.' }
    }
    Write-Host 'PASS Requires distinct literal port names and a declared clock with an explicit edge'

    $evalArgs = @('-Manifest', $manifest, '-Mode', 'check', '-Parallelism', 2, '-OutDir', (Join-Path $root 'calibration'), '-TimeoutSeconds', 85, '-Json')
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @evalArgs
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.metrics.controlsPassed -ne 1 -or $run.metrics.faultsAtExpectedStage -ne 1) {
        throw "Calibration failed. $($run.error) $($run.runDirectory)"
    }
    $case = $run.cases[0]
    $control = Read-Run $case.control.reportPath
    $fault = Read-Run $case.fault.reportPath
    $timing = $control.initial.timing
    $skew = $timing.outputBusSkew
    $rejected = $fault.initial.timing.outputBusSkew
    if (-not $case.controlSnapshotMatched -or -not $case.faultSnapshotMatched -or $skew.status -cne 'passed' -or
        $skew.checks.Count -ne 2 -or $control.initial.netlist.sdf.status -cne 'applied' -or
        $control.validation.status -cne 'passed' -or $fault.initial.simulate.exitCode -ne 0 -or
        $fault.initial.timing.clockToOutput.status -cne 'passed' -or $rejected.reason -cne 'output_bus_skew_violation' -or
        $rejected.violations.Count -ne 1 -or $rejected.violations[0].corner -cne 'slow' -or $fault.validation -or $fault.initial.netlist) {
        throw 'Expected the encoded bus to fail skew after public simulation and per-port delay checks.'
    }
    Write-Host 'PASS Native routing accepts the direct bus and rejects the encoded bus despite passing each port delay'

    $lines = [IO.File]::ReadAllLines($timing.reportPath)
    foreach ($check in $skew.checks) {
        if ($check.lanes.Count -ne 3 -or $check.earliest.port -ceq $check.latest.port -or $check.clockEdge -cne 'rising' -or
            -not $lines[$check.earliest.line - 1].Contains($check.earliest.port) -or
            -not $lines[$check.latest.line - 1].Contains($check.latest.port)) { throw 'Missing measured lane or endpoint provenance.' }
    }
    if ($skew.reportSha256 -cne (Get-FileHash -LiteralPath $timing.reportPath).Hash) { throw 'The native timing digest does not match.' }
    Write-Host 'PASS Retains the complete lane scope, both corners, and two native endpoint rows'

    $native = Read-RtlPangoClockToOutputReport $timing.reportPath
    $limit = $group.Clone()
    $largest = ($skew.checks | Sort-Object { $_.actualNs } -Descending | Select-Object -First 1).actualNs
    $limit.maxSkewNs = $largest
    $equal = Get-RtlPangoOutputBusSkewEvidence $timing.reportPath @($limit) $native
    $limit.maxSkewNs = $largest - 0.001
    $tight = Get-RtlPangoOutputBusSkewEvidence $timing.reportPath @($limit) $native
    if ($equal.status -cne 'passed' -or $tight.status -cne 'failed') { throw 'An equal limit or a 1 ps violation was evaluated incorrectly.' }
    Write-Host 'PASS Preserves equality and detects a one-picosecond excess'

    $modified = Join-Path $root 'synthetic-same-port-extremes.rtr'
    $slow = $skew.checks | Where-Object corner -CEQ 'slow'
    $lanes = @($slow.lanes | Sort-Object { $_.maxNs } -Descending)
    $minIndex = $lanes[0].minLine - 1
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $token = ([double]$lanes[0].minNs).ToString('0.000', $culture) + ' (r)'
    $replacement = '1.000 (r)'.PadRight($token.Length)
    $offset = $lines[$minIndex].LastIndexOf($token, [StringComparison]::Ordinal)
    if ($offset -lt 0) { throw 'Could not locate the minimum for the synthetic range.' }
    $lines[$minIndex] = $lines[$minIndex].Remove($offset, $token.Length).Insert($offset, $replacement)
    [IO.File]::WriteAllLines($modified, $lines)
    $distinct = Get-RtlPangoOutputBusSkewEvidence $modified @($group) (Read-RtlPangoClockToOutputReport $modified)
    $sameExtreme = $distinct.checks | Where-Object corner -CEQ 'slow'
    if ($sameExtreme.latest.port -cne $lanes[1].port -or $sameExtreme.earliest.port -cne $lanes[0].port -or
        [Math]::Abs($sameExtreme.actualNs - ($lanes[1].maxNs - 1)) -gt 0.00001) { throw 'A single pin was used for both extrema.' }
    Write-Host 'PASS Uses distinct ports when one lane has both overall extrema'

    $lines[$minIndex] = $lines[$minIndex].Remove($offset, $replacement.Length).Insert($offset, $replacement.Replace('(r)', '(f)'))
    $differentEdge = Join-Path $root 'synthetic-mixed-edges.rtr'
    [IO.File]::WriteAllLines($differentEdge, $lines)
    $edgeScope = Get-RtlPangoOutputBusSkewEvidence $differentEdge @($group) (Read-RtlPangoClockToOutputReport $differentEdge)
    if ($edgeScope.reason -cne 'output_bus_skew_unmeasured' -or $edgeScope.checks.Count -ne 1 -or
        $edgeScope.checks[0].corner -cne 'fast' -or $edgeScope.missing.Count -ne 1 -or $edgeScope.missing[0].minRows -ne 0) {
        throw 'Opposite launch edges were combined into a skew result.'
    }
    Write-Host 'PASS Keeps the measured corner and refuses a missing bound on the selected clock edge'

    $only = Join-Path $root 'skew-only'
    Copy-Item -LiteralPath $source -Destination $only -Recurse
    $config = Join-Path $only 'rtlcheck.json'
    $settings.synthesis.timing.Remove('clockToOutput')
    $group.ports[2] = 'LED[2]'
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 10))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root 'missing') -TimeoutSeconds 85 -Json
    $code = $LASTEXITCODE
    $missing = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $missingTiming = $missing.initial.timing
    if ($code -ne 2 -or $missingTiming.reason -cne 'output_bus_skew_unmeasured' -or $missingTiming.Contains('clockToOutput') -or
        $missingTiming.outputBusSkew.missing.Count -ne 2 -or $missing.validation -or $missing.initial.netlist) {
        throw "A skew-only build accepted an unmeasured lane. $($missing.error) $($missing.runDirectory)"
    }
    Write-Host 'PASS Requests native arrivals with skew alone and stops on a missing literal output'

    if ($EvidenceDir) {
        $receipt = [ordered]@{ control=$case.control.reportPath; fault=$case.fault.reportPath
            unmeasured=(Join-Path $missing.runDirectory 'summary.json'); nativeReport=$timing.reportPath
            checks=$skew.checks; failed=$rejected.violations }
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt -Depth 10))
        Write-Host "Evidence in $root"
    }
} finally {
    $env:PATH = $priorPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Apds-output-skew-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
