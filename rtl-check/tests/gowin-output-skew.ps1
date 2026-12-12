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
if (-not $GowinShell -or -not $ModelSimBin) { Write-Host 'SKIP Gowin output skew requires gw_sh and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$ExpectedExit, [string]$Mode = 'check') {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 12))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') $Mode -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 85 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('gowin-skew-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
try {
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/gowin-io-pipe') -Destination $project -Recurse
    $config = Join-Path $project 'skew.json'
    $settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
    $settings.synthesis.executable = $GowinShell
    $settings.simulator.binDirectory = $ModelSimBin
    $timing = $settings.synthesis.timing
    $groups = $timing.outputBusSkew
    $group = $groups[0]
    $good = Invoke-Case 'all-stages' 0
    $result = $good.initial.timing
    $skew = $result.outputBusSkew
    $checked = $skew.checks[0]
    $runs = $good.initial.netlist.selectionRuns
    if ($result.ioSlack.status -cne 'passed' -or $result.ioSlack.checks.Count -ne 8 -or
        $skew.status -cne 'passed' -or $checked.actualNs -ne 3.551 -or $checked.basis -cne 'setup_hold_envelope' -or
        $checked.lanes.Count -ne 4 -or ($runs.status -join ',') -cne 'passed,passed,passed' -or
        $good.validation.status -cne 'passed') {
        throw 'Expected independent per-port, bus group, original SDF and holdout checks on the healthy design.'
    }
    Write-Host 'PASS Checks four external output pins and the measured Gowin skew bound before SDF and independent validation'

    $lines = [IO.File]::ReadAllLines($result.reportPath)
    $first = $checked.earliest
    $last = $checked.latest
    if ($first.port -ceq $last.port -or $first.actualNs -ne 5.963 -or $last.actualNs -ne 9.514 -or
        $first.analysis -cne 'hold' -or $first.delayModel -cnotlike 'Fast*' -or
        $last.analysis -cne 'setup' -or $last.delayModel -cnotlike 'Slow*' -or
        $lines[$first.launchLine - 1] -notmatch '^\s*0\.000\s+0\.000\s+active clock edge time' -or
        $lines[$last.line - 1] -notmatch '3\.486.*tx_[0-3]_obuf/O' -or
        $lines[$last.arrivalLine - 1] -notmatch '^\s*9\.514.*tx_[0-3]_obuf/O' -or
        $lines[$last.constraintLine - 1] -notmatch '-7\.000\s+tOut\s+.*tx_[0-3]_obuf' -or
        $skew.netlistSha256 -cne $result.ioSlack.netlistSha256 -or
        $skew.netlistSha256 -cne (Get-FileHash -LiteralPath $skew.netlistPath).Hash -or
        $skew.reportSha256 -cne (Get-FileHash -LiteralPath $result.reportPath).Hash) {
        throw 'The bus result did not preserve two different ports, native models and exact artifact positions.'
    }
    Write-Host 'PASS Binds both skew endpoints to the pad netlist, launch origins, signed delays and two native timing models'

    $rtl = Join-Path $project 'port_pipe.v'
    $original = [IO.File]::ReadAllText($rtl)
    $manifest = [IO.File]::ReadAllText((Join-Path $kit 'examples/evaluation/gowin-output-skew.json')) | ConvertFrom-Json -AsHashtable
    $mutation = $manifest.cases[0].mutations[0]
    [IO.File]::WriteAllText($rtl, $original.Replace($mutation.before, $mutation.after))
    $fault = Invoke-Case 'late-lane' 1
    $violation = $fault.initial.timing.outputBusSkew.violations[0]
    if ($fault.initial.stage -cne 'timing' -or $fault.initial.timing.reason -cne 'output_bus_skew_violation' -or
        $fault.initial.simulate.exitCode -ne 0 -or $fault.initial.timing.violations -or
        $fault.initial.timing.ioSlack.status -cne 'passed' -or $fault.initial.netlist -or $fault.validation -or
        $violation.actualNs -ne 6.168 -or $violation.limitNs -ne 5 -or $violation.latest.port -cne 'tx[3]' -or
        $violation.earliest.port -ceq 'tx[3]' -or $violation.latest.actualNs -ne 12.131) {
        throw 'The isolated late lane must fail the 5 ns group limit despite passing each pin.'
    }
    Write-Host 'PASS Detects the late high bit at 6.168 ns while all individual timing limits and the original RTL case pass'

    $settings.synthesis.Remove('netlistSimulation')
    $timing.Remove('outputBusSkew')
    $portsOnly = Invoke-Case 'ports-only' 0
    if ($portsOnly.initial.timing.ioSlack.status -cne 'passed' -or $portsOnly.validation.status -cne 'passed') {
        throw 'The original per-port checks and independent suite should pass on the late-lane implementation.'
    }
    Write-Host 'PASS Accepts the same fault in the original functional and per-pin checks alone'

    [IO.File]::WriteAllText($rtl, $original)
    $timing.outputBusSkew = $groups
    $group.clockEdge = 'falling'
    $missing = Invoke-Case 'missing-edge' 2 'repair'
    if ($missing.initial.timing.reason -cne 'output_bus_skew_unmeasured' -or $missing.attempts.Count -ne 0 -or
        $missing.initial.timing.outputBusSkew.missing.Count -ne 4 -or
        $missing.initial.timing.outputBusSkew.missing[0].reason -cne 'missing_bounds') {
        throw 'A rising-launch report cannot qualify the requested falling-launch bus.'
    }
    Write-Host 'PASS Stops before any model call when the selected launch edge is absent'

    $sdc = Join-Path $project 'io.sdc'
    [IO.File]::WriteAllText($rtl, $original.Replace('posedge', 'negedge'))
    $newConstraints = [IO.File]::ReadAllText($sdc).Replace('-clock [get_clocks {board_clk}]', '-clock [get_clocks {board_clk}] -clock_fall')
    [IO.File]::WriteAllText($sdc, $newConstraints)
    $timing.Remove('ioSlack')
    $settings.top = 'port_pipe'
    $settings.testbenches = @()
    $settings.simulator = @{engine='icarus'}
    $settings.Remove('waveform')
    $settings.Remove('passMarker')
    $settings.Remove('validation')
    $group.maxSkewNs = 3
    $falling = Invoke-Case 'falling-launch' 0
    $fallingSkew = $falling.initial.timing.outputBusSkew
    $fall = $fallingSkew.checks[0]
    if ($fallingSkew.status -cne 'passed' -or $fall.actualNs -ne 2.932 -or
        $fall.earliest.launchNs -ne 10 -or $fall.latest.launchNs -ne 10 -or
        $fall.earliest.arrivalNs -ne 14.987 -or $fall.latest.arrivalNs -ne 17.919 -or
        $fall.earliest.actualNs -ne 4.987 -or $fall.latest.actualNs -ne 7.919 -or
        -not [IO.File]::Exists($fallingSkew.netlistPath)) {
        throw 'The native falling-edge arrivals must be normalized to the 10 ns launch origins.'
    }
    Write-Host 'PASS Normalizes a real falling launch to its nonzero clock origin without enabling netlist simulation'

    $group.clockEdge = 'rising'
    $group.maxSkewNs = 3.551
    $native = Read-RtlGowinTimingReport $result.reportPath -IncludeIoDetails
    $onLimit = Get-RtlGowinOutputBusSkewEvidence $native $result.reportPath $skew.netlistPath 'port_pipe' $groups
    $altered = $lines.Clone()
    $altered[$last.launchLine - 1] = $altered[$last.launchLine - 1].Replace('active clock edge time', 'edge origin unavailable')
    $damaged = Join-Path $root 'missing-launch.tr'
    [IO.File]::WriteAllLines($damaged, [string[]]$altered)
    $native = Read-RtlGowinTimingReport $damaged -IncludeIoDetails
    $lost = Get-RtlGowinOutputBusSkewEvidence $native $damaged $skew.netlistPath 'port_pipe' $groups
    if ($onLimit.status -cne 'passed' -or $onLimit.checks[0].actualNs -ne 3.551 -or
        $lost.reason -cne 'output_bus_skew_unmeasured' -or $lost.missing[0].port -cne $last.port -or
        $lost.missing[0].reason -cne 'invalid_bounds') {
        throw 'The exact limit needs the reported origin and the original decimal precision.'
    }
    Write-Host 'PASS Accepts the exact decimal boundary and rejects a matching path without its launch time'

    $bounds = @(@{port='a';minNs=[decimal]4;maxNs=[decimal]12}, @{port='b';minNs=[decimal]6;maxNs=[decimal]8})
    $distinct = Get-RtlDistinctOutputBusSkew $bounds
    if ($distinct.actualNs -ne 6 -or $distinct.earliest.port -cne 'b' -or $distinct.latest.port -cne 'a') {
        throw 'The same lane may not be paired with itself even when it supplies both overall extrema.'
    }
    Write-Host 'PASS Excludes two measurements of the same lane from the skew bound'

    foreach ($invalid in @(@{id='repeated';clock='board_clk';clockEdge='rising';ports=@('tx[0]','tx[0]');maxSkewNs=1},
        @{id='wildcard';clock='board_clk';clockEdge='rising';ports=@('tx[*]','tx[1]');maxSkewNs=1},
        @{id='badclock';clock='absent';clockEdge='rising';ports=@('tx[0]','tx[1]');maxSkewNs=1})) {
        $message = try { $null = Read-RtlGowinTimingSettings @{clocks=@{board_clk=20};outputBusSkew=@($invalid)} @('io.sdc') }
            catch { $_.Exception.Message }
        if ($message -notmatch 'outputBusSkew') { throw 'Accepted an invalid Gowin bus scope.' }
    }
    Write-Host 'PASS Validates literal and distinct lanes and declared launch clocks'

    if ($EvidenceDir) {
        $proof = [ordered]@{good=(Join-Path $good.runDirectory 'summary.json');fault=(Join-Path $fault.runDirectory 'summary.json')
            portsOnly=(Join-Path $portsOnly.runDirectory 'summary.json');falling=(Join-Path $falling.runDirectory 'summary.json')
            missing=(Join-Path $missing.runDirectory 'summary.json')}
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $proof))
        Write-Host "Evidence in $root"
    }
} finally {
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Agowin-skew-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
