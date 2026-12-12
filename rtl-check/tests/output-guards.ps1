#requires -Version 7.2
param([string]$Yosys)

$ErrorActionPreference = 'Stop'
$toolkit = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolkit 'lib/Check.ps1')
if (-not $Yosys) {
    try { $Yosys = Find-RtlYosys '' }
    catch {
        Write-Host 'SKIP output guard tests. Provide -Yosys or add Yosys to PATH.'
        exit 0
    }
}
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
$root = [IO.Directory]::CreateDirectory((Join-Path $tempRoot "rtl-output-guard-tests-$([guid]::NewGuid().ToString('N'))")).FullName
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$examples = Join-Path $toolkit 'examples/evaluation'
$manifest = Join-Path $root 'cases.json'
$out = Join-Path $root 'runs'

function Read-GuardReport([string]$Path) {
    [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
}

function Invoke-GuardFixture([array]$Cases, [int]$ExpectedExit, [string]$Mode = 'testbench') {
    [IO.File]::WriteAllText($manifest, (ConvertTo-Json -InputObject @{ cases = $Cases } -Depth 15))
    $options = @('-Manifest', $manifest, '-Mode', $Mode, '-ReuseControls', '-Parallelism', '2', '-OutDir', $out, '-TimeoutSeconds', '45', '-Json')
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $evaluate @options
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) {
        $diagnostics = @($result.cases | ForEach-Object { $_.equivalence.diagnostic }) -join ' '
        throw "Expected exit $ExpectedExit, got $code. $($result.error) $diagnostics"
    }
    return $result
}

