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
if (-not $GowinShell -or -not $ModelSimBin) { Write-Host 'SKIP Gowin SDF assertion history requires gw_sh and ModelSim.'; exit 0 }
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')

$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('assertion-history-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$projectDirectory = Join-Path $root 'project'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/gowin-ddr') -Destination $projectDirectory -Recurse
$config = Join-Path $projectDirectory 'sdf-repair-cases.json'
$settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
$settings.synthesis.executable = $GowinShell
foreach ($suite in $settings.regressions) { $suite.simulator.binDirectory = $ModelSimBin }
[IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $settings -Depth 18))
$source = Join-Path $projectDirectory 'ddr_tx.sv'
$correct = [IO.File]::ReadAllText($source).Replace("`r`n","`n")
$fault = $correct.Replace('.D1(pair[lane+2])','.D1(pair[(lane == 0) ? lane : lane+2])')
[IO.File]::WriteAllText($source,$fault)
$protected = Get-FileHash -LiteralPath @('ddr_tx.sv','edges_tb.sv','edges_phase_tb.sv','edges_timed_tb.sv','matrix_tb.sv','sdf-repair-cases.json' |
    ForEach-Object { Join-Path $projectDirectory $_ })

$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root 'baseline-check') -TimeoutSeconds 105 -Json
$code = $LASTEXITCODE
$before = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
$initial = $before.initial.netlist
if ($code -ne 1 -or $before.initial.stage -cne 'netlist' -or $initial.case -cne 'valid-gating' -or
    $initial.firstError.line -ne 46 -or $initial.firstError.simulationTime -ne 136 -or
    $initial.firstError.message -cnotlike '*expected=10 actual=11*' -or ($initial.selectionRuns.status -join ',') -cne 'passed,failed') {
    throw "The initial native run must fail on the expected falling-half sample. $($before.runDirectory)"
}

$project = Read-RtlProject $config
foreach ($suite in $project.Regressions) { Initialize-RtlModelSimTools $suite.Simulator }
$project.Synthesis.executable = Find-RtlVendorExecutable $project.Synthesis
Initialize-RtlGowinNetlistSimulation $project.Synthesis
$compiler = Find-RtlExecutable 'iverilog'
$simulator = Find-RtlExecutable 'vvp'
$baseline = Join-Path $before.runDirectory 'baseline'
$summary = @{status='failed';initial=$before.initial;inputSha256=$before.inputSha256;runDirectory=$root;
    attempts=[Collections.Generic.List[object]]::new();applied=$false;validation=$null;stopReason=$null}

# The native tools run every check. Only the two model responses are fixed.
$insert = @'
    reg [3:0] capture, delayed;
    always @(posedge clk) begin
        capture <= pair;
        delayed <= capture;
    end
    genvar lane;
'@
$changedSource = $fault.Replace('    genvar lane;', $insert).Replace('.D0(pair[lane])','.D0(delayed[lane])').
    Replace('.D1(pair[(lane == 0) ? lane : lane+2])','.D1(delayed[lane+2])')
$edits = @(
    @{path='ddr_tx.sv';before=$fault;after=$changedSource}
    @{path='ddr_tx.sv';before=$changedSource;after=$correct}
)
$prompts = [Collections.Generic.List[object]]::new()
$nativeInvoker = (Get-Item -LiteralPath 'Function:Invoke-RtlProcess').ScriptBlock
$executableFinder = (Get-Item -LiteralPath 'Function:Find-RtlExecutable').ScriptBlock
function Find-RtlExecutable([string]$Name) {
    if ($Name -ceq 'codex') { return 'codex' }
    return & $executableFinder $Name
}
function Invoke-RtlProcess([string]$Executable, [string[]]$Arguments, [string]$WorkingDirectory,
                          [string]$LogPrefix, [int]$TimeoutSeconds, [string]$InputText = '',
                          [System.Collections.IDictionary]$Environment) {
    if ($Executable -cne 'codex') { return & $nativeInvoker @PSBoundParameters }
    $payload = ($InputText -split '\r?\nProject inputs and diagnostic data:\r?\n',2)[1] | ConvertFrom-Json -AsHashtable
    $prompts.Add($payload)
    $proposal = @{explanation='Scripted test edit';edits=@($edits[$prompts.Count-1])}
    $response = $Arguments[[array]::IndexOf($Arguments,'--output-last-message')+1]
    [IO.File]::WriteAllText($response,(ConvertTo-Json -InputObject $proposal -Depth 6))
    return @{timedOut=$false;exitCode=0;arguments=$Arguments}
}
function Write-RtlProgress([string]$Message, [string]$Stage) {}

