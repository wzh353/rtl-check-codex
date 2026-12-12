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
if (-not $PdsShell -or -not $ModelSimBin) { Write-Host 'SKIP Pango output timing requires PDS and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$ExpectedCode) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 10))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 85 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedCode) { throw "$Name returned $code. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)" }
    return $report
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pds-io-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$priorPath = $env:PATH
try {
    $env:PATH = ((Split-Path -Parent $PdsShell), $ModelSimBin, $priorPath) -join [IO.Path]::PathSeparator
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/mes50hp') -Destination $project -Recurse
    $config = Join-Path $project 'pango-io.json'
    $settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
    $inputs = @('mes50hp_blink.v', 'mes50hp.fdc', 'blink_timing_tb.sv', 'blink_holdout.sv', 'spec.txt')
    $inputSha = Get-RtlInputDigest $project $inputs

    $pass = Invoke-Case 'pass' 0
    $timing = $pass.initial.timing
    $io = $timing.clockToOutput
    $lines = [IO.File]::ReadAllLines($timing.reportPath)
    if ($io.status -cne 'passed' -or $io.checks.Count -ne 4 -or $io.missing.Count -or $io.violations.Count -or
        $pass.initial.netlist.sdf.status -cne 'applied' -or $pass.initial.netlist.waveform.status -cne 'captured' -or
        $pass.validation.status -cne 'passed' -or $timing.process.stdout -cne $pass.initial.netlist.process.stdout -or
        $io.reportSha256 -cne (Get-FileHash -LiteralPath $timing.reportPath).Hash -or
        $lines[$io.headingLine - 1].Trim() -cne 'Output Ports Clock-to-out') { throw 'Missing same-route evidence for both bounds at both corners or original acceptance.' }
    foreach ($bound in @('max', 'min')) {
        foreach ($corner in @('slow', 'fast')) {
            $rows = @($io.checks | Where-Object { $_.bound -ceq $bound -and $_.corner -ceq $corner })
            if ($rows.Count -ne 1 -or $rows[0].clock -cne 'board_clk' -or $rows[0].port -cne 'led' -or
                $rows[0].clockEdge -cne 'rising' -or $lines[$rows[0].line - 1] -notmatch ('\bled\b.+\b' + $corner + '\b')) {
                throw "Missing $bound evidence at the $corner corner."
            }
        }
    }
    Write-Host 'PASS Reads both bounds and both corners from the same MES50HP route used by SDF and independent validation'

    $largest = ($io.checks | Where-Object bound -ceq 'max' | Sort-Object actualNs -Descending | Select-Object -First 1)
    $smallest = ($io.checks | Where-Object bound -ceq 'min' | Sort-Object actualNs | Select-Object -First 1)
    $limit = $settings.synthesis.timing.clockToOutput[0]
    $limit.maxNs = $largest.actualNs
    $limit.minNs = $smallest.actualNs
    $equal = Get-RtlPangoClockToOutputEvidence $timing.reportPath @($limit)
    if ($equal.status -cne 'passed') { throw 'Equal reported bounds must pass.' }
    Write-Host 'PASS Accepts equality at the native minimum and maximum without rounding the report'

    $limit.maxNs = $largest.actualNs - 0.004
    $tooSlow = Invoke-Case 'maximum' 1
    $bad = $tooSlow.initial.timing.clockToOutput.violations
    if ($tooSlow.initial.stage -cne 'timing' -or $bad.Count -ne 1 -or $bad[0].bound -cne 'max' -or
        $bad[0].corner -cne $largest.corner -or $bad[0].actualNs -ne $largest.actualNs -or
        $tooSlow.initial.timing.reason -cne 'clock_to_output_violation' -or $tooSlow.initial.netlist -or $tooSlow.validation) {
        throw 'An excessive output delay did not stop acceptance at timing.'
    }
    Write-Host 'PASS Rejects the excessive native maximum at its measured corner'

    $limit.maxNs = $largest.actualNs
    $limit.minNs = $smallest.actualNs + 0.064
    $tooFast = Invoke-Case 'minimum' 1
    $bad = $tooFast.initial.timing.clockToOutput.violations
    if ($tooFast.initial.stage -cne 'timing' -or $bad.Count -ne 1 -or $bad[0].bound -cne 'min' -or
        $bad[0].corner -cne $smallest.corner -or $bad[0].actualNs -ne $smallest.actualNs -or
        $tooFast.initial.timing.reason -cne 'clock_to_output_violation' -or $tooFast.initial.netlist -or $tooFast.validation) {
        throw 'An insufficient output delay did not stop acceptance at timing.'
    }
    Write-Host 'PASS Rejects the insufficient native minimum independently of the maximum'

    $limit.minNs = $smallest.actualNs
    $settings.synthesis.timing.clockToOutput += @{clock='board_clk'; port='LED'; maxNs=14}
    $unmeasured = Invoke-Case 'unmeasured' 2
    $unknown = $unmeasured.initial.timing.clockToOutput
    if ($unmeasured.initial.stage -cne 'timing' -or $unknown.reason -cne 'clock_to_output_unmeasured' -or
        $unknown.missing.Count -ne 2 -or @($unknown.missing | Where-Object port -cne 'LED').Count -or
        $unknown.checks.Count -ne 4 -or $unmeasured.initial.netlist -or $unmeasured.validation) {
        throw 'The unresolved port must remain unmeasured while preserving valid measurements.'
    }
    Write-Host 'PASS Does not match a differently cased port or discard evidence for a measured port'

    $short = Join-Path $root 'truncated.rtr'
    $lastEvidenceLine = ($io.checks | Measure-Object -Property line -Maximum).Maximum
    [IO.File]::WriteAllLines($short, $lines[0..($lastEvidenceLine - 1)])
    if ((Get-RtlPangoClockToOutputEvidence $short @($limit)).reason -cne 'unrecognized_clock_to_output_report' -or
        (Get-RtlInputDigest $project $inputs) -cne $inputSha) {
        throw 'An incomplete native section was accepted or a read-only input was modified.'
    }
    Write-Host 'PASS Rejects a truncated report and preserves the original RTL, FDC, specification and testbenches'

    $wide = Join-Path $root 'wide project'
    Copy-Item -LiteralPath $project -Destination $wide -Recurse
    $config = Join-Path $wide 'pango-io.json'
    $clockName = 'reference_clock_for_wide_name_test'
    $portName = 'aligned_activity_indicator_bus'
    $bit = $portName + '[3]'
    $rtl = Join-Path $wide 'mes50hp_blink.v'
    $fdc = Join-Path $wide 'mes50hp.fdc'
    $renamedRtl = [IO.File]::ReadAllText($rtl).Replace('output wire led', "output wire [3:3] $portName").Replace('assign led =', "assign $bit =")
    $renamedFdc = [IO.File]::ReadAllText($fdc).Replace('board_clk', $clockName).Replace('{led}', "{$bit}").Replace('{p:led}', "{p:$bit}")
    [IO.File]::WriteAllText($rtl, $renamedRtl)
    [IO.File]::WriteAllText($fdc, $renamedFdc)
    $settings.synthesis.timing.clocks = @{$clockName = 20}
    $settings.synthesis.timing.clockToOutput = @(@{clock=$clockName; port=$bit; maxNs=14; minNs=-1})
    $settings.synthesis.Remove('netlistSimulation')
    # Limit this renamed-interface fixture to public simulation and native timing.
    $settings.Remove('validation')
    $wrapped = Invoke-Case 'wrapped-labels' 0
    $wrappedTiming = $wrapped.initial.timing
    $wrappedLines = [IO.File]::ReadAllLines($wrappedTiming.reportPath)
    if ($wrappedTiming.checks.Count -ne 4 -or $wrappedTiming.clockToOutput.status -cne 'passed' -or
        $wrappedTiming.clockToOutput.checks.Count -ne 4 -or $wrapped.initial.simulate.exitCode -ne 0) {
        throw 'The PDS build with wrapped clock and port names did not pass.'
    }
    foreach ($measurement in $wrappedTiming.clockToOutput.checks) {
        if ($measurement.clock -cne $clockName -or $measurement.port -cne $bit -or
            $wrappedLines[$measurement.line - 2].Trim() -cne $bit -or
            $wrappedLines[$measurement.line - 3].Trim() -cne $clockName) { throw 'A wrapped native row lost its exact clock or bus-bit name.' }
    }
    Write-Host 'PASS Reads clock slack and output delay from native wrapped rows with a long clock name and bus bit'

    if ($EvidenceDir) {
        $receipt = [ordered]@{ inputSha256=$inputSha; nativeReport=$timing.reportPath; measurements=$io.checks }
        foreach ($case in @($pass, $tooSlow, $tooFast, $unmeasured, $wrapped)) {
            $kind = Split-Path -Leaf (Split-Path -Parent $case.runDirectory)
            $receipt[$kind] = Join-Path $case.runDirectory 'summary.json'
        }
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt -Depth 6))
        Write-Host "Evidence in $root"
    }
}
finally {
    $env:PATH = $priorPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Apds-io-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
