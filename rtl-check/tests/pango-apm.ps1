#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
try { $PdsShell = Find-RtlPangoShell $PdsShell }
catch {
    if ($PdsShell) { throw }
    Write-Host 'SKIP Pango APM requires pds_shell.'
    exit 0
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $ModelSimBin) { Write-Host 'SKIP Pango APM requires ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$Expected, [string]$Mode = 'check') {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 15))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') $Mode -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pango-apm-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project = Join-Path $root 'project'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/pango-apm-rounding') -Destination $project -Recurse
$config = Join-Path $project 'rtlcheck.json'
$rtl = Join-Path $project 'scale_pair.v'
$settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
$settings.synthesis.executable = $PdsShell
$settings.simulator.binDirectory = $ModelSimBin
$policy = $settings.synthesis.dspBlocks
$preferred = 'scale_pair/preferred/u_round'
$auxiliary = 'scale_pair/auxiliary/u_round'
$control = Invoke-Case '归属正确' 0
$fit = $control.initial.fit
$mapped = $fit.dspBlocks
$placement = $mapped.placements[0]
$corners = $control.initial.netlist.cornerRuns
if ($mapped.status -cne 'passed' -or $mapped.counts.DSP.used -ne 0.5 -or $mapped.counts.DSP.available -ne 84 -or
    $mapped.byEntity[$preferred].used -ne 0.5 -or $mapped.byEntity[$auxiliary].used -ne 0 -or
    $mapped.primitiveCounts.V_APM_E1.used -ne 1 -or $mapped.placements.Count -ne 1 -or
    $placement.entity -cne $preferred -or -not $placement.useSimd -or -not $placement.xSigned -or -not $placement.ySigned -or
    ($corners.status -join ',') -cne 'passed,passed' -or ($corners.requestedCorner -join ',') -cne 'fast,slow' -or
    $control.validation.status -cne 'passed' -or
    -not (Select-String -LiteralPath $control.validation.simulate.stdout -SimpleMatch 'ROUND_VALIDATED pairs=65536 holds=256 resets=2' -Quiet)) {
    throw 'Expected one signed narrow APM in the preferred hierarchy and both timed corners plus exhaustive verification.'
}
Write-Host 'PASS Fits one signed multiplier in the preferred nested scope and verifies both original timed corners'

$reportLines = [IO.File]::ReadAllLines($fit.reportPath)
$netlistLines = [IO.File]::ReadAllLines($mapped.netlistPath)
if ($mapped.reportSha256 -cne (Get-FileHash -LiteralPath $fit.reportPath).Hash -or
    $mapped.netlistSha256 -cne (Get-FileHash -LiteralPath $mapped.netlistPath).Hash -or $mapped.netlistSha256 -cne $corners[0].exportedSha256 -or
    $reportLines[$mapped.counts.DSP.line - 1].Trim() -cne $mapped.counts.DSP.text -or
    $reportLines[$mapped.byEntity[$preferred].line - 1].Trim() -cne $mapped.byEntity[$preferred].text -or
    $netlistLines[$placement.netlistLine - 1] -notmatch [regex]::Escape($placement.site + '/V_APM_E1') -or
    ($IsWindows -and (-not $fit.process.executionDirectory -or (Test-Path -LiteralPath $fit.process.executionDirectory)))) {
    throw 'Placed APM evidence did not bind the original routed netlist and complete report, or the Unicode alias remained.'
}
Write-Host 'PASS Binds the native hierarchy row and placed atom to the actual completed fit and exported netlist'

$wave = $control.waveformAcceptance
if ($wave.status -cne 'ready' -or $wave.sampleCount -ne 9 -or $wave.vcdValueChecks -ne 72 -or
    -not (Select-String -LiteralPath $wave.stimulusPath -Pattern 'Negative and positive ties.*240 ns.*345 ns.*a=-7.*left=-4, right=2.*left=-4, right=2' -Quiet)) {
    throw "Expected the verified signed rounding ties in the GTKWave comparison table. $($wave.diagnostic)"
}
Write-Host 'PASS Exports the original signed half-to-even assertion at 345 ns'

$original = [IO.File]::ReadAllText($rtl)
$manifest = [IO.File]::ReadAllText((Join-Path $kit 'examples/evaluation/pango-apm.json')) | ConvertFrom-Json -AsHashtable
$edit = $manifest.cases[0].mutations[0]
$mutant = $original.Replace($edit.before, $edit.after)
if ($mutant -ceq $original) { throw 'The ownership mutation did not change the source.' }
[IO.File]::WriteAllText($rtl, $mutant)
$fault = Invoke-Case 'swapped-apm' 1
$displaced = $fault.initial.fit.dspBlocks
if ($fault.initial.fit.reason -cne 'dsp_entity_limit' -or $fault.initial.stage -cne 'fit' -or
    $fault.initial.simulate.exitCode -ne 0 -or $fault.initial.netlist -or $fault.validation -or
    $displaced.counts.DSP.used -ne $mapped.counts.DSP.used -or $displaced.placements.Count -ne 1 -or
    $displaced.placements[0].entity -cne $auxiliary -or $displaced.byEntity[$preferred].used -ne 0 -or
    $displaced.byEntity[$auxiliary].used -ne 0.5 -or ($displaced.violations.entity -join ',') -cne "$preferred,$auxiliary") {
    throw 'Expected the same APM total with two opposite hierarchy violations and no independent acceptance.'
}
Write-Host 'PASS Rejects the functionally equivalent swap despite an unchanged whole-design APM count'

