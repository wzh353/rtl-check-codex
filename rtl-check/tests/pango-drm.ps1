#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
try { $PdsShell = Find-RtlPangoShell $PdsShell }
catch {
    if ($PdsShell) { throw }
    Write-Host 'SKIP Pango DRM requires pds_shell.'
    exit 0
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $ModelSimBin) { Write-Host 'SKIP Pango DRM requires ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$Expected, [string]$Mode = 'check') {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 16))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') $Mode -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pango-drm-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project = Join-Path $root 'project'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/pango-drm-banks') -Destination $project -Recurse
$config = Join-Path $project 'rtlcheck.json'
$rtlFile = Join-Path $project 'drm_pair.v'
$settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
$settings.synthesis.executable = $PdsShell
$settings.simulator.binDirectory = $ModelSimBin
$preferred = 'drm_pair/preferred/u_bank'
$auxiliary = 'drm_pair/auxiliary/u_bank'

$control = Invoke-Case '片上归属' 0
$fit = $control.initial.fit
$memory = $fit.ramBlocks
$cell = $memory.placements[0]
if ($memory.status -cne 'passed' -or $memory.counts.DRM.used -ne 0.5 -or $memory.counts.DRM.available -ne 134 -or
    $memory.byEntity[$preferred].used -ne 0.5 -or $memory.byEntity[$auxiliary].used -ne 0 -or
    $memory.physicalSites -ne 1 -or $memory.primitiveCounts.V_DRM9K.used -ne 1 -or $cell.entity -cne $preferred -or
    $cell.half -notin 0,1 -or $cell.drmUnits -ne 0.5 -or $cell.dataWidthA -ne 16 -or $cell.dataWidthB -ne 16 -or
    $cell.writeModeA -cne 'NORMAL_WRITE' -or $cell.writeModeB -cne 'NORMAL_WRITE' -or
    $control.initial.netlist.status -cne 'passed' -or $control.validation.status -cne 'passed' -or
    -not (Select-String -LiteralPath $control.validation.simulate.stdout -SimpleMatch 'DRM_VALIDATED pairs=1024 holds=32' -Quiet)) {
    throw 'Expected a single half DRM in the preferred scope and both functional checks.'
}
Write-Host 'PASS Fits the preferred nested bank in one DRM half and validates the native netlist and all address pairs'

$reportLines = [IO.File]::ReadAllLines($fit.reportPath)
$placedLines = [IO.File]::ReadAllLines($memory.netlistPath)
if ($memory.reportSha256 -cne (Get-FileHash -LiteralPath $fit.reportPath).Hash -or
    $memory.netlistSha256 -cne (Get-FileHash -LiteralPath $memory.netlistPath).Hash -or
    $memory.netlistSha256 -cne $control.initial.netlist.exportedSha256 -or
    $reportLines[$memory.counts.DRM.line - 1].Trim() -cne $memory.counts.DRM.text -or
    $reportLines[$memory.byEntity[$preferred].line - 1].Trim() -cne $memory.byEntity[$preferred].text -or
    $placedLines[$cell.netlistLine - 1] -cnotmatch [regex]::Escape($cell.location) -or
    ($IsWindows -and (-not $fit.process.executionDirectory -or (Test-Path -LiteralPath $fit.process.executionDirectory)))) {
    throw 'The half-site report or linked netlist differs from the original successful build.'
}
Write-Host 'PASS Binds the fitted hierarchy row, DRM half and exact simulation netlist after path restoration'

$wave = $control.waveformAcceptance
$sample = '| Same-address read and write | 400 ns | 470 ns | wr_en=1, rd_en=1, wr_addr=31, rd_addr=31, left_in=4951, right_in=48879 | left_out=4660, right_out=48879 | left_out=4660, right_out=48879 | drm_pair_tb.sv:28 |'
if ($wave.status -cne 'ready' -or $wave.sampleCount -ne 5 -or $wave.vcdValueChecks -ne 40 -or
    [IO.File]::ReadAllLines($wave.stimulusPath) -cnotcontains $sample) { throw 'Missing the original old and new outputs at 470 ns.' }
Write-Host 'PASS Exports the original collision assertion and verifies its actual Waveform samples at 470 ns'

