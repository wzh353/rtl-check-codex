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
if (-not $GowinShell -or -not $ModelSimBin) { Write-Host 'SKIP Gowin SDF retry requires gw_sh and ModelSim.'; exit 0 }
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')

$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('gowin-retry-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$projectDirectory = Join-Path $root 'project'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/gowin-ddr') -Destination $projectDirectory -Recurse
$config = Join-Path $projectDirectory 'sdf-repair-cases.json'
$settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
$settings.synthesis.executable = $GowinShell
$settings.synthesis.netlistSimulation.sdfCases = [ordered]@{
    'valid-gating'='edges_timed_tb.dut'
    'phase-probe'='edges_phase_tb.dut'
}
foreach ($suite in $settings.regressions) { $suite.simulator.binDirectory = $ModelSimBin }
[IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 18))
$source = Join-Path $projectDirectory 'ddr_tx.sv'
$fault = '.D0(rising_data[lane])'
$fix = '.D0(pair[lane])'
[IO.File]::WriteAllText($source, [IO.File]::ReadAllText($source).Replace($fix, $fault))
$protected = Get-FileHash -LiteralPath @('ddr_tx.sv','edges_tb.sv','edges_phase_tb.sv','edges_timed_tb.sv','matrix_tb.sv','sdf-repair-cases.json' |
    ForEach-Object { Join-Path $projectDirectory $_ })

$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root 'baseline-check') -TimeoutSeconds 100 -Json
$exit = $LASTEXITCODE
$baselineCheck = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
$native = $baselineCheck.initial.netlist
if ($exit -ne 1 -or $baselineCheck.initial.stage -cne 'netlist' -or $native.case -cne 'valid-gating' -or
    $native.binding.instance -cne 'edges_timed_tb.dut' -or $native.firstError.scope -cne 'edges_timed_tb' -or
    $native.firstError.line -ne 36 -or $native.firstError.simulationTime -ne 196 -or $native.firstError.simulationTimeUnit -cne 'ns' -or
    ($native.selectionRuns.status -join ',') -cne 'failed,passed' -or $baselineCheck.validation) {
    throw "Only the named gate case must fail at 196 ns. $($baselineCheck.runDirectory)"
}

$project = Read-RtlProject $config
foreach ($suite in $project.Regressions) { Initialize-RtlModelSimTools $suite.Simulator }
$project.Synthesis.executable = Find-RtlVendorExecutable $project.Synthesis
Initialize-RtlGowinNetlistSimulation $project.Synthesis
$baseline = Join-Path $baselineCheck.runDirectory 'baseline'
$compiler = Find-RtlExecutable 'iverilog'
$simulator = Find-RtlExecutable 'vvp'
$summary = @{status='failed';initial=$baselineCheck.initial;inputSha256=$baselineCheck.inputSha256;runDirectory=$root;
    attempts=[Collections.Generic.List[object]]::new();applied=$false;validation=$null;stopReason=$null}

