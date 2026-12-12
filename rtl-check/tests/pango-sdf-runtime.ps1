#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
if (-not $PdsShell) {
    $PdsShell = (Get-Command pds_shell -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $PdsShell -or -not $ModelSimBin) { Write-Host 'SKIP Pango runtime timing requires PDS and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$ExpectedExit) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 12))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pds-runtime-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$priorPath = $env:PATH
try {
    $env:PATH = ((Split-Path -Parent $PdsShell), $ModelSimBin, $priorPath) -join [IO.Path]::PathSeparator
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/pango-ddr-capture') -Destination $project -Recurse
    $config = Join-Path $project 'runtime.json'
    $settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
    $policy = $settings.synthesis.netlistSimulation.sdfRuntime
    $good = Invoke-Case 'calibrated' 0
    $corners = $good.initial.netlist.cornerRuns
    if (($corners.sdf.runtime.status -join ',') -cne 'passed,passed' -or $good.validation.status -cne 'passed' -or
        ($corners.sdf.runtime.counts.violations -join ',') -cne '0,0' -or
        ($corners.sdf.runtime.counts.zeroedLimits -join ',') -cne '2,2') {
        throw 'The calibrated receiver must pass both timing checks and the original independent suite.'
    }
    Write-Host 'PASS Accepts the calibrated taps and exactly the two configured native normalizations'

    foreach ($run in $corners) {
        $audit = Get-Content -LiteralPath $run.sdf.runtime.path -Raw | ConvertFrom-Json -AsHashtable
        $row = $audit.zeroedLimits[0]
        $native = [IO.File]::ReadAllLines($row.log)
        if ($audit.sdfSha256 -cne $run.sdf.sha256 -or $audit.corner -cne $run.sdf.corner -or
            $audit.logs.stdout.sha256 -cne (Get-FileHash -LiteralPath $row.log).Hash -or
            $row.code -cne 'vsim-3004' -or $row.modelLine -ne 275 -or
            $row.instance -cnotlike 'ddr_runtime_tb.dut.*V_ISERDES' -or
            $native[$row.logLine - 1] -notmatch 'Setting negative limit to zero') {
            throw 'The exact simulator normalization provenance is missing.'
        }
    }
    Write-Host 'PASS Attributes zeroed limits to the actual model rather than the testbench context at time zero'

    $rtl = Join-Path $project 'ddr_capture_runtime.v'
    $source = [IO.File]::ReadAllText($rtl)
    $faulty = $source.Replace(".DELAY_STEP(7'd5)", ".DELAY_STEP(7'd8)")
    if ($faulty -ceq $source) { throw 'The tap mutation was not applied.' }
    [IO.File]::WriteAllText($rtl, $faulty)
    $bad = Invoke-Case 'late-data' 1
    $slow, $fast = $bad.initial.netlist.cornerRuns
    $event = $slow.sdf.runtime.firstViolation
    if ($bad.initial.netlist.reason -cne 'netlist_sdf_timing_violation' -or $bad.initial.simulate.exitCode -ne 0 -or
        $bad.initial.timing.status -cne 'passed' -or $bad.validation -or $slow.sdf.coverage.status -cne 'passed' -or
        $fast.status -cne 'passed' -or $fast.sdf.runtime.counts.violations -ne 0 -or
        $event.check -cne 'setup' -or $event.modelLine -ne 258 -or
        $event.simulationTime -ne 65353 -or $event.simulationTimeUnit -cne 'ps' -or
        $event.intervalFs -ne 258000 -or $event.limitFs -ne 296000 -or
        $slow.waveform.traceBasis -cne 'timingCheck' -or $slow.waveform.trace.failureTick -ne 65353000 -or
        -not (Select-String -LiteralPath $event.log -Pattern '^# PANGO_IDDR_PAIRS 6$' -Quiet)) {
        throw 'The native slow setup violation was not separated from static timing and the passing public assertions.'
    }
    Write-Host 'PASS Identifies the slow 258 ps setup interval and retains its exact times and waveform'

    $edges = $slow.waveform.setupEdges
    $pin = 'ddr_runtime_tb.dut.IOL_327_134/IDDR/V_ISERDES'
    if ($edges.status -cne 'matched' -or $edges.log -cne $event.log -or $edges.logLine -ne $event.logLine -or
        $edges.intervalFs -ne 258000 -or $edges.limitFs -ne 296000 -or
        $edges.clock.signal -cne "$pin.RCLK" -or $edges.clock.tick -ne 65353000 -or
        $edges.clock.before -cne '0' -or $edges.clock.after -cne '1' -or
        $edges.data.signal -cne "$pin.DI" -or $edges.data.tick -ne 65095000 -or
        $edges.data.before -cne '0' -or $edges.data.after -cne '1' -or
        $slow.waveform.nativeSignals.missing.Count -ne 0 -or
        -not ([IO.File]::ReadAllLines($slow.waveform.gtkwPath) -ccontains "$pin.DI")) {
        throw 'The Pango timing event was not aligned to native pins under the escaped instance name.'
    }
    Write-Host 'PASS Aligns the Pango setup event to the exact escaped DI and RCLK pins in the native VCD'

    [IO.File]::WriteAllText($rtl, $source)
    $policy.maxZeroedLimits = 1
    $strict = Invoke-Case 'strict-normalization' 1
    if ($strict.initial.netlist.reason -cne 'netlist_sdf_runtime_failed' -or $strict.validation -or
        ($strict.initial.netlist.cornerRuns.check.status -join ',') -cne 'passed,passed' -or
        ($strict.initial.netlist.cornerRuns.sdf.runtime.status -join ',') -cne 'failed,failed' -or
        $strict.initial.netlist.sdf.runtime.diagnostic -notmatch '2 zeroed timing limits.*limit 1') {
        throw 'The optional zeroed-limit gate did not reject two native normalizations after passing assertions.'
    }
    Write-Host 'PASS Enforces the optional zeroed-limit budget on both otherwise passing timed runs'

    $withoutPolicy = Get-RtlModelSimTimingAudit $corners[0].check.simulate $corners[0].sdf @{}
    if ($withoutPolicy.status -cne 'reported' -or $withoutPolicy.counts.zeroedLimits -ne 2) {
        throw 'A replay with no timing diagnostics policy must still report normalizations.'
    }
    Write-Host 'PASS Keeps detailed simulator diagnostics informational without a budget'

    $text = Join-Path $root 'sample.log'
    $noText = Join-Path $root 'stderr.log'
    [IO.File]::WriteAllText($noText, '')
    [IO.File]::WriteAllLines($text, @(
        '# ** Warning: bench.v(8): $width( posedge clk:5 ns, :5400 ps, 1 ns );',
        '#    Time: 5400 ps  Iteration: 1  Instance: /ddr_runtime_tb/shadow',
        '# ** Warning: gate.v(8): $width( posedge clk:5 ns, :5400 ps, 1 ns );',
        '#    Time: 5400 ps  Iteration: 1  Instance: /ddr_runtime_tb/dut/clock_gate'))
    $mixed = Get-RtlModelSimTimingAudit @{stdout=$text;stderr=$noText} $corners[0].sdf @{maxViolations=0}
    if ($mixed.status -cne 'failed' -or $mixed.counts.violations -ne 1 -or
        $mixed.violations[0].intervalFs -ne 400000 -or $mixed.violations[0].limitFs -ne 1000000) {
        throw 'Warning severity, mixed units or the scope boundary lost the timing evidence.'
    }
    [IO.File]::WriteAllLines($text, @('# ** Warning: gate.v(8): $width( posedge clk:5 ns, :5400 ps, 1 ns );'))
    if ((Get-RtlModelSimTimingAudit @{stdout=$text;stderr=$noText} $corners[0].sdf @{maxViolations=0}).status -cne 'unavailable') {
        throw 'A truncated timing violation must not certify a passing budget.'
    }
    [IO.File]::WriteAllLines($text, @('# ** Warning: (vsim-3316) No solution possible for some delayed timing check nets. 2 negative limits were zeroed. Use +ntc_warn for more info.'))
    $streams = @{stdout=$text;stderr=$noText}
    $partial = Get-RtlModelSimTimingAudit $streams $corners[0].sdf @{maxViolations=0}
    $unscoped = Get-RtlModelSimTimingAudit $streams $corners[0].sdf @{maxZeroedLimits=2}
    if ($partial.status -cne 'passed' -or $null -ne $partial.counts.zeroedLimits -or $unscoped.status -cne 'unavailable') {
        throw 'An aggregate warning cannot certify a scoped zeroed-limit budget.'
    }
    $streams.arguments = @('+no_tchk_msg')
    if ((Get-RtlModelSimTimingAudit $streams $corners[0].sdf @{maxViolations=0}).status -cne 'unavailable') {
        throw 'Suppressed ModelSim timing messages cannot certify a runtime limit.'
    }
    Write-Host 'PASS Enforces scoped warnings and detects truncated or suppressed timing evidence'

    foreach ($setting in @(@{}, @{maxZeroedLimits=-1}, @{maxViolations='0'}, @{limit=1})) {
        $message = try { $null = Read-RtlPangoSdfRuntimeSettings $setting } catch { $_.Exception.Message }
        if ($message -notmatch 'sdfRuntime') { throw 'Accepted an invalid runtime diagnostics budget.' }
    }
    $annotation = try {
        $null = Read-RtlNetlistSimulationSettings @{Synthesis=@{engine='pango'}} @{sdfRuntime=@{maxViolations=0}}
    } catch { $_.Exception.Message }
    if ($annotation -notmatch 'sdfRuntime requires Pango SDF') { throw 'A functional replay may not claim SDF runtime checks.' }
    Write-Host 'PASS Validates numeric runtime diagnostics budgets'

    $config = Join-Path $project 'runtime-late-phase.json'
    $settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
    if ($settings.parameters.RESET_DRIVE_PS -ne 63289) { throw 'The packaged phase exercise must drive the prescribed reset transition.' }
    $phaseCases = @(
        @{name='phase-short'; tap=6; phase=63289; exitCode=1; interval=284; limit=285},
        @{name='phase-boundary'; tap=6; phase=63288; exitCode=0; interval=285; limit=285},
        @{name='phase-repaired'; tap=5; phase=63289; exitCode=0; interval=301; limit=279}
    )
    $phase = @(foreach ($trial in $phaseCases) {
        $settings.parameters.RESET_DRIVE_PS = $trial.phase
        $rtlText = $source.Replace(".DELAY_STEP(7'd5)", ".DELAY_STEP(7'd$($trial.tap))")
        [IO.File]::WriteAllText($rtl, $rtlText)
        $replay = Invoke-Case $trial.name $trial.exitCode
        $lateSlow, $lateFast = $replay.initial.netlist.cornerRuns
        $selected = Get-Content -LiteralPath $lateSlow.sdf.coverage.path -Raw | ConvertFrom-Json -AsHashtable
        $site = $selected.requiredSetupHold[0].records[0]
        $trace = Read-RtlVcdTrace $lateSlow.waveform.path @("$pin.DI","$pin.RCLK") 32 66000 'ps'
        $data = $trace.signalTransitions["$pin.DI"] | Where-Object value -CEQ '1' | Select-Object -Last 1
        $clock = $trace.signalTransitions["$pin.RCLK"] | Where-Object value -CEQ '1' | Select-Object -Last 1
        $interval = ($clock.tick - $data.tick) / 1000
        if ($trace.timescale -cne '1fs' -or $clock.tick -ne 65353000 -or $interval -ne $trial.interval -or
            [int]$site.selectedSetup -ne $trial.limit -or $lateSlow.sdf.timescale -cne '1ps' -or
            $lateSlow.simulationParameters.parameters.RESET_DRIVE_PS -ne $trial.phase -or $lateFast.status -cne 'passed' -or
            ($trial.exitCode -eq 0 -and $replay.validation.status -cne 'passed') -or
            ($trial.exitCode -eq 1 -and ($replay.initial.netlist.reason -cne 'netlist_sdf_timing_violation' -or
                $lateSlow.waveform.setupEdges.status -cne 'matched' -or $replay.validation))) {
            throw "The prescribed Pango phase did not reproduce its local setup margin. $($replay.runDirectory)"
        }
        if ($trial.exitCode -eq 1) {
            $repairProject = Read-RtlProject $config
            $prompt = New-RtlRepairPrompt $repairProject $repairProject.RepairFiles $project $replay.initial.diagnostic `
                $replay.initial.firstError $null $lateSlow.waveform $replay.initial
            $payload = ($prompt -split '\r?\nProject inputs and diagnostic data:\r?\n', 2)[1] | ConvertFrom-Json -AsHashtable
            $observed = $payload.waveformContext.setupEdges
            if ($payload.waveformContext.traceBasis -cne 'timingCheck' -or $observed.status -cne 'matched' -or
                $observed.logLine -ne $lateSlow.sdf.runtime.firstViolation.logLine -or $observed.data.tick -ne $data.tick -or
                $observed.clock.tick -ne $clock.tick -or $observed.intervalFs -ne 284000 -or $observed.limitFs -ne 285000 -or
                $payload.netlistContext.sdf.sha256 -cne $lateSlow.sdf.sha256 -or
                $payload.elaborationParameters.RESET_DRIVE_PS -ne 63289) {
                throw 'The repair prompt lost the native setup pair, its routed SDF, or the frozen phase.'
            }
        }
        [ordered]@{ case=$trial.name; tap=$trial.tap; phasePs=$trial.phase; intervalPs=$interval; limitPs=$site.selectedSetup
            report=(Join-Path $replay.runDirectory 'summary.json'); vcd=$lateSlow.waveform.path; gtkw=$lateSlow.waveform.gtkwPath
            command=$lateSlow.waveform.openCommand; validation=$replay.validation.status }
    })
    Write-Host 'PASS Replays one ps either side of the native setup boundary and proves the repaired phase margin'
    Write-Host 'PASS Gives Codex the exact same-run edge pair, routed SDF digest and actual public phase'

    if ($EvidenceDir) {
        $evidence = [ordered]@{ good=(Join-Path $good.runDirectory 'summary.json'); late=(Join-Path $bad.runDirectory 'summary.json')
            strict=(Join-Path $strict.runDirectory 'summary.json'); setup=$edges; vcd=$slow.waveform.path
            gtkw=$slow.waveform.gtkwPath; command=$slow.waveform.openCommand; phase=$phase }
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $evidence -Depth 7))
        Write-Host "Evidence in $root"
    }
} finally {
    $env:PATH = $priorPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Apds-runtime-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
