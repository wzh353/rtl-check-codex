#requires -Version 7.2
param([string]$Yosys, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
try {
    $tool = [IO.Path]::GetFullPath((Find-RtlYosys $Yosys))
} catch {
    if ($_.Exception.Message -notlike 'Yosys was not found*') { throw }
    Write-Host 'SKIP FIR width masking requires yosys or yowasp-yosys'
    return
}
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('fir-mask-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$examples = Join-Path $kit 'examples/evaluation'
$manifest = Join-Path $examples 'symmetric-fir-widths.json'
$rtl = Join-Path $examples 'symmetric-fir/symmetric_fir.sv'
$manifestHash = (Get-FileHash -LiteralPath $manifest).Hash
$rtlHash = (Get-FileHash -LiteralPath $rtl).Hash
$original = [IO.File]::ReadAllText($rtl)
$cases = (Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json -AsHashtable).cases

function Replace-Once([string]$Text, [string]$Before, [string]$After) {
    if (!$Before -or !$After -or $Before -ceq $After -or
        [regex]::Matches($Text,[regex]::Escape($Before)).Count -ne 1) {
        throw "Expected one RTL match for '$Before'."
    }
    return $Text.Replace($Before,$After)
}

$designs = [ordered]@{healthy=$original}
$single = @{}
foreach ($id in 'accumulator','pair','both') {
    $selected = @($cases | Where-Object id -CEQ "odd-$id")
    $count = if ($id -ceq 'both') { 2 } else { 1 }
    if ($selected.Count -ne 1 -or $selected[0].config -cne 'symmetric-fir/widths.json' -or
        $selected[0].mutations.Count -ne $count) { throw "Unexpected odd-$id configuration." }
    $text = $original
    foreach ($edit in $selected[0].mutations) {
        if ($edit.path -cne 'symmetric_fir.sv') { throw "Unexpected mutation target in odd-$id." }
        $text = Replace-Once $text $edit.before $edit.after
        if ($count -eq 1) { $single[$id] = $edit }
    }
    $designs[$id] = $text
}
# Undo only the pre-adder edit. It must expose exactly the accumulator-only variant.
$repair = Replace-Once $designs.both $single.pair.after $single.pair.before
if ($repair -cne $designs.accumulator -or
    (Replace-Once $designs.both $single.accumulator.after $single.accumulator.before) -cne $designs.pair) {
    throw 'The double fault is not the composition of the two individual edits.'
}

# Observe register state without changing any DUT assignment. Both compared
# variants use two W-bit pre-adders when W is odd.
$ports = @'
output reg signed [WIDTH-1:0] out_sample,
    output wire [4*WIDTH-1:0] history,
    output wire pvalid,
    output wire [3*WIDTH-1:0] payload,
    output wire signed [WIDTH+4:0] raw_value, rounded_value
'@
$taps = @'
    assign history = {x1,x2,x3,x4};
    assign pvalid = pair_valid;
    assign payload = {outer_pair,inner_pair,center};
    assign raw_value = numerator;
    assign rounded_value = rounded;
endmodule
'@
$hashes = [ordered]@{}
foreach ($entry in $designs.GetEnumerator()) {
    $name = $entry.Key
    $text = Replace-Once $entry.Value 'module symmetric_fir #' "module dut_$name #"
    if ($name -cin 'pair','both') {
        $text = Replace-Once $text 'output reg signed [WIDTH-1:0] out_sample' $ports
        $text = Replace-Once $text 'endmodule' $taps
    }
    $path = Join-Path $root "$name.sv"
    [IO.File]::WriteAllText($path,$text)
    $hashes[$name] = (Get-FileHash -LiteralPath $path).Hash
}
$miter = @'
module compare_fir #(parameter integer W=5)(
    input wire clk,rst,in_valid,out_ready,
    input wire signed [W-1:0] in_sample,
    output wire matching_state, matching_output, matching_arithmetic, stall_full,
    output wire signatures, repaired_equal,
    output wire signed [W-1:0] good, acc_only, pair_only, combined
);
    wire ar,br,av,bv,ap,bp,gr,cr,gv,cv;
    wire [4*W-1:0] ah,bh;
    wire [3*W-1:0] ad,bd;
    wire signed [W+4:0] an,bn,aq,bq;
    dut_pair #(.WIDTH(W)) a(clk,rst,in_valid,out_ready,in_sample,ar,av,pair_only,ah,ap,ad,an,aq);
    dut_both #(.WIDTH(W)) b(clk,rst,in_valid,out_ready,in_sample,br,bv,combined,bh,bp,bd,bn,bq);
    assign matching_state = (ah==bh) && (ap==bp) && (av==bv) && (!ap || ad==bd) && (!av || pair_only==combined);
    assign matching_output = (ar==br) && (av==bv) && (!av || pair_only==combined);
    assign matching_arithmetic = !ap || (an==bn && aq==bq);
    assign stall_full = ap && av && !out_ready && !rst && in_valid && !ar;
    dut_healthy #(.WIDTH(W)) g(clk,rst,in_valid,out_ready,in_sample,gr,gv,good);
    dut_accumulator #(.WIDTH(W)) c(clk,rst,in_valid,out_ready,in_sample,cr,cv,acc_only);
    localparam integer H=1<<(W-1);
    assign signatures = av && bv && gv && cv && (good==-H) && (acc_only==15*H/16)
                       && (pair_only==-9*H/16) && (combined==pair_only);
    assign repaired_equal = (gv==cv) && (!gv || good==acc_only);
endmodule
'@
[IO.File]::WriteAllText((Join-Path $root 'compare.sv'),$miter)
$checks = @(foreach ($w in 5,7,9,11) {
    $half = 1 -shl ($w-1)
    # Step 1 resets; steps 2..5 accept four minimum values; 6 and 7 drain.
    $minimum = "-set rst 0 -set-at 1 rst 1 -set in_valid 1 -set-at 1 in_valid 0 -set-at 6 in_valid 0 -set-at 7 in_valid 0 -set out_ready 1 -set in_sample $half"
    $script = @"
read_verilog -sv healthy.sv accumulator.sv pair.sv both.sv compare.sv
chparam -set W $w compare_fir
prep -top compare_fir -flatten
# Base case after the initial synchronous reset and preservation under all common binary inputs.
sat -set-def-inputs -set-init-def -seq 2 -set-at 1 rst 1 -prove matching_state 1 -prove-skip 1 -verify
sat -set-def-inputs -set-init-def -seq 2 -set-at 1 matching_state 1 -prove matching_state 1 -prove-skip 1 -verify
sat -set-def-inputs -set-init-def -seq 1 -set-at 1 matching_state 1 -prove matching_output 1 -prove matching_arithmetic 1 -verify
# Cover a full stall after reset. Refutation of 'never stalled' is required.
sat -set-def-inputs -set-init-def -seq 4 -set-at 1 rst 1 -set-at 4 matching_state 1 -prove stall_full 0 -prove-skip 3 -falsify -show-ports -dump_vcd stall-$w.vcd
# The same vector must expose the accumulator fault after the pre-adder is fixed.
sat -set-def-inputs -set-init-def -seq 7 $minimum -prove signatures 1 -prove-skip 6 -verify
sat -set-def-inputs -set-init-def -seq 7 $minimum -prove repaired_equal 1 -prove-skip 6 -falsify -show-ports -dump_vcd mismatch-$w.vcd
"@
    $name = "mask-$w.ys"
    [IO.File]::WriteAllText((Join-Path $root $name),$script)
    $run = Invoke-RtlFormalScript $tool $name $root (Join-Path $root "mask-$w") 180
    $results = @(Select-String -LiteralPath $run.stdout -Pattern 'SAT proof finished - .*: (SUCCESS|FAIL)!' |
        ForEach-Object { $_.Matches[0].Groups[1].Value })
    if ($run.timedOut -or $run.exitCode -ne 0 -or ($results -join ',') -cne 'SUCCESS,SUCCESS,SUCCESS,FAIL,SUCCESS,FAIL' -or
        (Select-String -LiteralPath $run.stdout,$run.stderr -Pattern 'Warning: Resizing|ERROR:' -Quiet)) {
        throw "Unexpected FIR masking proof or cover at width $w. $($run.stdout) $($run.stderr)"
    }
    $stall = Join-Path $root "stall-$w.vcd"
    $mismatch = Join-Path $root "mismatch-$w.vcd"
    foreach ($wave in $stall,$mismatch) {
        if (!(Select-String -LiteralPath $wave -Pattern '^\$enddefinitions' -Quiet)) { throw "Missing witness in $wave." }
    }
    Write-Host "PASS W=$w proves masking after reset, covers a full stall and exposes the accumulator after a pre-adder fix"
    [ordered]@{width=$w;proofs=4;fullStall=$stall;repairMismatch=$mismatch;process=$run;
        minimumOutput=[ordered]@{healthy=-$half;accumulator=15*$half/16;pair=-9*$half/16;both=-9*$half/16}}
})
if ((Get-FileHash -LiteralPath $manifest).Hash -cne $manifestHash -or (Get-FileHash -LiteralPath $rtl).Hash -cne $rtlHash) {
    throw 'The original mutation list or FIR source changed.'
}
$summary = [ordered]@{sourceSha256=$rtlHash;manifestSha256=$manifestHash;instrumentedSha256=$hashes;
    scope='Common binary inputs after an initial synchronous reset. Payload compared only when valid.';checks=$checks}
[IO.File]::WriteAllText((Join-Path $root 'summary.json'),($summary | ConvertTo-Json -Depth 10))
Write-Host "Evidence $root"
