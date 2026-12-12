#requires -Version 7.2
param()
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$work = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('rtl-uvm-' + [guid]::NewGuid().ToString('N')))).FullName
$script:tests = 0
function Test-Transcript([string]$Name, [string[]]$Stdout, [scriptblock]$Expect, [switch]$Required, [string[]]$Stderr = @()) {
    $proc = @{stdout = Join-Path $work 'out.log'; stderr = Join-Path $work 'err.log'; exitCode = 0}
    [IO.File]::WriteAllLines($proc.stdout, $Stdout)
    [IO.File]::WriteAllLines($proc.stderr, $Stderr)
    $report = New-RtlCheckReport 'modelsim'
    $report.simulate = $proc
    $report.status = 'passed'
    Add-RtlUvmReport $report $work -Required:$Required
    if (-not (& $Expect $report)) { throw "$Name failed: $(ConvertTo-Json $report -Depth 9 -Compress)" }
    $script:tests++
    Write-Host "PASS $Name"
}
$head = @('# --- UVM Report Summary ---', '# ** Report counts by severity')
$rows = @('# UVM_INFO : 5', '# UVM_WARNING : 1', '# UVM_ERROR : 0', '# UVM_FATAL : 0')
$event = '# UVM_ERROR ./tb with spaces.sv(17) @ 1000: uvm_test_top.score [COUNT] mismatch'
try {
    Test-Transcript 'Plain HDL with a pass marker' @('RTL_CHECK_PASS') {param($r) $r.status -eq 'passed' -and -not $r['uvmReport']}
    Test-Transcript 'Required report missing' @('RTL_CHECK_PASS') {param($r) $r.status -eq 'error' -and $r.uvmReport.summaryCount -eq 0} -Required
    Test-Transcript 'UVM warnings, catcher statistics and IDs do not count as errors' (@('# Number of demoted UVM_ERROR reports : 2', '# UVM_WARNING @ 1: uvm_test_top [MSG] text includes UVM_ERROR') + $head + $rows + @('# ** Report counts by id','# [UVM_FATAL] 9')) {param($r) $r.status -eq 'passed' -and $r.uvmReport.counts.UVM_WARNING -eq 1} -Required
    Test-Transcript 'The scoreboard event keeps source, ID and unitless simulator time' (@($event) + $head + ($rows -replace 'ERROR : 0','ERROR : 1') + @('# RTL_CHECK_PASS','# Errors: 0, Warnings: 0')) {param($r) $r.status -eq 'failed' -and $r.firstError.inputFile -ceq 'tb with spaces.sv' -and $r.firstError.line -eq 17 -and $r.firstError.logLine -eq 1 -and $r.firstError.id -ceq 'COUNT' -and $r.firstError.timeText -ceq '1000' -and $null -eq $r.firstError.simulationTime}
    Test-Transcript 'A count-only fatal keeps its log and no invented source' ($head + ($rows -replace 'FATAL : 0','FATAL : 2')) {param($r) $r.status -eq 'failed' -and $null -eq $r.firstError -and $r.uvmReport.firstNonzero.value -eq 2 -and $r.uvmReport.firstNonzero.logLine -eq 6}
    Test-Transcript 'An earlier nonzero summary survives a later zero summary' ($head + ($rows -replace 'ERROR : 0','ERROR : 3') + $head + $rows) {param($r) $r.status -eq 'failed' -and $r.uvmReport.summaryCount -eq 2 -and $r.uvmReport.counts.UVM_ERROR -eq 0 -and $r.uvmReport.firstNonzero.value -eq 3}
    Test-Transcript 'Late error after a clean summary with explicit time unit' ($head + $rows + @('UVM_FATAL @ 1.25 ns: reporter [LATE] late check')) {param($r) $r.status -eq 'failed' -and $r.firstError.id -ceq 'LATE' -and $r.firstError.simulationTime -eq 1.25 -and $r.firstError.simulationTimeUnit -ceq 'ns'}
    Test-Transcript 'Requirements cannot join partial reports across stdout and stderr' ($head + $rows[0..1]) {param($r) $r.status -eq 'error' -and $r.uvmReport.incompleteCount -eq 1} -Stderr $rows[2..3]
    Test-Transcript 'Duplicate severity rows invalidate the summary' ($head + $rows + $rows[2]) {param($r) $r.status -eq 'error' -and $r.uvmReport.incompleteCount -eq 1}
    Test-Transcript 'Count overflow does not crash or certify the run' ($head + ($rows -replace 'ERROR : 0','ERROR : 999999999999999999999999999999')) {param($r) $r.status -eq 'error'}
    Test-Transcript 'A source-free visible UVM error on stderr fails without a summary' @('RTL_CHECK_PASS') {param($r) $r.status -eq 'failed' -and $r.firstError.scope -ceq 'reporter' -and $r.firstError.id -ceq 'SCORE' -and -not $r.firstError.inputFile} -Stderr @('UVM_ERROR @ 0: reporter [SCORE] mismatch')
    Test-Transcript 'An ID section cannot supply a missing severity' ($head + $rows[0..2] + @('# ** Report counts by id', '# UVM_FATAL : 0')) {param($r) $r.status -eq 'error'}
    Test-Transcript 'Indexed UVM component names keep their report ID' @('# UVM_ERROR(UVM_NONE) /t.sv(9) @ 8: uvm_test_top.agents[2].score [MISMATCH] bad bit') {param($r) $r.status -eq 'failed' -and $r.firstError.scope -ceq 'uvm_test_top.agents[2].score' -and $r.firstError.id -ceq 'MISMATCH'}
    Test-Transcript 'A partially printed nonzero error still fails' ($head + @('# UVM_ERROR : 2')) {param($r) $r.status -eq 'failed' -and $r.uvmReport.incompleteCount -eq 1}
    foreach ($invalid in @(
        @{engine='modelsim';libraries='mtiUvm'},
        @{engine='modelsim';libraries=@('-work')},
        @{engine='modelsim';libraries=@('libA','libA')},
        @{engine='modelsim';libraries=@('./missing-compiled-lib')},
        @{engine='icarus';libraries=@('mtiUvm')}
    )) {
        $rejected = $false
        try { $null = Read-RtlSimulatorSettings $work @{simulator=$invalid} } catch { $rejected = $true }
        if (-not $rejected) { throw 'Expected invalid simulator.libraries to be rejected.' }
    }
    $script:tests++
    Write-Host 'PASS ModelSim library options reject wrong types, option flags, duplicates, missing directories and Icarus'
    foreach ($invalid in @('yes', $true)) {
        $rejected = $false
        try { $null = Read-RtlTestSuite $work @{top='dut'; requireUvmSummary=$invalid} @('dut.v') } catch { $rejected = $true }
        if (-not $rejected) { throw 'Expected invalid requireUvmSummary to be rejected.' }
    }
    $script:tests++
    Write-Host 'PASS UVM summary requirements enforce boolean and simulation-only inputs'
    [IO.File]::WriteAllText((Join-Path $work 'dut.sv'), 'module dut; endmodule')
    [IO.File]::WriteAllText((Join-Path $work 'tb.sv'), @'
module tb;
    initial begin
        $display("UVM_ERROR @ 1 ns: scoreboard [FIXTURE] replayed event");
        $display("RTL_CHECK_PASS");
        $finish;
    end
endmodule
'@)
    $cfg = Join-Path $work 'test.json'
    [IO.File]::WriteAllText($cfg, '{"top":"tb","sources":["dut.sv"],"testbenches":["tb.sv"]}')
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $cfg -OutDir (Join-Path $work 'runs') -Json
    $code = $LASTEXITCODE
    $replayed = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 1 -or $replayed.initial.engine -ne 'icarus' -or $replayed.initial.firstError.id -cne 'FIXTURE' -or
        $replayed.initial.firstError.simulationTimeUnit -cne 'ns') { throw 'Icarus failed to classify the replayed transcript.' }
    $script:tests++
    Write-Host 'PASS Icarus checks UVM-format events through the normal CLI entry point'
    Write-Host "All $script:tests UVM report tests passed."
} finally {
    if ([IO.Path]::GetDirectoryName($work) -eq [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($work) -match '^rtl-uvm-[a-f0-9]{32}$') { [IO.Directory]::Delete($work, $true) }
}
