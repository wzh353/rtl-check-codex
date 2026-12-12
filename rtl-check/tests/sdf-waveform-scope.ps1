#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $ModelSimBin) { Write-Host 'SKIP Native waveform scope requires ModelSim.'; exit 0 }
. (Join-Path $kit 'lib/Check.ps1')

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('sdf-scope-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$design = @'
`timescale 1ps/1ps
module timing_leaf(input D0, CLK);
    specify
        $setup(posedge D0, posedge CLK, 3);
    endspecify
endmodule
module flat_leaf(input D0, CLK);
    specify
        $setup(posedge D0, posedge CLK, 4);
    endspecify
endmodule
module timing_branch(input d, clk);
    timing_leaf branch(d, clk);
endmodule
module timing_dut(input d, clk);
    timing_branch leg(d, clk);
    flat_leaf \leg.branch  (d, clk);
endmodule
'@
$bench = @'
`timescale 1ps/1ps
module timing_tb;
    reg d=0, clk=0;
    timing_dut dut(d, clk);
    initial begin
        #5 d=1;
        #2 clk=1;
        #1 $display("SCOPE_PASS");
        $finish;
    end
endmodule
'@
$scopeList = @'
(DELAYFILE
 (DIVIDER /)
 (CELL
  (CELLTYPE "timing_leaf")
  (INSTANCE leg/branch)
 )
 (CELL
  (CELLTYPE "flat_leaf")
  (INSTANCE leg\.branch)
 )
)
'@
function Invoke-Capture([string]$Name, $Pins) {
    $logs = [IO.Directory]::CreateDirectory((Join-Path $root $Name)).FullName
    $work = [IO.Directory]::CreateDirectory((Join-Path $logs 'work')).FullName
    Copy-RtlInputs $project $root $work
    $project.NativeVcd = '../timing.vcd'
    $project.NativeVcdPins = $Pins
    $simulation = Invoke-RtlSimulationCheck $project $work $logs '' '' 25 $root
    $audit = Get-RtlModelSimTimingAudit $simulation.simulate $sdf @{maxViolations=0}
    $nested = $audit.violations | Where-Object instance -CEQ '/timing_tb/dut/leg/branch'
    $flat = $audit.violations | Where-Object instance -CEQ '/timing_tb/dut/\leg.branch'
    if ($simulation.timedOut -or $audit.counts.violations -ne 2 -or
        $nested.intervalFs -ne 2000 -or $nested.limitFs -ne 3000 -or $flat.intervalFs -ne 2000 -or $flat.limitFs -ne 4000 -or
        -not (Select-String -LiteralPath $simulation.simulate.stdout -Pattern '^# SCOPE_PASS$' -Quiet)) {
        throw "The scope fixture did not emit both original setup violations. $logs"
    }
    return [ordered]@{logs=$logs; check=$simulation; nested=$nested; flat=$flat}
}

function Locate-Edges($Capture, $Event, $Pins) {
    $result = @{sdf=@{runtime=@{primaryError=$Event}}}
    Add-RtlSdfWaveform $result $Capture.check $project.Waveform $Capture.logs -NativePins $Pins
    if ($result.waveform.status -cne 'captured') { throw "The public waveform was lost. $($result.waveform.diagnostic)" }
    return $result.waveform
}

try {
    [IO.File]::WriteAllText((Join-Path $root 'scope.sv'), $design)
    [IO.File]::WriteAllText((Join-Path $root 'scope_tb.sv'), $bench)
    $sdfPath = Join-Path $root 'scope.sdf'
    [IO.File]::WriteAllText($sdfPath, $scopeList)
    $config = Join-Path $root 'scope.json'
    $settings = @{top='timing_tb';sources=@('scope.sv');testbenches=@('scope_tb.sv');passMarker='SCOPE_PASS';
        simulator=@{engine='modelsim';binDirectory=$ModelSimBin};waveform=@{signals=@('timing_tb.clk');maxEvents=16}}
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 5))
    $project = Read-RtlProject $config
    Initialize-RtlModelSimTools $project.Simulator
    $sdf = @{instance='timing_tb.dut';path=$sdfPath;selection='maximum';sha256=(Get-FileHash -LiteralPath $sdfPath).Hash}
    $rules = @('timing_leaf','flat_leaf' | ForEach-Object { @{cellType=$_;data='posedge D0';clock='posedge CLK'} })
    $both = Get-RtlSdfWavePins @{requiredSetupHold=$rules} $sdf $sdf.instance
    $nestedOnly = Get-RtlSdfWavePins @{requiredSetupHold=@($rules[0])} $sdf $sdf.instance
    $flatOnly = Get-RtlSdfWavePins @{requiredSetupHold=@($rules[1])} $sdf $sdf.instance
    $data = 'timing_tb.dut.leg.branch.D0'
    $clock = 'timing_tb.dut.leg.branch.CLK'

    $collision = Invoke-Capture 'both' $both
    $unknown = Locate-Edges $collision $collision.nested $both
    if ($unknown.nativeSignals.ambiguous -cnotcontains $data -or $unknown.nativeSignals.ambiguous -cnotcontains $clock -or
        $unknown.nativeSignals.captured.Count -or $unknown.setupEdges.status -cne 'unavailable' -or
        $unknown.setupEdges.data.after) { throw 'A waveform display name was shared by two distinct ModelSim scopes.' }
    Write-Host 'PASS Keeps the public VCD and reports colliding native pin names without assigning a value'

    $capture = Invoke-Capture 'only-nested' $nestedOnly
    $bound = Locate-Edges $capture $capture.nested $nestedOnly
    $otherWarning = Locate-Edges $capture $capture.flat $nestedOnly
    $otherPlan = Locate-Edges $capture $capture.flat $flatOnly
    if ($bound.setupEdges.status -cne 'matched' -or $bound.setupEdges.clock.tick -ne 7000 -or $bound.setupEdges.data.tick -ne 5000 -or
        ($bound.nativeSignals.captured.Count -ne 2) -or $otherWarning.setupEdges.status -cne 'unavailable' -or
        $otherWarning.setupEdges.data.after -or $otherPlan.nativeSignals.captured.Count -or
        $otherPlan.nativeSignals.missing.Count -ne 2 -or $otherPlan.setupEdges.status -cne 'unavailable') {
        throw 'Identical signal names and times cannot attribute a waveform to a different instance.'
    }
    Write-Host 'PASS Requires the original native scope for both the capture plan and the warning'
    if ($EvidenceDir) {
        $proof = [ordered]@{ambiguous=$unknown.nativeSignals; correct=$bound.setupEdges; unrelatedWarning=$otherWarning.setupEdges;
            unrelatedCapture=$otherPlan.nativeSignals; trace=$otherPlan.setupEdges; waveform=$otherPlan.path; source=$sdfPath}
        $path = Join-Path $root 'evidence.json'
        [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $proof -Depth 9))
        Write-Host "Evidence in $path"
    }
} finally {
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Asdf-scope-[a-f0-9]{8}\z') { Remove-Item -LiteralPath $target -Recurse -Force }
    }
}