try {
    Copy-Item -LiteralPath (Join-Path $examples 'elastic') -Destination $root -Recurse
    $recipes = (Read-GuardReport (Join-Path $examples 'output-guards.json')).cases
    foreach ($case in $recipes) { $case.equivalence.executable = $Yosys }
    $suite = Invoke-GuardFixture $recipes 0
    $raw, $idle, $idleX, $stall, $valid = $suite.cases.equivalence
    $rawSteps = Read-GuardReport $raw.stepsPath
    $idleStep = $rawSteps[$raw.firstDifferenceStep - 1]
    if ($suite.detectionCounts.survived -ne 5 -or $suite.metrics.controlReuses -ne 4 -or $suite.metrics.modelCalls -ne 0 -or
        $raw.outcome -cne 'different' -or $idleStep.controlOutputs.out_valid -cne '0' -or
        $idleStep.faultOutputs.out_valid -cne '0' -or $idleStep.differentOutputs -cnotcontains 'out_data' -or
        $idle.outcome -cne 'inductive_equivalent' -or $idle.outputGuards.out_last -cne 'out_valid' -or
        $idle.guardReachability.Count -ne 1 -or -not $idle.guardReachability[0].jointlyActive) {
        throw 'The same idle-only difference must be visible in strict comparison and masked on a reachable valid interface.'
    }
    Write-Host 'PASS Retains strict defaults and proves equality when idle payload is explicitly unobserved'
    if ($idleX.outcome -cne 'inductive_equivalent' -or -not $idleX.outputsDefined -or
        $idleX.undefinedOutputs.Count -or $idleX.induction.outcome -cne 'proved') {
        throw 'Inactive unknown payload must be ignored by both the base and the induction queries.'
    }
    Write-Host 'PASS Allows X in idle data and last flags throughout guarded induction'

    $steps = Read-GuardReport $stall.stepsPath
    if ($stall.outcome -cne 'different' -or $stall.firstDifferenceStep -ne 3 -or $steps[1].faultOutputs.out_data -cne 'xxxxxxxx' -or
        $steps[1].ignoredOutputs.faultOutputs -cnotcontains 'out_data' -or $steps[1].undefinedOutputs -ccontains 'gate_out_data' -or
        $steps[2].inputs.out_ready -cne '0' -or $steps[2].controlOutputs.out_valid -cne '1' -or
        $steps[2].faultOutputs.out_valid -cne '1' -or $steps[2].controlOutputs.out_data -cne '11111111' -or
        $steps[2].faultOutputs.out_data -cne '11111110' -or $steps[2].differentOutputs -cnotcontains 'out_data' -or
        $steps[2].ignoredOutputs.controlOutputs.Count -or $steps[2].ignoredOutputs.faultOutputs.Count) {
        throw 'The decoded witness must retain idle X and find corrupted data while valid and stalled.'
    }
    Write-Host 'PASS Detects corrupted valid payload during backpressure and preserves raw inactive X'
    $validSteps = Read-GuardReport $valid.stepsPath
    $validStep = $validSteps[$valid.firstDifferenceStep - 1]
    if ($valid.outcome -cne 'different' -or ($validStep.differentOutputs -join ',') -cne 'out_valid' -or
        $validStep.controlOutputs.out_valid -cne '1' -or $validStep.faultOutputs.out_valid -cne '0' -or
        $validStep.ignoredOutputs.faultOutputs -cnotcontains 'out_data') {
        throw 'A validity mismatch must remain visible even when the corresponding payload is ignored on one side.'
    }
    Write-Host 'PASS Compares the scalar guard itself even when one payload is inactive'

    $badFlag = $recipes[4] | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable
    $badFlag.id = 'unknown-guard'
    $badFlag.mutations[1].after = $badFlag.mutations[1].after.Replace(
        "held_valid && out_data != 8'hff", "(held_valid && out_data == 8'hff) ? 1'bx : held_valid")
    $badData = $recipes[3] | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable
    $badData.id = 'unknown-active-data'
    $badData.mutations[1].after = $badData.mutations[1].after.Replace("8'hfe", "8'bxxxxxxxx")
    $unknown = Invoke-GuardFixture @($badFlag, $badData) 1
    $unknownFlag, $unknownData = $unknown.cases.equivalence
    if ($unknown.detectionCounts.survived -ne 2 -or $unknownFlag.reason -cne 'undefined_output' -or
        $unknownFlag.undefinedOutputs -cnotcontains 'gate_out_valid' -or $unknownData.reason -cne 'undefined_output' -or
        $unknownData.undefinedOutputs -cnotcontains 'gate_out_data' -or $unknownData.counterexamplePath) {
        throw 'An unknown guard or unknown active payload must prevent proof.'
    }
    Write-Host 'PASS Refuses proof with X on a guard or on active payload'

    $wrong = $recipes[1] | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable
    $wrong.equivalence.outputGuards.out_data = 'out_ready'
    $misconfigured = Invoke-GuardFixture @($wrong) 2
    if ($misconfigured.cases[0].equivalence.reason -cne 'invalid_output_guard' -or
        $misconfigured.cases[0].detection.outcome -cne 'survived') {
        throw 'A guard must name a scalar output on the compared interface.'
    }
    $wrong.equivalence.outputGuards.out_data = 'out_valid'
    $wrong.equivalence.outputGuards.out_valid = 'out_last'
    $nested = Invoke-GuardFixture @($wrong) 2
    if ($nested.runDirectory -or $nested.error -notmatch 'unconditionally observed') { throw 'A guard that is itself guarded must be rejected.' }
    Write-Host 'PASS Validates the port directions and forbids hiding an observation guard'

    $wireRoot = [IO.Directory]::CreateDirectory((Join-Path $root 'route')).FullName
    [IO.File]::WriteAllText((Join-Path $wireRoot 'route.sv'), @'
module route(input req, input [3:0] word, output valid, quiet, output [3:0] payload, spare);
    assign valid = req;
    assign quiet = 0;
    assign payload = valid ? word : 4'd0;
    assign spare = 4'bxxxx;
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $wireRoot 'route_tb.sv'), @'
module route_tb;
    reg req = 1;
    reg [3:0] word = 4'h7;
    wire valid, quiet;
    wire [3:0] payload, spare;
    route dut (.*);
    initial begin
        #1;
        if ({valid, quiet, payload} !== 6'b100111) $fatal(1, "active route failed");
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@)
    [IO.File]::WriteAllText((Join-Path $wireRoot 'rtlcheck.json'), '{"top":"route_tb","sources":["route.sv"],"testbenches":["route_tb.sv"],"repairFiles":["route.sv"]}')
    $static = @{
        id = 'combinational-idle'; config = 'route/rtlcheck.json'
        equivalence = @{ top = 'route'; executable = $Yosys; outputGuards = @{ payload = 'valid'; spare = 'quiet' } }
        mutations = @(@{ path = 'route.sv'; before = "valid ? word : 4'd0"; after = "valid ? word : 4'bxxxx" })
    }
    $staticFault = $static | ConvertTo-Json -Depth 12 | ConvertFrom-Json -AsHashtable
    $staticFault.id = 'combinational-difference'
    $staticFault.mutations[0].after = "valid ? (word == 4'hd ? 4'hc : word) : 4'bxxxx"
    $combinational = Invoke-GuardFixture @($static, $staticFault) 0
    $staticIgnores, $staticDiff = $combinational.cases.equivalence
    $quiet = $staticIgnores.guardReachability | Where-Object guard -CEQ 'quiet'
    $live = $staticIgnores.guardReachability | Where-Object guard -CEQ 'valid'
    if ($staticIgnores.outcome -cne 'equivalent' -or -not $quiet -or $quiet.jointlyActive -or -not $live.jointlyActive -or
        $staticDiff.outcome -cne 'different' -or $staticDiff.vector.inputs.word -cne '1101' -or
        ($staticDiff.vector.differentOutputs -join ',') -cne 'payload' -or
        $staticDiff.vector.faultOutputs.spare -cne 'xxxx' -or $staticDiff.vector.ignoredOutputs.faultOutputs -cnotcontains 'spare') {
        throw 'Combinational comparison must retain inactive values and flag a guard with no jointly active assignment.'
    }
    Write-Host 'PASS Uses guards in combinational proof and records inactive guard coverage'

    $replayRecipe = (Read-GuardReport (Join-Path $examples 'output-guards-repair.json')).cases
    $replayPath = Join-Path $root $replayRecipe[0].config
    $replayConfig = Read-GuardReport $replayPath
    $bits = @($steps | ForEach-Object {
        $i = $_.inputs
        "$($i.rst_n)$($i.in_valid)$($i.in_data)$($i.in_last)$($i.out_ready)"
    }) -join ''
    $replayConfig.regressions[-1].plusArgs = @("+DRIVES=$bits")
    [IO.File]::WriteAllText($replayPath, ($replayConfig | ConvertTo-Json -Depth 12))
    $replay = Invoke-GuardFixture $replayRecipe 0 'check'
    $healthy = Read-GuardReport $replay.cases[0].control.reportPath
    $fault = Read-GuardReport $replay.cases[0].fault.reportPath
    $reference = $healthy.validation.cases | Where-Object id -CEQ 'all-stalled-payloads'
    $failure = $fault.initial.regressions[-1].check
    if ($healthy.validation.status -cne 'passed' -or $healthy.validation.configuredCount -ne 2 -or
        -not (Select-String -LiteralPath $reference.check.simulate.stdout -Pattern '^CHECKED_PAYLOADS 512$' -Quiet) -or
        $fault.initial.regressionsPassed -ne 2 -or $failure.firstError.simulationTime -ne 21000 -or
        $failure.waveform.status -cne 'captured' -or $failure.waveform.trace.timescale -cne '1ps') {
        throw 'Expected a 21 ns stall replay failure and two independent guards on the healthy control.'
    }
    foreach ($side in @(@{run=$healthy; group='controlOutputs'}, @{run=$fault; group='faultOutputs'})) {
        $process = $side.run.initial.regressions[-1].check.simulate
        if ($process.arguments -cnotcontains "+DRIVES=$bits") { throw 'Icarus did not receive the SAT drives.' }
        foreach ($step in $steps) {
            $i = $step.inputs
            $v = $step[$side.group]
            $line = "GUARD_REPLAY step=$($step.step) rst_n=$($i.rst_n) in_valid=$($i.in_valid) in_data=$($i.in_data) in_last=$($i.in_last) out_ready=$($i.out_ready) in_ready=$($v.in_ready) out_valid=$($v.out_valid) out_data=$($v.out_data) out_last=$($v.out_last)"
            if (-not (Select-String -LiteralPath $process.stdout -SimpleMatch -Pattern $line -Quiet)) {
                throw "Icarus did not reproduce the native values on step $($step.step)."
            }
        }
    }
    Write-Host 'PASS Replays the actual stalled transfer and independently checks all 512 payloads'
}
finally {
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempRoot -and [IO.Path]::GetFileName($resolved) -match '^rtl-output-guard-tests-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
Write-Host '8 output guard tests passed.'
