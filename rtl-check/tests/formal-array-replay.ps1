#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys = Find-RtlYosys '' } catch { Write-Host 'SKIP Formal array replay requires Yosys'; return } }
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-array-' + [guid]::NewGuid().ToString('N').Substring(0,12)))).FullName
function Write-TestFile([string]$Name, [string]$Source) { [IO.File]::WriteAllText((Join-Path $root $Name), $Source) }
function Read-TestJson([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Invoke-ArrayCheck($Config, [string]$Name) {
    $path = Join-Path $root "$Name.json"
    Write-TestFile "$Name.json" ($Config | ConvertTo-Json -Depth 10)
    $output = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $report = ($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $report.status -cne 'passed' -or $report.initial.formal.status -cne 'passed') {
        throw "$Name did not pass its original native testbench and Yosys proof: $($report.runDirectory) $($report.error)"
    }
    return $report
}
function Get-ArrayTrace($Trace) {
    if (!$Trace.observationsPath -or !(Test-Path -LiteralPath $Trace.gtkwPath -PathType Leaf) -or
        (Get-FileHash -LiteralPath $Trace.vcdPath).Hash -cne $Trace.vcdSha256) {
        throw "Missing the native waveform for $($Trace.id): $($Trace.diagnostic)"
    }
    return @(Read-TestJson $Trace.observationsPath)[-1]
}
try {
    Write-TestFile 'address.sv' @'
module address_source(input [1:0] mode, output reg [1:0] address);
    always @* begin
`ifdef FORMAL
        address = (mode == 2) ? 2'b00 : mode;
`else
        case (mode)
            0: address = 2'b00;
            1: address = 2'b01;
            2: address = 2'b0x;
            3: address = 2'b1z;
        endcase
`endif
    end
endmodule
'@
    Write-TestFile 'lookup.sv' @'
module lookup(input [1:0] mode, output [1:0] address, output [7:0] word);
    address_source dut(.*);
    reg [7:0] table_data[0:3];
`ifdef INLINE_INIT
    initial begin
        table_data[0] = 8'ha4;
        table_data[1] = 8'ha5;
        table_data[2] = 8'ha6;
        table_data[3] = 8'ha7;
    end
`else
    initial $readmemh("table.hex", table_data);
`endif
    assign word = table_data[address];
`ifdef FORMAL
    always @* begin
        valid: assert(address == ((mode == 2) ? 2'b00 : mode));
        at_zero: cover(mode==0 && word[7]);
        at_one: cover(mode==1 && word[7]);
        at_x: cover(mode==2 && word[7]);
        at_z: cover(mode==3 && word[7]);
    end
`endif
endmodule
'@
    Write-TestFile 'table.hex' "a4`na5`na6`na7`n"
    Write-TestFile 'oracle.sv' @'
`timescale 1ns/1ps
module oracle;
    reg [1:0] mode;
    wire [1:0] address;
    wire [7:0] word;
    lookup source(.*);
    task automatic sample(input [1:0] drive, expected_address, input [7:0] expected);
        begin
            mode=drive; #5;
            $display("ARRAY_ORACLE %0d %b %b",mode,address,word);
            if(address !== expected_address || word !== expected) $fatal(1,"Incorrect source lookup");
        end
    endtask
    initial begin
        sample(0,2'b00,8'ha4);
        sample(1,2'b01,8'ha5);
        sample(2,2'b0x,8'hxx);
        sample(3,2'b1z,8'hxx);
        $display("ARRAY_ORACLE_PASS"); $finish;
    end
endmodule
'@
    $ids = @('at_zero','at_one','at_x','at_z')
    $engines = @('icarus')
    if ($ModelSimBin) { $engines += 'modelsim' }
    foreach ($engine in $engines) {
        foreach ($useLiterals in $false,$true) {
            $config = @{top='oracle';sources=@('address.sv','lookup.sv');testbenches=@('oracle.sv');passMarker='ARRAY_ORACLE_PASS';
                formal=@{top='lookup';sources=@();depth=1;executable=$Yosys;requiredCovers=$ids;replay=@{dut='address_source'}}}
            if ($useLiterals) { $config.defines=@('INLINE_INIT') } else { $config.supportFiles=@('table.hex') }
            if ($engine -ceq 'modelsim') { $config.simulator=@{engine=$engine;binDirectory=$ModelSimBin} }
            $r = Invoke-ArrayCheck $config "$engine-literals-$useLiterals"
            $f = $r.initial.formal
            if ($f.reachedCoverCount -ne 4 -or $f.replay.traces.Count -ne 4 -or $f.replay.status -cne 'inconclusive') {
                throw "The native lookup did not report four known and unknown-address witnesses: $($r.runDirectory)"
            }
            if ($useLiterals -and ($f.replay.initializerPreparation.status -cne 'prepared' -or $f.replay.initializerPreparation.selectedCells -ne 4)) {
                throw "Literal initializers were not resolved from the original four memory writes: $($r.runDirectory)"
            }
            $nativeLog = [IO.File]::ReadAllText($r.initial.simulate.stdout)
            foreach ($trace in $f.replay.traces) {
                $index = [Array]::IndexOf($ids,$trace.id)
                if ($index -lt 0) { throw "Unexpected cover $($trace.id)" }
                $sample = Get-ArrayTrace $trace
                $address = @('00','01','0x','1z')[$index]
                $word = @('10100100','10100101','xxxxxxxx','xxxxxxxx')[$index]
                $status = if ($index -lt 2) { 'reproduced' } else { 'inconclusive' }
                $condition = if ($index -lt 2) { '1' } else { 'x' }
                if (!$nativeLog.Contains("ARRAY_ORACLE $index $address $word") -or
                    $trace.status -cne $status -or $trace.endpoint.condition -cne $condition -or
                    $trace.vcdValueChecks -ne 5 -or $sample.pins.address -cne $address -or $sample.pins.word -cne $word -or
                    ($index -ge 2 -and $null -ne $sample.decimalPins.word)) {
                    throw "$engine cover $($trace.id) differs from the original source observations: $($r.runDirectory)"
                }
            }
        }
    }
    Write-Host 'PASS Native array lookups reproduce known addresses and preserve whole-word X for X/Z addresses with both initialization forms'

    Write-TestFile 'ports.sv' @'
module port_source(input [1:0] mode, output reg [4:0] read_address,write_address);
    always @* begin
        read_address=5'd2;
        write_address=5'd2;
        case(mode)
            1: begin
`ifdef FORMAL
                read_address=5'd3;
`else
                read_address=5'b0001x;
                write_address=5'bz0010;
`endif
            end
            2: write_address=5'd18;
            3: read_address=5'd30;
            default: ;
        endcase
    end
endmodule
'@
    Write-TestFile 'registered.sv' @'
module registered(input clk,we,input [1:0] mode,output [4:0] read_address,write_address,
                  output [7:0] async_word,output reg [7:0] sync_word,output reg [2:0] phase=0);
    port_source dut(.*);
    reg [7:0] table_data[2:5];
    initial $readmemh("offset.hex",table_data);
    assign async_word=table_data[read_address];
    always @(posedge clk) begin
        if(we) table_data[write_address]<=8'h55;
        sync_word<=table_data[read_address];
        if(phase<4) phase<=phase+1'b1;
`ifdef FORMAL
        if(phase==0) start: assume(mode==0 && !we);
        if(phase==1) unknown_port: assume(mode==1 && we);
        if(phase==2) high_write: assume(mode==2 && we);
        if(phase==3) high_read: assume(mode==3 && !we);
        if(phase==4) last_read: assume(mode==0 && !we);
        bounded: assert(phase<=4);
        after_sequence: cover(phase==4 && async_word==8'h55);
`endif
    end
endmodule
'@
    Write-TestFile 'offset.hex' "c2`nc3`nd4`ne5`n"
    Write-TestFile 'clocked_oracle.sv' @'
`timescale 1ns/1ps
module clocked_oracle;
    reg clk=0,we;
    reg [1:0] mode;
    wire [4:0] read_address,write_address;
    wire [7:0] async_word,sync_word;
    wire [2:0] phase;
    registered source(.*);
    task automatic sample(input [1:0] drive,input write_now,input [4:0] read_pin,write_pin,
                          input [7:0] asynchronous,synchronous);
        begin
            mode=drive; we=write_now; #5;
            $display("CLOCKED_ORACLE %0d %b %b %b %b",phase,read_address,write_address,async_word,sync_word);
            if({read_address,write_address,async_word,sync_word} !== {read_pin,write_pin,asynchronous,synchronous})
                $fatal(1,"Incorrect clocked source lookup");
            clk=1; #5; clk=0;
        end
    endtask
    initial begin
        sample(0,0,5'd2,5'd2,8'hc2,8'hxx);
        sample(1,1,5'b0001x,5'bz0010,8'hxx,8'hc2);
        sample(2,1,5'd2,5'd18,8'hc2,8'hxx);
        sample(3,0,5'd30,5'd2,8'hxx,8'hc2);
        sample(0,0,5'd2,5'd2,8'hc2,8'hxx);
        $display("CLOCKED_ORACLE_PASS"); $finish;
    end
endmodule
'@
    foreach ($engine in $engines) {
        $config = @{top='clocked_oracle';sources=@('ports.sv','registered.sv');testbenches=@('clocked_oracle.sv');supportFiles=@('offset.hex');
            passMarker='CLOCKED_ORACLE_PASS';formal=@{top='registered';sources=@();clock='clk';depth=5;executable=$Yosys;
                requiredCovers=@('after_sequence');replay=@{dut='port_source'}}}
        if ($engine -ceq 'modelsim') { $config.simulator=@{engine=$engine;binDirectory=$ModelSimBin} }
        $r = Invoke-ArrayCheck $config "$engine-clocked"
        $trace = $r.initial.formal.replay.traces | Where-Object id -CEQ 'after_sequence'
        $end = Get-ArrayTrace $trace
        $rows = @(Read-TestJson $trace.observationsPath)
        $seen = @([IO.File]::ReadLines($r.initial.simulate.stdout) | ForEach-Object {
            if ($_ -cmatch 'CLOCKED_ORACLE \d [01xz]{5} [01xz]{5} [01xz]{8} [01xz]{8}') { $Matches[0] }
        })
        if ($rows.Count -ne 5 -or $seen.Count -ne 5 -or $end.pins.async_word -cne '11000010' -or $trace.status -cne 'diverged') {
            throw "Missing original or replayed out-of-range write evidence: $($r.runDirectory)"
        }
        for ($i=0; $i -lt $rows.Count; $i++) {
            $s=$rows[$i]; $p=$s.pins
            $line="CLOCKED_ORACLE $i $($p.read_address) $($p.write_address) $($p.async_word) $($p.sync_word)"
            if ($seen[$i] -cne $line -or $s.timePs -ne (5000+10000*$i)) {
                throw "$engine cycle $i differs from its source array oracle: $($r.runDirectory)"
            }
        }
    }
    Write-Host 'PASS Preserves offset array ranges, out-of-range accesses and registered values when write addresses contain Z'
} finally {
    if (!$EvidenceDir -and [IO.Path]::GetDirectoryName($root).TrimEnd('\','/') -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-array-[a-f0-9]{12}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
