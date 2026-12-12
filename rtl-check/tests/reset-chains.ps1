#requires -Version 7.2
param([string]$Yosys,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3.0
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) {
    try {$Yosys=Find-RtlYosys} catch {Write-Host 'SKIP Reset chain tests require Yosys'; return}
}
$Yosys=(Resolve-Path -LiteralPath $Yosys).Path
$base=if ($EvidenceDir) {[IO.Path]::GetFullPath($EvidenceDir)} else {[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('reset-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

# The first stage is HDL index 10. The enabled consumer may have arbitrary reset data.
$rtl=@'
module domain(input clk, spare, en, event_i, input [1:2] request, input [4:7] d,
              output [4:7] q, output local_rst, tap, mirror, comb, output reg event_o);
    reg [8:10] pipe;
    always @(negedge clk or posedge request[1])
        if (request[1]) pipe <= 3'b111;
        else pipe <= {pipe[9:10], 1'b0};
    assign local_rst = pipe[8];
    assign tap = local_rst;
    reg [4:7] state;
    always @(negedge clk or posedge local_rst)
        if (local_rst) state <= 4'b1010;
        else if (en) state <= d;
    assign q = state;
    assign mirror = q[4];
    assign comb = d[7] ^ en;
    reg event_meta;
    always @(posedge spare) begin event_meta <= event_i; event_o <= event_meta; end
endmodule
'@
function New-ResetSettings {
    $reset=@{id='rst';source='request[1]';destination='pipe[8]';destinationClock='clk';destinationEdge='negedge'
        activeLevel=1;stages=3;sinks=@('q[4]','q[7]')}
    $data=@{id='event';source='event_i';destination='event_o';destinationClock='spare';stages=2}
    return @{top='domain';sources=@('domain.sv');cdc=@{top='domain';executable=$Yosys;chains=@($data);resetChains=@($reset)}}
}

function Invoke-ResetCase([string]$Name,[string]$Expected,[string]$Design=$rtl,[scriptblock]$Edit) {
    $folder=[IO.Directory]::CreateDirectory((Join-Path $root $Name)).FullName
    $config=New-ResetSettings
    if ($Edit) {$null=& $Edit $config.cdc.resetChains[0] $config.cdc}
    $path=Join-Path $folder 'config.json'
    [IO.File]::WriteAllText((Join-Path $folder 'domain.sv'),$Design)
    [IO.File]::WriteAllText($path,($config|ConvertTo-Json -Depth 12))
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -TimeoutSeconds 60 -Json
    $code=$LASTEXITCODE
    $run=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    $want=switch ($Expected) {'passed' {0} 'inconclusive' {2} default {1}}
    if ($code -ne $want -or !$run.initial -or $run.initial.stage -cne 'cdc') {
        throw "Case $Name expected $Expected (exit $want), got $code. $($run.error) $($run.runDirectory)"
    }
    $cdc=$run.initial.cdc
    $row=$cdc.resetChains[0]
    if ($cdc.resetChains.Count -ne 1 -or $row.id -cne 'rst' -or
        ($config.cdc.Contains('chains') -and $cdc.chains[0].status -cne 'passed')) {throw "Incorrect chain attribution for $Name."}
    switch ($want) {
        0 {if ($cdc.status -cne 'passed' -or $row.status -cne 'passed' -or $row.findings.Count) {throw "Unexpected verdict in $Name."}}
        1 {if ($cdc.reason -cne 'chain_violation' -or $row.status -cne 'failed' -or
                !($row.findings.code | Where-Object {$_ -cin $Expected.Split('|')})) {
                throw "Expected $Expected in $Name. $($row.diagnostic)"
            }}
        2 {if ($cdc.reason -cne 'cdc_inconclusive' -or $row.status -cne 'inconclusive' -or
                !$row.diagnostic) {throw "Missing uncertainty diagnostic in $Name."}}
    }
    $proof=Get-Content -LiteralPath $cdc.evidencePath -Raw|ConvertFrom-Json -AsHashtable
    if ($proof.inputSha256 -cne (Get-RtlInputDigest $folder @('domain.sv')) -or
        $proof.resetNetlistSha256 -cne (Get-FileHash -LiteralPath $cdc.resetNetlistPath).Hash -or
        $proof.resetChains[0].status -cne $row.status) {throw "Evidence not bound to the design in $Name."}
    return $cdc
}

$ok=Invoke-ResetCase 'mixed' 'passed'
$r=$ok.resetChains[0]
$mod=(Get-Content -LiteralPath $ok.resetNetlistPath -Raw|ConvertFrom-Json -AsHashtable).modules.domain
if ($ok.chains[0].id -cne 'event' -or ($r.stages.stage -join ',') -cne '1,2,3' -or
    ($r.stages.bit -join ',') -cne ($mod.netnames.pipe.bits -join ',') -or
    ($r.stages.dataBit -join ',') -cne ('0,'+($mod.netnames.pipe.bits[0..1] -join ','))) {throw 'Reversed stage order or wrong release constant.'}
foreach ($stage in $r.stages) {
    if ($stage.resetBit -ne $mod.ports.request.bits[1] -or $stage.resetLevel -ne 1 -or $stage.resetValue -ne 1 -or
        $stage.clockBit -ne $mod.ports.clk.bits[0] -or $stage.edge -cne 'negedge' -or $stage.enabled) {throw 'Wrong reset or clock polarity.'}
}
Write-Host 'PASS Traces an active-high negative-edge reset and an ordinary CDC chain on different clocks'
if (($r.sinks.signal -join ',') -cne 'q[4],q[7]' -or ($r.sinks.resetValue -join ',') -cne '1,0' -or
    ($r.sinks.bit -join ',') -cne ($mod.ports.q.bits[3,0] -join ',')) {throw 'Wrong ascending indices or per-bit reset data.'}
foreach ($sink in $r.sinks) {
    if ($sink.resetBit -ne $mod.ports.local_rst.bits[0] -or $sink.resetLevel -ne 1 -or
        $sink.clockBit -ne $mod.ports.clk.bits[0] -or $sink.edge -cne 'negedge') {throw 'Incorrect consumer connectivity.'}
}
Write-Host 'PASS Selects both ends of an ascending packed consumer with an enable and mixed reset data'

$low=@'
module domain(input clk, arst_n, output reg rst_n);
    reg meta;
    always @(posedge clk or negedge arst_n)
        if (!arst_n) {rst_n,meta} <= 2'b00;
        else {rst_n,meta} <= {meta,1'b1};
endmodule
'@
$resetOnly={
    param($chain,$cdc)
    $cdc.Remove('chains')
    $cdc.resetChains=@(@{id='rst';source='arst_n';destination='rst_n';destinationClock='clk';activeLevel=0;stages=2})
}
$only=Invoke-ResetCase 'reset-only' 'passed' $low $resetOnly
if (($only.resetChains[0].stages.resetValue -join ',') -cne '0,0' -or
    ($only.resetChains[0].stages.edge -join ',') -cne 'posedge,posedge') {throw 'Wrong default edge or active-low data.'}
Write-Host 'PASS Allows reset-only checks without sinks and defaults to rising edges'

# Optimization can merge both copies of the final stage. Trace before the merge.
$split=@'
module domain(input clk, arst_n, data, output reg rst_n, other_n, capture);
    reg meta;
    always @(posedge clk or negedge arst_n)
        if (!arst_n) {rst_n,meta} <= 2'b00;
        else {rst_n,meta} <= {meta,1'b1};
    always @(posedge clk or negedge arst_n)
        if (!arst_n) other_n <= 0;
        else other_n <= meta;
    always @(posedge clk or negedge other_n)
        if (!other_n) capture <= 0;
        else capture <= data;
endmodule
'@
$dup=Invoke-ResetCase 'split' 'extra_load' $split {
    param($chain,$cdc)
    & $resetOnly $chain $cdc
    $cdc.resetChains[0].sinks=@('capture')
}
$pre=(Get-Content -LiteralPath $dup.resetNetlistPath -Raw|ConvertFrom-Json -AsHashtable).modules.domain
$splitRow=$dup.resetChains[0]
if ($pre.ports.rst_n.bits[0] -eq $pre.ports.other_n.bits[0] -or
    $splitRow.findings.code -cnotcontains 'sink_reset' -or
    $splitRow.sinks[0].resetBit -ne $pre.ports.other_n.bits[0]) {throw 'Merged copies concealed the second release driver.'}
Write-Host 'PASS Finds distinct final registers fed by one first stage and a sink reset by the undeclared copy'

$leak=Invoke-ResetCase 'middle-tap' 'extra_load' ($rtl.Replace('tap = local_rst','tap = pipe[9]'))
$f=$leak.resetChains[0].findings[0]
if ($f.pin.kind -cne 'port' -or $f.pin.pin -cne 'tap' -or $f.location.file -cne 'domain.sv' -or !$f.location.line -or
    $leak.firstError.inputFile -cne 'domain.sv' -or $leak.inputSha256 -ceq $ok.inputSha256) {throw 'Fanout source or candidate identity lost.'}
Write-Host 'PASS Allows final-stage fanout but identifies a middle-stage output alias at its source'
$null=Invoke-ResetCase 'other-raw-bit' 'reset_pin' ($rtl.Replace('request[1]','request[2]'))
$null=Invoke-ResetCase 'inverted-raw' 'reset_pin' ($rtl.Replace('posedge request','negedge request').Replace('if (request','if (!request'))
$null=Invoke-ResetCase 'sync-only' 'reset_pin' ($rtl.Replace(' or posedge request[1]',''))
Write-Host 'PASS Rejects a neighboring raw reset bit, reversed assertion polarity and synchronous-only reset'
$bad=Invoke-ResetCase 'middle-reset' 'reset_value' ($rtl.Replace("3'b111","3'b101"))
if (($bad.resetChains[0].stages.resetValue -join ',') -cne '1,0,1') {throw 'Bad reset value was attributed to the wrong stage.'}
Write-Host 'PASS Checks every stage reset value independently of the consumer data'
$unknown=Invoke-ResetCase 'unknown-assertion' 'reset_value' ($rtl.Replace("3'b111","3'b1x1"))
$floating=Invoke-ResetCase 'floating-release' 'release_value' ($rtl.Replace("1'b0","1'bz"))
if ($unknown.resetChains[0].stages[1].resetValue -cne 'x' -or
    $floating.resetChains[0].stages[0].dataBit -cne 'z') {throw 'Unknown reset or floating release lost in evidence.'}
Write-Host 'PASS Preserves X and Z in failing reset and release data'
$null=Invoke-ResetCase 'dynamic-release' 'release_value' ($rtl.Replace("1'b0",'en'))
$null=Invoke-ResetCase 'constant-assertion' 'release_value' ($rtl.Replace("1'b0","1'b1"))
$null=Invoke-ResetCase 'too-short' 'release_value' -Edit {param($r) $r.stages=2}
$null=Invoke-ResetCase 'too-long' 'receiver' -Edit {param($r) $r.stages=4}
Write-Host 'PASS Rejects a data-dependent release, a stuck reset and incorrect declared stage counts'
$null=Invoke-ResetCase 'gated' 'receiver|receiver_clock' ($rtl.Replace('else pipe','else if (en) pipe'))
$null=Invoke-ResetCase 'other-edge' 'receiver_clock' ($rtl.Replace('negedge clk or posedge request','posedge clk or posedge request'))
Write-Host 'PASS Requires continuous sampling on the declared edge'
$null=Invoke-ResetCase 'sink-bypass' 'sink_reset' ($rtl.Replace('posedge local_rst','posedge request[1]').Replace('if (local_rst)','if (request[1])'))
$null=Invoke-ResetCase 'sink-negated' 'sink_reset' ($rtl.Replace('posedge local_rst','negedge local_rst').Replace('if (local_rst)','if (!local_rst)'))
$null=Invoke-ResetCase 'sink-sync' 'sink_reset' ($rtl.Replace(' or posedge local_rst',''))
Write-Host 'PASS Detects a raw reset bypass, inverted consumer polarity and synchronous consumer reset'
$null=Invoke-ResetCase 'sink-clock' 'sink_clock' ($rtl.Replace('negedge clk or posedge local','negedge spare or posedge local'))
$null=Invoke-ResetCase 'sink-edge' 'sink_clock' ($rtl.Replace('negedge clk or posedge local','posedge clk or posedge local'))
$null=Invoke-ResetCase 'sink-logic' 'sink_register' -Edit {param($r) $r.sinks=@('comb')}
Write-Host 'PASS Rejects wrong-domain consumers, opposite clock edges and combinational sink names'
$null=Invoke-ResetCase 'sink-alias' 'inconclusive' -Edit {param($r) $r.sinks=@('q[4]','mirror')}
$null=Invoke-ResetCase 'sink-outside' 'inconclusive' -Edit {param($r) $r.sinks=@('q[8]')}
$null=Invoke-ResetCase 'source-missing' 'inconclusive' -Edit {param($r) $r.source='absent'}
$null=Invoke-ResetCase 'clock-alias' 'inconclusive' -Edit {param($r) $r.destinationClock='request[1]'}
Write-Host 'PASS Withholds a verdict for aliased consumer bits, missing endpoints and clock/reset aliasing'

$path=Join-Path $root 'mixed/malformed.json'
foreach ($invalid in @(
    {param($r) $r.activeLevel=$false}, {param($r) $r.activeLevel=2}, {param($r) $r.Remove('activeLevel')},
    {param($r) $r.stages=1}, {param($r) $r.stages='3'}, {param($r) $r.id='event'},
    {param($r) $r.sinks='q[4]'}, {param($r) $r.sinks=@()}, {param($r) $r.sinks=@('q[4]','q[4]')}, {param($r) $r.sinks=@('q[*]')},
    {param($r) $r.destinationEdge='either'}, {param($r) $r.sourceClock='spare'}, {param($r) $r.extraField=0}
)) {
    $cfg=New-ResetSettings
    $null=& $invalid $cfg.cdc.resetChains[0]
    [IO.File]::WriteAllText($path,($cfg|ConvertTo-Json -Depth 12))
    try {$null=Read-RtlProject $path} catch {
        if ($_.Exception.Message -notmatch 'cdc|reset') {throw}
        continue
    }
    throw "Malformed reset settings accepted. $invalid"
}
Write-Host 'PASS Rejects malformed reset contracts and duplicate IDs across both kinds of chain'