# Model responses are scripted. Each candidate still goes through native routing and SDF replay.
$rejectedEdits = @(
    @{path='ddr_tx.sv';before='    genvar lane;';after=@'
    reg [3:0] capture, delayed;
    always @(posedge clk) begin
        capture <= pair;
        delayed <= capture;
    end
    genvar lane;
'@}
    @{path='ddr_tx.sv';before=$fault;after='.D0(delayed[lane])'}
    @{path='ddr_tx.sv';before='.D1(pair[lane+2])';after='.D1(delayed[lane+2])'}
)
$phaseRegression = @{path='ddr_tx.sv';before=$fault;after='.D0(pair[(lane == 0) ? lane : lane+2])'}
$annotationEdits = @(
    @{path='ddr_tx.sv';before='    genvar lane;';after=@'
    reg [3:0] capture, delayed, pad_pair;
    always @(posedge clk) begin
        capture <= pair;
        delayed <= capture;
    end
    always @(negedge clk) pad_pair <= delayed;
    genvar lane;
'@}
    @{path='ddr_tx.sv';before=$fault;after='.D0(pad_pair[lane])'}
    @{path='ddr_tx.sv';before='.D1(pair[lane+2])';after='.D1(pad_pair[lane+2])'}
)
$proposals = @(
    @{explanation='Add a rising-edge pipeline';edits=$rejectedEdits}
    @{explanation='Change the upper lane to the other half';edits=@($phaseRegression)}
    @{explanation='Add a falling-edge register to the pad pair';edits=$annotationEdits}
    @{explanation='Restore the valid-gated rising half';edits=@(@{path='ddr_tx.sv';before=$fault;after=$fix})}
)
$prompts = [Collections.Generic.List[object]]::new()
$retrySources = [Collections.Generic.List[string]]::new()
$nativeProcess = (Get-Item -LiteralPath 'Function:Invoke-RtlProcess').ScriptBlock
$resolveExecutable = (Get-Item -LiteralPath 'Function:Find-RtlExecutable').ScriptBlock
function Find-RtlExecutable([string]$Name) {
    if ($Name -ceq 'codex') { return 'codex' }
    return & $resolveExecutable $Name
}
function Invoke-RtlProcess([string]$Executable, [string[]]$Arguments, [string]$WorkingDirectory,
                          [string]$LogPrefix, [int]$TimeoutSeconds, [string]$InputText = '',
                          [System.Collections.IDictionary]$Environment) {
    if ($Executable -cne 'codex') { return & $nativeProcess @PSBoundParameters }
    $payload = ($InputText -split '\r?\nProject inputs and diagnostic data:\r?\n', 2)[1] | ConvertFrom-Json -AsHashtable
    $prompts.Add($payload)
    $retrySources.Add([IO.File]::ReadAllText((Join-Path $WorkingDirectory 'ddr_tx.sv')))
    $response = $Arguments[[array]::IndexOf($Arguments,'--output-last-message')+1]
    [IO.File]::WriteAllText($response, (ConvertTo-Json -InputObject $proposals[$prompts.Count-1] -Depth 6))
    return @{timedOut=$false;exitCode=0;arguments=$Arguments}
}
function Write-RtlProgress([string]$Message, [string]$Stage) {}

Invoke-RtlRepair $project $summary $baseline @('ddr_tx.sv') $compiler $simulator (Join-Path $kit 'repair-response.schema.json') 100 15 4 ''
$discarded = $summary.attempts[0].check
$discardedError = $discarded.netlist.firstError
if (($summary.attempts.status -join ',') -cne 'regressed,regressed,regressed,passed' -or ($summary.attempts.baseRound -join ',') -cne '0,0,0,0' -or
    $discardedError.simulationTime -ne 116 -or $discardedError.line -ne 36 -or $discardedError.scope -cne 'edges_timed_tb' -or
    ($retrySources | Where-Object { $_ -cne $retrySources[0] }) -or $summary.status -cne 'repaired' -or $summary.applied -or
    $summary.validation.status -cne 'passed' -or ($summary.attempts[-1].check.netlist.selectionRuns.status -join ',') -cne 'passed,passed') {
    throw "The earlier failure must be discarded and the next edit must pass all checks. $root"
}
Write-Host 'PASS Rolls back a routed DDR candidate that fails the same assertion earlier and independently verifies the next edit'

$rejected = $prompts[1].rejectedCandidate
if ($rejected.errorContext.path -cne 'edges_timed_tb.sv' -or $rejected.errorContext.errorLine -ne 36 -or
    -not $rejected.errorContext.text.Contains('Rising half frame=') -or
    (ConvertTo-Json -InputObject $rejected.edits -Depth 6 -Compress) -cne (ConvertTo-Json -InputObject $rejectedEdits -Depth 6 -Compress) -or
    [IO.File]::Exists((Join-Path $root '01-repair/work/edges_timed_tb.sv')) -or
    -not [IO.File]::Exists((Join-Path $discarded.netlist.check.simulate.workingDirectory 'edges_timed_tb.sv'))) {
    throw 'The retry must include the rejected edits and the assertion excerpt from its named replay directory.'
}
Write-Host 'PASS Reads the rejected assertion from the named replay and supplies the exact rejected edits on retry'

$pin = 'edges_timed_tb.dut.pads[1].driver.D0'
$clock = 'edges_timed_tb.dut.pads[1].driver.CLK'
$context = $prompts[1].waveformContext
$header = Read-RtlWaveformAcceptanceVcd $native.waveform.path @($pin,$clock)
$view = [IO.File]::ReadAllLines($native.waveform.gtkwPath)
if ($prompts[1].netlistContext.case -cne 'valid-gating' -or $context.failureTick -ne 196000000 -or
    $context.values[$pin] -cne '1' -or $context.values[$clock] -cne '1' -or
    $header.variables[$pin].viewName -cnotin $view -or $header.variables[$clock].viewName -cnotin $view) {
    throw 'The original assertion waveform must retain its true captured DDR pins in the prompt and saved view.'
}
Write-Host 'PASS Keeps the native ODDR clock and data pin values at the retained assertion in GTKWave and the prompt'

# Use the captured failure as a control and vary one member of its replay identity at a time.
$copy = ConvertTo-Json -InputObject @{stage='netlist';netlist=$discarded.netlist} -Depth 30 -Compress
$different = @(
    { param($r) $r.netlist.firstError.scope = 'edges_timed_tb.other_assertion' },
    { param($r) $r.netlist.firstError.line = 46 },
    { param($r) $r.netlist.case = 'phase-probe' },
    { param($r) $r.netlist.requestedSelection = 'minimum' },
    { param($r) $r.netlist.binding.instance = 'edges_timed_tb.other_dut' },
    { param($r) $r.netlist.simulationParameters.plusArgs = @('+DDR_SEED=42') },
    { param($r) $r.netlist.libraries[0].sha256 = ('F' * 64) },
    { param($r) $r.netlist.testInputSha256 = 'different input snapshot' }
)
foreach ($change in $different) {
    $other = $copy | ConvertFrom-Json -AsHashtable
    & $change $other
    if (Test-RtlEarlierFailure $baselineCheck.initial $other) { throw 'Compared assertion times from different replay identities.' }
}
$equivalentUnits = $copy | ConvertFrom-Json -AsHashtable
$equivalentUnits.netlist.firstError.simulationTime = 116000
$equivalentUnits.netlist.firstError.simulationTimeUnit = 'ps'
if (-not (Test-RtlEarlierFailure $baselineCheck.initial $equivalentUnits)) { throw 'Earlier failure must compare times in equivalent units.' }
foreach ($file in $protected) {
    if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash) { throw "Repair changed the original file $($file.Path)." }
}
Write-Host 'PASS Compares only the same assertion and replay identity and preserves all original inputs'

$mixed = $summary.attempts[1].check.netlist
$lost = $prompts[2].rejectedCandidate
if ($mixed.case -cne 'valid-gating' -or ($mixed.selectionRuns.status -join ',') -cne 'failed,failed' -or
    $mixed.selectionRuns[1].firstError.simulationTime -ne 236 -or $lost.netlistReplay.case -cne 'phase-probe' -or
    $lost.netlistReplay.instance -cne 'edges_phase_tb.dut' -or $lost.errorContext.path -cne 'edges_phase_tb.sv' -or
    -not $lost.errorContext.text.Contains('Other DDR lane rising bit') -or $lost.edits[0].after -cne $phaseRegression.after -or
    $summary.attempts[1].regressedReplay.case -cne 'phase-probe' -or $prompts[2].waveformContext.failureTick -ne 196000000) {
    throw 'A newly failing replay must be disclosed even when another failed case appears first.'
}
$changedPhase = ConvertTo-Json -InputObject $mixed -Depth 35 -Compress | ConvertFrom-Json -AsHashtable
$changedPhase.selectionRuns[1].simulationParameters.plusArgs = @('+PHASE_PS=-6501')
if (Find-RtlRegressedNetlistReplay $native $changedPhase) { throw 'The named replay changed its phase and must be compared separately.' }
Write-Host 'PASS Preserves an earlier passing replay and identifies the real regression after the primary failed case'

$mismatch = $summary.attempts[2].check.netlist
$sdfRejection = $prompts[3].rejectedCandidate
if (($mismatch.selectionRuns.status -join ',') -cne 'error,error' -or $mismatch.sdf.status -cne 'failed' -or
    $sdfRejection.netlistReplay.reason -cne 'netlist_sdf_annotation_error' -or $sdfRejection.errorContext -or
    -not $sdfRejection.diagnostic.Contains('vsim-SDF-12090') -or -not $sdfRejection.edits[0].after.Contains('pad_pair') -or
    $summary.attempts[2].regressedReplay.reason -cne 'netlist_sdf_annotation_error' -or $prompts[3].waveformContext.failureTick -ne 196000000) {
    throw 'A routed SDF mismatch must be rejected while the original sample is retained for the next repair.'
}
Write-Host 'PASS Rejects a candidate-only ModelSim timing-model mismatch and retries the original RTL'

$rawLog = $mismatch.selectionRuns[0].check.elaborate.stdout
$otherLog = Join-Path $root 'unrelated-error.log'
[IO.File]::WriteAllText($otherLog, [IO.File]::ReadAllText($rawLog) + "`n# ** Error: (vsim-LIC-1) License checkout failed`n")
$controls = @(
    { param($n) $n.selectionRuns[0].reason = 'missing_netlist' }
    { param($n) $n.selectionRuns[0].check.elaborate.stdout = $otherLog }
    { param($n) $n.selectionRuns[0].check.elaborate.timedOut = $true }
    { param($n) $n.selectionRuns[0].libraries[0].sha256 = ('F' * 64) }
    { param($n) $n.selectionRuns[1].sdf.instance = 'edges_phase_tb.other_dut' }
)
$mismatchJson = ConvertTo-Json -InputObject $mismatch -Depth 35 -Compress
foreach ($change in $controls) {
    $other = $mismatchJson | ConvertFrom-Json -AsHashtable
    & $change $other
    if (Find-RtlCandidateSdfMismatch $native $other) { throw 'An unrelated tool failure qualified for candidate retry.' }
}
Write-Host 'PASS Leaves unrelated tool errors, timeout and changed device libraries out of candidate retry'

$proof = [ordered]@{retained=$native.firstError;discarded=$discardedError;case=$native.case;instance=$native.binding.instance;
    baselineReport=(Join-Path $baselineCheck.runDirectory 'summary.json');failedExcerpt=$rejected.errorContext;
    proposal=$summary.attempts[-1].proposalPath;validation=$summary.validation.status;checks=$summary.attempts[-1].check.netlist.selectionRuns.status;
    attempts=$summary.attempts.status;replayRegression=$lost.netlistReplay;replayExcerpt=$lost.errorContext;
    annotationRegression=$sdfRejection.netlistReplay;annotationDiagnostic=$sdfRejection.diagnostic;
    vcd=$native.waveform.path;gtkw=$native.waveform.gtkwPath;command=$native.waveform.openCommand}
[IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $proof -Depth 9))
Write-Host "Evidence in $root"