$source = [IO.File]::ReadAllText($rtlFile)
$manifest = [IO.File]::ReadAllText((Join-Path $kit 'examples/evaluation/pango-drm.json')) | ConvertFrom-Json -AsHashtable
$mutation = $manifest.cases[0].mutations[0]
$swapped = $source.Replace($mutation.before, $mutation.after)
if ($swapped -ceq $source) { throw 'The ownership mutation did not change the RTL.' }
[IO.File]::WriteAllText($rtlFile, $swapped)
$fault = Invoke-Case 'swapped' 1
$displaced = $fault.initial.fit.ramBlocks
if ($fault.initial.fit.reason -cne 'ram_entity_limit' -or $fault.initial.stage -cne 'fit' -or
    $fault.initial.simulate.exitCode -ne 0 -or $fault.initial.netlist -or $fault.validation -or
    $displaced.counts.DRM.used -ne 0.5 -or $displaced.placements[0].entity -cne $auxiliary -or
    $displaced.byEntity[$preferred].used -ne 0 -or $displaced.byEntity[$auxiliary].used -ne 0.5 -or
    ($displaced.violations.entity -join ',') -cne "$preferred,$auxiliary") { throw 'The resource owner swap was not detected at fit.' }
Write-Host 'PASS Rejects an ownership swap that keeps the same total and passes public RTL simulation'

$settings.synthesis.ramBlocks = @{DRM=@{min=0.5;max=0.5}}
$totalOnly = Invoke-Case 'total-only' 0
if ($totalOnly.initial.netlist.status -cne 'passed' -or $totalOnly.validation.status -cne 'passed' -or
    $totalOnly.initial.fit.ramBlocks.placements[0].entity -cne $auxiliary) { throw 'The swapped design did not preserve original behavior.' }
Write-Host 'PASS The same swapped design passes native replay and the independent tests under the total-only rule'

$originalSettings = (Read-RtlProject (Join-Path $control.runDirectory 'baseline/rtlcheck.json')).Synthesis
$detached = [ordered]@{status='passed'; process=$fit.process; reportPath=$fit.reportPath}
Add-RtlPangoResourceEvidence $detached $originalSettings $displaced.netlistPath 'ramBlocks'
if ($detached.status -cne 'error' -or $detached.reason -cne 'unrecognized_ram_blocks') { throw 'A foreign netlist with a different owner was accepted.' }
Write-Host 'PASS Refuses a foreign routed netlist with the same device and global DRM use'

$fitSettings = @{} + $settings.synthesis
$null = $fitSettings.Remove('netlistSimulation')
$fitSettings.ramBlocks = @{DRM=@{min=1;max=1;byEntity=@{$preferred=@{min=0.5;max=0.5};$auxiliary=@{min=0.5;max=0.5}}}}
$fitSettings.dspBlocks = @{DSP=@{max=0}}
$settings = @{top='drm_pair'; sources=@('drm_pair.v'); synthesis=$fitSettings}
$both = $source.Replace('.HARD(0), .FORWARD(1)) auxiliary', '.HARD(1), .FORWARD(0)) auxiliary')
[IO.File]::WriteAllText($rtlFile, $both)
$packed = Invoke-Case 'packed-halves' 0
$packedFit = $packed.initial.fit
$pack = $packedFit.ramBlocks
if ($packed.initial.stage -cne 'fit' -or $packed.initial.netlist -or
    $pack.counts.DRM.used -ne 1 -or $pack.physicalSites -ne 1 -or $pack.primitiveCounts.V_DRM9K.used -ne 2 -or
    (($pack.placements.half | Sort-Object) -join ',') -cne '0,1' -or
    $pack.byEntity[$preferred].used -ne 0.5 -or $pack.byEntity[$auxiliary].used -ne 0.5 -or
    $packedFit.dspBlocks.counts.DSP.used -ne 0 -or $packedFit.dspBlocks.netlistSha256 -cne $pack.netlistSha256) {
    throw 'Expected two independent placed halves at one physical site in the shared resource snapshot.'
}
Write-Host 'PASS Counts two separate half-block instances in one site and checks APM on the same native export'

$packedSettings = (Read-RtlProject (Join-Path $packed.runDirectory 'baseline/rtlcheck.json')).Synthesis
$duplicatePath = Join-Path $root 'duplicate-half.v'
$route = [IO.File]::ReadAllText($pack.netlistPath)
[IO.File]::WriteAllText($duplicatePath, $route.Replace('V_DRM9K_1','V_DRM9K_0'))
$duplicate = [ordered]@{status='passed'; process=$packedFit.process; reportPath=$packedFit.reportPath}
Add-RtlPangoResourceEvidence $duplicate $packedSettings $duplicatePath 'ramBlocks'
if ($duplicate.status -cne 'error' -or $duplicate.diagnostic -cnotmatch 'Overlapping PDS DRM placement') { throw 'Accepted two primitives placed in the same half.' }
Write-Host 'PASS Rejects duplicate half occupancy while allowing two different halves of one site'

