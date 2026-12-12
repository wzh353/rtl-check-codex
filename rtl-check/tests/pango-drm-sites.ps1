#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$QuartusMap, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
try { $PdsShell = Find-RtlPangoShell $PdsShell }
catch {
    if ($PdsShell) { throw }
    Write-Host 'SKIP Pango site checks require pds_shell.'
    exit 0
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $ModelSimBin) { Write-Host 'SKIP Pango site checks require ModelSim.'; exit 0 }
if ($QuartusMap) { $QuartusMap = Find-RtlQuartusMap $QuartusMap }

function Read-Data([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Invoke-Example([string]$Config, [string]$RunName, [int]$Expected = 0, [string]$Mode = 'check') {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') $Mode -Config $Config `
        -OutDir (Join-Path $root $RunName) -TimeoutSeconds 110 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) { throw "$RunName returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('drm-sites-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$fixtures = Join-Path $kit 'examples/evaluation/ram-blocks'
$previousPath = $env:PATH
$previousQuartus = $env:QUARTUS_ROOTDIR
try {
    $env:PATH = @((Split-Path -Parent $PdsShell), $ModelSimBin, $env:PATH) -join [IO.Path]::PathSeparator
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest (Join-Path (Split-Path -Parent $fixtures) 'pango-byte-bank.json') `
        -Mode check -ReuseControls -Parallelism 2 -TimeoutSeconds 90 -OutDir (Join-Path $root 'evaluation') -Json
    $code = $LASTEXITCODE
    $evaluation = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $evaluation.metrics.controlRuns -ne 1 -or $evaluation.metrics.faultsAtExpectedStage -ne 2) {
        throw "Both ownership and inference cases need a passing common control. $($evaluation.error) $($evaluation.runDirectory)"
    }
    $arrayCase = $evaluation.cases[0]
    $siteCase = $evaluation.cases[1]
    $control = Read-Data $siteCase.control.reportPath
    $controlFit = $control.initial.fit
    $oneSite = $controlFit.ramBlocks
    $matrix = $control.validation.cases[0].check.simulate.stdout
    if ($control.initial.engine -cne 'icarus' -or $control.initial.netlist.case -cne 'native-netlist' -or
        $control.initial.netlist.check.engine -cne 'modelsim' -or $control.initial.netlist.status -cne 'passed' -or
        $control.validation.status -cne 'passed' -or $oneSite.counts.DRM.used -ne 1 -or $oneSite.physicalSites -ne 1 -or
        $oneSite.primitiveCounts.V_DRM9K.used -ne 2 -or (($oneSite.placements.half | Sort-Object) -join ',') -cne '0,1' -or
        -not (Select-String -LiteralPath $matrix -SimpleMatch 'BANK_MATRIX addresses=256 masks=4 checks=4352' -Quiet)) {
        throw 'The packed byte bank did not retain its original tests and both placed halves.'
    }
    Write-Host 'PASS Runs the same byte-bank assertions in Icarus and on the routed ModelSim netlist, with the original 4,352 independent checks'

    $wave = $control.waveformAcceptance
    $table = [IO.File]::ReadAllText($wave.stimulusPath)
    if ($wave.status -cne 'ready' -or $wave.engine -cne 'icarus' -or $wave.sampleCount -ne 10 -or
        $wave.vcdValueChecks -ne 60 -or $wave.unspecifiedExpectedBits -ne 32 -or
        $table -cnotmatch 'rd_data=10100101\?{8} \| rd_data=10100101X{8}' -or
        $table -cnotmatch '\| Collision returns previous word \| 50 ns \| 56 ns [^\r\n]+rd_data=42413 \| rd_data=42413' -or
        $table -cnotmatch '\| Read replacement word \| 60 ns \| 66 ns [^\r\n]+rd_data=4660 \| rd_data=4660') {
        throw 'Missing the checked previous, new or partially initialized values from the original Icarus replay.'
    }
    Write-Host 'PASS The accepted waveform keeps unspecified bytes and samples the original 56 ns and 66 ns assertions'

    $packingFault = Read-Data $arrayCase.fault.reportPath
    $packingMemory = $packingFault.initial.fit.ramBlocks
    if ($packingFault.initial.fit.reason -cne 'ram_block_limit' -or $packingMemory.counts.DRM.used -ne 0 -or
        $packingMemory.physicalSites -ne 0 -or $packingFault.initial.simulate.exitCode -ne 0 -or $packingFault.validation) {
        throw 'A packed-array declaration with the correct native attribute escaped the DRM gate.'
    }
    Write-Host 'PASS Rejects the packed declaration with zero inferred DRM while its public simulation passes'

    $split = Read-Data $siteCase.fault.reportPath
    $splitFit = $split.initial.fit
    $twoSites = $splitFit.ramBlocks
    $violation = $twoSites.violations[0]
    if (-not $siteCase.controlSnapshotMatched -or -not $siteCase.faultSnapshotMatched -or
        $split.initial.stage -cne 'fit' -or $splitFit.reason -cne 'ram_site_limit' -or $split.initial.simulate.exitCode -ne 0 -or
        $split.initial.netlist -or $split.validation -or $twoSites.counts.DRM.used -ne $oneSite.counts.DRM.used -or
        $twoSites.physicalSites -ne 2 -or ($twoSites.placements.site | Sort-Object -Unique).Count -ne 2 -or
        $violation.metric -cne 'physicalSites' -or $violation.used -ne 2 -or $violation.limit -ne 1 -or
        $violation.bound -cne 'max' -or $null -ne $violation.line -or
        $twoSites.reportSha256 -cne (Get-FileHash -LiteralPath $splitFit.reportPath).Hash -or
        $twoSites.netlistSha256 -cne (Get-FileHash -LiteralPath $twoSites.netlistPath).Hash) { throw 'A physical rather than logical DRM violation was expected.' }
    Write-Host 'PASS Rejects distinct physical sites at identical DRM use and retains the native location evidence'

    $relaxedDir = Join-Path $root 'relaxed'
    Copy-Item -LiteralPath (Split-Path -Parent $siteCase.faultConfig) -Destination $relaxedDir -Recurse
    $relaxedConfig = Join-Path $relaxedDir 'pango.json'
    $relaxedSettings = Read-Data $relaxedConfig
    $null = $relaxedSettings.synthesis.ramBlocks.DRM.Remove('physicalSites')
    [IO.File]::WriteAllText($relaxedConfig, (ConvertTo-Json -InputObject $relaxedSettings -Depth 15))
    $relaxed = Invoke-Example $relaxedConfig 'total-only'
    if ($relaxed.initial.fit.ramBlocks.physicalSites -ne 2 -or $relaxed.initial.netlist.status -cne 'passed' -or
        $relaxed.validation.status -cne 'passed' -or $relaxed.initial.netlist.testInputSha256 -cne $control.initial.netlist.testInputSha256) {
        throw 'The prior total-only policy did not reproduce unchanged behavior with two native locations.'
    }
    Write-Host 'PASS The same two-site snapshot passes native simulation and independent tests under the total-only policy'

    $synthesis = @{} + (Read-RtlProject $siteCase.controlConfig).Synthesis
    $synthesis.ramBlocks = Read-RtlPangoResourceLimits @{DRM=@{min=1;max=1;physicalSites=@{min=2}}} 'ramBlocks'
    $tooFew = [ordered]@{status='passed'; process=$controlFit.process; reportPath=$controlFit.reportPath}
    Add-RtlPangoResourceEvidence $tooFew $synthesis $oneSite.netlistPath 'ramBlocks'
    if ($tooFew.reason -cne 'ram_site_limit' -or $tooFew.ramBlocks.violations[0].bound -cne 'min' -or
        $tooFew.ramBlocks.violations[0].used -ne 1 -or $tooFew.ramBlocks.violations[0].limit -ne 2) { throw 'The physical lower bound did not use the original native locations.' }
    Write-Host 'PASS Evaluates a lower site bound against the actual packed placement'

    $capacityDir = Join-Path $root 'capacity-project'
    Copy-Item -LiteralPath (Split-Path -Parent $siteCase.controlConfig) -Destination $capacityDir -Recurse
    $capacityCfg = Join-Path $capacityDir 'pango.json'
    $capacitySettings = Read-Data $capacityCfg
    $capacitySettings.synthesis.ramBlocks.DRM = @{physicalSites=@{min=135}}
    [IO.File]::WriteAllText($capacityCfg, (ConvertTo-Json -InputObject $capacitySettings -Depth 15))
    $capacity = Invoke-Example $capacityCfg 'over-capacity' 2 'repair'
    if ($capacity.initial.fit.reason -cne 'ram_site_capacity' -or $capacity.attempts.Count -ne 0) { throw 'An impossible device site count reached repair.' }
    Write-Host 'PASS Stops before the model if the number of requested sites exceeds device capacity'

    $invalid = @(
        @{ resource=@{DRM=@{physicalSites=@{max=0.5}}}; field='ramBlocks'; message='expects nonnegative integer' }
        @{ resource=@{DRM=@{min=2;physicalSites=@{max=1}}}; field='ramBlocks'; message='requires compatible DRM units' }
        @{ resource=@{DRM=@{max=0.5;physicalSites=@{min=2}}}; field='ramBlocks'; message='requires compatible DRM units' }
        @{ resource=@{DSP=@{physicalSites=@{max=1}}}; field='dspBlocks'; message='has no resource range field' }
    )
    foreach ($item in $invalid) {
        $message = $null
        try { $null = Read-RtlPangoResourceLimits $item.resource $item.field }
        catch { $message = $_.Exception.Message }
        if ($message -cnotlike "*$($item.message)*") { throw 'An invalid or inconsistent physical site policy was accepted.' }
    }
    Write-Host 'PASS Rejects fractional, incompatible and non-RAM site policies before running PDS'

    $quartus = @{}
    if ($QuartusMap) {
        $env:QUARTUS_ROOTDIR = Split-Path -Parent (Split-Path -Parent $QuartusMap)
        $matrixHash = (Get-FileHash -LiteralPath (Join-Path $control.runDirectory 'baseline/bank_matrix_tb.sv')).Hash
        foreach ($layout in 'packed','split') {
            $projectDir = Join-Path $root "quartus-$layout-project"
            Copy-Item -LiteralPath $fixtures -Destination $projectDir -Recurse
            $config = Join-Path $projectDir 'rtlcheck.json'
            $settings = Read-Data $config
            $settings.synthesis.executable = $QuartusMap
            $settings.synthesis.ramBlocks.M9K = @{max=66}
            $settings.synthesis.netlistSimulation = @{instance='bank_tb.dut'; libraries=@('altera_primitives.v','cycloneive_atoms.v')}
            if ($layout -ceq 'split') { [IO.File]::Copy((Join-Path $fixtures 'pango_byte_bank.sv'), (Join-Path $projectDir 'byte_bank.sv'), $true) }
            [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 15))
            $result = Invoke-Example $config "quartus-$layout"
            $expected = if ($layout -ceq 'packed') { 1 } else { 2 }
            if ($result.initial.fit.ramBlocks.counts.M9K.used -ne $expected -or $result.initial.netlist.status -cne 'passed' -or
                $result.validation.status -cne 'passed' -or $result.initial.netlist.testInputSha256 -cne $control.initial.netlist.testInputSha256 -or
                $result.waveformAcceptance.observerSha256 -cne $wave.observerSha256 -or
                (Get-FileHash -LiteralPath (Join-Path $result.runDirectory 'baseline/bank_matrix_tb.sv')).Hash -cne $matrixHash) {
                throw "The Quartus $layout version did not preserve the common testbench and expected fitted count."
            }
            $quartus[$layout] = Join-Path $result.runDirectory 'summary.json'
        }
        Write-Host 'PASS Quartus replays both byte organizations with the identical Icarus testbench and uses one M9K for the packed array and two for the split array'
    }

    if ($EvidenceDir) {
        $receipt = [ordered]@{
            control=$siteCase.control.reportPath; arrayFault=$arrayCase.fault.reportPath; siteFault=$siteCase.fault.reportPath
            relaxed=(Join-Path $relaxed.runDirectory 'summary.json'); capacity=(Join-Path $capacity.runDirectory 'summary.json'); quartus=$quartus
        }
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt -Depth 5))
        Write-Host "Evidence in $root"
    }
} finally {
    $env:PATH = $previousPath
    $env:QUARTUS_ROOTDIR = $previousQuartus
    if (-not $EvidenceDir) {
        $resolved = (Resolve-Path -LiteralPath $root).Path
        $parent = (Resolve-Path -LiteralPath $base).Path.TrimEnd('\','/')
        if ((Split-Path -Parent $resolved) -cne $parent -or (Split-Path -Leaf $resolved) -cnotmatch '^drm-sites-[0-9a-f]{8}$') {
            throw 'Unexpected DRM site test output path.'
        }
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
