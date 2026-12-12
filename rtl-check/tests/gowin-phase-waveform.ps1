#requires -Version 7.2
param([string]$GowinShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
if (-not $GowinShell) {
    $GowinShell = (Get-Command gw_sh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $GowinShell -or -not $ModelSimBin) { Write-Host 'SKIP Gowin phase waveform requires gw_sh and ModelSim.'; exit 0 }
. (Join-Path $kit 'lib/Check.ps1')

function Invoke-Phase([string]$Name, [int]$Phase, [int]$ExpectedExit) {
    $settings.regressions[0].plusArgs = @("+PHASE_PS=$Phase")
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 15))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 105 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $run = $report.initial.netlist.selectionRuns[0]
    if ($code -ne $ExpectedExit -or $report.initial.simulate.exitCode -ne 0 -or $run.case -cne 'ddr-phase' -or
        ($run.simulationParameters.plusArgs -join ',') -cne "+PHASE_PS=$Phase" -or
        $run.sdf.actualSelection -cne 'maximum' -or $run.sdf.coverage.status -cne 'passed' -or
        $run.waveform.nativeSignals.captured.Count -ne 6 -or $run.waveform.nativeSignals.missing.Count -ne 0 -or
        -not (Select-String -LiteralPath $run.check.simulate.stdout -Pattern '^# GOWIN_PHASE_PASS$' -Quiet)) {
        throw "$Name returned $code. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)"
    }
    return $report
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('gowin-phase-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
try {
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/gowin-ddr') -Destination $project -Recurse
    $config = Join-Path $project 'sdf-phase.json'
    $settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
    $settings.synthesis.executable = $GowinShell
    $settings.simulator.binDirectory = $ModelSimBin
    $settings.regressions[0].simulator.binDirectory = $ModelSimBin
    $protected = Get-FileHash -LiteralPath @('ddr_tx.sv','edges_phase_tb.sv','edges_timed_tb.sv','matrix_tb.sv' |
        ForEach-Object { Join-Path $project $_ })
    $scope = 'edges_phase_tb.dut.pads[0].driver'
    $clock = "$scope.CLK"
    $data = "$scope.D0"
    $cases = @(
        @{ kind='setup'; passing=-1803; failing=-1802; interval=44000; limit=45000; dataTick=144448000; boundaryTick=144447000 },
        @{ kind='hold'; passing=-1743; failing=-1744; interval=14000; limit=15000; dataTick=144506000; boundaryTick=144507000 }
    )
    $proof = foreach ($case in $cases) {
        $kind = $case.kind
        $control = Invoke-Phase "$kind-boundary" $case.passing 0
        $passing = $control.initial.netlist.selectionRuns[0]
        $trace = Read-RtlVcdTrace $passing.waveform.path @($clock,$data) 32 145000 'ps'
        if ($control.validation.status -cne 'passed' -or $passing.sdf.runtime.counts.violations -ne 0 -or
            -not (Select-String -LiteralPath $control.validation.cases[0].check.simulate.stdout -SimpleMatch 'DDR_MATRIX transitions=1024 frames=2048 edges=4096' -Quiet) -or
            -not ($trace.signalTransitions[$clock] | Where-Object { $_.tick -eq 144492000 -and $_.value -ceq '1' }) -or
            -not ($trace.signalTransitions[$data] | Where-Object { $_.tick -eq $case.boundaryTick -and $_.value -ceq '1' })) {
            throw "The $kind boundary must pass independent acceptance with the expected local transitions. $($control.runDirectory)"
        }

        $short = Invoke-Phase "$kind-one-ps-short" $case.failing 1
        $replay = $short.initial.netlist.selectionRuns[0]
        $event = $replay.sdf.runtime.firstViolation
        $edges = $replay.waveform[$kind + 'Edges']
        $view = [IO.File]::ReadAllLines($replay.waveform.gtkwPath)
        $timestamp = '(?m)^//Created Time:[^\r\n]*'
        foreach ($artifact in @(@($passing.netlistPath, $replay.netlistPath), @($passing.sdf.path, $replay.sdf.path))) {
            $first = [IO.File]::ReadAllText($artifact[0]) -creplace $timestamp, ''
            $second = [IO.File]::ReadAllText($artifact[1]) -creplace $timestamp, ''
            if ($first -cne $second) { throw "The physical model changed between the $kind phase settings." }
        }
        if ($short.initial.netlist.reason -cne 'netlist_sdf_timing_violation' -or $short.validation -or
            $passing.testInputSha256 -cne $replay.testInputSha256 -or $event.check -cne $kind -or
            $replay.waveform.traceBasis -cne 'timingCheck' -or $edges.status -cne 'matched' -or
            $edges.log -cne $event.log -or $edges.logLine -ne $event.logLine -or
            $edges.intervalFs -ne $case.interval -or $edges.limitFs -ne $case.limit -or
            $edges.clock.signal -cne $clock -or $edges.clock.tick -ne 144492000 -or
            $edges.clock.before -cne '0' -or $edges.clock.after -cne '1' -or
            $edges.data.signal -cne $data -or $edges.data.tick -ne $case.dataTick -or
            $edges.data.before -cne '0' -or $edges.data.after -cne '1' -or
            $view -cnotcontains $clock -or $view -cnotcontains $data -or $view -ccontains 'edges_phase_tb.dut.pads[1].driver.CLK') {
            throw "The one-ps $kind violation must match the clock and data in the same maximum-delay run. $($short.runDirectory)"
        }
        Write-Host "PASS Checks the $kind limit and aligns both native pins on the one-ps-short run"
        [ordered]@{ check=$kind; passingPhase=$case.passing; failingPhase=$case.failing
            control=(Join-Path $control.runDirectory 'summary.json'); report=(Join-Path $short.runDirectory 'summary.json')
            edges=$edges; vcd=$replay.waveform.path; gtkw=$replay.waveform.gtkwPath; command=$replay.waveform.openCommand }
    }
    foreach ($file in $protected) {
        if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash) { throw "A practice input changed: $($file.Path)." }
    }
    if ($EvidenceDir) {
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject @($proof) -Depth 8))
        Write-Host "Evidence in $root"
    }
} finally {
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Agowin-phase-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
