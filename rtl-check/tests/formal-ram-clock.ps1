#requires -Version 7.2
param([string]$Yosys, [string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP RAM clock tests require Yosys'; return } }
$base=if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-ram-clock-'+[guid]::NewGuid().ToString('N')))).FullName
$design=Join-Path $root 'register_file.sv'
$cfg=Join-Path $root 'rtlcheck.json'
function Invoke-RamCheck([string]$Run,[int]$ExitCode) {
    $output=& ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $cfg -OutDir (Join-Path $root $Run) -TimeoutSeconds 45 -Json
    $code=$LASTEXITCODE
    $r=($output -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if ($code -ne $ExitCode) { throw "$Run expected exit $ExitCode, observed $code. $($r.initial.diagnostic)" }
    return $r.initial.formal
}
try {
    $ram=@'
module register_file(input clk,we,input [1:0] wa,ra,input [7:0] data,output reg [7:0] q);
    reg [7:0] bank[0:3];
    initial begin bank[0]=8'h10; bank[1]=8'h3a; bank[2]=8'h24; bank[3]=8'h53; end
    always @(posedge clk) if(we) bank[wa]<=data;
    always @(posedge clk) q<=bank[ra];
endmodule
'@
    [IO.File]::WriteAllText($design,$ram)
    [IO.File]::WriteAllText((Join-Path $root 'properties.sv'),@'
module properties(input clk,we,input [1:0] wa,ra,input [7:0] data,output wire [7:0] q);
    register_file dut(.*);
    reg [1:0] phase=0;
    always @(posedge clk) begin
        if(phase==0) first: assume(we && wa==1 && ra==1 && data==8'hc2);
        if(phase==1) second: assume(!we && ra==1);
        if(phase==1) old_word: assert(q==8'h3a);
        if(phase==2) new_word: assert(q==8'hc2);
        collision: cover(phase==1 && q==8'h3a);
        reread: cover(phase==2 && q==8'hc2);
        if(phase!=3) phase<=phase+1'b1;
    end
endmodule
'@)
    $config=@{top='register_file';sources=@('register_file.sv');formal=@{top='properties';sources=@('properties.sv');clock='clk';
        depth=3;executable=$Yosys;requiredCovers=@('collision','reread');replay=@{dut='register_file'}}}
    [IO.File]::WriteAllText($cfg,($config|ConvertTo-Json -Depth 6))
    $f=Invoke-RamCheck 'rising' 0
    if ($f.reachedCount -ne 2 -or $f.reachedCoverCount -ne 2 -or $f.replay.status -cne 'reproduced') { throw 'Missing registered RAM samples.' }
    foreach ($trace in $f.replay.traces) {
        $o=@(Get-Content -Raw -LiteralPath $trace.observationsPath|ConvertFrom-Json -AsHashtable)[-1]
        $expected=if ($trace.id -ceq 'collision') { '58' } else { '194' }
        if ($o.decimalPins.q -cne $expected -or $trace.status -cne 'reproduced') { throw "Wrong native RAM output at $($trace.id)" }
    }
    Write-Host 'PASS Proves and natively replays old and updated words after Yosys maps an initialized single-clock RAM'

    $module=(Get-Content -Raw -LiteralPath $f.preparedModel|ConvertFrom-Json -AsHashtable).modules[$f.modelTop]
    $cell=@($module.cells.Values|Where-Object type -ceq '$dff')[0]
    if (!$cell) { throw 'No genuine DFF in the mapped RAM model.' }
    foreach ($polarity in @('1',('0'*31+'1'))) {
        $cell.parameters.CLK_POLARITY=$polarity
        if (!(Test-RtlFormalClock $module 'clk')) { throw "Rejected a known rising-edge encoding: $polarity" }
    }
    foreach ($polarity in @('0',('0'*32),'000x','000z','0010')) {
        $cell.parameters.CLK_POLARITY=$polarity
        if (Test-RtlFormalClock $module 'clk') { throw "Accepted an invalid rising-edge encoding: $polarity" }
    }
    [IO.File]::WriteAllText($design,$ram.Replace('posedge clk) if(we)','negedge clk) if(we)'))
    $negative=Invoke-RamCheck 'falling' 2
    if ($negative.reason -cne 'unsupported_clock') { throw 'The falling-edge RAM must be rejected at clock qualification.' }
    Write-Host 'PASS Rejects an actual falling-edge RAM, unknown bits and non-Boolean DFF polarity encodings'

    [IO.File]::WriteAllText($design,@'
module register_file(input [1:0] addr,output [7:0] q,output [1:0] dc);
    assign q=8'h55;
`ifdef FORMAL
    assign dc=2'b11;
`else
    assign dc=2'bxz;
`endif
endmodule
'@)
    $reference=@'
module properties(input [1:0] addr, output [7:0] q,expected,output [1:0] dc);
    register_file dut(.addr(addr),.q(q),.dc(dc));
    reg [7:0] bank[0:3];
    integer slot;
    initial for(slot=0;slot<4;slot=slot+1) bank[slot]=68+17*slot;
    assign expected=bank[addr];
    always @* begin
        selected: assume(addr==1);
        contents: assert(q==expected);
        reference_word: cover(q==expected);
        four_state: cover(dc==dc);
    end
endmodule
'@
    $properties=Join-Path $root 'properties.sv'
    [IO.File]::WriteAllText($properties,$reference)
    $config.formal=@{top='properties';sources=@('properties.sv');depth=1;executable=$Yosys;
        requiredCovers=@('reference_word','four_state');replay=@{dut='register_file'}}
    [IO.File]::WriteAllText($cfg,($config|ConvertTo-Json -Depth 6))
    $arithmetic=Invoke-RamCheck 'initialized-reference' 0
    $prep=$arithmetic.replay.initializerPreparation
    $known=$arithmetic.replay.traces|Where-Object id -ceq 'reference_word'
    $unknown=$arithmetic.replay.traces|Where-Object id -ceq 'four_state'
    $pins=@(Get-Content -Raw -LiteralPath $unknown.observationsPath|ConvertFrom-Json -AsHashtable)[-1].pins
    if ($prep.status -cne 'prepared' -or $prep.selectedCells -lt 2 -or $known.status -cne 'reproduced' -or
        $unknown.status -cne 'inconclusive' -or $unknown.endpoint.condition -cne 'x' -or
        $pins.dc -cne 'xz' -or $pins.expected -cne '01010101' -or $pins.q -cne $pins.expected) {
        throw 'Initializer processing changed either the known reference word or the four-state equality.'
    }
    Write-Host 'PASS Folds constant RAM initializer arithmetic while the original four-state self-comparison remains unknown'

    $modules=(Get-Content -Raw -LiteralPath $prep.modelPath|ConvertFrom-Json -AsHashtable).modules
    $cone=[Collections.Generic.HashSet[string]]::new([IO.File]::ReadAllLines($prep.selectionPath),[StringComparer]::Ordinal)
    $m=$modules.properties
    $add=@($m.cells.Values|Where-Object type -ceq '$add')[0]
    $init=@($m.cells.Values|Where-Object type -ceq '$meminit_v2')[0]
    $initBit=$init.connections.DATA[0]
    foreach ($bit in 'x','z') {
        $init.connections.DATA[0]=$bit
        if (!(Test-RtlReplayInitializerCone $modules $cone)) { throw "Rejected a literal $bit in RAM data." }
    }
    $init.connections.DATA[0]=$initBit
    $operand=$add.connections.A[0]
    foreach ($bit in 'x','z',$m.ports.addr.bits[0]) {
        $add.connections.A[0]=$bit
        if (Test-RtlReplayInitializerCone $modules $cone) { throw "Accepted an unresolved initializer operand: $bit" }
    }
    $add.connections.A[0]=$operand
    $add.type='$div'
    if (Test-RtlReplayInitializerCone $modules $cone) { throw 'Accepted a divider without a proven nonzero divisor.' }
    $add.type='$add'
    $add.connections.Y[0]=$add.connections.Y[1]
    if (Test-RtlReplayInitializerCone $modules $cone) { throw 'Accepted multiple drivers for the same initializer bit.' }
    Write-Host 'PASS Distinguishes literal four-state memory data from unresolved inputs, division and conflicting drivers'

    [IO.File]::WriteAllText($properties,$reference.Replace('68+17*slot','(addr==addr ? 68 : 68)+17*slot'))
    $dynamic=Invoke-RamCheck 'external-initializer-input' 0
    if ($dynamic.status -cne 'passed' -or $dynamic.replay.status -cne 'inconclusive' -or
        $dynamic.replay.initializerPreparation.reason -cne 'initializer_not_proven_constant' -or $dynamic.replay.traces.Count) {
        throw 'An initializer connected to an external port must retain its unresolved replay status.'
    }
    Write-Host 'PASS Leaves native replay inconclusive for an unqualified initializer with primary input dependencies'

    $loop=$reference.Replace('integer slot;','wire [7:0] feedback; assign feedback=(feedback & 8''h00) | 8''h44; integer slot;')
    [IO.File]::WriteAllText($properties,$loop.Replace('68+17*slot','feedback+17*slot'))
    $cyclic=Invoke-RamCheck 'initializer-feedback' 0
    if ($cyclic.replay.status -cne 'inconclusive' -or $cyclic.replay.initializerPreparation.reason -cne 'initializer_feedback' -or
        !(Select-String -LiteralPath $cyclic.replay.prepare.stderr -Quiet -Pattern 'Found 1 SCCs? but expected 0')) {
        throw 'Native SCC analysis must include the actual wires between initializer cells.'
    }
    Write-Host 'PASS Detects a physical loop between two initializer cells before any expression folding'

    foreach ($expr in '(204+51*slot)/3','(324+17*slot)%256') {
        [IO.File]::WriteAllText($properties,$reference.Replace('68+17*slot',$expr))
        $knownDivisor=Invoke-RamCheck 'constant-divisor' 0
        $t=$knownDivisor.replay.traces|Where-Object id -ceq 'reference_word'
        $row=@(Get-Content -Raw -LiteralPath $t.observationsPath|ConvertFrom-Json -AsHashtable)[-1]
        if ($knownDivisor.replay.initializerPreparation.status -cne 'prepared' -or $t.status -cne 'reproduced' -or $row.pins.expected -cne '01010101') {
            throw "Known RAM calibration value differs for $expr"
        }
    }
    Write-Host 'PASS Replays initialized quantization tables using division or remainder by a literal nonzero divisor'

    foreach ($divisor in '0',"8'b000000x1") {
        $uncertain=$reference.Replace('68+17*slot',("(204+51*slot)/"+$divisor)).Replace('assert(q==expected)','assert(q==8''h55)').Replace('cover(q==expected)','cover(addr==1)')
        [IO.File]::WriteAllText($properties,$uncertain)
        $u=Invoke-RamCheck 'unresolved-divisor' 0
        if ($u.replay.initializerPreparation.reason -cne 'initializer_not_proven_constant' -or $u.replay.status -cne 'inconclusive' -or $u.replay.traces.Count) {
            throw "Unexpectedly folded an initializer divided by $divisor"
        }
    }
    Write-Host 'PASS Preserves unresolved replay for a zero divisor or a divisor containing X'
} finally {
    if (!$EvidenceDir -and [IO.Path]::GetDirectoryName($root).TrimEnd('\','/') -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -match '^rtl-ram-clock-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
