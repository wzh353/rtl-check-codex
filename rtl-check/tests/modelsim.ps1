#requires -Version 7.2

param([string]$ModelSimBin)

$ErrorActionPreference = 'Stop'
$toolRoot = Split-Path -Parent $PSScriptRoot
$cli = Join-Path $toolRoot 'rtl-check.ps1'
if (-not $ModelSimBin) {
    $command = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) {
        Write-Host 'SKIP ModelSim integration. Provide -ModelSimBin or put vsim on PATH.'
        exit 0
    }
    $ModelSimBin = [IO.Path]::GetDirectoryName($command.Source)
}
$root = Join-Path ([IO.Path]::GetTempPath()) "rtl-modelsim-tests-$([guid]::NewGuid().ToString('N'))"
$project = Join-Path $root 'project with spaces'
$null = [IO.Directory]::CreateDirectory($root)
Copy-Item -LiteralPath (Join-Path $toolRoot 'examples/counter') -Destination $project -Recurse
$manifest = Join-Path $project 'rtlcheck.json'
$outDir = Join-Path $root 'runs with spaces'
$bench = Join-Path $project 'counter_tb.sv'
$originalBench = [IO.File]::ReadAllText($bench)
$original = [IO.File]::ReadAllText((Join-Path $project 'counter.sv'))
$sourceName = 'RTL source/counter.sv'
$source = Join-Path $project $sourceName
$null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($source))
$include = Join-Path $project 'header folder/constants.svh'
$null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($include))
[IO.File]::WriteAllText($include, '`define RTL_STEP `INCREMENT_TERM' + [Environment]::NewLine)
$bad = '`include "constants.svh"' + [Environment]::NewLine + $original.Replace("count + 8'd2", 'count + `RTL_STEP')
$good = $bad.Replace('count + `RTL_STEP', "count + 8'd1")
[IO.File]::WriteAllText($source, $bad)
$config = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json -AsHashtable
$config.sources = @($sourceName)
$config.repairFiles = @($sourceName)
$config.includeDirs = @('header folder')
$config.supportFiles = @('header folder/constants.svh')
$config.defines = @("INCREMENT_TERM=(8'd1 + 8'd1)")
$config.simulator = @{ engine = 'modelsim'; binDirectory = $ModelSimBin }
$config.waveform = @{ signals = @('counter_tb.clk', 'counter_tb.count'); maxEvents = 6 }
$validation = $config.validation
$script:tests = 0

function Invoke-ModelSimTest([string]$Name, [int]$ExitCode, [scriptblock]$Verify, [int]$Timeout = 20,
                             [string]$OutputDirectory = $outDir) {
    [IO.File]::WriteAllText($manifest, (ConvertTo-Json -InputObject $config -Depth 8))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $cli check -Config $manifest -OutDir $OutputDirectory -TimeoutSeconds $Timeout -Json
    $actual = $LASTEXITCODE
    $result = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($actual -ne $ExitCode) {
        throw "$Name returned $actual instead of $ExitCode. $($result.error) $($result.initial.diagnostic) $($result.validation.diagnostic)"
    }
    & $Verify $result
    $script:tests++
    Write-Host "PASS $Name"
}

