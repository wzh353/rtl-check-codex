#requires -Version 7.2
param([string]$QuartusMap, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
try { $QuartusMap = Find-RtlQuartusMap $QuartusMap }
catch {
    if ($QuartusMap) { throw }
    Write-Host 'SKIP AHB-Lite timing and netlist replay require Quartus II with Cyclone IV E support.'
    exit 0
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('ahb-phases-quartus-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$fixture = Join-Path $kit 'examples/evaluation/ahb-phases'
$inputHashes = @{}
foreach ($file in Get-ChildItem -LiteralPath $fixture -File) {
    $inputHashes[$file.Name] = (Get-FileHash -LiteralPath $file.FullName).Hash
}

function Invoke-Case([string]$Name, [string]$Project, [int]$ExpectedCode) {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config (Join-Path $Project 'quartus.json') `
        -OutDir (Join-Path $root $Name) -TimeoutSeconds 110 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedCode) { throw "$Name returned $code. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)" }
    $report
}

$originalPath = $env:PATH
$quartusBin = Split-Path -Parent (Resolve-Path -LiteralPath $QuartusMap).Path
try {
    $env:PATH = $quartusBin + [IO.Path]::PathSeparator + $originalPath
    $healthy = Invoke-Case 'constrained' $fixture 0
    $check = $healthy.initial
    $timing = $check.timing
    if ($healthy.status -cne 'passed' -or $check.synthesis.status -cne 'passed' -or $check.fit.status -cne 'passed' -or
        $timing.status -cne 'passed' -or -not $timing.constraintsComplete -or $timing.clocks.ahb_clk -ne 20 -or
        $null -eq $timing.worstSetupSlackNs -or $timing.worstSetupSlackNs -lt 0 -or
        $null -eq $timing.worstHoldSlackNs -or $timing.worstHoldSlackNs -lt 0 -or
        $check.netlist.status -cne 'passed' -or $check.netlist.case -cne 'wait-and-turnover' -or
        $check.netlist.binding.instance -cne 'ahb_phases_tb.dut' -or
        $healthy.validation.status -cne 'passed' -or $healthy.waveformAcceptance.status -cne 'ready') {
        throw "The fitted design, timing constraints, or functional replay failed. $($healthy.runDirectory)"
    }
    Write-Host 'PASS AHB-Lite Cyclone IV E meets 20 ns and passes functional netlist and independent replay.'

    $project = Join-Path $root 'missing-hready-delay'
    Copy-Item -LiteralPath $fixture -Destination $project -Recurse
    $sdcPath = Join-Path $project 'ahb.sdc'
    $sdc = [IO.File]::ReadAllText($sdcPath)
    if ([regex]::Matches($sdc, '(?m)^set_input_delay [^\r\n]+ HREADY\}\]').Count -ne 2) {
        throw 'Both input delay constraints must cover HREADY.'
    }
    [IO.File]::WriteAllText($sdcPath, $sdc.Replace(' HREADY}]', '}]'))
    $missing = Invoke-Case 'unconstrained' $project 1
    $failed = $missing.initial.timing
    $ports = $failed.coverage['Unconstrained Input Ports']
    $paths = $failed.coverage['Unconstrained Input Port Paths']
    if ($missing.status -cne 'failed' -or $missing.initial.stage -cne 'timing' -or
        $missing.initial.fit.status -cne 'passed' -or $failed.status -cne 'failed' -or
        $failed.reason -cne 'unconstrained_paths' -or $failed.constraintsComplete -ne $false -or
        $ports.setup -ne 1 -or $ports.hold -ne 1 -or $paths.setup -lt 1 -or $paths.hold -lt 1 -or
        $missing.initial.netlist -or $missing.validation -or $missing.waveformAcceptance.status -cne 'not_run' -or
        $missing.waveformAcceptance.vcdPath) {
        throw "TimeQuest did not stop acceptance on the missing HREADY input delays. $($missing.runDirectory)"
    }
    foreach ($entry in $inputHashes.GetEnumerator()) {
        if ((Get-FileHash -LiteralPath (Join-Path $fixture $entry.Key)).Hash -cne $entry.Value -or
            ($entry.Key -cne 'ahb.sdc' -and (Get-FileHash -LiteralPath (Join-Path $project $entry.Key)).Hash -cne $entry.Value)) {
            throw "The test changed a fixture input at $($entry.Key)."
        }
    }
    Write-Host 'PASS AHB-Lite missing HREADY input delays halt acceptance at TimeQuest.'
} finally {
    $env:PATH = $originalPath
}

$evidence = [ordered]@{
    healthy = Join-Path $healthy.runDirectory 'summary.json'
    unconstrained = Join-Path $missing.runDirectory 'summary.json'
    clockPeriodNs = $timing.clocks.ahb_clk
    worstSetupSlackNs = $timing.worstSetupSlackNs
    worstHoldSlackNs = $timing.worstHoldSlackNs
    netlist = $check.netlist.exportedPath
    netlistSha256 = $check.netlist.netlistSha256
    functionalCase = $check.netlist.case
    validation = $healthy.validation.status
    gtkw = $healthy.waveformAcceptance.gtkwPath
    stimulus = $healthy.waveformAcceptance.stimulusPath
    failedReason = $failed.reason
    unconstrainedInputPorts = $ports
    unconstrainedInputPaths = $paths
    sourceHashes = $inputHashes
}
[IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $evidence -Depth 10))
Write-Host "Evidence $root"