$settings.synthesis.dspBlocks = @{DSP=@{min=0.5;max=0.5}}
$arithmetic = Invoke-Case 'swapped-with-total-only' 0
if ($arithmetic.validation.status -cne 'passed' -or ($arithmetic.initial.netlist.cornerRuns.status -join ',') -cne 'passed,passed') {
    throw 'The original arithmetic and holdout did not both pass on the displaced multiplier.'
}
Write-Host 'PASS Reproduces the arithmetic equivalence of both native layouts under the total-only policy'

$loaded = Read-RtlProject (Join-Path (Join-Path $control.runDirectory 'baseline') 'rtlcheck.json')
$bad = [ordered]@{status='passed'; process=$fit.process; reportPath=$fit.reportPath}
Add-RtlPangoResourceEvidence $bad $loaded.Synthesis $displaced.netlistPath 'dspBlocks'
if ($bad.status -cne 'error' -or $bad.reason -cne 'unrecognized_dsp_blocks') {
    throw 'A foreign netlist with the same top and APM total must not certify the saved report.'
}
Write-Host 'PASS Rejects a routed netlist detached from the report even when its total is identical'

$missing = [ordered]@{status='passed'; process=$fit.process; reportPath=$fit.reportPath}
$wrongScope = @{} + $loaded.Synthesis
$wrongScope.dspBlocks = Read-RtlPangoResourceLimits @{DSP=@{byEntity=@{'scale_pair/preferred/U_round'=@{max=0}}}} 'dspBlocks'
Add-RtlPangoResourceEvidence $missing $wrongScope $mapped.netlistPath 'dspBlocks'
if ($missing.status -cne 'error' -or $missing.reason -cne 'dsp_entity_missing') {
    throw 'An absent exact scope must have no measurable zero even when its upper bound is zero.'
}
Write-Host 'PASS Requires the exact PDS hierarchy name even for a zero-use policy'

[IO.File]::WriteAllText($rtl, $original.Replace('FABRIC(0)) preferred', 'FABRIC(1)) preferred'))
$settings.synthesis.Remove('netlistSimulation')
$settings.synthesis.dspBlocks = @{DSP=@{max=0}}
$zero = Invoke-Case 'zero-apm' 0
if ($zero.initial.fit.dspBlocks.counts.DSP.used -ne 0 -or $zero.initial.fit.dspBlocks.counts.DSP.available -ne 84 -or
    $zero.initial.fit.dspBlocks.placements.Count -ne 0 -or -not (Test-Path -LiteralPath $zero.initial.fit.dspBlocks.netlistPath -PathType Leaf) -or
    $zero.initial.netlist -or $zero.validation.status -cne 'passed') { throw 'Zero usage needs the complete native report and empty native placement evidence.' }
Write-Host 'PASS Certifies explicit zero usage even when the user requests no netlist simulation'

[IO.File]::WriteAllText($rtl, $original)
$settings.synthesis.dspBlocks = @{DSP=@{min=85}}
$capacity = Invoke-Case 'capacity' 2 'repair'
if ($capacity.initial.fit.reason -cne 'dsp_block_capacity' -or $capacity.attempts.Count -ne 0) { throw 'The native 84-unit capacity must prevent a repair attempt.' }
Write-Host 'PASS Rejects an impossible minimum before invoking the repair model'

$wideFile = Join-Path $project 'wide_mul.v'
[IO.File]::WriteAllText($wideFile, 'module wide_mul(input wire clk,input wire signed [15:0] a,b,output reg signed [31:0] y); always @(posedge clk) y <= a*b; endmodule')
$wideSynth = @{} + $settings.synthesis
$wideSynth.top = 'wide_mul'
$wideSynth.dspBlocks = @{DSP=@{min=1;max=1}}
$settings = @{top='wide_mul'; sources=@('wide_mul.v'); synthesis=$wideSynth}
$wide = Invoke-Case 'wide-multiplier' 0
$wider = $wide.initial.fit.dspBlocks
if ($wider.counts.DSP.used -ne 1 -or $wider.primitiveCounts.V_APM_E1.used -ne 1 -or $wider.placements.Count -ne 1 -or
    $wider.placements[0].useSimd -ne $false) { throw 'The normal-width multiplier must have its original full-unit usage and independent atom count.' }
Write-Host 'PASS Separates one full-unit multiply from the narrow half-unit placement'

if ($EvidenceDir) {
    $receipt = [ordered]@{}
    foreach ($name in 'control','fault','arithmetic','zero','capacity','wide') {
        $receipt[$name] = Join-Path (Get-Variable -Name $name -ValueOnly).runDirectory 'summary.json'
    }
    [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt))
    Write-Host "Evidence in $root"
} else {
    $resolved = (Resolve-Path -LiteralPath $root).Path
    $parent = (Resolve-Path -LiteralPath $base).Path.TrimEnd('\','/')
    if ((Split-Path -Parent $resolved) -cne $parent -or (Split-Path -Leaf $resolved) -cnotmatch '^pango-apm-[0-9a-f]{8}$') {
        throw 'Unexpected Pango APM test output path.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
