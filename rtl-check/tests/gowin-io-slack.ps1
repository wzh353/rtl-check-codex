#requires -Version 7.2
param([string]$GowinShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (-not $GowinShell) {
    $GowinShell = (Get-Command gw_sh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $GowinShell -or -not $ModelSimBin) { Write-Host 'SKIP Gowin I/O slack requires gw_sh and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$ExpectedExit, [string]$Mode = 'check') {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 12))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') $Mode -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 85 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('gowin-io-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
try {
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/gowin-io-pipe') -Destination $project -Recurse
    $config = Join-Path $project 'rtlcheck.json'
    $settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
    $settings.synthesis.executable = $GowinShell
    $settings.simulator.binDirectory = $ModelSimBin
    $limits = $settings.synthesis.timing.ioSlack
    $passed = Invoke-Case 'original' 0
    $timing = $passed.initial.timing
    $io = $timing.ioSlack
    $outputSetup, $outputHold, $inputSetup, $inputHold = $io.checks
    if ($io.status -cne 'passed' -or $io.checks.Count -ne 4 -or
        ($passed.initial.netlist.selectionRuns.sdf.actualSelection -join ',') -cne 'minimum,typical,maximum' -or
        ($passed.initial.netlist.selectionRuns.status -join ',') -cne 'passed,passed,passed' -or
        $passed.validation.status -cne 'passed' -or
        -not (Select-String -LiteralPath $passed.validation.cases[0].check.simulate.stdout -SimpleMatch 'IO_PIPE_VALIDATED checks=16' -Quiet)) {
        throw 'The four physical I/O bounds must pass before timed simulation and independent acceptance.'
    }
    Write-Host 'PASS Checks four scoped Gowin bounds before three native SDF selections and independent validation'

    $lines = [IO.File]::ReadAllLines($timing.reportPath)
    if ($outputSetup.port -cne 'tx[3]' -or $outputSetup.to -cne 'tx_3_obuf/O' -or $outputSetup.slackNs -ne 3.486 -or
        $outputSetup.arrivalNs -ne 9.514 -or $outputSetup.requiredNs -ne 13 -or $outputSetup.constraintDelayNs -ne -7 -or
        $outputSetup.launchEdge -cne 'rising' -or $outputSetup.captureEdge -cne 'rising' -or
        $outputSetup.delayModel -cnotlike 'Slow*' -or $outputHold.constraintDelayNs -ne 0.5 -or
        $inputSetup.from -cne 'd_0_ibuf/I' -or $inputSetup.constraintDelayNs -ne 3 -or
        $inputHold.slackNs -ne 1.043 -or $inputHold.constraintDelayNs -ne 1.6 -or $inputHold.delayModel -cnotlike 'Fast*' -or
        $lines[$outputSetup.line - 1] -notmatch '3\.486.*tx_3_obuf/O' -or
        $lines[$outputSetup.constraintLine - 1] -notmatch '-7\.000\s+tOut\s+.*tx_3_obuf' -or
        $lines[$inputHold.constraintLine - 1] -notmatch '1\.600\s+tIn\s+.*d_0_ibuf/I' -or
        $io.reportSha256 -cne (Get-FileHash -LiteralPath $timing.reportPath).Hash -or
        $io.netlistSha256 -cne (Get-FileHash -LiteralPath $io.netlistPath).Hash) {
        throw 'The scoped paths lost exact physical endpoints, timing values, report locations, or original artifacts.'
    }
    Write-Host 'PASS Binds each logical bit and signed external delay to original report and pad netlist rows'

    $timed = $settings.synthesis.netlistSimulation
    $simulator = $settings.simulator
    $settings.synthesis.Remove('netlistSimulation')
    $settings.simulator = @{engine='icarus'}
    $static = Invoke-Case 'scoped-icarus' 0
    $settings.synthesis.netlistSimulation = $timed
    $settings.simulator = $simulator
    if ($static.initial.engine -cne 'icarus' -or $static.initial.timing.ioSlack.status -cne 'passed' -or
        $static.initial.netlist -or $static.validation.status -cne 'passed' -or
        -not [IO.File]::Exists($static.initial.timing.ioSlack.netlistPath)) {
        throw 'Scoped timing must export the pad netlist and work with Icarus before any timed simulation is configured.'
    }
    Write-Host 'PASS Measures scoped I/O slack with an Icarus public case and no netlist replay'

    $rtlPath = Join-Path $project 'port_pipe.v'
    $original = [IO.File]::ReadAllText($rtlPath)
    $mutant = $original.Replace('else sent <= mixed;', 'else sent <= d;').Replace('assign tx = sent;', "assign tx = sent + {sent[2:0], 1'b0};")
    [IO.File]::WriteAllText($rtlPath, $mutant)
    $fault = Invoke-Case 'fault' 1
    $gate = $fault.initial.timing
    $hit = $gate.ioSlack.violations[0]
    if ($fault.initial.stage -cne 'timing' -or $fault.initial.fit.status -cne 'passed' -or $fault.initial.simulate.exitCode -ne 0 -or
        $gate.worstSetupSlackNs -lt 0 -or $gate.worstHoldSlackNs -lt 0 -or $gate.reason -cne 'io_slack_violation' -or
        $gate.ioSlack.violations.Count -ne 1 -or $hit.port -cne 'tx[3]' -or $hit.type -cne 'setup' -or
        $hit.slackNs -ne 0.718 -or $hit.minimumNs -ne 1 -or $hit.arrivalNs -ne 12.282 -or
        $fault.initial.netlist -or $fault.validation) {
        throw 'The post-register encoder must fail on the scoped 1 ns tx[3] margin before running SDF.'
    }
    Write-Host 'PASS Finds the positive 0.718 ns setup slack below the 1 ns output margin with passing global timing'

    $timed.replayOnTimingFailure = $true
    $diagnostic = Invoke-Case 'scoped-fault-replay' 1
    $gate = $diagnostic.initial.netlist
    $runs = $gate.selectionRuns
    $worst = $runs | Where-Object requestedSelection -CEQ 'maximum'
    if ($diagnostic.initial.stage -cne 'timing' -or $diagnostic.initial.timing.reason -cne 'io_slack_violation' -or
        $diagnostic.validation -or -not $gate.diagnosticOnly -or
        ($runs.sdf.actualSelection -join ',') -cne 'minimum,typical,maximum' -or
        ($runs.status -join ',') -cne 'passed,passed,failed' -or
        ($runs.sdf.sha256 | Select-Object -Unique).Count -ne 1 -or
        ($runs | Where-Object netlistSha256 -CNE $diagnostic.initial.timing.ioSlack.netlistSha256) -or
        $gate.testInputSha256 -cne $passed.initial.netlist.testInputSha256 -or
        $worst.firstError.inputFile -cne 'io_pipe_tb.sv' -or $worst.firstError.simulationTime -ne 83 -or
        $worst.firstError.simulationTimeUnit -cne 'ns' -or $worst.firstError.message -cne 'sample=1 input=1 expected=3 actual=1' -or
        $worst.waveform.status -cne 'captured' -or -not [IO.File]::Exists($worst.waveform.gtkwPath)) {
        throw 'The scoped Gowin failure did not retain the original routed artifact and its maximum-delay assertion.'
    }
    Write-Host 'PASS Replays all Gowin delay selections after a measured timing failure and retains the 83 ns maximum-delay assertion'

    $settings.synthesis.Remove('netlistSimulation')
    $settings.synthesis.timing.Remove('ioSlack')
    $global = Invoke-Case 'global-only' 0
    if ($global.initial.timing.status -cne 'passed' -or $global.validation.status -cne 'passed') {
        throw 'The same mutant must pass the global timing and independent functional checks.'
    }
    Write-Host 'PASS The same fault passes with only global timing and the original functional tests'

    [IO.File]::WriteAllText($rtlPath, $original)
    $settings.synthesis.netlistSimulation = $timed
    $settings.synthesis.timing.ioSlack = $limits
    $limits[0].referenceEdge = 'falling'
    $wrongEdge = Invoke-Case 'wrong-edge' 2 'repair'
    $limits[0].referenceEdge = 'rising'
    if ($wrongEdge.initial.timing.reason -cne 'io_slack_unmeasured' -or $wrongEdge.initial.netlist -or $wrongEdge.attempts.Count -ne 0 -or
        ($wrongEdge.initial.timing.ioSlack.missing.referenceEdge -join ',') -cne 'falling,falling') {
        throw 'Missing falling-edge paths should stop before calling Codex.'
    }
    Write-Host 'PASS Requires the requested reference edge before any repair attempt'

    $changed = $lines.Clone()
    $changed[$outputSetup.constraintLine - 1] = $changed[$outputSetup.constraintLine - 1].Replace('tOut', 'tNET')
    $damaged = Join-Path $root 'damaged.tr'
    [IO.File]::WriteAllLines($damaged, [string[]]$changed)
    $native = Read-RtlGowinTimingReport $damaged -IncludeIoDetails
    $check = Get-RtlGowinIoSlackEvidence $native $damaged $io.netlistPath 'port_pipe' $limits
    if ($check.reason -cne 'io_slack_unmeasured' -or
        $check.missing[0].reason -cne 'external_delay_unmeasured' -or $check.missing[0].port -cne 'tx[3]') {
        throw 'A numeric slack row alone must not certify an external output-delay measurement.'
    }
    Write-Host 'PASS Requires a matching external delay row as well as the numeric slack'

    $netlist = [IO.File]::ReadAllText($io.netlistPath)
    $foreign = Join-Path $root 'foreign.vo'
    [IO.File]::WriteAllText($foreign, $netlist.Replace('module port_pipe(', 'module foreign_top('))
    $wrongTop = Get-RtlGowinIoSlackEvidence $native $damaged $foreign 'port_pipe' $limits
    $ambiguous = Join-Path $root 'ambiguous.vo'
    $duplicate = "OBUF duplicate_pad (.I(tx_d[3]), .O(tx[3]));`nendmodule"
    [IO.File]::WriteAllText($ambiguous, $netlist.Replace('endmodule', $duplicate))
    $wrongPort = Get-RtlGowinIoSlackEvidence $native $damaged $ambiguous 'port_pipe' $limits
    if ($wrongTop.reason -cne 'invalid_io_netlist' -or $wrongPort.missing[0].reason -cne 'ambiguous_pad') {
        throw 'The requested top-level bit must bind to one routed physical pad.'
    }
    Write-Host 'PASS Rejects a foreign top or multiple routed pads for the same logical bit'

    foreach ($entry in @(
        @{ioSlack=@()},
        @{ioSlack=@($limits[0],$limits[0])},
        @{ioSlack=@(@{direction='output';port='tx[*]';referenceClock='board_clk';referenceEdge='rising';minSetupSlackNs=1})},
        @{ioSlack=@(@{direction='output';port='tx[3]';referenceClock='board_clk';referenceEdge='rising'})}
    )) {
        $entry.clocks = @{board_clk=20}
        $message = try { $null = Read-RtlGowinTimingSettings $entry @('io.sdc') } catch { $_.Exception.Message }
        if ($message -notmatch 'ioSlack') { throw 'An invalid I/O slack scope was accepted.' }
    }
    Write-Host 'PASS Validates unique literal scopes and explicit required margins'

    if ($EvidenceDir) {
        $receipt = [ordered]@{passed=(Join-Path $passed.runDirectory 'summary.json'); fault=(Join-Path $fault.runDirectory 'summary.json')
            diagnostic=(Join-Path $diagnostic.runDirectory 'summary.json')
            global=(Join-Path $global.runDirectory 'summary.json'); wrongEdge=(Join-Path $wrongEdge.runDirectory 'summary.json')}
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt))
        Write-Host "Evidence in $root"
    }
} finally {
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Agowin-io-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
