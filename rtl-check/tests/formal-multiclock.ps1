#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Multiclock formal checks require Yosys'; return } }
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$base=if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { $temp }
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-multiclock-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project=Join-Path $root 'fifo'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/async-fifo-flags') -Destination $project -Recurse
$config=Join-Path $project 'multiclock.json'
$source=Join-Path $project 'async_fifo4.sv'
$harness=Join-Path $project 'fifo_clock_formal.sv'
$original=[IO.File]::ReadAllText($source)
$originalHarness=[IO.File]::ReadAllText($harness)
$inputs=@('async_fifo4.sv','fifo_smoke_tb.sv','fifo_clock_formal.sv','flags_model_tb.sv','spec.txt')
function Read-Data([string]$Path) {[IO.File]::ReadAllText($Path)|ConvertFrom-Json -AsHashtable}
$template=[IO.File]::ReadAllText($config)
function Settings {
    $p=$template|ConvertFrom-Json -AsHashtable
    $p.formal.executable=$Yosys
    $p
}
function Check([string]$Name,$Settings,[int]$Expected=0) {
    [IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $Settings -Depth 18))
    $digest=Get-RtlInputDigest $project $inputs
    $output=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code=$LASTEXITCODE
    $report=($output -join "`n")|ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected -or (Get-RtlInputDigest $project $inputs) -cne $digest) {
        throw "Unexpected exit $code for $Name. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)"
    }
    $report
}
function Confirm-ResetOrder($Formal) {
    $trace=$Formal.replay.traces | Where-Object id -ceq 'release_after_held_reset'
    $rows=@(Read-Data $trace.observationsPath)
    if ($trace.status -cne 'reproduced' -or $trace.step -ne 2 -or $rows[0].pins.rst_n -cne '0' -or $rows[0].pins.wreq -cne '1' -or
        $rows[1].pins.rst_n -cne '1' -or $rows[1].pins.wreq -cne '0' -or $rows[1].pins.rempty -cne '1' -or
        !($rows[1].clockEdges | Where-Object {$_.signal -ceq 'wclk' -and $_.edge -ceq 'posedge' -and $_.timePs -eq 10000}) -or !$trace.vcdClockEdgeChecks) {
        throw 'The replay did not hold reset and request across the clock transition in the shared step.'
    }
}

