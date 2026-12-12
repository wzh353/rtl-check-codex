#requires -Version 7.2
param([string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('icarus-timebase-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project = [IO.Directory]::CreateDirectory((Join-Path $root 'project')).FullName
$bench = @'
`timescale 1ns/10ps
module timing_tb;
    reg drive=0;
    wire marker;
    timing_probe dut(.value(drive), .marker(marker));
`ifdef FINE_SCOPE
    companion other();
`endif
    initial begin
        $timeformat(-6, 3, " us", 0);
        if ($test$plusargs("NO_TIME")) begin
            $display("ERROR: wrapper test without a timestamp");
            $finish;
        end
        if ($test$plusargs("ZERO")) $fatal(1,"failure at zero");
        #1.01 drive = 1;
        #1.34 $fatal(1,"scope formatted time %0t",$realtime);
    end
endmodule
`ifdef FINE_SCOPE
`timescale 1ns/1ps
module companion;
    reg activity = 0;
    initial #0.123 activity = 1;
endmodule
`endif
'@
[IO.File]::WriteAllText((Join-Path $project 'timing_tb.sv'), $bench)
[IO.File]::WriteAllText((Join-Path $project 'timing_probe.sv'), @'
`timescale 1ns/10ps
module timing_probe(input wire value, output wire marker);
    assign marker = value;
endmodule
'@)
$config = Join-Path $project 'rtlcheck.json'

function Run-TimeCase([string]$Name, [switch]$Fine, [string[]]$PlusArgs = @(), [switch]$Waveform) {
    $settings = [ordered]@{top='timing_tb';sources=@('timing_probe.sv');testbenches=@('timing_tb.sv');plusArgs=$PlusArgs}
    if ($Fine) { $settings.defines = @('FINE_SCOPE') }
    if ($Waveform) { $settings.waveform = @{signals=@('timing_tb.marker');maxEvents=4} }
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 8))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $report = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne 1 -or $report.status -cne 'failed' -or $report.initial.stage -cne 'simulate' -or -not $report.initial.firstError) {
        throw "Expected a real Icarus diagnostic for $Name. Report: $($report.runDirectory), error: $($report.error)"
    }
    $report
}

$coarse = Run-TimeCase 'coarse' -Waveform
$c = $coarse.initial.firstError
$coarseWave = $coarse.initial.waveform
if ($c.simulationTime -ne 235 -or $c.simulationTimescale -cne '10ps' -or $c['simulationTimeUnit'] -or
    $coarseWave.replayError.simulationTimescale -cne '10ps' -or $coarseWave.status -cne 'captured' -or
    $coarseWave.trace.failureTick -ne 235 -or $coarseWave.trace.timescale -cne '10ps') {
    throw "The assertion must keep raw ticks, each worth 10 ps, in $($coarse.runDirectory)."
}
Write-Host 'PASS Preserves native ticks and the 10 ps resolution of the compiled run and VCD replay'

$fine = Run-TimeCase 'fine' -Fine -Waveform
$f = $fine.initial.firstError
$fineWave = $fine.initial.waveform
if ($f.simulationTime -ne 2350 -or $f.simulationTimescale -cne '1ps' -or $f.simulationTimeUnit -cne 'ps' -or
    $fineWave.trace.failureTick -ne 2350 -or $fineWave.trace.timescale -cne '1ps' -or $fineWave.status -cne 'captured' -or
    $f.message -cnotlike '* us' -or $c.message -cne $f.message -or $c.scope -cne $f.scope) {
    throw "The runtime must use global precision independently of scope and message formatting: $($fine.runDirectory)."
}
Write-Host 'PASS Uses global compiled precision even when the asserting scope and formatted message use other units'

$zero = Run-TimeCase 'zero' -Fine -PlusArgs '+ZERO'
$z = $zero.initial.firstError
$missing = Run-TimeCase 'no-time' -Fine -PlusArgs '+NO_TIME'
$n = $missing.initial.firstError
if ($null -eq $z.simulationTime -or $z.simulationTime -ne 0 -or $z.simulationTimescale -cne '1ps' -or
    $null -ne $n.simulationTime -or $n.Contains('simulationTimescale') -or $n.Contains('simulationTimeUnit')) {
    throw "Distinguish an assertion at zero from a message without a timestamp. $root"
}
Write-Host 'PASS Attributes time zero only when the simulator actually supplies a time'

$receipt = [ordered]@{coarse=$c;fine=$f;zero=$z;untimed=$n;coarseWave=$coarseWave.path;fineWave=$fineWave.path;
    reports=@($coarse,$fine,$zero,$missing | ForEach-Object { Join-Path $_.runDirectory 'summary.json' })}
[IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt -Depth 10))
"Evidence in $root"
