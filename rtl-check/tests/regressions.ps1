#requires -Version 7.2

$ErrorActionPreference = 'Stop'
$toolRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolRoot 'lib/Check.ps1')
. (Join-Path $toolRoot 'lib/Repair.ps1')
$cli = Join-Path $toolRoot 'rtl-check.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) "rtl-regression-tests-$([guid]::NewGuid().ToString('N'))"
$null = [IO.Directory]::CreateDirectory($root)
$fixture = Join-Path $root 'project'
Copy-Item -LiteralPath (Join-Path $toolRoot 'examples/counter') -Destination $fixture -Recurse
$configPath = Join-Path $fixture 'rtlcheck.json'
$source = Join-Path $fixture 'counter.sv'
$validation = Join-Path $fixture 'counter_validation_tb.sv'
$guard = Join-Path $fixture 'guard_tb.sv'
$guardData = Join-Path $fixture 'guard.data'
$stress = Join-Path $fixture 'reset_regression_tb.sv'
$fixed = [IO.File]::ReadAllText($source).Replace("count + 8'd2", "count + 8'd1")
$asynchronous = $fixed.Replace('posedge clk)', 'posedge clk or negedge rst_n)')
[IO.File]::WriteAllText($source, $asynchronous)
[IO.File]::WriteAllText($guardData, 'fixture for the first regression')
[IO.File]::WriteAllText($guard, @'
module guard_tb;
    integer handle;
    initial begin
        handle = $fopen("guard.data", "r");
        if (handle == 0 || `EXPECT_VALUE != 5) $fatal(1, "case files or override missing");
        $fclose(handle);
        $display("GUARD_PASS");
        $finish;
    end
endmodule
'@)
$validationText = [IO.File]::ReadAllText($validation)
[IO.File]::WriteAllText($stress, $validationText.Replace('counter_validation_tb', 'reset_regression_tb').
    Replace('independent reset check', 'public reset check'))
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
$config.repairFiles = @('counter.sv')
$config.defines = @('EXPECT_VALUE=1')
$config.regressions = @(
    @{ id = 'case-data'; top = 'guard_tb'; testbenches = @('guard_tb.sv'); supportFiles = @('guard.data')
        defines = @('EXPECT_VALUE=5'); passMarker = 'GUARD_PASS' },
    @{ id = 'reset-timing'; top = 'reset_regression_tb'; testbenches = @('reset_regression_tb.sv')
        passMarker = $config.validation.passMarker }
)

function Invoke-RegressionTest([string]$Name, [int]$ExpectedExit, [scriptblock]$Verify,
                               [string]$Mode = 'check') {
    [IO.File]::WriteAllText($configPath, (ConvertTo-Json -InputObject $config -Depth 8))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File $cli $Mode -Config $configPath -Json
    $actual = $LASTEXITCODE
    $result = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($actual -ne $ExpectedExit) {
        throw "$Name returned $actual instead of $ExpectedExit. $($result.error) $($result.initial.diagnostic)"
    }
    & $Verify $result
    Write-Host "PASS $Name"
    return $result
}

try {
    $null = Invoke-RegressionTest 'Runs additional test tops and reports the first failure with its evidence' 1 {
        param($result)
        $initial = $result.initial
        $guardCheck = $initial.regressions[0].check
        $failedCheck = $initial.regressions[1].check
        if ($initial.simulate.exitCode -ne 0 -or $initial.stage -ne 'regression' -or
            $initial.failedRegression -ne 'reset-timing' -or $initial.regressionsPassed -ne 1 -or
            $guardCheck.status -ne 'passed' -or $failedCheck.stage -ne 'simulate' -or
            $initial.firstError.inputFile -ne 'reset_regression_tb.sv' -or $result.validation) {
            throw 'Expected a pass in the first case and a structured independent failure in the second case.'
        }
        if (-not [IO.File]::Exists((Join-Path $guardCheck.simulate.workingDirectory 'guard.data')) -or
            [IO.File]::Exists((Join-Path $initial.simulate.workingDirectory 'guard.data')) -or
            [IO.File]::Exists((Join-Path $failedCheck.simulate.workingDirectory 'guard.data')) -or
            [IO.File]::Exists((Join-Path $guardCheck.simulate.workingDirectory 'counter_validation_tb.sv'))) {
            throw 'Per-case runtime files must be isolated from other test runs and the private testbench.'
        }
    }

    [IO.File]::WriteAllText($source, $fixed)
    $good = Invoke-RegressionTest 'Runs independent validation after every public case passes' 0 {
        param($result)
        if ($result.initial.regressionsPassed -ne 2 -or $result.validation.status -ne 'passed' -or $result.attempts.Count) {
            throw 'Expected all public checks followed by independent validation.'
        }
    }

    [IO.File]::AppendAllText($guardData, "`nchanged after the run")
    $project = Read-RtlProject $configPath
    $baseline = Join-Path $good.runDirectory 'baseline'
    $candidate = @{ 'counter.sv' = [Text.Encoding]::UTF8.GetBytes($fixed + "`n// candidate") }
    $failure = try { Publish-RtlRepair $project $baseline $candidate } catch { $_.Exception.Message }
    if ($failure -notmatch 'changed since the baseline: guard\.data' -or [IO.File]::ReadAllText($source) -cne $fixed) {
        throw 'A changed regression fixture must prevent publication.'
    }
    Write-Host 'PASS Refuses publication when a regression input changed'

    $config.regressions[1].id = 'CASE-DATA'
    $null = Invoke-RegressionTest 'Rejects duplicate case identifiers before compiling' 2 {
        param($result)
        if ($result.initial -or $result.error -notmatch 'Duplicate regression id') { throw 'Expected a duplicate case ID error.' }
    }
    $config.regressions[1].id = 'reset-timing'

    $config.regressions[1].supportFiles = @('counter_validation_tb.sv')
    $null = Invoke-RegressionTest 'Rejects a private testbench staged as public case data' 2 {
        param($result)
        if ($result.initial -or $result.error -notmatch 'validation.testbenches') { throw 'Expected private testbench disjointness.' }
    }
    $null = $config.regressions[1].Remove('supportFiles')

    $config.top = 'counter'
    $null = $config.Remove('testbenches')
    $null = Invoke-RegressionTest 'Allows public regressions to provide self-checking tests after compile-only top' 0 {
        param($result)
        if ($result.initial.simulate -or $result.initial.regressionsPassed -ne 2 -or $result.validation.status -ne 'passed') {
            throw 'Expected the public cases and holdout to run after a compile-only design entry.'
        }
    } -Mode repair

    [IO.File]::WriteAllText((Join-Path $fixture 'seed_tb.sv'), @'
module seed_tb;
    integer seed;
    string label;
    initial begin
        if (!$value$plusargs("SEED=%d", seed) || !$value$plusargs("LABEL=%s", label))
            $fatal(1, "runtime inputs missing");
        $display("GOT %0d %s", seed, label);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@)
    [IO.File]::WriteAllText($validation, @'
module counter_validation_tb;
    initial begin
        if ($test$plusargs("SEED") || $test$plusargs("LABEL")) $fatal(1, "inherited arguments must be cleared");
        $display("VALIDATION_PASS");
        $finish;
    end
endmodule
'@)
    $config.top = 'seed_tb'
    $config.testbenches = @('seed_tb.sv')
    $config.plusArgs = @('+SEED=11', '+LABEL=normal input')
    $config.regressions = @(
        @{ id = 'inherit'; top = 'seed_tb'; testbenches = @('seed_tb.sv') },
        @{ id = 'replace'; top = 'seed_tb'; testbenches = @('seed_tb.sv'); plusArgs = @('+SEED=29', '+LABEL=regression input') }
    )
    $config.validation.plusArgs = @()
    $null = Invoke-RegressionTest 'Inherits, replaces and clears runtime arguments by suite' 0 {
        param($result)
        $primary = $result.initial.simulate
        $inherited = $result.initial.regressions[0].check.simulate
        $replaced = $result.initial.regressions[1].check.simulate
        if ([IO.File]::ReadAllText($primary.stdout) -notmatch 'GOT 11 normal input' -or
            [IO.File]::ReadAllText($inherited.stdout) -notmatch 'GOT 11 normal input' -or
            [IO.File]::ReadAllText($replaced.stdout) -notmatch 'GOT 29 regression input' -or
            $result.validation.status -ne 'passed' -or $result.validation.simulate.arguments.Count -ne 2) {
            throw 'Simulator processes did not observe their effective runtime arguments.'
        }
    }

    $config.regressions[1].plusArgs = @('-N')
    $null = Invoke-RegressionTest 'Rejects simulator switches in runtime plusargs before testing' 2 {
        param($result)
        if ($result.initial -or $result.error -notmatch 'regressions\.replace\.plusArgs') {
            throw 'Expected a configuration error naming the bad value in its suite.'
        }
    }

    [IO.File]::WriteAllText((Join-Path $fixture 'params_tb.sv'), @'
module params_leaf #(parameter integer DEPTH = 4) ();
endmodule
module params_tb #(parameter integer DEPTH = 4, OFFSET = 2) ();
    localparam integer CONSTANT_DEPTH = 4;
    params_leaf leaf();
    initial begin
        $display("PARAMS depth=%0d offset=%0d child=%0d", DEPTH, OFFSET, leaf.DEPTH);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@)
    $config.top = 'params_tb'
    $config.testbenches = @('params_tb.sv')
    $config.parameters = @{ DEPTH = 5; OFFSET = -3 }
    $config.regressions = @(
        @{id='inherited-parameters'; top='params_tb'; testbenches=@('params_tb.sv')},
        @{id='replacement-parameters'; top='params_tb'; testbenches=@('params_tb.sv'); parameters=@{DEPTH=9}},
        @{id='cleared-parameters'; top='params_tb'; testbenches=@('params_tb.sv'); parameters=@{}}
    )
    $null = Invoke-RegressionTest 'Applies integer parameters to the effective top and preserves nested defaults' 0 {
        param($result)
        $logs = @($result.initial.simulate.stdout) + @($result.initial.regressions.check.simulate.stdout)
        $observed = @(foreach ($log in $logs) { Select-String -LiteralPath $log -Pattern '^PARAMS ' | ForEach-Object Line })
        if (($observed -join ',') -cne 'PARAMS depth=5 offset=-3 child=4,PARAMS depth=5 offset=-3 child=4,PARAMS depth=9 offset=2 child=4,PARAMS depth=4 offset=2 child=4' -or
            '-Pparams_tb.OFFSET=-3' -cnotin $result.initial.compile.arguments -or
            ($result.validation.compile.arguments | Where-Object { $_ -like '-P*' }) -or $result.validation.status -ne 'passed' -or
            $result.initial.simulate.arguments -contains '-Pparams_tb.DEPTH=5') {
            throw 'Only the selected top and configured suites should observe parameter overrides.'
        }
    }

    $config.regressions = @()
    foreach ($parameterName in @('UNKNOWN_DEPTH', 'CONSTANT_DEPTH')) {
        $config.parameters = @{ $parameterName = 7 }
        $null = Invoke-RegressionTest "Reports rejected Icarus override $parameterName as a setup error" 2 {
            param($result)
            if ($result.initial.status -ne 'error' -or $result.initial.simulate -or $result.error -notmatch $parameterName) {
                throw 'A rejected parameter must be visible before simulation.'
            }
        }
    }
    $config.parameters = @{ DEPTH = '7' }
    $null = Invoke-RegressionTest 'Rejects a non-integer JSON parameter value before compiling' 2 {
        param($result)
        if ($result.initial -or $result.error -notmatch 'parameters.*integer') { throw 'Expected a parameter shape error.' }
    }

    $config.parameters = @{ DEPTH = 5 }
    $legacyValidation = $config.validation
    $config.validation = @()
    $null = Invoke-RegressionTest 'Rejects an empty independent suite list' 2 {
        param($result)
        if ($result.initial -or $result.error -notmatch 'validation.*nonempty') { throw 'An empty validation array must be diagnosed.' }
    }
    $first = @{ id = 'independent-reset'; top = $legacyValidation.top; testbenches = $legacyValidation.testbenches }
    $duplicate = @{ id = 'INDEPENDENT-RESET'; top = $legacyValidation.top; testbenches = $legacyValidation.testbenches }
    $config.validation = @($first, $duplicate)
    $null = Invoke-RegressionTest 'Rejects duplicate named independent cases' 2 {
        param($result)
        if ($result.initial -or $result.error -notmatch 'Duplicate validation id') { throw 'Independent case IDs must be distinct.' }
    }
    $config.validation[1] = @{ id = 'overlap'; top = 'params_tb'; testbenches = @('params_tb.sv') }
    $null = Invoke-RegressionTest 'Rejects a public testbench listed in any independent case' 2 {
        param($result)
        if ($result.initial -or $result.error -notmatch 'validation.*overlap.*testbenches') {
            throw 'Every named validation testbench must be disjoint from the public input set.'
        }
    }
}
finally {
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $resolved = (Resolve-Path -LiteralPath $root).ProviderPath
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempRoot -and [IO.Path]::GetFileName($resolved) -match '^rtl-regression-tests-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
Write-Host '15 regression suite tests passed.'
