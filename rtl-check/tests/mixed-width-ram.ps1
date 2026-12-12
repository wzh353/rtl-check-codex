#requires -Version 7.2
param([switch]$Quartus, [string]$QuartusMap, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$fixture = Join-Path $kit 'examples/evaluation/mixed-width-ram'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('mixed-width-ram-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Invoke-RamCheck([string]$Config, [string]$Name, [string]$ExpectedStatus = 'passed') {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Config `
        -OutDir (Join-Path $root $Name) -TimeoutSeconds 120 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $expectedCode = if ($ExpectedStatus -ceq 'passed') { 0 } else { 1 }
    if ($code -ne $expectedCode -or $report.status -cne $ExpectedStatus) {
        throw "$Name failed. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)"
    }
    $report
}

$report = Invoke-RamCheck (Join-Path $fixture 'rtlcheck.json') 'portable'
$wave = $report.waveformAcceptance
$validation = $report.validation
if ($wave.status -cne 'ready' -or $wave.engine -cne 'icarus' -or $wave.sampleCount -ne 10 -or
    $wave.vcdValueChecks -ne 60 -or $wave.timescale -cne '1ps' -or $wave.randomSeeds.status -cne 'not_used' -or
    $validation.status -cne 'passed' -or $validation.passedCount -ne 1 -or
    -not (Select-String -LiteralPath $validation.cases[0].check.simulate.stdout -Pattern '^MIXED_WIDTH_SWEEP_PASS comparisons=1088$' -Quiet) -or
    -not [IO.File]::Exists($wave.gtkwPath)) {
    throw 'Missing primary replay, GTKWave save file, or independent sweep.'
}
$signal = 'mixed_width_ram_tb.rd_data'
foreach ($sample in @(
    @{drive=60; time=66; word=0x44a52211},
    @{drive=70; time=76; word=0x44a52211},
    @{drive=80; time=86; word=0x44a5b611},
    @{drive=90; time=96; word=0x44a5b611},
    @{drive=170; time=176; word=(0xE9345678L)}
)) {
    $trace = Read-RtlVcdTrace $wave.vcdPath @($signal) 4 $sample.time 'ns'
    $bits = [Convert]::ToString([long]$sample.word, 2).PadLeft(32, '0')
    $sampleRow = "| $($sample.drive) ns | $($sample.time) ns |"
    $expectedValues = "| rd_data=$($sample.word) | rd_data=$($sample.word) |"
    $tableMatches = Select-String -LiteralPath $wave.stimulusPath -Pattern $sampleRow -SimpleMatch
    if ($trace.valuesBeforeFailure[$signal] -cne $bits -or -not $tableMatches.Line.Contains($expectedValues)) {
        throw "The replay or table differs at $($sample.time) ns."
    }
}
$checks = 1
Write-Host 'PASS Icarus GTKWave replay and 1,088 independent comparisons'

$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -ReuseControls `
    -Manifest (Join-Path $kit 'examples/evaluation/mixed-width-ram.json') -OutDir (Join-Path $root 'matrix') -Json
$code = $LASTEXITCODE
$matrix = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 8) {
    throw "Mutation matrix failed. $($matrix.error) $($matrix.runDirectory)"
}
foreach ($id in 'compares-byte-and-word-address', 'forwards-wrong-byte-lane', 'updates-bypass-while-read-disabled', 'drops-high-word-address-bit') {
    $public = $matrix.cases | Where-Object id -CEQ "public.$id"
    $independent = $matrix.cases | Where-Object id -CEQ "independent.$id"
    if (-not ($public.controlRtlMatched -and $independent.controlRtlMatched -and $public.faultRtlMatched -and $independent.faultRtlMatched) -or
        $public.faultRtlSha256 -cne $independent.faultRtlSha256) {
        throw "Profiles used different RTL for $id."
    }
    if ($id -ceq 'drops-high-word-address-bit') {
        if ($public.detection.outcome -cne 'survived' -or $independent.detection.outcome -cne 'validation_only' -or
            $independent.observedFailure.validation -cne 'all-bytes-cross-half' -or
            $independent.observedFailure.message -cne 'Sweep wr=1 rd=1 byte=80 word=00 expected=4ee17462 actual=4ee17431') {
            throw 'The independent cross-half alias check did not distinguish the dropped address bit.'
        }
    } elseif ($public.detection.outcome -cne 'public_detected' -or $independent.detection.outcome -cne 'public_detected' -or
        $public.observedFailure.stage -cne 'simulate' -or $public.observedFailure.message -cne $public.expectedFailure.messageContains) {
        throw "Wrong assertion for $id."
    }
    $checks++
    Write-Host "PASS $id"
}

if ($Quartus -or $QuartusMap) {
    $originalPath = $env:PATH
    $map = Find-RtlQuartusMap $QuartusMap
    try {
        $env:PATH = (Split-Path -Parent $map) + [IO.Path]::PathSeparator + $originalPath
        $config = Join-Path $fixture 'quartus.json'
        $control = Invoke-RamCheck $config 'quartus'
        $faultDir = Join-Path $root 'mode-mutation'
        Copy-Item -LiteralPath $fixture -Destination $faultDir -Recurse
        $faultRtl = Join-Path $faultDir 'mixed_width_ram.sv'
        $rtlText = [IO.File]::ReadAllText($faultRtl)
        $mode = '.read_during_write_mode_mixed_ports("OLD_DATA")'
        if ([regex]::Matches($rtlText, [regex]::Escape($mode)).Count -ne 1) {
            throw 'Could not isolate the mixed-port collision mode.'
        }
        [IO.File]::WriteAllText($faultRtl, $rtlText.Replace($mode, '.read_during_write_mode_mixed_ports("DONT_CARE")'))
        $gateOnly = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
        $gateOnly.synthesis.Remove('ramBlocks')
        $faultConfig = Join-Path $faultDir 'quartus.json'
        [IO.File]::WriteAllText($faultConfig, ($gateOnly | ConvertTo-Json -Depth 12))
        $fault = Invoke-RamCheck $faultConfig 'quartus-dont-care' 'failed'

        $ungatedDir = Join-Path $root 'mode-mutation-ungated'
        Copy-Item -LiteralPath $faultDir -Destination $ungatedDir -Recurse
        $noContract = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
        $noContract.synthesis.Remove('ramInstances')
        $ungatedConfig = Join-Path $ungatedDir 'quartus.json'
        [IO.File]::WriteAllText($ungatedConfig, ($noContract | ConvertTo-Json -Depth 12))
        $ungated = Invoke-RamCheck $ungatedConfig 'quartus-dont-care-ungated'
    } finally { $env:PATH = $originalPath }

    foreach ($case in $control, $ungated) {
        $netlist = $case.initial.netlist
        if ($case.initial.fit.ramBlocks.counts.M9K.used -ne 1 -or $netlist.status -cne 'passed' -or
            $netlist.sourceStage -cne 'quartus_eda' -or $netlist.case -cne 'physical-sweep' -or
            -not (Select-String -LiteralPath $netlist.check.simulate.stdout -Pattern 'MIXED_WIDTH_SWEEP_PASS comparisons=1088' -Quiet)) {
            throw "Expected one fitted M9K and 1,088 native checks in $($case.runDirectory)."
        }
    }

    $good = $control.initial.fit.ramInstances
    $ram = $good.instances[0]
    if ($good.status -cne 'passed' -or $good.instances.Count -ne 1 -or $good.mismatches.Count -ne 0 -or
        $ram.values.clockMode -cne 'Single Clock' -or $ram.values.mixedPortReadDuringWrite -cne 'Old data' -or
        $ram.values.portADepth -ne 256 -or $ram.values.portAWidth -ne 8 -or
        $ram.values.portBDepth -ne 64 -or $ram.values.portBWidth -ne 32) {
        throw "Expected a single clock, 256x8 and 64x32, and Old data in $($control.runDirectory)."
    }
    $checks++
    Write-Host 'PASS Checks the fitted RAM contract and 1,088 functional netlist comparisons'

    $native = $fault.initial.fit.ramInstances
    $modeDiff = $native.mismatches | Where-Object field -CEQ 'mixedPortReadDuringWrite'
    $clockDiff = $native.mismatches | Where-Object field -CEQ 'clockMode'
    if ($fault.initial.stage -cne 'fit' -or $fault.initial.fit.reason -cne 'ram_instance_mismatch' -or
        $fault.initial.fit.ramBlocks -or $fault.initial.netlist -or $native.status -cne 'failed' -or
        $fault.initial.regressionsPassed -ne 1 -or $fault.initial.simulate.exitCode -ne 0 -or
        $native.mismatches.Count -ne 2 -or $modeDiff.expected -cne 'Old data' -or $modeDiff.actual -cne "Don't care" -or
        $clockDiff.expected -cne 'Single Clock' -or $clockDiff.actual -cne 'Dual Clocks' -or
        $ram.name -ceq $native.instances[0].name -or $ram.selector -cne $native.instances[0].selector -or
        $native.reportSha256 -cne (Get-FileHash -LiteralPath $fault.initial.fit.reportPath).Hash) {
        throw "The gate missed a measured hardware mismatch in $($fault.runDirectory)."
    }
    $checks++
    Write-Host 'PASS Stops at Fitter with the clock and collision mismatch despite both RTL simulations passing'
    if ($control.initial.netlist.testInputSha256 -cne $ungated.initial.netlist.testInputSha256 -or
        $control.initial.netlist.rtlSha256 -ceq $ungated.initial.netlist.rtlSha256 -or
        (Get-FileHash -LiteralPath $faultRtl).Hash -cne (Get-FileHash -LiteralPath (Join-Path $ungatedDir 'mixed_width_ram.sv')).Hash) {
        throw 'The native comparison did not preserve the exact test stimulus and fault.'
    }
    $receipt = [ordered]@{ referenceRun=$control.runDirectory; gatedRun=$fault.runDirectory; ungatedRun=$ungated.runDirectory;
        reportPath=$fault.initial.fit.reportPath; reportSha256=$native.reportSha256; actual=$native.instances; mismatches=$native.mismatches;
        testInputSha256=$control.initial.netlist.testInputSha256 }
    [IO.File]::WriteAllText((Join-Path $root 'native-evidence.json'), ($receipt | ConvertTo-Json -Depth 8))
    $checks++
    Write-Host 'PASS Reproduces the same defect escaping functional netlist replay without the contract'
}
Write-Host "All $checks mixed-width RAM checks passed."
Write-Host "Evidence $root"
