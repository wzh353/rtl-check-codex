#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) {
    try { $Yosys = Find-RtlYosys '' } catch { Write-Host 'SKIP Deferred elaboration requires Yosys'; return }
}
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-defer-' + [guid]::NewGuid().ToString('N')))).FullName
$fixture = [IO.Directory]::CreateDirectory((Join-Path $root 'project')).FullName

function Read-Data($Path) {
    Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable
}

function Write-Data($Path, $Value) {
    [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $Value -Depth 16))
}

function Check-Case([string]$Name, $Config, [int]$Expected) {
    $path = Join-Path $fixture "$Name.json"
    Write-Data $path $Config
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Name) -TimeoutSeconds 45 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) {
        throw "$Name expected exit $Expected, received $code. $($report.initial.formal.reason) $($report.initial.cdc.reason) $($report.runDirectory) $($report.error)"
    }
    $report
}

try {
    [IO.File]::WriteAllText((Join-Path $fixture 'copy.sv'), @'
module configured_copy #(parameter integer WIDTH=0)
    (input wire [WIDTH-1:0] a, output wire [WIDTH-1:0] y);
    if (WIDTH == 0) initial $error("Set a positive WIDTH");
    function automatic [WIDTH-1:0] copy_data(input [WIDTH-1:0] value);
        if (WIDTH > 0) copy_data=value;
        else begin
            $error("Invalid copy width");
            $finish;
        end
    endfunction
    assign y=copy_data(a);
endmodule
module unused_shape(input wire a);
    if (1) initial $error("The selected top must not reach this shape");
endmodule
module deferred_top(input wire d, output wire y);
    wire [2:0] result;
    configured_copy #(.WIDTH(3)) u_copy(.a({2'b00,d}), .y(result));
    assign y=result[0];
endmodule
module deferred_receiver(input wire clk, d, output reg q);
    wire y;
    deferred_top u_input(.d(d), .y(y));
    reg first;
    always @(posedge clk) begin first <= y; q <= first; end
endmodule
module invalid_shape(input wire d, output wire y);
    wire [1:0] bad_result;
    configured_copy #(.WIDTH(0)) u_bad(.a({d,d}), .y(bad_result));
    assign y=bad_result[0];
`ifdef FORMAL
    always @* reachable_shape: assert(y==d);
`endif
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $fixture 'harness.sv'), @'
module deferred_properties(input wire d, output wire y);
    deferred_top u(.*);
    always @* begin
        identity: assert (y==d);
        high: cover (d && y);
    end
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $fixture 'public_tb.sv'), @'
`timescale 1ns/1ps
module public_tb;
    wire y;
    deferred_top u(.d(1'b0), .y(y));
    initial begin
        #1;
        if (y !== 1'b0) $fatal(1,"zero input mismatch");
        $display("DEFER_PUBLIC_PASS");
        $finish;
    end
endmodule
'@)
    $public = @{top='public_tb'; sources=@('copy.sv'); testbenches=@('public_tb.sv'); passMarker='DEFER_PUBLIC_PASS'}
    $formal = $public.Clone()
    $formal.formal = @{top='deferred_properties'; sources=@('harness.sv'); executable=$Yosys; depth=1;
        requiredCovers=@('high'); replay=@{dut='configured_copy'}}
    foreach ($engine in @('icarus') + @(if ($ModelSimBin) { 'modelsim' })) {
        if ($engine -ceq 'modelsim') { $formal.simulator = @{engine=$engine; binDirectory=$ModelSimBin} }
        $checked = (Check-Case "specialized-$engine" $formal 0).initial.formal
        $trace = $checked.replay.traces[0]
        $row = @(Read-Data $trace.observationsPath)[-1]
        if ($checked.status -cne 'passed' -or $checked.elaboration.parameters.psbase.Count -ne 0 -or
            $checked.replay.engine -cne $engine -or $checked.replay.status -cne 'reproduced' -or
            $checked.replay.elaborationSha256 -cne $checked.elaboration.sha256 -or
            $checked.replay.instances.Count -ne 1 -or [Convert]::ToInt32($checked.replay.instances[0].parameters.WIDTH, 2) -ne 3 -or
            $row.pins.d -cne '1' -or $row.pins.y -cne '1' -or $trace.endpoint.condition -cne '1') {
            throw "Deferred preparation or native parameter binding failed in $engine."
        }
        Write-Host "PASS $engine reproduces the reachable three-bit instance and cover with no top-level overrides"
    }

    $invalid = $public.Clone()
    $invalid.formal = @{top='invalid_shape'; executable=$Yosys; depth=1}
    $failed = (Check-Case 'selected-invalid' $invalid 2).initial.formal
    if ($failed.reason -cne 'formal_preparation_error' -or $failed.prepare.timedOut -or
        !(Select-String -LiteralPath $failed.prepare.stderr -SimpleMatch 'copy.sv:3:' -Quiet)) {
        throw 'An illegal selected specialization did not produce a source-linked preparation error.'
    }
    Write-Host 'PASS Reports an illegal selected specialization as a preparation error'

    $unused = $public.Clone()
    $unused.formal = $formal.formal.Clone()
    $unused.formal.replay = @{dut='unused_shape'}
    $missing = (Check-Case 'missing-boundary' $unused 0).initial.formal.replay
    if ($missing.status -cne 'inconclusive' -or $missing.reason -cne 'observer_unavailable' -or
        $missing.diagnostic -cnotmatch 'no retained instance' -or $missing.deferredPrepare) {
        throw 'An uninstantiated DUT must leave replay inconclusive without a declared-interface retry.'
    }
    Write-Host 'PASS An unreachable DUT boundary leaves the proof intact and replay inconclusive'

    $cdc = $public.Clone()
    $cdc.cdc = @{top='deferred_receiver'; executable=$Yosys;
        chains=@(@{id='receiver'; source='d'; destination='q'; destinationClock='clk'; stages=2})}
    $chain = (Check-Case 'cdc' $cdc 0).initial.cdc
    if ($chain.status -cne 'passed' -or $chain.chains[0].stages.Count -ne 2) {
        throw 'CDC failed to trace the two registers through the configured nested IP.'
    }
    Write-Host 'PASS CDC checks the reachable hierarchy with nested RTL parameters'

    Write-Data (Join-Path $fixture 'public.json') $public
    $manifest = Join-Path $root 'audit.json'
    $comparison = @{top='deferred_top'; executable=$Yosys; replay=$true}
    Write-Data $manifest @{cases=@(
        @{id='same'; config='project/public.json'; equivalence=$comparison;
            mutations=@(@{path='copy.sv'; before='assign y=result[0];'; after="assign y=result[0] ^ 1'b0;"})}
        @{id='different'; config='project/public.json'; equivalence=$comparison;
            mutations=@(@{path='copy.sv'; before='assign y=result[0];'; after="assign y=1'b0;"})}
    )}
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -OutDir (Join-Path $root 'comparison') -TimeoutSeconds 45 -Json
    $code = $LASTEXITCODE
    $audit = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $same = $audit.cases[0].equivalence
    $different = $audit.cases[1].equivalence
    if ($code -ne 0 -or $same.outcome -cne 'equivalent' -or $different.outcome -cne 'different' -or
        $different.vector.inputs.d -cne '1' -or $different.vector.controlOutputs.y -cne '1' -or
        $different.vector.faultOutputs.y -cne '0' -or $different.replay.status -cne 'reproduced') {
        throw "Incorrect equivalence outcome or native counterexample. $($audit.runDirectory) $($audit.error)"
    }
    Write-Host 'PASS Equivalence distinguishes an identity rewrite from the missed high output and reproduces it in original HDL'

    [IO.File]::WriteAllText((Join-Path $fixture 'multi-required.sv'), @'
module required_copy #(
    parameter integer WIDTH=0, parameter GAP=1, parameter BIAS=0, parameter MODE="COPY"
) (
    input wire [0:WIDTH+GAP-1] a, output wire signed [WIDTH+GAP+1:2] y
);
    if (WIDTH == 0) initial $error("A width override is required");
    assign y = MODE=="INVERT" && BIAS<0 ? ~a : a;
endmodule

module required_properties #(parameter LEFT=5)
    (input wire [LEFT-1:0] a, input wire [5:0] b, output wire [LEFT-1:0] y, output wire [5:0] z);
    required_copy #(.WIDTH(LEFT-3), .GAP(3), .BIAS(-1), .MODE("INVERT")) narrow(.a(a), .y(y));
    required_copy #(.WIDTH(5)) wide(.a(b), .y(z));
`ifdef FORMAL
    always @* begin
        identity: assert(y==~a && z==b);
        seen: cover(y==5'd18 && z==6'd39);
    end
