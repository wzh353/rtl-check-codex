#requires -Version 7.2
param([string]$ModelSimBin, [string]$UvmLibrary = 'mtiUvm', [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$cli = Join-Path $kit 'rtl-check.ps1'
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $vsim) { Write-Host 'SKIP UVM integration requires ModelSim and a mapped UVM library.'; exit 0 }
    $ModelSimBin = Split-Path -Parent $vsim.Source
}
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$work = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-uvm-sim-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$cfgPath = Join-Path $work 'rtlcheck.json'
$cfg = @{top='report_tb'; sources=@('dut.sv'); testbenches=@('report_tb.sv'); requireUvmSummary=$true
    simulator=@{engine='modelsim'; binDirectory=$ModelSimBin; libraries=@($UvmLibrary)}}
$script:tests = 0
function Test-Run([string]$Name, [string]$Scenario, [int]$Expected, [scriptblock]$Assert, [string]$Mode = 'check') {
    $cfg.plusArgs = @("+SCENARIO=$Scenario")
    [IO.File]::WriteAllText($cfgPath, (ConvertTo-Json $cfg -Depth 7))
    $raw = & pwsh -NoProfile -File $cli $Mode -Config $cfgPath -OutDir (Join-Path $work 'runs') -TimeoutSeconds 45 -Json
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected -or -not (& $Assert $r)) { throw "$Name returned $code. $($r.error) $($r.initial.diagnostic) $($r.runDirectory)" }
    $script:tests++
    Write-Host "PASS $Name"
}
try {
    [IO.File]::WriteAllText((Join-Path $work 'dut.sv'), 'module dut; endmodule')
    [IO.File]::WriteAllText((Join-Path $work 'report_tb.sv'), @'
`timescale 1ns/1ps
module report_tb;
    import uvm_pkg::*;
    dut inst();
    uvm_report_server server;
    string scenario;
    initial begin
        if (!$value$plusargs("SCENARIO=%s", scenario)) $fatal(1,"missing scenario");
        server = uvm_report_server::get_server();
        #1;
        case (scenario)
            "demoted": begin
                uvm_top.set_report_severity_id_override(UVM_ERROR, "EXPECTED", UVM_WARNING);
                uvm_report_error("EXPECTED", "calibrated warning", UVM_NONE, `__FILE__, `__LINE__);
            end
            "quiet": begin
                uvm_top.set_report_id_action("SILENT", UVM_COUNT);
                uvm_report_error("SILENT", "not printed", UVM_NONE, `__FILE__, `__LINE__);
            end
            "public": uvm_report_error("MISMATCH", "reference disagrees", UVM_NONE, `__FILE__, `__LINE__);
            "native": $error("native error before summary");
        endcase
        if (scenario != "missing") server.summarize();
        if (scenario == "late") uvm_report_error("LATE", "error after summary", UVM_NONE, `__FILE__, `__LINE__);
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@)
    Test-Run 'UVM runs from the requested library at compile and simulation' 'clean' 0 {
        param($r) $c=$r.initial
        $c.uvmReport.counts.UVM_ERROR -eq 0 -and $c.uvmReport.counts.UVM_FATAL -eq 0 -and
            $c.compile.arguments[$c.compile.arguments.IndexOf('-L') + 1] -ceq $UvmLibrary.Replace('\','/') -and
            $c.simulate.arguments[$c.simulate.arguments.IndexOf('-L') + 1] -ceq $UvmLibrary.Replace('\','/')
    }
    Test-Run 'Effective severity follows an actual UVM report override' 'demoted' 0 {
        param($r) $s=$r.initial.uvmReport
        $s.counts.UVM_WARNING -eq 1 -and $s.counts.UVM_ERROR -eq 0 -and -not $s.firstEvent
    }
    Test-Run 'An actual count-only UVM action prevents success' 'quiet' 1 {
        param($r) $s=$r.initial.uvmReport
        $s.firstNonzero.severity -eq 'UVM_ERROR' -and $s.firstNonzero.value -eq 1 -and -not $s.firstEvent -and -not $r.initial.firstError
    }
    Test-Run 'The UVM event reports the scoreboard location despite native simulator success' 'public' 1 {
        param($r) $c=$r.initial
        $c.exitCode -eq 0 -and $c.firstError.fromTestbench -and $c.firstError.id -ceq 'MISMATCH' -and
            $c.firstError.line -gt 0 -and $c.firstError.inputFile -ceq 'report_tb.sv' -and $c.uvmReport.counts.UVM_ERROR -eq 1
    }
    Test-Run 'A real post-summary error still fails' 'late' 1 {
        param($r) $c=$r.initial
        $c.uvmReport.counts.UVM_ERROR -eq 0 -and $c.firstError.id -ceq 'LATE'
    }
    $cfg.repairFiles = @('dut.sv')
    Test-Run 'Required missing summary stops repair before a model call' 'missing' 2 {
        param($r) $r.initial.status -eq "error" -and $r.initial.uvmReport.summaryCount -eq 0 -and $r.attempts.Count -eq 0
    } 'repair'
    Test-Run 'A native simulation error keeps its diagnostic' 'native' 1 {
        param($r) $r.initial.firstError.message -like '*native error before summary*' -and $r.initial.uvmReport.counts.UVM_ERROR -eq 0
    }
    $cfg.simulator.libraries = @('rtlcheckMissingUvmLibrary')
    Test-Run 'Missing UVM package stops before RTL repair' 'clean' 2 {
        param($r) $r.initial.status -eq 'error' -and $r.initial.stage -eq 'compile' -and $r.attempts.Count -eq 0 -and $r.error -like '*uvm_pkg*'
    } 'repair'
    $examples = Join-Path $kit 'examples/evaluation'
    Copy-Item -LiteralPath (Join-Path $examples 'popcount-uvm') -Destination (Join-Path $work 'popcount-uvm') -Recurse
    $manifest = Join-Path $work 'popcount-uvm.json'
    Copy-Item -LiteralPath (Join-Path $examples 'popcount-uvm.json') -Destination $manifest
    $projectFile = Join-Path $work 'popcount-uvm/rtlcheck.json'
    $project = Get-Content -LiteralPath $projectFile -Raw | ConvertFrom-Json -AsHashtable
    $project.regressions[0].simulator = @{engine='modelsim'; binDirectory=$ModelSimBin; libraries=@($UvmLibrary)}
    [IO.File]::WriteAllText($projectFile, (ConvertTo-Json $project -Depth 8))
    $evalArgs = @{Mode='testbench'; Manifest=$manifest; ReuseControls=$true; Parallelism=2; TimeoutSeconds=60; OutDir=(Join-Path $work 'eval'); Json=$true}
    $raw = & (Join-Path $kit 'rtl-evaluate.ps1') @evalArgs
    $code = $LASTEXITCODE
    $evaluation = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $evaluation.metrics.controlRuns -ne 1 -or $evaluation.cases.Count -ne 3) { throw 'Incomplete population-count exercise.' }
    foreach ($case in $evaluation.cases) {
        if ($case.detection.outcome -cne 'public_detected' -or $case.detection.regression -cne 'uvm-scoreboard' -or
            $case.observedFailure.assertion.file -cne 'mask_score_tb.sv' -or -not $case.observedFailure.assertion.timeText) {
            throw "Missing located scoreboard detection for $($case.id): $($case.detection | ConvertTo-Json -Compress)"
        }
    }
    $control = Get-Content -LiteralPath $evaluation.cases[0].control.reportPath -Raw | ConvertFrom-Json -AsHashtable
    if ($control.validation.passedCount -ne 1 -or -not (Select-String -LiteralPath $control.validation.cases[0].check.simulate.stdout -SimpleMatch 'MASKS_CHECKED 65536' -Quiet)) {
        throw 'Expected the independent exhaustive population check.'
    }
    $script:tests++
    Write-Host 'PASS Three population-count faults are attributed to their UVM scoreboard with all 65536 masks checked on the healthy design'
    Write-Host "All $script:tests UVM integration tests passed."
} finally {
    if (-not $EvidenceDir -and [IO.Path]::GetDirectoryName($work) -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/')) {
        [IO.Directory]::Delete($work,$true)
    }
}
