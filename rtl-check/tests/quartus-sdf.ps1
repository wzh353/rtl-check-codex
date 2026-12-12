#requires -Version 7.2
param([string]$QuartusMap, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
if (-not $QuartusMap) { $QuartusMap=(Get-Command quartus_map -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
if (-not $ModelSimBin) {
    $vsim=Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin=Split-Path -Parent $vsim.Source }
}
if (-not $QuartusMap -or -not $ModelSimBin) { Write-Host 'SKIP Quartus SDF replay requires Quartus II and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$ExpectedCode) {
    [IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $settings -Depth 16))
    $text=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 100 -Json
    $code=$LASTEXITCODE
    $report=($text -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedCode) { throw "$Name returned $code. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)" }
    $report
}

function Invoke-HoldGapReplay([string]$Directory, $Replay, [int]$Line) {
    $work = [IO.Directory]::CreateDirectory((Join-Path $Directory 'work')).FullName
    $source = $Replay.check.simulate.workingDirectory
    Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $source) 'models') -Destination (Join-Path $Directory 'models') -Recurse
    [IO.File]::Copy($Replay.netlistPath, (Join-Path $Directory 'timing-bound.vo'))
    foreach ($file in Get-ChildItem -LiteralPath $source -File) { [IO.File]::Copy($file.FullName, (Join-Path $work $file.Name)) }
    $lines = [Collections.Generic.List[string]]::new([IO.File]::ReadAllLines($Replay.sdf.path))
    if ($lines[$Line - 2].Trim() -cne '(TIMINGCHECK' -or $lines[$Line - 1].Trim() -cnotmatch '^\(HOLD d \(posedge clk\)' -or
        $lines[$Line].Trim() -cne ')') { throw 'Expected one exported HOLD in this TIMINGCHECK block.' }
    $lines.RemoveRange($Line - 2, 3)
    $path = Join-Path $Directory 'quartus-timing.sdf'
    [IO.File]::WriteAllLines($path, $lines)
    foreach ($stage in 'library','compile','simulate') {
        $command = $Replay.check[$stage]
        $result = Invoke-RtlProcess $command.executable ([string[]]$command.arguments) $work (Join-Path $Directory $stage) 45
        if ($result.exitCode -ne 0) { throw "The native hold-gap trial failed during $stage. $($result.stdout)" }
    }
    if (-not (Select-String -LiteralPath $result.stdout -SimpleMatch 'BANK_TIMING_PASS samples=5' -Quiet)) {
        throw 'The original timed bench must pass in both missing-HOLD trials.'
    }
    return @{ path=$path; sha256=(Get-FileHash -LiteralPath $path).Hash; instance=$Replay.binding.instance;
        coverageReport=Join-Path $Directory 'sdf-report.txt'; selection='maximum'; stdout=$result.stdout }
}

