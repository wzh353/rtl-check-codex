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
if (-not $PdsShell -or -not $ModelSimBin) { Write-Host 'SKIP Pango DDR requires PDS and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$ExpectedCode) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 12))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 85 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedCode) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pds-ddr-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$priorPath = $env:PATH
try {
    $env:PATH = ((Split-Path -Parent $PdsShell), $ModelSimBin, $priorPath) -join [IO.Path]::PathSeparator
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/pango-ddr') -Destination $project -Recurse
    $config = Join-Path $project 'rtlcheck.json'
    $settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
    $netlistSettings = $settings.synthesis.netlistSimulation
    $invalid = @(
        @{ timingAnnotation='sdf'; sdfCorners='slow' }
        @{ timingAnnotation='sdf'; sdfCorners=@() }
        @{ timingAnnotation='sdf'; sdfCorners=@('slow','slow') }
        @{ timingAnnotation='sdf'; sdfCorners=@('FF') }
        @{ timingAnnotation='none'; sdfCorners=@('fast') }
    )
    foreach ($entry in $invalid) {
        $message = try { $null = Read-RtlNetlistSimulationSettings @{Synthesis=@{engine='pango'}} $entry } catch { $_.Exception.Message }
        if ($message -notmatch 'sdfCorners') { throw 'Invalid corner selection was accepted.' }
    }
    Write-Host 'PASS Accepts unique explicit PDS SDF corner names'

    $pass = Invoke-Case '双沿通过' 0
    $gate = $pass.initial.netlist
    $corners = $gate.cornerRuns
    if ($corners.Count -ne 2 -or ($corners.requestedCorner -join ',') -cne 'slow,fast' -or
        $pass.validation.status -cne 'passed' -or $pass.initial.timing.clockToOutput.checks.Count -ne 8) {
        throw 'Both corner replays and the independent reset check must pass.'
    }
    foreach ($corner in $corners) {
        if ($corner.status -cne 'passed' -or $corner.sdf.status -cne 'applied' -or
            $corner.sdf.corner -cne $corner.requestedCorner -or $corner.binding.instance -cne 'pad_edges_tb.dut' -or
            $corner.sdf.instance -cne $corner.binding.instance -or $corner.waveform.status -cne 'captured' -or
            -not (Select-String -LiteralPath $corner.check.simulate.stdout -Pattern 'PANGO_DDR_SAMPLES rising=16 falling=16 offset=12' -SimpleMatch -Quiet)) {
            throw "Missing complete dual-edge evidence at $($corner.requestedCorner)."
        }
    }
    Write-Host 'PASS Runs the original 32 dual-edge assertions at both native corners and then the holdout'

    if ($corners[0].sdf.sha256 -ceq $corners[1].sdf.sha256 -or
        $corners[0].synthesisInputSha256 -cne $corners[1].synthesisInputSha256 -or
        $corners[0].testInputSha256 -cne $corners[1].testInputSha256 -or
        $corners[0].process.stdout -cne $corners[1].process.stdout -or
        $corners[0].sdf.log -ceq $corners[1].sdf.log -or
        $corners[0].waveform.path -ceq $corners[1].waveform.path -or
        @(Select-String -LiteralPath $gate.process.stdout -Pattern '^Process "Place & Route" started\.$').Count -ne 1) {
        throw 'Two corners did not bind distinct artifacts from one hardware run.'
    }
    foreach ($corner in $corners) {
        if ($corner.sdf.sha256 -cne (Get-FileHash -LiteralPath $corner.exportedSdfPath).Hash -or
            $corner.exportedSha256 -cne (Get-FileHash -LiteralPath $corner.exportedPath).Hash -or
            -not (Test-Path -LiteralPath $corner.waveform.gtkwPath -PathType Leaf)) { throw 'A saved corner artifact is unavailable or changed.' }
    }
    if ($IsWindows -and ($gate.process.workingDirectory -notmatch '双沿通过' -or
        -not $gate.process.executionDirectory -or $gate.process.executionDirectory -match '[^\x00-\x7f]' -or
        (Test-Path -LiteralPath $gate.process.executionDirectory))) {
        throw 'The native work alias did not preserve the Unicode report paths or was left behind.'
    }
    Write-Host 'PASS Binds distinct SDF digests and waveforms to one layout and identical inputs'

    $settings.parameters = @{ SAMPLE_NS = 8 }
    $netlistSettings.sdfCorners = @('fast','slow')
    $netlistSettings.parallelism = 2
    $early = Invoke-Case 'early' 1
    $failed = $early.initial.netlist
    $fast, $slow = $failed.cornerRuns
    if ($early.initial.simulate.exitCode -ne 0 -or $early.validation -or
        $fast.requestedCorner -cne 'fast' -or $fast.status -cne 'passed' -or
        $slow.requestedCorner -cne 'slow' -or $slow.status -cne 'failed' -or
        $failed.reason -cne 'netlist_simulation_failed' -or $failed.sdf.corner -cne 'slow' -or
        $failed.waveform.path -cne $slow.waveform.path -or
        $failed.firstError.simulationTime -ne 143 -or $failed.firstError.simulationTimeUnit -cne 'ns' -or
        $failed.firstError.message -cne 'DDR rising frame=4 expected=01 actual=00') {
        throw 'The slow corner failure did not determine the overall result after a fast pass.'
    }
    Write-Host 'PASS Returns the original slow-corner failure at 143 ns after the fast replay passes'

    $led = 'pad_edges_tb.led'
    $signals = @($led, 'pad_edges_tb.expected_rise')
    $fastSample = Read-RtlVcdTrace $fast.waveform.path $signals 24 143 'ns'
    if ($fastSample.values[$led] -cne '01' -or $slow.waveform.trace.values[$led] -cne '00' -or
        $slow.waveform.trace.failureTick -ne 143000000) { throw 'The native traces did not explain the early assertion.' }
    Write-Host 'PASS Captures the different measured values from the two corner simulations'

    $execution = $failed.sdfExecution
    $windows = $execution.runs
    if ($execution.parallelism -ne 2 -or $execution.effectiveParallelism -ne 2 -or
        ($windows.name -join ',') -cne 'fast,slow' -or
        ($windows.startMs | Measure-Object -Maximum).Maximum -ge ($windows.endMs | Measure-Object -Minimum).Minimum -or
        $fast.sdf.sha256 -ceq $slow.sdf.sha256 -or $fast.check.compile.workingDirectory -ceq $slow.check.compile.workingDirectory) {
        throw 'PDS corners must overlap with isolated work libraries and their own SDF artifacts.'
    }
    Write-Host 'PASS Overlaps genuine PDS corners and preserves each implementation artifact and diagnostic'

    $netlistSettings.sdfCorners = @('fast')
    $only = Invoke-Case 'fast-only' 0
    if ($only.initial.netlist.cornerRuns.Count -ne 1 -or $only.initial.netlist.sdf.corner -cne 'fast' -or
        $only.initial.netlist.sdfExecution.effectiveParallelism -ne 1 -or
        $only.validation.status -cne 'passed') { throw 'The requested single fast corner was not honored.' }
    Write-Host 'PASS Replays a single opt-in fast corner and the independent suite'

    $wrong = @{ status='passed'; process=$gate.process; requestedCorner='slow'; exportedSdfPath=$corners[1].exportedSdfPath }
    $scratch = [IO.Directory]::CreateDirectory((Join-Path $root 'wrong-corner')).FullName
    Add-RtlPangoSdfInput $wrong 'ddr_launch' 'pad_edges_tb.dut' $scratch
    if ($wrong.status -cne 'error' -or $wrong.sdf.corner -cne 'fast' -or
        $wrong.reason -cne 'netlist_sdf_corner_mismatch' -or $wrong.sdf.log) {
        throw 'A wrong-corner header was accepted or reached simulation.'
    }
    Write-Host 'PASS Rejects a genuine SDF from the wrong process corner before applying it'

    if ($EvidenceDir) {
        $receipt = [ordered]@{ pass=(Join-Path $pass.runDirectory 'summary.json'); early=(Join-Path $early.runDirectory 'summary.json')
            fastOnly=(Join-Path $only.runDirectory 'summary.json'); wrongCorner=$wrong.reason }
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt -Depth 8))
        Write-Host "Evidence in $root"
    }
} finally {
    $env:PATH = $priorPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Apds-ddr-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
