#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Global-clock formal checks require Yosys'; return } }
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$base=if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { $temp }
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-global-clock-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project=Join-Path $root 'snapshot'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/dual-edge-snapshot') -Destination $project -Recurse
$config=Join-Path $project 'snapshot.json'
$source=Join-Path $project 'snapshot.sv'
$original=[IO.File]::ReadAllText($source)
$mutant=$original.Replace('popped <= payload;', 'popped <= {payload[3:0], payload[7:4]};')
$inputs=@('snapshot.sv','snapshot_smoke_tb.sv','snapshot_formal.sv','snapshot_model_tb.sv','spec.txt')
$template=[IO.File]::ReadAllText($config)
function Read-Data([string]$Path) { [IO.File]::ReadAllText($Path)|ConvertFrom-Json -AsHashtable }
function Check([string]$Name,[string]$Engine,[int]$Expected,[switch]$WithoutFormal) {
    $profile=$template | ConvertFrom-Json -AsHashtable
    $profile.formal.executable=$Yosys
    if ($Engine -ceq 'modelsim') { $profile.simulator=@{engine='modelsim';binDirectory=$ModelSimBin} }
    if ($WithoutFormal) { $profile.Remove('formal') }
    [IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $profile -Depth 14))
    $digest=Get-RtlInputDigest $project $inputs
    $output=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code=$LASTEXITCODE
    $report=($output -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected -or (Get-RtlInputDigest $project $inputs) -cne $digest) {
        throw "Unexpected exit $code for $Name. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)"
    }
    $report
}

function Confirm-GlobalTraces($Formal) {
    if ($Formal.multiclock.globalClockCells -lt 1 -or $Formal.replay.globalClock.stateCells -lt 1 -or
        $Formal.replay.globalClock.samplePhase -cne 'before_physical_edges' -or $Formal.replay.status -cne 'reproduced') {
        throw "Missing global clock replay. $($Formal.replay.diagnostic)"
    }
    foreach ($trace in $Formal.replay.traces) {
        $rows=@(Read-Data $trace.observationsPath)
        if ($trace.status -cne 'reproduced' -or $trace.vcdGlobalClockEdgeChecks -ne (2*($rows.Count-1)) -or
            $rows[0].Contains('globalClockTimePs') -or $rows[0].pins.payload -cne '10100101' -or
            $trace.firstUnknownAssumption -or $trace.firstAssumptionViolation -or !$trace.vcdPath -or !$trace.gtkwPath) {
            throw "Invalid global trace '$($trace.id)'. $($trace.diagnostic) $($trace.observationsPath)"
        }
        for ($i=1; $i -lt $rows.Count; $i++) {
            if ($rows[$i].globalClockTimePs -ne $i*10000 -or $rows[$i].pins.payload -ceq $rows[$i-1].pins.payload) {
                throw 'The common step or global assumption was lost in the native replay.'
            }
        }
        if (!(Select-String -LiteralPath $trace.gtkwPath -Pattern ([regex]::Escape($Formal.replay.globalClock.signal)) -Quiet)) {
            throw 'GTKWave omits the native observer clock.'
        }
    }
    $shared=$Formal.replay.traces | Where-Object id -CEQ 'shared_edges'
    $idle=$Formal.replay.traces | Where-Object id -CEQ 'hold_clocks'
    $fall=$Formal.replay.traces | Where-Object id -CEQ 'falling_sample'
    $both=@(Read-Data $shared.observationsPath)[-1]
    $held=@(Read-Data $idle.observationsPath)[-1]
    $falling=@(Read-Data $fall.observationsPath)[-1]
    if ($both.step -ne 2 -or $held.step -ne 2 -or ($both.clockEdges.signal -join ',') -cne 'push_clk,pop_clk' -or
        ($both.clockEdges.edge -join ',') -cne 'posedge,negedge' -or
        ($both.clockEdges | Where-Object timePs -NE $both.globalClockTimePs) -or $both.timePs -ne 15000 -or
        $both.pins.staged_payload -cne '10100101' -or $both.pins.pushed -cne '00000000' -or $both.pins.popped -cne '00000000' -or
        $idle.vcdClockEdgeChecks -ne 0 -or $held.clockEdges.Count -or $held.pins.staged_payload -cne '10100101' -or
        $falling.target.samplePhase -cne 'before_edge' -or $falling.target.inputStep -ne 1 -or
        $falling.target.clockEdges[0].timePs -ne $falling.globalClockTimePs) {
        throw 'The replay lost the held data, idle step, or physical falling-edge sampling point.'
    }
}

try {
    $engines=@('icarus')
    if ($ModelSimBin) { $engines+='modelsim' }
    foreach ($engine in $engines) {
        [IO.File]::WriteAllText($source,$original)
        $good=Check "$engine-control" $engine 0
        $f=$good.initial.formal
        if ($f.status -cne 'passed' -or !$f.assumptionsFeasible -or $f.assumptionCount -ne 2 -or
            $f.reachedCount -ne 3 -or $f.reachedCoverCount -ne 3 -or $good.validation.status -cne 'passed') {
            throw "Missing formal or independent model results for $engine. $($f.diagnostic) $($good.runDirectory)"
        }
        Confirm-GlobalTraces $f
        Write-Host "PASS $engine replays shared and idle clock steps with held payload, global history and the original falling-edge property"

        [IO.File]::WriteAllText($source,$mutant)
        $bad=Check "$engine-mutation" $engine 1
        $f=$bad.initial.formal
        if ($bad.initial.stage -cne 'formal' -or $f.reason -cne 'assertion_failed' -or
            $f.violations.Count -ne 1 -or $f.violations[0].id -cne 'pop_sample') {
            throw "The byte ordering fault missed its original assertion in $engine. $($bad.runDirectory)"
        }
        Confirm-GlobalTraces $f
        $trace=$f.replay.traces | Where-Object id -CEQ 'pop_sample'
        $rows=@(Read-Data $trace.observationsPath)
        $last=$rows[-1]
        $before=$rows[-2].pins.staged_payload
        if ($trace.step -lt 3 -or $last.target.event -cne 'hit' -or
            ($last.clockEdges | Where-Object signal -CEQ 'pop_clk').edge -cne 'negedge' -or
            $last.pins.popped -ceq $before -or $last.pins.popped -cne ($before.Substring(4)+$before.Substring(0,4))) {
            throw "The native assertion failed without reproducing the swapped data in $engine."
        }
        Write-Host "PASS $engine reproduces the original assertion and the two swapped payload nibbles"
    }
    $independent=Check 'independent-mutation' 'icarus' 1 -WithoutFormal
    if ($independent.initial.status -cne 'passed' -or $independent.validation.status -cne 'failed') {
        throw "The independent model failed to detect the fault that passed the smoke test. $($independent.runDirectory)"
    }
    Write-Host 'PASS The immutable independent model detects the fault missed by the public smoke test'
    if ($EvidenceDir) { Write-Host "Evidence: $root" }
} finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root) -ceq $temp -and (Split-Path -Leaf $root) -cmatch '^rtl-global-clock-[0-9a-f]{8}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