$base=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('quartus-sdf-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project=Join-Path $root 'project'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/ram-blocks') -Destination $project -Recurse
$config=Join-Path $project 'quartus-timing.json'
$settings=Get-Content -LiteralPath $config -Raw|ConvertFrom-Json -AsHashtable
$settings.synthesis.executable=$QuartusMap
$settings.regressions[0].simulator.binDirectory=$ModelSimBin
$testbench='bank_timing_tb.sv'
$benchSha=(Get-FileHash -LiteralPath (Join-Path $project $testbench)).Hash
$constraints=Join-Path $project 'quartus-bank-timing.sdc'
$sdcSha=(Get-FileHash -LiteralPath $constraints).Hash
$expected=@('Slow -6 1.2V 85 Model','Slow -6 1.2V 0 Model','Fast -M 1.2V 0 Model')
$control=Invoke-Case 'control' 0
$gate=$control.initial.netlist
$replays=$gate.cornerRuns
$manifest=$gate.cornerManifest
if ($control.status -cne 'passed' -or $control.initial.timing.status -cne 'passed' -or
    $control.initial.fit.ramBlocks.counts.M9K.used -ne 1 -or $control.validation.status -cne 'passed' -or
    $control.waveformAcceptance.status -cne 'ready' -or $gate.status -cne 'passed' -or $gate.case -cne 'native-timing' -or
    ($replays.requestedCorner -join ',') -cne ($expected -join ',') -or ($replays.sdf.corner -join ',') -cne ($expected -join ',') -or
    ($replays.sdf.status -join ',') -cne 'applied,applied,applied' -or ($replays.status -join ',') -cne 'passed,passed,passed' -or
    ($replays.sdf.temperatureC -join ',') -cne '85,0,0' -or
    -not (Select-String -LiteralPath $control.validation.cases[0].check.simulate.stdout -SimpleMatch 'BANK_MATRIX addresses=256 masks=4 checks=4352' -Quiet) -or
    $manifest.sha256 -cne (Get-FileHash -LiteralPath $manifest.path).Hash) {
    throw 'The fitted Quartus RAM did not keep every native corner and pass the original validation.'
}
foreach ($replay in $replays) {
    if ($replay.sdf.sha256 -cne (Get-FileHash -LiteralPath $replay.exportedSdfPath).Hash -or
        $replay.netlistSha256 -cne (Get-FileHash -LiteralPath $replay.netlistPath).Hash -or
        $replay.exportedSha256 -cne (Get-FileHash -LiteralPath $replay.exportedPath).Hash -or
        $replay.sdf.actualSelection -cne 'maximum' -or $replay.binding.instance -cne 'bank_timing_tb.dut' -or
        -not (Select-String -LiteralPath $replay.exportedPath -SimpleMatch '$sdf_annotate' -Quiet) -or
        (Select-String -LiteralPath $replay.netlistPath -SimpleMatch '$sdf_annotate' -Quiet) -or
        $replay.waveform.status -cne 'captured' -or -not [IO.File]::Exists($replay.waveform.gtkwPath) -or
        (Get-FileHash -LiteralPath (Join-Path $replay.check.simulate.workingDirectory $testbench)).Hash -cne $benchSha) {
        throw "Invalid netlist, SDF, testbench or waveform binding for $($replay.requestedCorner)."
    }
}
Write-Host 'PASS Replays the three declared Quartus timing models and accepts the same one-M9K design'
if (($replays.sdf.coverage.requiredHold.value -join ',') -cne '187,169,104' -or
    @($replays | Where-Object { $_.sdf.coverage.status -cne 'passed' -or $_.sdf.coverage.requiredHold[0].gapLines.Count -or
        $_.sdf.coverage.requiredHold[0].timescale -cne '1ps' -or $_.sdf.coverage.requiredHold[0].line -le 0 }).Count) {
    throw 'The exact write-enable HOLD must pass with the declared native limit in each model.'
}
Write-Host 'PASS Verifies the scoped write-enable HOLD at 187, 169 and 104 ps in the three Quartus models'

$timed=$settings.synthesis.netlistSimulation
$timed.sdfCorners=@($expected[2],$expected[1])
$settings.synthesis.timing.minSetupSlackNs=5
$limited=Invoke-Case 'setup-budget' 1
$runs=$limited.initial.netlist.cornerRuns
if ($limited.initial.stage -cne 'timing' -or $limited.initial.timing.reason -cne 'slack_violation' -or
    -not $limited.initial.netlist.diagnosticOnly -or $limited.validation -or $limited.waveformAcceptance.status -ceq 'ready' -or
    ($runs.requestedCorner -join ',') -cne ($timed.sdfCorners -join ',') -or
    ($runs.sdf.temperatureC -join ',') -cne '0,0' -or ($runs.status -join ',') -cne 'passed,passed') {
    throw 'Selected Quartus models did not retain their order and the measured TimeQuest failure.'
}
Write-Host 'PASS Replays the requested models in order and keeps measured TimeQuest failure as the gate'

