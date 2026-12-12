#requires -Version 7.2
param([string]$QuartusMap, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
try { $QuartusMap = Find-RtlQuartusMap $QuartusMap }
catch {
    if ($QuartusMap) { throw }
    Write-Host 'SKIP Quartus DSP requires quartus_map and quartus_fit.'
    exit 0
}

function Invoke-Case([string]$Name, [int]$Expected, [string]$Mode = 'check') {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 12))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') $Mode -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('quartus-dsp-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$project = Join-Path $root 'project'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/quartus-q7-products') -Destination $project -Recurse
$config = Join-Path $project 'rtlcheck.json'
$rtl = Join-Path $project 'q7_products.sv'
$settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
$settings.synthesis.executable = $QuartusMap
$healthy = Invoke-Case 'packed' 0
$fit = $healthy.initial.fit
$dsp = $fit.dspBlocks
if ($fit.status -cne 'passed' -or $dsp.counts.DSP.used -ne 1 -or $dsp.counts.DSP.available -ne 15 -or
    $dsp.counts.MULT9_ELEMENT.used -ne 2 -or $dsp.counts.MULT9_ELEMENT.available -ne 30 -or
    $dsp.counts.MULT9X9.used -ne 2 -or $dsp.counts.MULT18X18.used -ne 0 -or
    $dsp.placements.Count -ne 2 -or ($dsp.placements.sign -join ',') -cne 'Signed,Signed' -or
    $dsp.placements[0].location -ceq $dsp.placements[1].location -or
    $healthy.initial.netlist.status -cne 'passed' -or $healthy.validation.status -cne 'passed' -or
    -not (Select-String -LiteralPath $healthy.validation.simulate.stdout -SimpleMatch 'Q7_VALIDATED sweep=65536 holds=256 resets=2' -Quiet)) {
    throw "Expected one physical block, two signed native multipliers, public netlist replay and an exhaustive signed sweep. $($healthy.runDirectory)"
}
Write-Host 'PASS Fits two registered products into one physical multiplier block and validates all signed operand pairs'

$native = [IO.File]::ReadAllLines($fit.reportPath)
if ($dsp.reportSha256 -cne (Get-FileHash -LiteralPath $fit.reportPath).Hash -or
    $dsp.summarySha256 -cne (Get-FileHash -LiteralPath $fit.summaryPath).Hash -or
    $native[$dsp.counts.DSP.line - 1].Trim() -cne $dsp.counts.DSP.text -or
    $native[$dsp.counts.MULT9_ELEMENT.line - 1].Trim() -cne $dsp.counts.MULT9_ELEMENT.text -or
    $native[$dsp.placements[0].line - 1].Trim() -cne $dsp.placements[0].text -or
    $dsp.placements[0].location -cnotmatch '^DSPMULT_X\d+_Y\d+_N\d+$') {
    throw 'DSP evidence did not retain the original Fitter report, summary, row and location.'
}
Write-Host 'PASS Binds resource units and multiplier locations to the same Fitter report and summary'

$wave = $healthy.waveformAcceptance
if ($wave.status -cne 'ready' -or $wave.sampleCount -ne 9 -or $wave.vcdValueChecks -ne 72 -or
    -not (Select-String -LiteralPath $wave.stimulusPath -Pattern 'Negative products.*20 ns.*26 ns.*a=-17.*left=-85.*left=-85' -Quiet)) {
    throw 'Expected the asserted negative products at 26 ns in the accepted VCD and comparison table.'
}
Write-Host 'PASS Binds signed DUT pins, expected values and measured products to the same public assertion time'

