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
if (-not $PdsShell -or -not $ModelSimBin) { Write-Host 'SKIP Pango input timing requires PDS and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$ExpectedExit) {
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pds-input-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$previousPath = $env:PATH
try {
    $env:PATH = ((Split-Path -Parent $PdsShell), $ModelSimBin, $previousPath) -join [IO.Path]::PathSeparator
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/pango-ddr-capture') -Destination $project -Recurse
    $config = Join-Path $project 'rtlcheck.json'
    $good = Invoke-Case 'pass' 0
    $timing = $good.initial.timing
    $inputTiming = $timing.inputSetupHold
    if ($inputTiming.status -cne 'passed' -or $inputTiming.checks.Count -ne 4 -or $inputTiming.missing.Count -or
        $inputTiming.violations.Count -or $inputTiming.reportSha256 -cne (Get-FileHash -LiteralPath $timing.reportPath).Hash -or
        $good.initial['timing'].Contains('clockToOutput')) {
        throw 'PDS did not check the original input at both corners without an output timing configuration.'
    }
    Write-Host 'PASS Evaluates both kinds of PDS input timing at both corners from a native report'

    $nativeLines = [IO.File]::ReadAllLines($timing.reportPath)
    foreach ($row in $inputTiming.checks) {
        $onRise = $row.bound -ceq 'setup'
        $numeric = $row.actualNs.ToString('0.000', [Globalization.CultureInfo]::InvariantCulture)
        if ($row.port -cne 'data_in' -or $row.clock -cne 'board_clk' -or $row.line -le $inputTiming.headingLine -or
            $nativeLines[$row.line - 1] -notmatch [regex]::Escape($numeric) -or
            ($onRise -and ($row.actualNs -ge 0 -or $row.clockEdge -cne 'rising')) -or
            (-not $onRise -and ($row.actualNs -le 0 -or $row.clockEdge -cne 'falling'))) {
            throw 'Signed input timing or capture-edge provenance was lost.'
        }
    }
    Write-Host 'PASS Preserves signed setup and the different hold edge with exact native report lines'

    $replays = $good.initial.netlist.cornerRuns
    if (($replays.requestedCorner -join ',') -cne 'slow,fast' -or ($replays.status -join ',') -cne 'passed,passed' -or
        $good.validation.status -cne 'passed') { throw 'Passing input timing did not reach both original netlist tests and the independent check.' }
    foreach ($run in $replays) {
        if ($run.sdf.status -cne 'applied' -or $run.waveform.status -cne 'captured' -or
            -not (Select-String -LiteralPath $run.check.simulate.stdout -Pattern 'PANGO_IDDR_PAIRS 6' -SimpleMatch -Quiet)) {
            throw 'A native replay is missing its original sample marker or waveform.'
        }
    }
    Write-Host 'PASS Continues to both routed six-pair tests and an independent receiver reset check'

    $rtl = Join-Path $project 'ddr_capture.v'
    $before = [IO.File]::ReadAllText($rtl)
    $mutation = $before.Replace(".DELAY_STEP(7'd8)", ".DELAY_STEP(7'd0)")
    if ($mutation -ceq $before) { throw 'Input delay mutation was not applied.' }
    [IO.File]::WriteAllText($rtl, $mutation)
    $fault = Invoke-Case 'zero-taps' 1
    $failed = $fault.initial.timing
    $violation = $failed.inputSetupHold.violations[0]
    if ($fault.initial.simulate.exitCode -ne 0 -or $fault.initial.stage -cne 'timing' -or $fault.validation -or
        $fault.initial.netlist -or $failed.violations.Count -or $failed.reason -cne 'input_setup_hold_violation' -or
        $failed.inputSetupHold.violations.Count -ne 1 -or $violation.bound -cne 'hold' -or
        $violation.corner -cne 'slow' -or $violation.clockEdge -cne 'falling' -or
        $violation.actualNs -le $violation.limitNs -or $violation.port -cne 'data_in') {
        throw 'The zero-tap design should fail the original input hold limit after portable simulation passes.'
    }
    Write-Host 'PASS Rejects zero hardware delay at the slow falling-edge hold limit'

    $maxSetup = ($inputTiming.checks | Where-Object bound -CEQ 'setup' | Measure-Object actualNs -Maximum).Maximum
    $maxHold = ($inputTiming.checks | Where-Object bound -CEQ 'hold' | Measure-Object actualNs -Maximum).Maximum
    $limit = [ordered]@{clock='board_clk';port='data_in';maxSetupNs=$maxSetup;maxHoldNs=$maxHold}
    if ((Get-RtlPangoIoTimingEvidence $timing.reportPath @($limit) -InputSetupHold).status -cne 'passed') {
        throw 'An exactly satisfied signed limit must pass.'
    }
    $limit.maxSetupNs -= 0.001
    $tooEarly = Get-RtlPangoIoTimingEvidence $timing.reportPath @($limit) -InputSetupHold
    if ($tooEarly.status -cne 'failed' -or $tooEarly.violations[0].bound -cne 'setup' -or $tooEarly.violations[0].corner -cne 'fast') {
        throw 'The comparison must enforce a tight negative setup limit.'
    }
    Write-Host 'PASS Applies inclusive signed limits and rejects too much required setup'

    $withoutFast = Join-Path $root 'missing-fast-input.rtr'
    $fastLine = ($inputTiming.checks | Where-Object corner -CEQ 'fast' | Select-Object -First 1).line
    $remaining = @(for ($index = 0; $index -lt $nativeLines.Length; $index++) {
        if (($index + 1) -ne $fastLine) { $nativeLines[$index] }
    })
    [IO.File]::WriteAllLines($withoutFast, [string[]]$remaining)
    $missing = Get-RtlPangoIoTimingEvidence $withoutFast @($limit) -InputSetupHold
    if ($missing.status -cne 'error' -or $missing.reason -cne 'input_setup_hold_unmeasured' -or
        $missing.missing.Count -ne 2 -or ($missing.missing.corner -join ',') -cne 'fast,fast') {
        throw 'An incomplete input timing report must fail closed with the requested corner and measurements.'
    }
    Write-Host 'PASS Fails closed when a selected input lacks native evidence at one corner'

    $invalid = @(
        ,@(@{clock='board_clk';port='data_in'})
        ,@(@{clock='board_clk';port='data*';maxHoldNs=4})
        ,@(@{clock='other';port='data_in';maxHoldNs=4})
        ,@(@{clock='board_clk';port='data_in';maxHoldNs='4'})
        ,@(@{clock='board_clk';port='data_in';maxHoldNs=4}, @{clock='board_clk';port='data_in';maxSetupNs=1})
    )
    foreach ($case in $invalid) {
        $message = try { $null = Read-RtlPangoIoTimingLimits $case @{board_clk=20} -InputSetupHold } catch { $_.Exception.Message }
        if ($message -notmatch 'inputSetupHold') { throw 'Invalid input timing limit was accepted.' }
    }
    Write-Host 'PASS Rejects invalid input timing scope, numbers and duplicate limits'

    if ($EvidenceDir) {
        $evidence = [ordered]@{good=(Join-Path $good.runDirectory 'summary.json'); fault=(Join-Path $fault.runDirectory 'summary.json');
            setupLimitNs=$maxSetup; holdLimitNs=$maxHold; missingReport=$withoutFast}
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $evidence -Depth 5))
        Write-Host "Evidence in $root"
    }
} finally {
    $env:PATH = $previousPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Apds-input-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