`endif
endmodule
'@)
    $required = @{top='required_properties'; sources=@('multi-required.sv'); formal=@{
        top='required_properties'; parameters=@{LEFT=5}; executable=$Yosys; depth=1; requiredCovers=@('seen');
        replay=@{dut='required_copy'}
    }}
    foreach ($engine in @('icarus') + @(if ($ModelSimBin) { 'modelsim' })) {
        if ($engine -ceq 'modelsim') { $required.simulator=@{engine=$engine; binDirectory=$ModelSimBin} }
        $proof = (Check-Case "required-variants-$engine" $required 0).initial.formal
        if ($proof.status -cne 'passed' -or $proof.replay.status -cne 'reproduced') {
            throw "Expected $engine to replay both legal variants. $($proof.replay.status) $($proof.replay.diagnostic)"
        }
        $instances = @($proof.replay.instances | Sort-Object instance)
        $interfaces = @($proof.replay.boundaryInterfaces | Sort-Object instance)
        $row = @(Read-Data $proof.replay.traces[0].observationsPath)[-1]
        if ($proof.replay.elaborationSha256 -cne $proof.elaboration.sha256 -or $instances.Count -ne 2 -or
            $interfaces.Count -ne 2 -or $interfaces[0].ports.a.width -ne 5 -or $interfaces[1].ports.a.width -ne 6 -or
            !$interfaces[1].ports.a.ascending -or !$interfaces[1].ports.y.signed -or
            $interfaces[1].ports.y.offset -ne 2 -or $interfaces[1].ports.y.connectedWidth -ne 6 -or
            $instances[0].parameters.MODE -cne 'INVERT' -or [Convert]::ToInt32($instances[0].parameters.BIAS,2) -ne -1 -or
            [Convert]::ToInt32($instances[1].parameters.WIDTH,2) -ne 5 -or $instances[1].parameters.Contains('GAP') -or
            $row.pins.y -cne '10010' -or $row.pins.z -cne '100111') {
            throw "Wrong port widths, signed parameter, string, omitted default or sample in $engine."
        }
        Write-Host "PASS $engine replays five-bit and six-bit specializations with an invalid default and preserves omitted and explicit overrides"
    }

    [IO.File]::WriteAllText((Join-Path $fixture 'multi.sv'), @'
module selectable_copy #(parameter integer WIDTH=2, parameter OFFSET=0)
    (input wire [WIDTH-1:0] a, output wire [WIDTH-1:0] y);
    assign y=a ^ {WIDTH{OFFSET < 0}};
endmodule
module unused_width_configuration;
    initial $error("This module is outside both replay hierarchies");
endmodule
module multi_properties(
    input wire [1:0] a, input wire [3:0] b,
    output wire [1:0] y, baseline, output wire [3:0] z
);
    selectable_copy default_copy(.a(a), .y(baseline));
    selectable_copy #(.WIDTH(2), .OFFSET(-1)) narrow(.a(a), .y(y));
    selectable_copy #(.WIDTH(4), .OFFSET(9)) wide(.a(b), .y(z));
`ifdef FORMAL
    always @* begin
        identity: assert (y==~a && z==b && baseline==a);
        both: cover (a==2'b10 && b==4'b1010 && y==2'b01 && z==4'b1010 && baseline==2'b10);
    end
`endif
endmodule
'@)
    $multi = @{top='multi_properties'; sources=@('multi.sv');
        formal=@{top='multi_properties'; executable=$Yosys; depth=1; requiredCovers=@('both'); replay=@{dut='selectable_copy'}}}
    $replay = (Check-Case 'multi' $multi 0).initial.formal.replay
    $settings = @($replay.instances | Sort-Object instance)
    $pins = @(Read-Data $replay.traces[0].observationsPath)[-1].pins
    if ($replay.status -cne 'reproduced' -or !$replay.deferredPrepare -or $replay.deferredPrepare.exitCode -eq 0 -or
        $replay.prepare.arguments[-1] -cne 'prepare-instances.ys' -or $settings.Count -ne 3 -or
        $settings[0].parameters.psbase.Count -ne 0 -or [Convert]::ToInt32($settings[1].parameters.OFFSET, 2) -ne -1 -or
        [Convert]::ToInt32($settings[2].parameters.WIDTH, 2) -ne 4 -or
        $pins.baseline -cne '10' -or $pins.y -cne '01' -or $pins.z -cne '1010') {
        throw 'The native observer lost a width or signed parameter across several configurations.'
    }
    Write-Host 'PASS Replays a declared default and two configured variants with their original signed overrides'
} finally {
    if ($EvidenceDir) { Write-Host "Evidence at $root" }
    else { Remove-Item -LiteralPath $root -Recurse -Force }
}