$saved = [IO.File]::ReadAllText($rtl)
$manifest = [IO.File]::ReadAllText((Join-Path $kit 'examples/evaluation/quartus-dsp.json')) | ConvertFrom-Json -AsHashtable
$edit = $manifest.cases[0].mutations[0]
$faultSource = $saved.Replace($edit.before, $edit.after)
if ($faultSource -ceq $saved) { throw 'The injected RTL must change exactly the right product.' }
[IO.File]::WriteAllText($rtl, $faultSource)
$fault = Invoke-Case 'one-fabric' 1
$broken = $fault.initial.fit.dspBlocks
if ($fault.initial.fit.reason -cne 'dsp_block_limit' -or $fault.initial.stage -cne 'fit' -or
    $broken.counts.DSP.used -ne 1 -or $broken.counts.MULT9_ELEMENT.used -ne 1 -or $broken.placements.Count -ne 1 -or
    $broken.violations[0].type -cne 'MULT9_ELEMENT' -or $fault.initial.simulate.exitCode -ne 0 -or
    $fit.resources.logicElements -ge $fault.initial.fit.resources.logicElements -or $fault.initial.netlist -or $fault.validation) {
    throw 'The equivalent fabric lane must fail the element gate while its physical block count stays at one.'
}
Write-Host 'PASS Rejects a fabric lane that still passes functional assertions and keeps one physical DSP block'

$settings.synthesis.dspBlocks.MULT9_ELEMENT = @{ min = 1; max = 1 }
$settings.synthesis.dspBlocks.MULT9X9 = @{ min = 1; max = 1 }
$one = Invoke-Case 'one-functional' 0
if ($one.initial.netlist.status -cne 'passed' -or $one.validation.status -cne 'passed' -or
    -not (Select-String -LiteralPath $one.validation.simulate.stdout -SimpleMatch 'Q7_VALIDATED sweep=65536 holds=256 resets=2' -Quiet)) {
    throw 'The fabric implementation did not pass the same netlist and independent signed sweep.'
}
Write-Host 'PASS Independently confirms arithmetic equivalence of the one-fabric-lane design'

[IO.File]::WriteAllText($rtl, $faultSource.Replace('left_product = a * b;', 'left_product = shift_product(a, b);'))
$settings.synthesis.dspBlocks = @{ DSP = @{max=0}; MULT9_ELEMENT = @{max=0}; MULT9X9 = @{max=0}; MULT18X18 = @{max=0} }
$zero = Invoke-Case 'no-dsp' 0
$none = $zero.initial.fit.dspBlocks
if ($none.counts.DSP.used -ne 0 -or $null -ne $none.counts.DSP.available -or $none.counts.MULT9_ELEMENT.used -ne 0 -or
    $none.counts.MULT9_ELEMENT.available -ne 30 -or $none.counts.MULT9X9.used -ne 0 -or $null -ne $none.counts.MULT18X18.available -or
    $none.placements.Count -ne 0 -or $zero.validation.status -cne 'passed') {
    throw 'Zero must be bound to the explicit 9-bit counts with no invented physical capacity.'
}
Write-Host 'PASS Certifies zero DSP usage from complete explicit zero-element reports'

[IO.File]::WriteAllText($rtl, $saved)
$settings.synthesis.dspBlocks = @{ DSP = @{min=16} }
$capacity = Invoke-Case 'capacity' 2 'repair'
if ($capacity.initial.fit.reason -cne 'dsp_block_capacity' -or $capacity.attempts.Count -ne 0) {
    throw 'The physical capacity of 15 should reject an impossible minimum without invoking repair.'
}
Write-Host 'PASS Rejects a minimum above the measured physical capacity before invoking Codex'

$foreignSummary = Join-Path $root 'mismatched.fit.summary'
$conflicting = [IO.File]::ReadAllText($fit.summaryPath) -creplace '(?m)(^Embedded Multiplier 9-bit elements\s*:\s*)2(?=\s*/)','${1}1'
[IO.File]::WriteAllText($foreignSummary, $conflicting)
$bad = [ordered]@{status='passed'; process=$fit.process; reportPath=$fit.reportPath; summaryPath=$foreignSummary}
Add-RtlQuartusDspEvidence $bad $dsp.limits $settings.synthesis ([IO.Path]::GetFileNameWithoutExtension($healthy.initial.synthesis.qsfPath))
if ($bad.status -cne 'error' -or $bad.reason -cne 'unrecognized_dsp_blocks') {
    throw 'Contradictory native utilization must not become a design fault.'
}
Write-Host 'PASS Distinguishes contradictory companion evidence from an RTL resource violation'

