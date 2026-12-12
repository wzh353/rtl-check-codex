#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Implicit clock checks require Yosys'; return } }
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$base=if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { $temp }
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-implicit-clock-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project=Join-Path $root 'bcd'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/bcd-add') -Destination $project -Recurse
$config=Join-Path $project 'global-clock.json'
$source=Join-Path $project 'bcd_add.sv'
$harness=Join-Path $project 'bcd_global_formal.sv'
$original=[IO.File]::ReadAllText($source)
$originalHarness=[IO.File]::ReadAllText($harness)
$mutant=$original.Replace("(high_raw >= 5'd10)","(high_raw > 5'd10)")
$inputs=@('bcd_add.sv','bcd_global_formal.sv','bcd_smoke_tb.sv','bcd_exhaustive_tb.sv','spec.txt')
$template=[IO.File]::ReadAllText($config)
function Read-Data([string]$Path) { [IO.File]::ReadAllText($Path)|ConvertFrom-Json -AsHashtable }
function Check([string]$Name,[string]$Engine,$Profile,[int]$Expected) {
    if ($Profile['formal']) { $Profile.formal.executable=$Yosys }
    if ($Engine -ceq 'modelsim') { $Profile.simulator=@{engine='modelsim';binDirectory=$ModelSimBin} }
    [IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $Profile -Depth 14))
    $digest=Get-RtlInputDigest $project $inputs
    $output=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code=$LASTEXITCODE
    $report=($output -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected -or (Get-RtlInputDigest $project $inputs) -cne $digest) {
        throw "Unexpected exit $code for $Name. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)"
    }
    $report
}
function Replay-Rows($Formal,[string]$Property,[int]$Step) {
    $trace=$Formal.replay.traces | Where-Object id -CEQ $Property
    if ($Formal.multiclock.clocks.Count -ne 0 -or !$Formal.multiclock.globalClockCells -or $Formal.replay.clocks.Count -ne 0 -or
        !$Formal.replay.globalClock.stateCells -or $trace.status -cne 'reproduced' -or $trace.step -ne $Step -or
        $trace.vcdClockEdgeChecks -ne 0 -or $trace.vcdGlobalClockEdgeChecks -ne 2*($Step-1) -or
        !$trace.vcdValueChecks -or !$trace.gtkwPath -or $trace.endpoint.event -cne 'hit') {
        throw "Missing implicit clock evidence for '$Property'. $($trace.diagnostic) $($Formal.replay.diagnostic)"
    }
    $rows=@(Read-Data $trace.observationsPath)
    if ($rows.Count -ne $Step -or $rows[0]['globalClockTimePs']) { throw 'Replay has an incorrect initial frame.' }
    for ($i=0; $i -lt $rows.Count; $i++) {
        if ($rows[$i].clockEdges.Count -ne 0 -or $rows[$i].timePs -ne 5000+10000*$i -or
            ($i -gt 0 -and $rows[$i].globalClockTimePs -ne 10000*$i)) {
            throw 'Replay changed the verified solver step schedule.'
        }
    }
    $rows
}