$timed.sdfCorners=@('Slow -6 1.2V 25 Model')
$settings.synthesis.timing.minSetupSlackNs=0
$unavailable=Invoke-Case 'unknown-corner' 2
if ($unavailable.initial.stage -cne 'netlist' -or $unavailable.initial.netlist.reason -cne 'netlist_sdf_corner_unavailable' -or
    ($unavailable.initial.netlist.cornerManifest.corners -join ',') -cne ($expected -join ',') -or $unavailable.initial.netlist.check) {
    throw 'Quartus substituted a timing corner that was not requested.'
}
Write-Host 'PASS Requires the exact requested corner and lists the actual Quartus models when it is missing'
$timed.Remove('sdfCorners')

$rtl=Join-Path $project 'quartus_byte_bank.sv'
$original=[IO.File]::ReadAllText($rtl)
$fault=$original.Replace('.read_during_write_mode_mixed_ports("OLD_DATA")','.read_during_write_mode_mixed_ports("DONT_CARE")')
if ($fault -ceq $original) { throw 'Expected a genuine mixed-port RAM mutation.' }
[IO.File]::WriteAllText($rtl,$fault)
$failed=Invoke-Case 'collision' 1
$bad=$failed.initial.netlist
$point=$bad.cornerRuns[0].firstError
if ($failed.initial.stage -cne 'netlist' -or $bad.reason -cne 'netlist_simulation_failed' -or
    $failed.initial.timing.status -cne 'passed' -or $failed.initial.fit.ramBlocks.counts.M9K.used -ne 1 -or
    $bad.diagnosticOnly -or $failed.validation -or $failed.waveformAcceptance.status -ceq 'ready' -or
    ($bad.cornerRuns.sdf.status -join ',') -cne 'applied,applied,applied' -or
    $point.inputFile -cne $testbench -or -not $point.fromTestbench -or
    $point.message -cne 'Write ones while reading old zero expected=0000 actual=xxxx' -or
    $bad.cornerRuns[0].waveform.trace.failureTick -ne 154550000 -or
    $bad.cornerRuns[0].waveform.trace.values['bank_timing_tb.rd_data'] -cne 'xxxxxxxxxxxxxxxx') {
    throw 'The chosen public timing bench did not reject the native mixed-port collision.'
}
Write-Host 'PASS Rejects the physical mixed-port collision at 154.550 ns with the original timing assertion'

. (Join-Path $kit 'lib/Check.ps1')
$cross=Join-Path $root 'swapped'
$null=[IO.Directory]::CreateDirectory($cross)
$wrong=[ordered]@{status='passed'; process=$gate.process; requestedCorner=$expected[0]; exportedSdfPath=$replays[1].exportedSdfPath}
Add-RtlRoutedSdfInput $wrong 'byte_bank' 'bank_timing_tb.dut' $cross 'Quartus' 'EP4CE22F17C6'
if ($wrong.reason -cne 'netlist_sdf_corner_mismatch' -or $wrong.sdf.corner -cne $expected[1] -or
    $wrong.sdf.status -cne 'wrong_corner') { throw 'The 0 C slow file was accepted as the 85 C slow file.' }
Write-Host 'PASS Rejects a valid slow SDF from a different physical temperature'

$ambiguous=Join-Path $root 'ambiguous.sft'
$sft=[IO.File]::ReadAllText($manifest.path)
[IO.File]::WriteAllText($ambiguous,$sft.Replace($expected[1],$expected[0]))
$diagnostic=try { $null=Read-RtlQuartusSdfManifest $ambiguous ([IO.Path]::GetDirectoryName($replays[0].exportedPath)) }
    catch { $_.Exception.Message }
if ($diagnostic -cnotlike '*declared*more than once*') { throw 'The manifest accepted two entries for one timing model.' }
if ((Get-FileHash -LiteralPath $constraints).Hash -cne $sdcSha -or
    (Get-FileHash -LiteralPath (Join-Path $project $testbench)).Hash -cne $benchSha) {
    throw 'A native timing check changed the protected SDC or testbench.'
}
Write-Host 'PASS Rejects ambiguous native timing entries and preserves the exact source constraints and bench'