try {
    $good=Check 'control' (Settings)
    $f=$good.initial.formal
    if ($f.status -cne 'passed' -or $f.multiclock.samplePhase -cne 'after_clock_and_inputs' -or $f.replay.status -cne 'reproduced' -or
        !$f.assumptionsFeasible -or $f.reachedCount -ne 4 -or $f.reachedCoverCount -ne 6 -or $good.validation.status -cne 'passed' -or
        !$f.clockedChecks.sites.Count -or !(Select-String -LiteralPath $good.validation.simulate.stdout -Pattern '^FLAG_HISTORIES 32 CHECKS 3600 ' -Quiet)) {
        throw "Missing multiclock proof or native replay. $($f.diagnostic) $($f.replay.diagnostic) $($good.runDirectory)"
    }
    $both=@(Read-Data (($f.replay.traces|Where-Object id -ceq 'published_together').observationsPath))[-1]
    $later=@(Read-Data (($f.replay.traces|Where-Object id -ceq 'reader_observes_later').observationsPath))[-1]
    if ($both.step -ne 3 -or ($both.clockEdges.signal -join ',') -cne 'wclk,rclk' -or $later.step -ne 4 -or
        ($later.clockEdges | Where-Object signal -ceq 'rclk').edge -cne 'posedge') {throw 'The solved witnesses lost the actual two clock orders.'}
    Write-Host 'PASS Proves one-word FIFO latency and payload, replays both clock orders, and passes 32 independent histories'
    Confirm-ResetOrder $f
    Write-Host 'PASS Applies new reset and data after the physical clocks in a shared step and verifies the held inputs in VCD'
    $fall=$f.replay.traces | Where-Object id -ceq 'visible_at_fall'
    $last=@(Read-Data $fall.observationsPath)[-1]
    if ($fall.status -cne 'reproduced' -or $last.target.samplePhase -cne 'before_edge' -or
        $last.target.inputStep -ne $last.step-1 -or $last.target.clockEdges[0].signal -cne 'rclk' -or
        $last.target.clockEdges[0].edge -cne 'negedge' -or $last.target.clockEdges[0].timePs -ne $last.timePs-5000) {
        throw 'The falling-edge property lost its original sampling time or phase.'
    }
    Write-Host 'PASS Reports the actual falling-edge property time and the preceding input sample'

    $high=Settings
    $high.formal.clocks[1].initialLevel=1
    $f=(Check 'high-start' $high).initial.formal
    $row=@(Read-Data $f.replay.traces[0].observationsPath)[0]
    if ($f.replay.status -cne 'reproduced' -or $row.pins.rclk -cne '1' -or $row.clockEdges.Count) {throw 'The declared initial high clock became a fictitious edge.'}
    Write-Host 'PASS Starts the symbolic clock at the requested high level without reporting a boundary edge'

    [IO.File]::WriteAllText($harness,$originalHarness.Replace('start_in_reset: assume (!rst_n);','start_in_reset: assume (!rst_n && !rclk);'))
    $f=(Check 'contradictory-start' $high 2).initial.formal
    if ($f.reason -cne 'inconsistent_assumptions' -or $f.assumptionsFeasible -or $f.stepsPath) {throw 'The declared initial clock level was ignored by SAT.'}
    [IO.File]::WriteAllText($harness,$originalHarness)
    Write-Host 'PASS Checks the initial clock levels in the solver feasibility query'

    $missing=Settings
    $missing.formal.clocks=@($missing.formal.clocks[0])
    $f=(Check 'undeclared-clock' $missing 2).initial.formal
    if ($f.reason -cne 'unsupported_clock' -or $f.diagnostic -cnotmatch 'undeclared clock|declared, direct input clock' -or $f.stepsPath) {
        throw 'An undeclared clock reached SAT.'
    }
    [IO.File]::WriteAllText($harness,$originalHarness.Replace('written_data <= wdata;',"written_data <= wdata ^ {8{rclk}};"))
    $f=(Check 'clock-as-data' (Settings) 2).initial.formal
    if ($f.reason -cne 'unsupported_clock' -or $f.diagnostic -cnotmatch 'also drives sampled data' -or $f.stepsPath) {
        throw 'An edge simultaneously interpreted as sampled data reached SAT.'
    }
    [IO.File]::WriteAllText($harness,$originalHarness)
    Write-Host 'PASS Identifies an unlisted clock and a clock feeding sampled data through combinational logic'

    [IO.File]::WriteAllText($source,$original.Replace('wire next_empty = rnext == wg2;','wire next_empty = rnext == wg1;'))
    $bad=Check 'fault' (Settings) 1
    $f=$bad.initial.formal
    if ($bad.initial.stage -cne 'formal' -or $f.reason -cne 'assertion_failed' -or $f.violations[0].id -cne 'empty_latency' -or
        $f.replay.status -cne 'reproduced' -or !$f.replay.traces[0].gtkwPath) { throw "Missing native FIFO counterexample. $($f.diagnostic) $($f.replay.diagnostic) $($bad.runDirectory)" }
    $trace=$f.replay.traces[0]
    $badRow=@(Read-Data $trace.observationsPath)[-1]
    if ($badRow.pins.rempty -cne '0' -or ($badRow.clockEdges | Where-Object signal -ceq 'rclk').edge -cne 'posedge') {throw 'The early empty failure did not occur after a real read edge.'}
    Write-Host 'PASS Reproduces early empty deassertion from the exact solver clocks and pins in Icarus'

    if ($ModelSimBin) {
        $profile=Settings
        $profile.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}
        $bad=Check 'fault-modelsim' $profile 1
        $f=$bad.initial.formal
        if ($f.reason -cne 'assertion_failed' -or $f.replay.engine -cne 'modelsim' -or $f.replay.status -cne 'reproduced' -or
            !$f.replay.traces[0].vcdValueChecks) { throw "ModelSim did not reproduce the same port and property evidence. $($bad.runDirectory)" }
        Confirm-ResetOrder $f
        Write-Host 'PASS Reproduces the assertion endpoint and verifies native clock edges in ModelSim'
    }
    if ($EvidenceDir) {Write-Host "Evidence: $root"}
} finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root) -ceq $temp -and (Split-Path -Leaf $root) -cmatch '^rtl-multiclock-[0-9a-f]{8}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
