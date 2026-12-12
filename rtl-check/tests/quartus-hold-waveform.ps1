#requires -Version 7.2
param([string]$QuartusMap, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
if (-not $QuartusMap) { $QuartusMap = (Get-Command quartus_map -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $QuartusMap -or -not $ModelSimBin) { Write-Host 'SKIP Quartus HOLD waveform requires Quartus II and ModelSim.'; exit 0 }
. (Join-Path $kit 'lib/Check.ps1')

$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('hold-waveform-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project = Join-Path $root 'project'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/ram-blocks') -Destination $project -Recurse
$config = Join-Path $project 'quartus-hold-phase.json'
$settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
$settings.synthesis.executable = $QuartusMap
$settings.regressions[0].simulator.binDirectory = $ModelSimBin
$protected = Get-FileHash -LiteralPath @('bank_hold_phase_tb.sv','bank_tb.sv','bank_matrix_tb.sv','quartus-bank-timing.sdc','quartus_byte_bank.sv' |
    ForEach-Object { Join-Path $project $_ })

function Invoke-Phase([string]$Case, [int]$Phase, [int]$ExpectedExit, [string]$ExpectedCase = 'hold-phase') {
    $settings.regressions[0].plusArgs = @("+PHASE_PS=$Phase")
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 16))
    $json = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Case) -TimeoutSeconds 105 -Json
    $code = $LASTEXITCODE
    $report = ($json -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit -or $report.initial.timing.status -cne 'passed' -or
        $report.initial.fit.ramBlocks.counts.M9K.used -ne 1 -or $report.initial.netlist.case -cne $ExpectedCase) {
        throw "Unexpected response for phase $Phase. $($report.error) $($report.runDirectory)"
    }
    return $report
}

$control = Invoke-Phase 'boundary' -5191 0
$models = $control.initial.netlist.cornerRuns
$scope = 'bank_hold_phase_tb.dut.storage|auto_generated|ram_block1a0.we_a_register'
$clock = "$scope.clk"
$data = "$scope.d"
$trace = Read-RtlVcdTrace $models[0].waveform.path @($clock,$data) 32 143000 'ps'
if (($models.status -join ',') -cne 'passed,passed,passed' -or $models[0].sdf.runtime.counts.violations -ne 0 -or
    $models[0].waveform.nativeSignals.captured.Count -ne 4 -or $models[0].waveform.nativeSignals.missing.Count -ne 0 -or
    -not ($trace.signalTransitions[$clock] | Where-Object { $_.tick -eq 142544000 -and $_.value -ceq '1' }) -or
    -not ($trace.signalTransitions[$data] | Where-Object { $_.tick -eq 142731000 -and $_.value -ceq '0' }) -or
    $control.validation.status -cne 'passed' -or $control.waveformAcceptance.status -cne 'ready' -or
    -not (Select-String -LiteralPath $control.validation.cases[0].check.simulate.stdout -SimpleMatch 'BANK_MATRIX addresses=256 masks=4 checks=4352' -Quiet)) {
    throw 'Exact 187 ps hold did not reach the original independent acceptance with native pin evidence.'
}
Write-Host 'PASS Replays the physical 187 ps HOLD boundary and completes independent acceptance'

$short = Invoke-Phase 'one-ps-short' -5192 1
$gate = $short.initial.netlist
$first = $gate.cornerRuns[0]
$edges = $first.waveform.holdEdges
$check = $first.sdf.runtime.firstViolation
if ($gate.reason -cne 'netlist_sdf_timing_violation' -or ($gate.cornerRuns.status -join ',') -cne 'failed,passed,passed' -or
    $first.waveform.traceBasis -cne 'timingCheck' -or $edges.status -cne 'matched' -or $edges.intervalFs -ne 186000 -or $edges.limitFs -ne 187000 -or
    $edges.log -cne $check.log -or $edges.logLine -ne $check.logLine -or
    $edges.clock.signal -cne $clock -or $edges.clock.tick -ne 142544000 -or $edges.clock.before -cne '0' -or $edges.clock.after -cne '1' -or
    $edges.data.signal -cne $data -or $edges.data.tick -ne 142730000 -or $edges.data.before -cne '1' -or $edges.data.after -cne '0' -or
    $short.validation -or $short.waveformAcceptance.status -ceq 'ready' -or
    -not ([IO.File]::ReadAllText($first.waveform.gtkwPath).Contains($data + '[0]'))) {
    throw 'The same-run VCD did not establish both exact local events from the Hold warning.'
}
Write-Host 'PASS Matches the local clock rise and write-enable fall for the native 186 ps violation'

$settings.synthesis.netlistSimulation.sdfCorners = @('Slow -6 1.2V 85 Model')
$packed = Invoke-Phase 'byte-enable' -4230 1
$vector = $packed.initial.netlist.cornerRuns[0].waveform.holdEdges
if ($vector.status -cne 'matched' -or $vector.intervalFs -ne 6000 -or $vector.clock.tick -ne 142547000 -or $vector.data.tick -ne 142553000 -or
    $vector.data.signal -cnotlike '*.byteena_a_register.d' -or $vector.data.before -cne '0001' -or $vector.data.after -cne '0000' -or
    $vector.data.transition -cne 'change') { throw 'The VCD did not retain all declared byte-enable bits at the real hold event.' }
Write-Host 'PASS Preserves the native packed byte-enable value across the timed transition'