try {
    Invoke-ModelSimTest 'Reports the failing counter with ModelSim time, source, and VCD values' 1 {
        param($result)
        $errorInfo = $result.initial.firstError
        $wave = $result.initial.waveform
        if ($result.initial.engine -ne 'modelsim' -or $result.initial.stage -ne 'simulate' -or
            $errorInfo.message -notmatch 'expected=1 actual=2' -or $errorInfo.inputFile -ne 'counter_tb.sv' -or
            $errorInfo.simulationTime -ne 36 -or $errorInfo.simulationTimeUnit -ne 'ns' -or
            $wave.status -ne 'captured' -or $wave.trace.values['counter_tb.count'] -ne '00000010' -or
            $wave.trace.events.Count -gt 6 -or -not [IO.File]::Exists($wave.path)) {
            throw 'Expected the actual ModelSim assertion and bounded waveform at the reported time.'
        }
    }

    $seededBench = $originalBench.Replace('    initial begin', @'
    integer seed;
    string label;
    initial begin
        if (!$value$plusargs("SEED=%d", seed) || seed != 57 ||
            !$value$plusargs("LABEL=%s", label) || label != "stall case")
            #1 $fatal(1, "runtime parameters absent or changed");
'@)
    [IO.File]::WriteAllText($bench, $seededBench)
    $config.plusArgs = @('+SEED=57', '+LABEL=stall case')
    Invoke-ModelSimTest 'Repeats the same ModelSim assertion with configured runtime arguments' 1 {
        param($result)
        if ($result.initial.firstError.message -notmatch 'expected=1 actual=2' -or
            $result.initial.waveform.status -ne 'captured' -or
            '+LABEL=stall case' -cnotin $result.initial.waveform.simulate.arguments) {
            throw 'ModelSim did not preserve the plusarg values in the original run and replay.'
        }
    }
    $null = $config.Remove('plusArgs')
    [IO.File]::WriteAllText($bench, $originalBench)

    if ($IsWindows) {
        $longOutput = Join-Path $outDir ('long-' + ('x' * 90))
        Invoke-ModelSimTest 'Uses a short native path and preserves durable VCD and compiler logs' 1 {
            param($result)
            $compile = $result.initial.compile
            $wave = $result.initial.waveform
            if ($result.initial.stage -ne 'simulate' -or $result.initial.firstError.inputFile -ne 'counter_tb.sv' -or
                -not $compile.executionDirectory -or $compile.executionDirectory.Length -ge $compile.workingDirectory.Length -or
                [IO.Directory]::Exists($compile.executionDirectory) -or -not [IO.Directory]::Exists($compile.workingDirectory) -or
                -not [IO.File]::Exists($compile.stdout) -or $wave.status -ne 'captured' -or
                -not [IO.File]::Exists($wave.path) -or [IO.Directory]::Exists($wave.compile.executionDirectory)) {
                throw 'The temporary path must apply to compilation and waveform replay, with durable artifacts at the configured location.'
            }
        } -OutputDirectory $longOutput

        $localized = Join-Path $root '板卡'
        Invoke-ModelSimTest 'Replays the original 36 ns assertion from a Unicode Windows report directory' 1 {
            param($result)
            $wave = $result.initial.waveform
            $compile = $result.initial.compile
            if ($result.initial.stage -cne 'simulate' -or $result.initial.firstError.inputFile -cne 'counter_tb.sv' -or
                $result.initial.firstError.simulationTime -ne 36 -or $result.initial.firstError.simulationTimeUnit -cne 'ns' -or
                !$compile.executionDirectory -or $compile.executionDirectory -match '[^\x00-\x7f]' -or
                [IO.Directory]::Exists($compile.executionDirectory) -or $compile.workingDirectory -notlike '*板卡*' -or
                $wave.status -cne 'captured' -or $wave.trace.values['counter_tb.count'] -cne '00000010' -or
                ![IO.File]::Exists($wave.path) -or ![IO.File]::Exists($compile.stdout)) {
                throw 'The Unicode report must retain the real simulation failure, VCD and log after the native alias has been released.'
            }
        } -OutputDirectory $localized

        $savedTemp = $env:TEMP
        $savedTmp = $env:TMP
        try {
            $localTemp = [IO.Directory]::CreateDirectory((Join-Path $root '临时')).FullName
            $env:TEMP = $localTemp
            $env:TMP = $localTemp
            [IO.File]::WriteAllText($source, $good)
            Invoke-ModelSimTest 'Completes independent validation with Unicode Windows TEMP and TMP' 0 {
                param($result)
                foreach ($stage in $result.initial, $result.validation) {
                    if ($stage.engine -cne 'modelsim' -or $stage.status -cne 'passed' -or
                        !$stage.nativeTempDirectory -or $stage.nativeTempDirectory -match '[^\x00-\x7f]' -or
                        ![IO.File]::Exists($stage.simulate.stdout)) {
                        throw 'Both ModelSim runs must complete with an ASCII child temporary path and durable logs.'
                    }
                }
            } -OutputDirectory $localized
        }
        finally {
            [Environment]::SetEnvironmentVariable('TEMP', $savedTemp)
            [Environment]::SetEnvironmentVariable('TMP', $savedTmp)
            [IO.File]::WriteAllText($source, $bad)
        }
    }

    $config.waveform.signals = @('counter_tb.clk')
    [IO.File]::WriteAllText($bench, @'
`timescale 1ns/1ps
module counter_tb;
    reg clk = 0;
    integer primary_library_log;
    initial begin
        primary_library_log = $fopen("../../vlib.stdout.log", "r");
        #1;
        if (primary_library_log == 0)
            $fatal(1, "same message at the same time");
        else
            $fatal(1, "same message at the same time");
    end
endmodule
'@)
    Invoke-ModelSimTest 'Discards a replay with the same assertion text at another line' 1 {
        param($result)
        $originalError = $result.initial.firstError
        $wave = $result.initial.waveform
        if ($wave.status -ne 'different_failure' -or $wave.trace -or
            $wave.replayError.scope -cne $originalError.scope -or $wave.replayError.textHash -cne $originalError.textHash -or
            $wave.replayError.simulationTime -ne $originalError.simulationTime -or $wave.replayError.line -eq $originalError.line) {
            throw 'A different assertion line must invalidate an otherwise matching replay.'
        }
    }

    [IO.File]::WriteAllText($source, $good)
    $sva = @'
    assert property (@(posedge clk) rst_n |-> !$isunknown(count));
endmodule
'@
    [IO.File]::WriteAllText($bench, $originalBench.Replace('endmodule', $sva))
    Invoke-ModelSimTest 'Runs a concurrent SystemVerilog assertion and inherits the simulator in validation' 0 {
        param($result)
        if ($result.initial.engine -ne 'modelsim' -or $result.initial.waveform -or
            $result.validation.engine -ne 'modelsim' -or $result.validation.status -ne 'passed') {
            throw 'Expected ModelSim to handle both configured test suites.'
        }
    }

    $validation.simulator = @{ engine = 'icarus' }
    Invoke-ModelSimTest 'Uses an explicitly selected independent simulator' 0 {
        param($result)
        if ($result.initial.engine -ne 'modelsim' -or $result.validation.engine -ne 'icarus' -or
            $result.validation.status -ne 'passed') {
            throw 'The validation simulator override did not reach the independent suite.'
        }
    }
    $null = $config.Remove('validation')
    $null = $config.Remove('waveform')

    [IO.File]::WriteAllText($source, "module counter( ;`n")
    Invoke-ModelSimTest 'Maps a vlog syntax error to the staged RTL filename and line' 1 {
        param($result)
        if ($result.initial.stage -ne 'compile' -or $result.initial.firstError.inputFile -cne $sourceName -or
            $result.initial.firstError.line -ne 1 -or $result.initial.simulate) {
            throw 'Expected a useful location for the first real compiler error.'
        }
    }
    [IO.File]::WriteAllText($source, $good)

    [IO.File]::WriteAllText($bench, 'module counter_tb; initial $finish; endmodule')
    Invoke-ModelSimTest 'Rejects early finish with a successful native exit code' 1 {
        param($result)
        if ($result.initial.simulate.exitCode -ne 0 -or $result.initial.diagnostic -notmatch 'without the success line') {
            throw 'A stopped simulator without the complete success marker cannot pass.'
        }
    }

    [IO.File]::WriteAllText($bench, 'module counter_tb; initial begin $display("RTL_CHECK_PASS"); $error("late assertion"); $finish; end endmodule')
    Invoke-ModelSimTest 'Rejects a late assertion even when the testbench already printed its success marker' 1 {
        param($result)
        if ($result.initial.stage -ne 'simulate' -or $result.initial.firstError.message -ne 'late assertion') {
            throw 'The assertion diagnostic must take precedence over the success marker.'
        }
    }

    [IO.File]::WriteAllText($bench, 'module counter_tb; initial begin $display("RTL_CHECK_PASS"); $stop; end endmodule')
    Invoke-ModelSimTest 'Rejects an explicit simulation stop after the success marker' 1 {
        param($result)
        if ($result.initial.stage -ne 'simulate' -or $result.initial.diagnostic -notmatch '\$stop') {
            throw 'An explicit simulation stop must prevent a pass.'
        }
    }

    [IO.File]::WriteAllText($bench, @'
module counter_tb;
    integer cycles = 0;
    always #1 begin
        cycles = cycles + 1;
        if (cycles % 65536 == 0) $display("still running, cycles=%0d", cycles);
    end
    initial $display("RTL_CHECK_PASS");
endmodule
'@)
    Invoke-ModelSimTest 'Bounds a nonterminating ModelSim testbench with a success marker' 1 {
        param($result)
        if ($result.initial.stage -ne 'simulate' -or $result.initial.simulate.timedOut -ne $true) {
            throw 'An infinite event queue must terminate at the configured wall clock timeout.'
        }
    } 6

    $config.top = 'counter'
    $null = $config.Remove('testbenches')
    Invoke-ModelSimTest 'Elaborates the declared top for a compile-only check' 0 {
        param($result)
        if ($result.initial.stage -ne 'compile' -or $result.initial.elaborate.exitCode -ne 0 -or $result.initial.simulate) {
            throw 'Compile-only ModelSim checks should elaborate without advancing simulation.'
        }
    }
    $config.top = 'missing_top'
    Invoke-ModelSimTest 'Rejects a missing elaboration top even if vlog succeeded' 1 {
        param($result)
        if ($result.initial.stage -ne 'compile' -or $result.initial.compile.exitCode -ne 0 -or
            $result.initial.firstError.message -notmatch 'missing_top') {
            throw 'A successful compilation cannot mask a missing design hierarchy.'
        }
    }

    [IO.File]::WriteAllText($bench, @'
`timescale 1ns/1ps
module param_leaf #(parameter integer DEPTH = 4) ();
endmodule
module counter_tb #(parameter integer DEPTH = 4) ();
    logic seen = 0;
    param_leaf leaf();
    initial begin
        #1 seen = 1;
        #(DEPTH-1);
        if (leaf.DEPTH != 4) $fatal(1, "top override affected a nested parameter");
        if (DEPTH == 7) $fatal(1, "observed top depth 7 with nested default 4");
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@)
    $config.top = 'counter_tb'
    $config.testbenches = @('counter_tb.sv')
    $config.parameters = @{ DEPTH=7 }
    $config.waveform = @{ signals = @('counter_tb.seen') }
    Invoke-ModelSimTest 'Keeps a top-level parameter override in ModelSim failure replay' 1 {
        param($result)
        $wave = $result.initial.waveform
        if ($result.initial.firstError.message -ne 'observed top depth 7 with nested default 4' -or
            $result.initial.firstError.simulationTime -ne 7 -or $result.initial.firstError.simulationTimeUnit -ne 'ns' -or
            $wave.status -ne 'captured' -or $wave.trace.values['counter_tb.seen'] -ne '1' -or
            -not ($wave.simulate.arguments | Where-Object { $_ -match '^-g.+counter_tb.*DEPTH=7$' })) {
            throw 'The selected override must be observed at the same assertion without affecting the nested parameter.'
        }
    }

    $config.parameters = @{ UNKNOWN_DEPTH=7 }
    Invoke-ModelSimTest 'Treats a missing ModelSim override as a setup error' 2 {
        param($result)
        if ($result.initial.status -ne 'error' -or $result.error -notmatch 'UNKNOWN_DEPTH') {
            throw 'An unrecognized parameter must not qualify as passing with its defaults.'
        }
    }

    $null = $config.Remove('parameters')
    $null = $config.Remove('waveform')
    $table = 'rom data/words.bin'
    $tablePath = Join-Path $project $table
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($tablePath))
    [IO.File]::WriteAllText($tablePath, "00110111`n")
    $memoryBench = @'
`timescale 1ns/1ps
module counter_tb;
    logic [7:0] words [0:0];
    initial begin
        $readmemb("rom data/words.bin", words);
        #1;
        $display("MEMORY word=%h", words[0]);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@
    [IO.File]::WriteAllText($bench, $memoryBench)
    Invoke-ModelSimTest 'Treats a missing declared input for readmemb as a configuration error' 2 {
        param($result)
        $check = $result.initial
        if ($check.simulate.exitCode -ne 0 -or $check.memoryLoadFailure.missingSupportFile -cne $table -or
            $result.error -notmatch '\(vsim-7\)' -or -not (Select-String -LiteralPath $check.simulate.stdout -Pattern '^# RTL_CHECK_PASS$' -Quiet)) {
            throw 'The native warning must prevent a setup pass even when the testbench emits its success line.'
        }
    }

    $config.supportFiles += $table
    Invoke-ModelSimTest 'Reads a declared binary memory input in a path containing spaces' 0 {
        param($result)
        if ($result.initial.memoryLoadFailure -or -not (Select-String -LiteralPath $result.initial.simulate.stdout -Pattern '^# MEMORY word=37$' -Quiet)) {
            throw 'Expected the actual staged binary word.'
        }
    }

    [IO.File]::WriteAllText($bench, $memoryBench.Replace('words.bin', 'wrong.bin'))
    Invoke-ModelSimTest 'Rejects a missing runtime file named by the HDL despite the success line' 1 {
        param($result)
        $failure = $result.initial.memoryLoadFailure
        if ($result.initial.status -ne 'failed' -or $failure.file -cne 'rom data/wrong.bin' -or $failure.missingSupportFile) {
            throw 'A failed open without a matching project file is diagnostic evidence for repair.'
        }
    }
}
finally {
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempRoot -and [IO.Path]::GetFileName($resolved) -match '^rtl-modelsim-tests-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
Write-Host "$script:tests ModelSim tests passed."