$scope = $timed.sdfCoverage
$rule = $scope.requiredHold[0]
$replay = $replays[0]
$registers = @(Read-RtlSdfTimingChecks $replay.sdf.path @($rule.cellType) 'maximum' -StandaloneHold)
$write = ($registers | Where-Object instance -CEQ $rule.instance).records | Where-Object kind -CEQ 'HOLD'
$read = ($registers | Where-Object instance -CEQ $rule.instance.Replace('.we_a_register', '.re_b_register')).records | Where-Object kind -CEQ 'HOLD'
$withoutWrite = Invoke-HoldGapReplay (Join-Path $root 'without-write-hold') $replay $write.line
$withoutRead = Invoke-HoldGapReplay (Join-Path $root 'without-read-hold') $replay $read.line
$writeGap = Get-RtlPangoSdfCoverageAudit $withoutWrite $scope
$readGap = Get-RtlPangoSdfCoverageAudit $withoutRead $scope
if ($writeGap.counts.checks -ne 127 -or $writeGap.counts.checks -ne $readGap.counts.checks -or $writeGap.status -cne 'failed' -or
    $writeGap.requiredHold[0].reason -cne 'required_hold_uncovered' -or $writeGap.requiredHold[0].record -or
    $writeGap.requiredHold[0].unannotated.Count -ne 1 -or $writeGap.requiredHold[0].unannotated[0].text -cnotmatch 'HOLD: \(posedge clk &&& reset\), \(d\[0\]\):' -or
    $readGap.status -cne 'passed' -or $readGap.requiredHold[0].record.selectedHold -cne '187') {
    throw 'The native reports with equal totals did not distinguish the intended write-enable HOLD gap.'
}
Write-Host 'PASS Distinguishes write-enable and read-enable HOLD gaps with the same native coverage total'

$contradicted = @{} + $replay.sdf
$contradicted.coverageReport = $withoutWrite.coverageReport
$unsupported = Get-RtlPangoSdfCoverageAudit $contradicted $scope
if ($unsupported.status -cne 'failed' -or $unsupported.requiredHold[0].record.selectedHold -cne '187' -or
    $unsupported.requiredHold[0].unannotated.Count -ne 1) { throw 'The exported record cannot override a missing native HOLD.' }
Write-Host 'PASS Rejects a reported native HOLD gap even when its SDF record exists'

[IO.File]::WriteAllText($rtl, $original.Replace(') storage (', ') storage_alias ('))
$missingHold = Invoke-Case 'missing-hold-instance' 1
$blocked = $missingHold.initial.netlist
if ($missingHold.initial.stage -cne 'netlist' -or $blocked.reason -cne 'netlist_sdf_coverage_failed' -or
    $blocked.sdf.coverage.firstViolation.reason -cne 'required_hold_uncovered' -or $blocked.sdf.coverage.requiredHold[0].line -or
    $blocked.check.status -cne 'passed' -or $missingHold.initial.fit.ramBlocks.counts.M9K.used -ne 1 -or $missingHold.validation -or
    $missingHold.waveformAcceptance.status -ceq 'ready' -or $blocked.waveform.status -cne 'captured' -or
    $blocked.waveform.nativeSignals.captured.Count -ne 0 -or $blocked.waveform.nativeSignals.missing.Count -ne 2 -or
    -not ([IO.File]::ReadAllText($blocked.waveform.gtkwPath).Contains('bank_timing_tb.clk'))) {
    throw 'A missing native HOLD instance must block acceptance and preserve the public waveform.'
}
Write-Host 'PASS Blocks the renamed physical RAM instance after the original timed bench passes'