$missing = [ordered]@{status='passed'; process=$fit.process; reportPath=$fit.reportPath}
$wrongScope = @{} + $originalSettings
$wrongScope.ramBlocks = Read-RtlPangoResourceLimits @{DRM=@{byEntity=@{'drm_pair/auxiliary/U_bank'=@{max=0}}}} 'ramBlocks'
Add-RtlPangoResourceEvidence $missing $wrongScope $memory.netlistPath 'ramBlocks'
if ($missing.status -cne 'error' -or $missing.reason -cne 'ram_entity_missing') { throw 'An absent exact path was treated as zero.' }
Write-Host 'PASS Requires the exact PDS hierarchy name for a zero-use constraint'

$fitSettings.Remove('dspBlocks')
$fitSettings.ramBlocks = @{DRM=@{max=0}}
[IO.File]::WriteAllText($rtlFile, $source.Replace('.HARD(1), .FORWARD(0)) preferred', '.HARD(0), .FORWARD(0)) preferred'))
$zero = Invoke-Case 'zero-drm' 0
$zeroMemory = $zero.initial.fit.ramBlocks
if ($zeroMemory.counts.DRM.used -ne 0 -or $zeroMemory.counts.DRM.available -ne 134 -or
    $zeroMemory.physicalSites -ne 0 -or $zeroMemory.placements.Count -ne 0 -or $zero.initial.netlist -or
    -not [IO.File]::Exists($zeroMemory.netlistPath)) { throw 'Explicit zero lacks native placement evidence.' }
Write-Host 'PASS Confirms explicit zero DRM with fit-only export and no placed primitives'

[IO.File]::WriteAllText($rtlFile, $source)
$settings = [IO.File]::ReadAllText((Join-Path $control.runDirectory 'baseline/rtlcheck.json')) | ConvertFrom-Json -AsHashtable
$settings.synthesis.ramBlocks = @{DRM=@{min=135}}
$capacity = Invoke-Case 'capacity' 2 'repair'
if ($capacity.initial.fit.reason -cne 'ram_block_capacity' -or $capacity.attempts.Count -ne 0) { throw 'The native capacity failed to stop the repair loop.' }
Write-Host 'PASS Stops before the model when the minimum exceeds the device capacity'

$deepRtl = @'
module deep_ram (input clk, wr_en, rd_en, input [9:0] wr_addr, rd_addr,
    input [15:0] wr_data, output reg [15:0] rd_data);
    reg [15:0] cells [0:1023] /* synthesis syn_ramstyle = "block_ram" */;
    always @(posedge clk) begin
        if (wr_en) cells[wr_addr] <= wr_data;
        if (rd_en) rd_data <= cells[rd_addr];
    end
endmodule
'@
[IO.File]::WriteAllText((Join-Path $project 'deep_ram.v'), $deepRtl)
$fitSettings.top = 'deep_ram'
$fitSettings.ramBlocks = @{DRM=@{min=1;max=1}}
$settings = @{top='deep_ram'; sources=@('deep_ram.v'); synthesis=$fitSettings}
$full = Invoke-Case 'full-drm' 0
$fullMemory = $full.initial.fit.ramBlocks
if ($fullMemory.counts.DRM.used -ne 1 -or $fullMemory.physicalSites -ne 1 -or
    $fullMemory.primitiveCounts.V_DRM18K.used -ne 1 -or $null -ne $fullMemory.placements[0].half -or
    $fullMemory.placements[0].drmUnits -ne 1) { throw 'A full 18K DRM must occupy the whole site.' }
Write-Host 'PASS Distinguishes one full 18K instance from two packed 9K instances with equal use'

if ($EvidenceDir) {
    $receipt = [ordered]@{}
    foreach ($name in 'control','fault','totalOnly','packed','zero','capacity','full') {
        $receipt[$name] = Join-Path (Get-Variable -Name $name -ValueOnly).runDirectory 'summary.json'
    }
    [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt))
    Write-Host "Evidence in $root"
} else {
    $resolved = (Resolve-Path -LiteralPath $root).Path
    $parent = (Resolve-Path -LiteralPath $base).Path.TrimEnd('\','/')
    if ((Split-Path -Parent $resolved) -cne $parent -or (Split-Path -Leaf $resolved) -cnotmatch '^pango-drm-[0-9a-f]{8}$') {
        throw 'Unexpected Pango DRM test output path.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