$baselineSuite = $settings.regressions[0]
$baselineSuite.id = 'at-limit'
$alternate = @{} + $baselineSuite
$alternate.id = 'one-ps-short'
$alternate.top = 'bank_hold_late_tb'
$alternate.testbenches = @('bank_hold_late_tb.sv')
$alternate.plusArgs = @('+PHASE_PS=-5192')
$alternate.waveform = @{} + $baselineSuite.waveform
$alternate.waveform.signals = @($baselineSuite.waveform.signals | ForEach-Object { $_.Replace($baselineSuite.top, $alternate.top) })
$benchText = [IO.File]::ReadAllText((Join-Path $project $baselineSuite.testbenches[0]))
[IO.File]::WriteAllText((Join-Path $project $alternate.testbenches[0]), $benchText.Replace($baselineSuite.top, $alternate.top))
$settings.regressions += $alternate
$replay = $settings.synthesis.netlistSimulation
$replay.Remove('regression')
$replay.Remove('instance')
$replay.sdfCases = [ordered]@{'at-limit'="$($baselineSuite.top).dut";'one-ps-short'="$($alternate.top).dut"}
$config = Join-Path $project 'quartus-hold-cases.json'
$pair = Invoke-Phase 'both-hold-phases' -5191 1 'one-ps-short'
$pairGate = $pair.initial.netlist
$atLimit, $oneShort = $pairGate.cornerRuns
if ($pair.initial.regressionsPassed -ne 2 -or $pair.validation -or $pair.waveformAcceptance.status -ceq 'ready' -or
    $pairGate.reason -cne 'netlist_sdf_timing_violation' -or ($pairGate.cornerRuns.status -join ',') -cne 'passed,failed' -or
    ($pairGate.cornerRuns.case -join ',') -cne 'at-limit,one-ps-short' -or $atLimit.sdf.sha256 -cne $oneShort.sdf.sha256 -or
    $atLimit.exportedPath -cne $oneShort.exportedPath -or $atLimit.testInputSha256 -ceq $oneShort.testInputSha256 -or
    $oneShort.binding.instance -cne 'bank_hold_late_tb.dut' -or $oneShort.waveform.holdEdges.status -cne 'matched' -or
    $oneShort.waveform.holdEdges.intervalFs -ne 186000 -or $oneShort.waveform.holdEdges.limitFs -ne 187000 -or
    $oneShort.waveform.holdEdges.clock.signal -cne $clock.Replace('bank_hold_phase_tb','bank_hold_late_tb')) {
    throw 'The two explicit Quartus bindings must share the routed corner and retain the correct late hold violation.'
}
Write-Host 'PASS Reuses the routed Quartus corner for separate public DUT instances and identifies the failing case'

$fourState = [IO.Directory]::CreateDirectory((Join-Path $root 'four-state')).FullName
$dump = @'
$timescale 1ps $end
$scope module tb $end
$scope module reg0 $end
$var wire 1 ! clk $end
$var wire 2 # d [0:1] $end
$upscope $end
$upscope $end
$enddefinitions $end
#0
$dumpvars
0!
bx1 #
$end
#6
1!
#7
bz1 #
'@
[IO.File]::WriteAllText((Join-Path $fourState 'timing.vcd'), $dump)
$point = @{ check='hold'; instance='/tb/reg0'; log='native.log'; logLine=1; simulationTime=7; simulationTimeUnit='ps'; intervalFs=1000; limitFs=2000;
    edges=@(@{event='posedge clk';time=6;unit='ps'}, @{event='d[0]';time=7;unit='ps'}) }
$trial = @{ sdf=@{runtime=@{firstViolation=$point}} }
$nativePins = [ordered]@{'tb.reg0.clk'='/tb/reg0/clk';'tb.reg0.d'='/tb/reg0/d'}
Add-RtlSdfWaveform $trial @{firstError=$null} @{signals=@('tb.reg0.clk');maxEvents=32} $fourState -NativePins $nativePins
$aligned = $trial.waveform.holdEdges
if ($aligned.status -cne 'matched' -or $aligned.data.before -cne 'x' -or $aligned.data.after -cne 'z' -or $aligned.data.transition -cne 'change') {
    throw 'The first four-state transition or ascending packed bit selection was lost.'
}
$point.edges[0].time = 5
$point.intervalFs = 2000
Add-RtlSdfWaveform $trial @{firstError=$null} @{signals=@('tb.reg0.clk');maxEvents=32} $fourState -NativePins $nativePins
if ($trial.waveform.status -cne 'captured' -or $trial.waveform.holdEdges.status -cne 'unavailable' -or $trial.waveform.holdEdges.clock.transition) {
    throw 'A missing exact edge must leave the GTKWave view and withhold timing alignment.'
}
foreach ($file in $protected) {
    if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash) { throw "Changed phase exercise input: $($file.Path)" }
}
Write-Host 'PASS Keeps X/Z on the first measured edge and refuses a mismatched native time'

if ($EvidenceDir) {
    $report = [ordered]@{ control=Join-Path $control.runDirectory 'summary.json'; short=Join-Path $short.runDirectory 'summary.json';
        packed=Join-Path $packed.runDirectory 'summary.json'; cases=Join-Path $pair.runDirectory 'summary.json';
        held=$edges; byteEnable=$vector; vcd=$first.waveform.path;
        gtkw=$first.waveform.gtkwPath; command=$first.waveform.openCommand; protected=@($protected | Select-Object Path,Hash) }
    [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $report -Depth 10))
}
