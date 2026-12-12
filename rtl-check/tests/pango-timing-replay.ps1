#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
if (-not $PdsShell) { $PdsShell = (Get-Command pds_shell -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
if (-not $ModelSimBin) {
    $modelSim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($modelSim) { $ModelSimBin = Split-Path -Parent $modelSim.Source }
}
if (-not $PdsShell -or -not $ModelSimBin) {
    Write-Host 'SKIP Pango timing replay requires PDS and ModelSim.'
    exit 0
}

function Invoke-Case([string]$Name, [int]$ExpectedCode) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 15))
    $json = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 100 -Json
    $code = $LASTEXITCODE
    $result = ($json -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedCode) { throw "$Name returned $code. $($result.error) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pds-timing-replay-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$project = Join-Path $root 'project'
$originalPath = $env:PATH
try {
    $env:PATH = ((Split-Path -Parent $PdsShell), $ModelSimBin, $originalPath) -join [IO.Path]::PathSeparator
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/ram-blocks') -Destination $project -Recurse
    $config = Join-Path $project 'pango-timing.json'
    $settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
    $unchanged = @('bank_tb.sv', 'bank_timing_tb.sv', 'bank_matrix_tb.sv', 'bank_observer.sv', 'pango-bank-timing.fdc', 'pango-timing-spec.txt')
    $originalHashes = @{}
    foreach ($file in $unchanged) {
        $originalHashes[$file] = (Get-FileHash -LiteralPath (Join-Path $project $file)).Hash
    }

    $settings.synthesis.netlistSimulation.Remove('replayOnTimingFailure')
    $default = Invoke-Case 'default' 1
    if ($default.initial.stage -cne 'timing' -or $default.initial.timing.reason -cne 'clock_to_output_violation' -or
        $default.initial.netlist -or $default.validation) {
        throw 'An unrequested SDF replay followed the static timing failure.'
    }
    Write-Host 'PASS Skips the diagnostic replay by default when static timing fails'

    $settings.synthesis.netlistSimulation.replayOnTimingFailure = $true
    $diagnosis = Invoke-Case 'diagnosis' 1
    $critical = $diagnosis.initial.timing.clockToOutput.violations | Where-Object port -CEQ 'rd_data[2]' | Select-Object -First 1
    $replay = $diagnosis.initial.netlist
    $corners = $replay.cornerRuns
    if ($diagnosis.status -cne 'failed' -or $diagnosis.initial.stage -cne 'timing' -or
        $diagnosis.initial.timing.reason -cne 'clock_to_output_violation' -or
        $critical.corner -cne 'slow' -or $critical.actualNs -le 14.55 -or -not $critical.line -or
        -not $replay.diagnosticOnly -or $diagnosis.validation -or
        $diagnosis.waveformAcceptance.status -ceq 'ready' -or
        ($corners.requestedCorner -join ',') -cne 'fast,slow' -or
        ($corners.sdf.status -join ',') -cne 'applied,applied' -or ($corners.status -join ',') -cne 'passed,passed' -or
        $replay.status -cne 'passed' -or
        ($corners.waveform.status -join ',') -cne 'captured,captured') {
        throw 'A measured timing failure did not retain both annotated diagnostic runs without accepting the design.'
    }
    foreach ($corner in $corners) {
        if ($corner.sdf.sha256 -cne (Get-FileHash -LiteralPath $corner.sdf.path).Hash -or
            $corner.netlistSha256 -cne (Get-FileHash -LiteralPath $corner.netlistPath).Hash -or
            $corner.sdf.instance -cne 'bank_timing_tb.dut' -or
            (Get-FileHash -LiteralPath (Join-Path $corner.check.simulate.workingDirectory 'bank_timing_tb.sv')).Hash -cne $originalHashes['bank_timing_tb.sv'] -or
            -not [IO.File]::Exists($corner.waveform.gtkwPath) -or -not $corner.waveform.openCommand) {
            throw 'The timing diagnosis did not bind its bench, annotated delays and GTKWave data.'
        }
    }
    Write-Host 'PASS Both diagnostic corners can pass while the measured static violation blocks acceptance'

    $settings.regressions[0].parameters = @{ SAMPLE_PS = 10000 }
    $early = Invoke-Case 'early-sample' 1
    $slow = $early.initial.netlist.cornerRuns | Where-Object requestedCorner -CEQ 'slow'
    $sample = $slow.waveform.trace.values
    if ($early.initial.stage -cne 'timing' -or $early.initial.timing.reason -cne 'clock_to_output_violation' -or
        -not $early.initial.netlist.diagnosticOnly -or $slow.status -cne 'failed' -or
        $slow.sdf.status -cne 'applied' -or -not $slow.firstError.fromTestbench -or
        $slow.firstError.inputFile -cne 'bank_timing_tb.sv' -or $slow.waveform.traceBasis -cne 'simulationError' -or
        $sample['bank_timing_tb.expected_at_edge'] -cne '1111111111111111' -or
        $sample['bank_timing_tb.rd_data'] -ceq '1111111111111111') {
        throw 'The diagnostic-only replay did not keep the failing public assertion and its sampled values.'
    }
    Write-Host 'PASS Captures a slow-corner assertion failure at its sample while timing remains the blocking stage'
    $settings.regressions[0].Remove('parameters')

    $settings.synthesis.timing.clockToOutput[0].port = 'rd_data[99]'
    $missing = Invoke-Case 'unmeasured-output' 2
    if ($missing.initial.stage -cne 'timing' -or $missing.initial.timing.reason -cne 'clock_to_output_unmeasured' -or
        $missing.initial.netlist) { throw 'An unmeasured port qualified as a native timing failure for diagnostic replay.' }
    Write-Host 'PASS Skips diagnostic replay when the requested path lacks a valid timing measurement'
    $settings.synthesis.timing.clockToOutput[0].port = 'rd_data[0]'

    $fixtures = Get-Content -LiteralPath (Join-Path $kit 'examples/evaluation/pango-byte-bank.json') -Raw | ConvertFrom-Json -AsHashtable
    $edit = ($fixtures.cases | Where-Object id -CEQ 'byte-lanes-at-separate-sites').mutations[0]
    $rtlPath = Join-Path $project $edit.path
    $unplaced = [IO.File]::ReadAllText($rtlPath).Replace("`r`n", "`n")
    $placed = $unplaced.Replace($edit.before, $edit.after)
    if ($placed -ceq $unplaced) { throw 'Expected the two byte lanes in the timing exercise.' }
    [IO.File]::WriteAllText($rtlPath, $placed)
    $recovered = Invoke-Case 'placed-lanes' 0
    if ($recovered.initial.timing.status -cne 'passed' -or $recovered.initial.fit.ramBlocks.physicalSites -ne 2 -or
        $recovered.initial.fit.ramBlocks.counts.DRM.used -ne 1 -or
        $recovered.initial.netlist.diagnosticOnly -or $recovered.initial.netlist.status -cne 'passed' -or
        ($recovered.initial.netlist.cornerRuns.status -join ',') -cne 'passed,passed' -or
        $recovered.initial.netlist.testInputSha256 -cne $replay.testInputSha256 -or
        $recovered.validation.status -cne 'passed' -or $recovered.waveformAcceptance.status -cne 'ready') {
        throw 'The timing repair did not pass both native corners, independent validation and waveform acceptance.'
    }
    foreach ($file in $unchanged) {
        if ((Get-FileHash -LiteralPath (Join-Path $project $file)).Hash -cne $originalHashes[$file]) {
            throw "Timing repair modified $file."
        }
    }
    Write-Host 'PASS Accepts two placed RAM lanes with the original clock, both SDF corners and independent tests'

    $settings.synthesis.netlistSimulation.timingAnnotation = 'none'
    $invalid = Invoke-Case 'without-sdf' 2
    if ($invalid.error -cnotlike '*replayOnTimingFailure*SDF timing annotation*' -or $invalid.initial) {
        throw 'The diagnostic option ran without valid timed replay settings.'
    }
    Write-Host 'PASS Rejects the diagnostic option when Pango SDF replay is disabled'

    if ($EvidenceDir) {
        $proof = [ordered]@{ default=$default.runDirectory; diagnosis=$diagnosis.runDirectory; earlySample=$early.runDirectory
            missingPath=$missing.runDirectory; recovered=$recovered.runDirectory; invalid=$invalid.runDirectory }
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $proof))
    }
} finally {
    $env:PATH = $originalPath
}