Invoke-RtlRepair $project $summary $baseline @('ddr_tx.sv') $compiler $simulator (Join-Path $kit 'repair-response.schema.json') 105 15 2 ''
$currentCheck = $summary.attempts[0].check
$current = $currentCheck.netlist
if (($summary.attempts.status -join ',') -cne 'failed,passed' -or ($summary.attempts.baseRound -join ',') -cne '0,1' -or
    $current.case -cne 'valid-gating' -or $current.firstError.line -ne 36 -or $current.firstError.simulationTime -ne 116 -or
    ($current.selectionRuns.status -join ',') -cne 'passed,failed' -or
    ($summary.attempts[1].check.netlist.selectionRuns.status -join ',') -cne 'passed,passed' -or
    $summary.validation.status -cne 'passed' -or $summary.applied) {
    throw "The native candidate must expose the new assertion before the correction passes both gates. $root"
}
Write-Host 'PASS Replays a different failing half in the same native case and verifies the subsequent edit'

$seen = $prompts[1].initialNetlistFailure
$stored = $summary.attempts[1].initialNetlistFailure
if ($prompts[0].initialNetlistFailure -or $summary.attempts[0]['initialNetlistFailure'] -or
    $seen.assertion.inputFile -cne 'edges_timed_tb.sv' -or $seen.assertion.line -ne 46 -or $seen.assertion.simulationTime -ne 136 -or
    $seen.waveform.failureTick -ne 136000000 -or $seen.waveform.values['edges_timed_tb.tx'] -cne '11' -or
    $seen.originalAtCurrentFailure.tick -ne 116000000 -or $seen.originalAtCurrentFailure.values['edges_timed_tb.tx'] -cne '01' -or
    $seen.originalAtCurrentFailure.values['edges_timed_tb.expected_tx'] -cne '01' -or
    $prompts[1].waveformContext.failureTick -ne 116000000 -or $prompts[1].waveformContext.values['edges_timed_tb.tx'] -cne '00' -or
    $prompts[1].netlistContext.assertion.line -ne 36 -or
    (ConvertTo-Json -InputObject $stored -Depth 10 -Compress) -cne (ConvertTo-Json -InputObject $seen -Depth 10 -Compress)) {
    throw "The prompt and report must retain the original and current samples separately. $root"
}
Write-Host 'PASS Records the original 136 ns assertion and its 116 ns waveform alongside the current failure'

$different = ConvertTo-Json -InputObject $currentCheck -Depth 35 -Compress | ConvertFrom-Json -AsHashtable
$different.netlist.libraries[0].sha256 = 'F' * 64
if (Get-RtlInitialNetlistFailure $before.initial $different) { throw 'Attached evidence from a different primitive library.' }
$different.netlist.libraries[0].sha256 = $current.libraries[0].sha256
$different.netlist.simulationParameters.plusArgs = @('+DDR_SEED=42')
if (Get-RtlInitialNetlistFailure $before.initial $different) { throw 'Attached evidence from a different runtime seed.' }
foreach ($file in $protected) {
    if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash) { throw "Changed original input $($file.Path)." }
}
Write-Host 'PASS Keeps original assertion evidence bound to the same replay, seed and primitive library'

$wrongTick = ConvertTo-Json -InputObject $before.initial -Depth 35 -Compress | ConvertFrom-Json -AsHashtable
$wrongTick.netlist.waveform.trace.failureTick = 135000000
$withoutTrace = Get-RtlInitialNetlistFailure $wrongTick $currentCheck
if ($withoutTrace.assertion.line -ne 46 -or $withoutTrace['waveform'] -or $withoutTrace['originalAtCurrentFailure']) {
    throw 'A waveform from a different time must leave only the original assertion.'
}
Write-Host 'PASS Preserves the original assertion when its waveform does not match the assertion time'

$proof = [ordered]@{original=$stored;current=$current.firstError;currentWaveform=$current.waveform.trace.values;
    baselineReport=(Join-Path $before.runDirectory 'summary.json');validation=$summary.validation.status;
    views=@($initial.waveform.gtkwPath,$current.waveform.gtkwPath);attempts=$summary.attempts.status}
$path = Join-Path $root 'evidence.json'
[IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $proof -Depth 10))
"Evidence in $root"
