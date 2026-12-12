#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Formal replay requires Yosys'; return } }
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { $temp }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-rp-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Write-Data([string]$Path,$Value) { [IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Value -Depth 20)) }
function Prompt-Evidence($Report) {
    $project=Read-RtlProject $Report.configPath
    $prompt=New-RtlRepairPrompt $project @($project.Sources[0]) $project.Root '' $Report.initial.firstError $null $null $Report.initial
    (($prompt -split '\r?\n')[-1] | ConvertFrom-Json -AsHashtable).formalContext
}
function Check([string]$Path,[int]$Expected,[string]$OutDir=(Join-Path $root 'c')) {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Path -OutDir $OutDir -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) { throw "Unexpected exit $code (expected $Expected). $($r.error) $($r.initial.diagnostic) $($r.runDirectory)" }
    $r
}
function Check-Trace($Proof,$Trace) {
    $rows = @(Read-Data $Trace.observationsPath)
    if ($Trace.status -cne 'reproduced' -or $Trace.step -ne $rows.Count -or $Trace.firstHitStep -ne $Trace.step -or
        $Trace.vcdValueChecks -ne ($Proof.replay.ports.Count+2)*$rows.Count -or $Trace.knownDifferenceBits -ne 0 -or
        $Trace.firstAssumptionViolation -or $Trace.firstUnknownAssumption -or $rows[-1].target.event -cne 'hit' -or
        $rows[-1].target.condition -cne $(if ($Trace.kind -ceq 'assert') {'0'} else {'1'}) -or
        $rows[-1].target.enable -cne '1' -or $Trace.witnessSha256 -cne (Get-FileHash -LiteralPath $Trace.witnessPath).Hash -or
        $Proof.replay.monitorSha256 -cne (Get-FileHash -LiteralPath $Proof.replay.monitor).Hash) { throw "Wrong trace evidence for $($Trace.id). $($Trace.diagnostic)" }
    for ($i=0; $i -lt $rows.Count; $i++) {
        if ($rows[$i].step -ne $i+1 -or $rows[$i].timePs -ne 5000+10000L*$i) { throw 'Native sample not on the original pre-edge boundary.' }
    }
    if ($rows[0].pins.crc -cne 'xxxxxxxx' -or $Trace.unknownBits -lt 8 -or ![IO.File]::Exists($Trace.vcdPath) -or
        ![IO.File]::ReadAllText($Trace.gtkwPath).Contains('[dumpfile] "'+$Trace.vcdPath.Replace('\','/')+'"')) { throw 'Initial X or GTKWave dump binding lost.' }
}
function Also-RunModelSim($Report,[string]$Config,[string]$Label) {
    $project = Read-RtlProject $Config
    $project.Formal.executable = $Yosys
    $project.Simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
    Initialize-RtlModelSimTools $project.Simulator
    $proof = $Report.initial.formal
    $first = $proof.replay
    $copy = $proof.Clone()
    Add-RtlFormalReplay $project $copy (Join-Path $Report.runDirectory '00-initial/work') (Join-Path $root "ms/$Label") '' '' 75
    if ($copy.replay.status -cne 'reproduced' -or $copy.replay.traces.Count -ne $first.traces.Count) { throw "ModelSim replay failed for $Label. $($copy.replay.diagnostic) $($copy.replay.traces.diagnostic)" }
    foreach ($trace in $copy.replay.traces) {
        Check-Trace $copy $trace
        $other = $first.traces | Where-Object { $_.id -ceq $trace.id -and $_.kind -ceq $trace.kind }
        if ($other.witnessSha256 -cne $trace.witnessSha256) { throw 'Different SAT stimulus used across engines.' }
        $left = @(Read-Data $other.observationsPath)
        $right = @(Read-Data $trace.observationsPath)
        for ($i=0; $i -lt $left.Count; $i++) {
            if ($left[$i].flags -cne $right[$i].flags -or $left[$i].timePs -ne $right[$i].timePs) { throw "Different property flags or time at step $($i+1)." }
            foreach ($name in $left[$i].pins.Keys) {
                if ($left[$i].pins[$name] -cne $right[$i].pins[$name]) { throw "Different $name at step $($i+1)." }
            }
        }
    }
    $copy.replay
}
try {
    $source = Join-Path $kit 'examples/evaluation'
    $fixture = Join-Path $root 'crc8-stream'
    Copy-Item -LiteralPath (Join-Path $source 'crc8-stream') -Destination $fixture -Recurse
    $manifest = Join-Path $root 'crc8-stream.json'
    Copy-Item -LiteralPath (Join-Path $source 'crc8-stream.json') -Destination $manifest
    $cfg = Join-Path $fixture 'rtlcheck.json'
    $settings = Read-Data $cfg
    $settings.formal.executable = $Yosys
    Write-Data $cfg $settings
    $env:PATH = (Split-Path -Parent $Yosys)+[IO.Path]::PathSeparator+$env:PATH
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $manifest -Mode check -ReuseControls -Parallelism 2 -OutDir (Join-Path $root 'e') -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $eval = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -or $eval.metrics.controlRuns -ne 1 -or $eval.metrics.faultsAtExpectedStage -ne 3 -or $eval.metrics.modelCalls) { throw "CRC calibration failed. $($eval.runDirectory) $($eval.error)" }
    $good = Read-Data $eval.cases[0].control.reportPath
    $p = $good.initial.formal
    if ($p.replay.status -cne 'reproduced' -or $p.replay.engine -cne 'icarus' -or $p.replay.traces.Count -ne 2 -or
        $p.replay.inputSha256 -cne $p.inputSha256 -or $p.replay.instances[0].instance -cne 'dut' -or
        $good.validation.status -cne 'passed' -or !(Select-String -LiteralPath $good.validation.cases[0].check.simulate.stdout -SimpleMatch 'CRC_MATRIX seed=37 pairs=65536 steps=197377' -Quiet)) { throw "Missing coverage or matrix. $($good.runDirectory)" }
    foreach ($trace in $p.replay.traces) { Check-Trace $p $trace }
    Write-Host 'PASS Confirms both clocked CRC covers, the uninitialized byte, waveform samples and the independent two-byte matrix'
    $receipts = [ordered]@{control=$eval.cases[0].control.reportPath;calibration=Join-Path $eval.runDirectory 'summary.json';negative=@();modelsim=@()}
    if ($ModelSimBin) { $receipts.modelsim += Also-RunModelSim $good $eval.cases[0].controlConfig 'control' }
    foreach ($case in $eval.cases) {
        $r = Read-Data $case.fault.reportPath
        $p = $r.initial.formal
        $trace = $p.replay.traces[0]
        if ($p.reason -cne 'assertion_failed' -or $trace.id -cne $p.violations[0].id -or $trace.id -cne 'specified_remainder' -or
            $trace.kind -cne 'assert' -or $trace.step -ne $p.violations[0].step) { throw "Solver and native target disagree for $($case.id)." }
        Check-Trace $p $trace
        $e=Prompt-Evidence $r
        $rows=@(Read-Data $trace.observationsPath | ForEach-Object {$_} | Select-Object -Last 2)
        $observed=$e.nativeReplay.trace.observations
        if($e.clock -cne 'clk' -or $e.samplePhase -cne 'before_edge' -or $observed.Count -ne 2){throw 'Clocked repair context lost the preceding sample or its phase.'}
        for($i=0;$i -lt $rows.Count;$i++){
            if($observed[$i].step -ne $rows[$i].step -or $observed[$i].timePs -ne $rows[$i].timePs -or
                $observed[$i].target.event -cne $rows[$i].target.event -or
                (ConvertTo-Json $observed[$i].pins -Compress) -cne (ConvertTo-Json $rows[$i].pins -Compress)){throw 'Repair feedback differs from actual native evidence.'}
        }
        $receipts.negative += $case.fault.reportPath
        if ($ModelSimBin) { $receipts.modelsim += Also-RunModelSim $r $case.faultConfig $case.id }
    }
    Write-Host 'PASS Reproduces the three real mutations at the same enabled assertion and sample as each original solver witness'
    if ($ModelSimBin) { Write-Host 'PASS ModelSim and Icarus agree on every native port, property bit and timestamp of the identical CRC witnesses' }

    $probe = [IO.Directory]::CreateDirectory((Join-Path $root 'probe')).FullName
    $path = Join-Path $probe 'config.json'
    $dut = Join-Path $probe 'probe.sv'
    $harness = Join-Path $probe 'h.sv'
    $config = @{top='probe';sources=@('probe.sv');formal=@{top='h';clock='clk';sources=@('h.sv');depth=1;executable=$Yosys;replay=@{dut='probe'}}}
    Write-Data $path $config
    [IO.File]::WriteAllText($dut,'module probe(input clk,a,output reg q); always @(posedge clk) q<=a; endmodule')
    [IO.File]::WriteAllText($harness,'module h(input clk,a,output q); probe u(.*); always @(posedge clk) must_be_high: assert(q); endmodule')
    $r = Check $path 1
    $trace = $r.initial.formal.replay.traces[0]
    if ($r.initial.formal.reason -cne 'assertion_failed' -or $trace.status -cne 'inconclusive' -or $trace.endpoint.event -cne 'unknown' -or
        @(Read-Data $trace.observationsPath)[0].pins.q -cne 'x') { throw 'Arbitrary solver power-up was copied into native RTL or compile-only replay failed.' }
    $e=Prompt-Evidence $r
    if($e.nativeReplay.trace.observations[0].pins.q -cne 'x' -or $e.nativeReplay.trace.observations[0].target.event -cne 'unknown' -or
        $e.nativeReplay.trace.status -cne 'inconclusive'){throw 'The repair prompt misreported an unknown native assertion as a known failure.'}
    Write-Host 'PASS Leaves uninitialized DUT state unknown on a compile-only public project with a real formal failure'
    $variant = @'
module probe(input clk,a,output q);
`ifdef FORMAL
    assign q=a;
`else
    assign q=1'bz;
`endif
endmodule
'@
    [IO.File]::WriteAllText($dut,$variant)
    $r = Check $path 1
    $trace = $r.initial.formal.replay.traces[0]
    if ($trace.status -cne 'inconclusive' -or @(Read-Data $trace.observationsPath)[0].pins.q -cne 'z') { throw 'Native Z was replaced by a solver value.' }
    $e=Prompt-Evidence $r
    if ($e.nativeReplay.trace.observations[0].pins.q -cne 'z') { throw 'The repair prompt lost native high impedance.' }
    [IO.File]::WriteAllText($dut,$variant.Replace("1'bz",'~a'))
    $r = Check $path 1
    $trace = $r.initial.formal.replay.traces[0]
    if ($trace.status -cne 'diverged' -or $trace.endpoint.event -cne 'miss' -or $trace.firstDifference.port -cne 'q' -or $r.initial.formal.reason -cne 'assertion_failed') { throw 'Known simulation mismatch suppressed or miscredited.' }
    $e=Prompt-Evidence $r
    if ($e.nativeReplay.trace.status -cne 'diverged' -or $e.nativeReplay.trace.observations[0].target.event -cne 'miss') { throw 'The repair prompt described a missed assertion as reproduced.' }
    Write-Host 'PASS Distinguishes high impedance from a known mismatch between formal and simulation definitions'
    [IO.File]::WriteAllText($harness,'module h(input clk,a,output q); probe u(.*); always @(posedge clk) begin assume(q); hit: cover(a); end endmodule')
    $config.formal.requiredCovers=@('hit')
    Write-Data $path $config
    $r = Check $path 0
    if ($r.initial.formal.replay.traces[0].firstAssumptionViolation.step -ne 1 -or $r.initial.formal.replay.status -cne 'diverged') { throw 'A violated environment assumption was credited.' }
    [IO.File]::WriteAllText($dut,$variant)
    $r = Check $path 0
    if ($r.initial.formal.replay.traces[0].firstUnknownAssumption.step -ne 1 -or $r.initial.formal.replay.status -cne 'inconclusive') { throw 'An unknown environment assumption was credited.' }
    Write-Host 'PASS Requires all active environment assumptions to hold throughout each reproduced run'
    [IO.File]::WriteAllText($dut,$variant.Replace('assign q=a;','assign q=a; always @* inside_dut: assume(!a);'))
    [IO.File]::WriteAllText($harness,'module h(input clk,a,output q); probe u(.*); always @(posedge clk) observed: cover(!q); endmodule')
    $config.formal.requiredCovers=@('observed')
    Write-Data $path $config
    $r = Check $path 0
    if ($r.initial.formal.replay.status -cne 'inconclusive' -or $r.initial.formal.replay.reason -cne 'observer_unavailable' -or $r.initial.formal.replay.diagnostic -notmatch 'assumption') { throw 'Silently discarded a DUT-local assumption.' }
    [IO.File]::WriteAllText($dut,'module probe(input clk,a,output q); assign q=a; endmodule')
    [IO.File]::WriteAllText($harness,'module h(input clk,a,output q); probe u(.*); always @(posedge clk) equality: assert(a==q); endmodule')
    $config.formal.Remove('requiredCovers')
    Write-Data $path $config
    $r = Check $path 0
    if ($r.initial.formal.replay.status -cne 'skipped' -or $r.initial.formal.replay.reason -cne 'no_witness') { throw 'Exported a nonexistent witness.' }
    Write-Host 'PASS Reports unavailable DUT-local assumptions and genuinely witness-free proofs separately'
    [IO.File]::WriteAllText($dut,'module probe #(parameter W=8)(input clk,en,input [W-1:0] d,output reg [W-1:0] q); always @(posedge clk) if(en) q<=d+`OFFSET; endmodule')
    [IO.File]::WriteAllText($harness,@'
module h(input clk,en,input [2:0] d,output [2:0] q);
    probe #(.W(3)) u(.*);
    reg [1:0] age=0;
    initial start_idle: assume(!en);
    always @(posedge clk) begin
        age<=age+1;
        if(age==2) sampled: cover(q==5 && $past(en) && $past(d)==2);
    end
endmodule
'@)
    $config.defines=@('OFFSET=(1 + 2)')
    $config.formal.depth=3
    $config.formal.requiredCovers=@('sampled')
    Write-Data $path $config
    $r = Check $path 0
    $p = $r.initial.formal
    $trace = $p.replay.traces[0]
    $rows = @(Read-Data $trace.observationsPath)
    if ($p.replay.status -cne 'reproduced' -or [Convert]::ToInt32($p.replay.instances[0].parameters.W,2) -ne 3 -or
        $p.defines[0] -cne 'OFFSET=(1 + 2)' -or $trace.step -ne 3 -or $rows[0].pins.en -cne '0' -or $rows[-1].pins.q -cne '101') { throw 'Parameter, macro or initial-only assumption did not survive native elaboration.' }
    Write-Host 'PASS Preserves parameter binding, macro expressions with spaces and initial-only assumptions on the native DUT'
    $config.formal.Remove('clock')
    $config.formal.depth=1
    $config.formal.requiredCovers=@('comb')
    Write-Data $path $config
    [IO.File]::WriteAllText($dut,'module probe(input a,output q); assign q=~a; endmodule')
    [IO.File]::WriteAllText($harness,'module h(input a,output q); probe u(.*); always @* comb: cover(q); endmodule')
    $deep=Join-Path (Join-Path $root ('workspace-'+'a'*80)) ('project-'+'b'*78)
    $r = Check $path 0 $deep
    $p = $r.initial.formal
    if ($p.replay.status -cne 'reproduced' -or $p.replay.samplePhase -cne 'settled' -or
        ($IsWindows -and (!$p.replay.prepare.executionDirectory -or (Test-Path -LiteralPath $p.replay.prepare.executionDirectory))) -or
        !(Test-Path -LiteralPath $p.replay.traces[0].vcdPath)) { throw 'Deep-path proof or combinational replay is unusable.' }
    Write-Host 'PASS Exports a settled combinational witness from a deeply nested project and retains accessible waveform paths'
    [IO.File]::WriteAllText($harness,'module h(input a,output q); probe u(.*); always @* should_follow: assert(q==a); endmodule')
    $config.formal.Remove('requiredCovers')
    Write-Data $path $config
    $r=Check $path 1
    $e=Prompt-Evidence $r
    $trace=$r.initial.formal.replay.traces[0];$row=@(Read-Data $trace.observationsPath)[0]
    if($e.clock -or $e.samplePhase -cne 'settled' -or $e.samples -isnot [array] -or $e.nativeReplay.trace.observations.Count -ne 1 -or
        $e.nativeReplay.trace.observations[0].timePs -ne $row.timePs -or $e.nativeReplay.trace.observations[0].pins.q -cne $row.pins.q -or
        $e.nativeReplay.trace.observations[0].target.event -cne 'hit'){throw 'Combinational failure feedback lacks the actual settled sample.'}
    Write-Host 'PASS Distinguishes settled combinational and before-edge clocked samples in Codex repair feedback'
    [IO.File]::WriteAllText($harness,'module h(input a,input [2047:0] payload,output q); probe u(.*); always @* should_follow: assert(q==a); endmodule')
    $r=Check $path 1;$e=Prompt-Evidence $r
    $trace=$r.initial.formal.replay.traces[0];$row=@(Read-Data $trace.observationsPath)[0]
    $sample=$e.nativeReplay.trace.observations[0]
    if(!$sample.pinsOmitted -or $sample.pins.a -cne $row.pins.a -or $sample.pins.q -cne $row.pins.q -or
        $sample.encodedPins.payload.width -ne 2048 -or $sample.target.event -cne 'hit' -or
        $sample.timePs -ne $row.timePs -or $row.pins.payload.Length -ne 2048){throw 'Wide input displaced the measured control pins.'}
    Write-Host 'PASS Preserves the sampled controls alongside a compact wide port and leaves the full binary trace on disk'
    if ($EvidenceDir) { Write-Data (Join-Path $root 'evidence.json') $receipts; Write-Host (Join-Path $root 'evidence.json') }
} finally {
    $path = [IO.Path]::GetFullPath($root)
    if (!$EvidenceDir -and [IO.Path]::GetDirectoryName($path) -ceq $temp -and [IO.Path]::GetFileName($path) -cmatch '^rtl-rp-[0-9a-f]{8}$') {
        Remove-Item -LiteralPath $path -Recurse -Force
    }
}