try {
    $engines=@('icarus')
    if ($ModelSimBin) { $engines+='modelsim' }
    foreach ($engine in $engines) {
        [IO.File]::WriteAllText($source,$original)
        $good=Check "$engine-control" $engine ($template|ConvertFrom-Json -AsHashtable) 0
        $f=$good.initial.formal
        if ($f.status -cne 'passed' -or !$f.assumptionsFeasible -or $f.reachedCount -ne 3 -or $f.reachedCoverCount -ne 2 -or
            $f.replay.status -cne 'reproduced' -or $good.validation.status -cne 'passed' -or
            !(Select-String -LiteralPath $good.validation.cases[0].check.simulate.stdout -Pattern 'BCD_EXHAUSTIVE vectors=20000 hundreds=10000' -Quiet)) {
            throw "Missing proof, replay or exhaustive BCD validation for $engine. $($f.diagnostic) $($good.runDirectory)"
        }
        $carry=@(Replay-Rows $f 'carry_after_staging' 2)
        $tens=@(Replay-Rows $f 'tens_after_hundred' 3)
        if ($carry[0].pins.drive_a -cne '10011001' -or $carry[0].pins.drive_b -cne '00000000' -or
            $carry[0].pins.drive_carry -cne '1' -or $carry[0].pins.carry_out -cne '0' -or
            $carry[1].pins.drive_carry -cne '0' -or $carry[1].pins.carry_out -cne '1' -or $carry[1].pins.sum -cne '00000000' -or
            $tens[1].pins.drive_a -cne '00001001' -or $tens[1].pins.drive_b -cne '00000001' -or $tens[1].pins.drive_carry -cne '0' -or
            $tens[2].pins.carry_out -cne '0' -or $tens[2].pins.sum -cne '00010000') {
            throw 'The original BCD samples do not match their previous or two-step input histories.'
        }
        Write-Host "PASS $engine replays the hundred and tens boundaries without a declared clock and validates 20000 original input cases"

        [IO.File]::WriteAllText($source,$mutant)
        $bad=Check "$engine-mutation" $engine ($template|ConvertFrom-Json -AsHashtable) 1
        $f=$bad.initial.formal
        if ($bad.initial.stage -cne 'formal' -or $f.reason -cne 'assertion_failed' -or
            $f.violations.Count -ne 1 -or $f.violations[0].id -cne 'valid_digits') {
            throw "The exact-hundred mutation missed the digit encoding assertion. $($bad.runDirectory)"
        }
        $rows=@(Replay-Rows $f 'valid_digits' 2)
        if ($rows[0].pins.drive_a -cne '10011001' -or $rows[0].pins.drive_carry -cne '1' -or $rows[1].pins.sum -cne '10100000' -or
            $rows[1].pins.carry_out -cne '0' -or $rows[1].target.condition -cne '0') {
            throw "Invalid digit A0 was not reproduced at the asserted sample in $engine."
        }
        Write-Host "PASS $engine reproduces A0 with carry zero at the original valid_digits assertion"
    }

    $withoutFormal=$template|ConvertFrom-Json -AsHashtable
    $withoutFormal.Remove('formal')
    $independent=Check 'independent-mutation' 'icarus' $withoutFormal 1
    if ($independent.initial.status -cne 'passed' -or $independent.validation.status -cne 'failed') {
        throw "The exhaustive model missed the mutation or the smoke test rejected it first. $($independent.runDirectory)"
    }
    Write-Host 'PASS The original exhaustive test detects the fault that passed the original smoke test'

    [IO.File]::WriteAllText($source,$original)
    $withClock=$originalHarness.Replace('    input drive_carry,','    input drive_carry, undeclared_clk,')
    $withClock=$withClock.Replace('    bcd_add dut(.*);',@'
    bcd_add dut(.*);
    reg pin_history = 0;
    always @(posedge undeclared_clk) pin_history <= drive_carry;
    always @* observes_pin_clock: cover(pin_history);
'@)
    [IO.File]::WriteAllText($harness,$withClock)
    $invalid=Check 'undeclared-clock' 'icarus' ($template|ConvertFrom-Json -AsHashtable) 2
    if ($invalid.initial.formal.reason -cne 'unsupported_clock' -or $invalid.initial.formal.stepsPath -or
        $invalid.initial.formal.diagnostic -cnotmatch 'declared, direct input clock') {
        throw 'A physical register reached SAT without a clock declaration.'
    }
    Write-Host 'PASS A harness with implicit state still requires a declaration for its physical register clock'

    [IO.File]::WriteAllText($harness,@'
module bcd_global_formal (output [7:0] sum, output carry_out);
    reg staged_carry = 0;
    bcd_add dut(.a(8'h99), .b(8'h00), .carry_in(staged_carry), .sum(sum), .carry_out(carry_out));
    always @($global_clock) staged_carry <= 1;
    always @* begin
        expected_value: assert(staged_carry ? (carry_out && sum == 0) : (!carry_out && sum == 8'h99));
        fixed_hundred: cover(staged_carry && carry_out && sum == 0);
    end
endmodule
'@)
    $fixed=$template|ConvertFrom-Json -AsHashtable
    $fixed.formal.requiredCovers=@('fixed_hundred')
    $fixed.formal.earliestCovers=@('fixed_hundred')
    $fixedReport=Check 'implicit-without-input-ports' 'icarus' $fixed 0
    $rows=@(Replay-Rows $fixedReport.initial.formal 'fixed_hundred' 2)
    if ($fixedReport.initial.formal.replay.ports.Count -ne 2 -or $rows[0].pins.sum -cne '10011001' -or
        $rows[1].pins.sum -cne '00000000' -or $rows[1].pins.carry_out -cne '1') {
        throw 'A harness with only outputs lost its internal state transition.'
    }
    Write-Host 'PASS A wholly internal global step replays with zero top-level input ports'
    if ($EvidenceDir) { Write-Host "Evidence: $root" }
} finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root) -ceq $temp -and (Split-Path -Leaf $root) -cmatch '^rtl-implicit-clock-[0-9a-f]{8}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