$config = Join-Path $project 'quartus-byte-masks.json'
$settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
$settings.synthesis.executable = $QuartusMap
foreach ($suite in $settings.regressions) { $suite.simulator.binDirectory = $ModelSimBin }
$maskBench = Join-Path $project 'bank_mask_timing_tb.sv'
$maskBenchSha = (Get-FileHash -LiteralPath $maskBench).Hash
[IO.File]::WriteAllText($rtl, $original)
$masksControl = Invoke-Case 'byte-masks-control' 0
$maskRuns = $masksControl.initial.netlist.cornerRuns
if ($masksControl.initial.timing.status -cne 'passed' -or $masksControl.validation.status -cne 'passed' -or
    $masksControl.initial.fit.ramBlocks.counts.M9K.used -ne 1 -or ($maskRuns.status -join ',') -cne 'passed,passed,passed,passed,passed,passed' -or
    ($maskRuns.case -join ',') -cne 'native-timing,native-timing,native-timing,byte-masks,byte-masks,byte-masks' -or
    ($maskRuns.binding.instance -join ',') -cne 'bank_timing_tb.dut,bank_timing_tb.dut,bank_timing_tb.dut,bank_mask_timing_tb.dut,bank_mask_timing_tb.dut,bank_mask_timing_tb.dut') {
    throw 'Both native benches must pass all slow and fast models before independent acceptance.'
}
Write-Host 'PASS Preserves old data on masked collisions and both independent byte lanes in all Quartus SDF corners'

$swappedMask = $original.Replace('.byteena_a(wr_mask)', '.byteena_a({wr_mask[0], wr_mask[1]})')
if ($swappedMask -ceq $original) { throw 'Expected a genuine change to the native byte enables.' }
[IO.File]::WriteAllText($rtl, $swappedMask)
$masksFault = Invoke-Case 'swapped-byte-masks' 1
$maskFailure = $masksFault.initial.netlist
$maskValues = $maskFailure.waveform.trace.values
if ($masksFault.initial.stage -cne 'netlist' -or $masksFault.initial.timing.status -cne 'passed' -or $masksFault.validation -or
    $maskFailure.case -cne 'byte-masks' -or ($maskFailure.cornerRuns.status -join ',') -cne 'passed,passed,passed,failed,failed,failed' -or
    $maskFailure.firstError.inputFile -cne 'bank_mask_timing_tb.sv' -or $maskFailure.firstError.line -ne 32 -or
    $maskFailure.firstError.simulationTime -ne 194550 -or $maskFailure.firstError.simulationTimeUnit -cne 'ps' -or
    $maskValues['bank_mask_timing_tb.rd_data'] -cne '1101100101011100' -or
    $maskValues['bank_mask_timing_tb.expected_at_edge'] -cne '1010000100111110' -or
    (Get-FileHash -LiteralPath $constraints).Hash -cne $sdcSha -or
    (Get-FileHash -LiteralPath $maskBench).Hash -cne $maskBenchSha) {
    throw 'Swapping the physical byte enables must fail the mask bench with the exact original waveform sample.'
}
Write-Host 'PASS Finds swapped M9K byte enables at 194.550 ns while the full-word SDF bench continues passing'

if ($EvidenceDir) {
    $proof = [ordered]@{ control=(Join-Path $control.runDirectory 'summary.json'); diagnostic=(Join-Path $limited.runDirectory 'summary.json')
        collision=(Join-Path $failed.runDirectory 'summary.json'); unavailable=(Join-Path $unavailable.runDirectory 'summary.json')
        swapped=$wrong; cornerManifest=$manifest; testbenchSha=$benchSha; sdcSha=$sdcSha;
        missingHold=(Join-Path $missingHold.runDirectory 'summary.json'); writeHoldTrial=$withoutWrite; readHoldTrial=$withoutRead;
        byteMasksControl=(Join-Path $masksControl.runDirectory 'summary.json'); byteMasksFault=(Join-Path $masksFault.runDirectory 'summary.json');
        byteMasksView=$maskFailure.waveform.gtkwPath }
    [IO.File]::WriteAllText((Join-Path $root 'evidence.json'),(ConvertTo-Json -InputObject $proof -Depth 14))
}