$wideSource = Join-Path $project 'wide_product.sv'
[IO.File]::WriteAllText($wideSource, 'module wide_product(input wire clk, input wire signed [11:0] a,b, output reg signed [23:0] y); always @(posedge clk) y <= a*b; endmodule')
$cv = $settings
$settings = @{top='wide_product'; sources=@('wide_product.sv'); synthesis=@{top='wide_product'; family='Cyclone IV E';
    device='EP4CE6E22C8'; executable=$QuartusMap; dspBlocks=[ordered]@{DSP=@{min=1;max=1};MULT9_ELEMENT=@{min=2;max=2}}}}
$wide = Invoke-Case 'wide-product' 0
$wideDsp = $wide.initial.fit.dspBlocks
if ($wideDsp.counts.DSP.used -ne 1 -or $wideDsp.counts.MULT9_ELEMENT.used -ne 2 -or
    $wideDsp.counts.MULT18X18.used -ne 1 -or $wideDsp.counts.MULT9X9.used -ne 0 -or
    $wideDsp.placements.Count -ne 1 -or $wideDsp.placements[0].mode -cne 'Simple Multiplier (18-bit)') {
    throw 'One wide multiply should use two 9-bit elements and one physical block.'
}
Write-Host 'PASS Preserves two native elements for one placed 18-bit operation'

$settings.synthesis.dspBlocks.MULT9X9 = @{min=2;max=2}
$wideLimit = Invoke-Case 'wide-narrow-limit' 1
$observed = $wideLimit.initial.fit.dspBlocks
if ($wideLimit.initial.fit.reason -cne 'dsp_block_limit' -or $observed.counts.DSP.used -ne 1 -or
    $observed.counts.MULT9_ELEMENT.used -ne 2 -or $observed.violations.Count -ne 1 -or
    $observed.violations[0].type -cne 'MULT9X9' -or $observed.violations[0].used -ne 0) {
    throw 'A wide operation with the same physical and element counts must fail the native narrow-mode requirement.'
}
Write-Host 'PASS Distinguishes one wide multiplier from two narrow multipliers under equal resource totals'

$settings = $cv
$settings.synthesis.family = 'Cyclone V'
$settings.synthesis.device = '5CSEMA5F31C6'
$settings.synthesis.dspBlocks = @{ DSP = @{min=1} }
$settings.synthesis.Remove('netlistSimulation')
$cycloneV = Invoke-Case 'cyclone-v' 0
$vDsp = $cycloneV.initial.fit.dspBlocks
if ($vDsp.counts.DSP.available -ne 87 -or $vDsp.counts.Contains('MULT9_ELEMENT') -or
    $vDsp.counts.DSP.text -cnotmatch 'Total DSP Blocks' -or $cycloneV.validation.status -cne 'passed') {
    throw 'Cyclone V must bind its native physical count without converting it into 9-bit elements.'
}
Write-Host 'PASS Reads the Cyclone V physical count without treating it as Cyclone IV multiplier elements'

if ($EvidenceDir) {
    $result = [ordered]@{}
    foreach ($name in 'healthy','fault','one','zero','capacity','wide','wideLimit','cycloneV') {
        $result[$name] = Join-Path (Get-Variable -Name $name -ValueOnly).runDirectory 'summary.json'
    }
    [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $result))
    Write-Host "Evidence in $root"
} else {
    $resolved = (Resolve-Path -LiteralPath $root).Path
    $parent = (Resolve-Path -LiteralPath $base).Path.TrimEnd('\','/')
    if ((Split-Path -Parent $resolved) -cne $parent -or (Split-Path -Leaf $resolved) -cnotmatch '^quartus-dsp-[0-9a-f]{8}$') {
        throw 'Unexpected Quartus DSP test output path.'
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
