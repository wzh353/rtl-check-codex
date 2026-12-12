#requires -Version 7.2
param([string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('ahb-phases-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$examples = Join-Path $kit 'examples/evaluation'
$projectDirectory = Join-Path $root 'ahb-phases'
Copy-Item -LiteralPath (Join-Path $examples 'ahb-phases') -Destination $projectDirectory -Recurse
$manifest = Join-Path $root 'ahb-phases.json'
[IO.File]::Copy((Join-Path $examples 'ahb-phases.json'),$manifest)
$config = Join-Path $projectDirectory 'rtlcheck.json'
$source = Join-Path $projectDirectory 'ahb_lite_bank.sv'

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Assert-Inputs($Hashes) {
    foreach ($file in $Hashes) {
        if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash) { throw "An input changed at $($file.Path)." }
    }
}
function Check-Bank([string]$Name, [int]$ExpectedExit) {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $result = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "Unexpected $Name exit $code. $($result.error)" }
    $result
}

$original = Get-FileHash -LiteralPath (@((Get-ChildItem -LiteralPath $projectDirectory -File).FullName) + $manifest)
$healthy = Check-Bank 'healthy' 0
$wave = $healthy.waveformAcceptance
$independent = $healthy.validation.cases[0].check.simulate.stdout
if ($healthy.status -cne 'passed' -or $healthy.validation.status -cne 'passed' -or $wave.status -cne 'ready' -or
    $wave.timescale -cne '1ps' -or $wave.handshakeCounts.address.transfers -ne 4 -or $wave.handshakeCounts.write.transfers -ne 2 -or
    $wave.handshakeHolds.address.held -ne 4 -or $wave.handshakeHolds.address.violations -ne 0 -or
    -not (Select-String -LiteralPath $independent -Pattern '^AHB_HISTORY accepted=13 commits=5 reads=8 local_waits=14 upstream_waits=2 turnover=11$' -Quiet)) {
    throw "The AHB bus history and published waveform must both pass. $root"
}
$ledger = Read-Data $wave.handshakeLedgerPath
$addresses = @($ledger.samples | Where-Object {$_.channels.address -ceq 'transfer'})
$writes = @($ledger.samples | Where-Object {$_.channels.write -ceq 'transfer'})
$writeWords = $writes.ForEach({ '{0:x8}' -f [Convert]::ToUInt32($_.pins['ahb_phases_tb.HWDATA'],2) })
$rowsByDrive = [IO.File]::ReadAllLines($wave.stimulusPath)
if (-not ($rowsByDrive -cmatch '^\| wait for slow write 1 \| 20 ns \| 25 ns \| [^|]+, HREADY=0 \| HREADYOUT=0, write_commit=0,') -or
    -not ($rowsByDrive -cmatch '^\| complete slow write and accept B \| 40 ns \| 45 ns \| [^|]+, HREADY=1 \| HREADYOUT=1, write_commit=1,')) {
    throw "The table must show the DUT's global HREADY pin on the wait and completion drives. $root"
}
$readWords = @(foreach ($ns in 85,95) {
    $trace = Read-RtlVcdTrace $wave.vcdPath @('ahb_phases_tb.HCLK','ahb_phases_tb.HRDATA') 6 $ns 'ns'
    $bits = $trace.valuesBeforeFailure['ahb_phases_tb.HRDATA']
    if ($bits -cnotmatch '^[01]{32}$') { throw "The recorded read at $ns ns has no known pre-edge data. $root" }
    '{0:x8}' -f [Convert]::ToUInt32($bits,2)
})
if (($addresses.tick -join ',') -cne '15000,45000,55000,85000' -or ($writes.tick -join ',') -cne '45000,55000' -or
    ($addresses.ForEach({$_.pins['ahb_phases_tb.HADDR']}) -join ',') -cne '1000,0100,1000,0100' -or
    ($writeWords -join ',') -cne '1203a803,3405b405' -or ($readWords -join ',') -cne '1203a803,3405b405' -or
    $ledger.samples[5].pins['ahb_phases_tb.HWDATA'] -cne ('X' * 32) -or
    $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash) {
    throw "Accepted addresses, write commits and read data must come from the same VCD. $root"
}
Write-Host 'PASS Captures a completing data phase alongside a different next address across local waits'

$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -ReuseControls -Parallelism 3 -OutDir (Join-Path $root 'matrix') -Json
$code = $LASTEXITCODE
$matrix = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
$rows = $matrix.profileComparison.rows
$expected = [ordered]@{
    'stores-at-next-address' = 'survived,public_detected,survived,public_detected,validation_only'
    'samples-address-phase-data' = 'survived,survived,public_detected,public_detected,validation_only'
    'commits-during-wait' = 'survived,survived,survived,public_detected,validation_only'
    'takes-address-with-global-wait' = 'survived,survived,survived,survived,validation_only'
}
if ($code -ne 0 -or $matrix.profileComparison.cellCount -ne 20 -or $matrix.metrics.controlRuns -ne 5 -or
    $matrix.metrics.controlsPassed -ne 20 -or $matrix.metrics.modelCalls -ne 0 -or $rows.Count -ne 4) {
    throw "The AHB fault matrix did not exercise all 20 cells. $root"
}
foreach ($row in $rows) {
    if (($row.outcomes.psbase.Values -join ',') -cne $expected[$row.mutationId]) { throw "Wrong detection for $($row.mutationId). $root" }
}
foreach ($cell in $matrix.cases) {
    $detection = $cell.detection
    if ($detection.outcome -ceq 'survived') {
        if ($detection.Contains('assertion')) { throw "A surviving mutation has an assertion in $($cell.id)." }
        continue
    }
    $rawFault = Read-Data $cell.fault.reportPath
    $actual = if ($detection.outcome -ceq 'validation_only') { $rawFault.validation.cases[0].check.firstError }
        else { $rawFault.initial.regressions[-1].check.firstError }
    $assertion = $detection.assertion
    if (-not $assertion -or -not $actual.fromTestbench -or $detection.file -cne $assertion.file -or
        $detection.line -ne $assertion.line -or $assertion.file -cne $actual.inputFile -or $assertion.line -ne $actual.line -or
        $assertion.scope -cne $actual.scope -or $assertion.simulationTime -ne $actual.simulationTime -or
        $assertion.simulationTimescale -cne '1ps' -or $assertion.simulationTimeUnit -cne 'ps') {
        throw "The matrix assertion did not come from the selected native check in $($cell.id)."
    }
}
$private = $matrix.cases | Where-Object id -CEQ 'independent.takes-address-with-global-wait'
$public = $matrix.cases | Where-Object id -CEQ 'overlap.stores-at-next-address'
if ($private.detection.assertion.simulationTime -ne 25000 -or $private.detection.validation -cne 'bus-history' -or
    $public.detection.assertion.simulationTime -ne 55000 -or $public.detection.regression -cne 'overlapped-addresses') {
    throw 'The public and independent assertions must retain their separate native times.'
}
Assert-Inputs $original
Write-Host 'PASS Attributes each detected mutation to the exact native assertion and keeps passing profiles free of failure evidence'

$text = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -CaseId 'takes-address-with-global-wait' `
    -ReuseControls -Parallelism 3 -OutDir (Join-Path $root 'text-report')
if ($LASTEXITCODE -ne 0 -or ($text -join "`n") -cnotmatch 'independent\.takes-address-with-global-wait\s+validation_only\s+bus-history\s+ahb_history_tb\.sv:62\s+25000 ps') {
    throw 'The terminal result must show the independent case, location and simulator time.'
}
Write-Host 'PASS Shows the independent case and native assertion time in the CLI result'

$good = 'assign write_commit = HRESETn && active && data_write && HREADY;'
$bad = 'assign write_commit = HRESETn && active && data_write;'
$rtl = [IO.File]::ReadAllText($source)
if (-not $rtl.Contains($good)) { throw 'The public fault no longer matches its RTL.' }
[IO.File]::WriteAllText($source,$rtl.Replace($good,$bad))
$fault = Check-Bank 'public-fault' 1
if ($fault.initial.failedRegression -cne 'wait-and-turnover' -or $fault.initial.firstError.simulationTime -ne 25000) {
    throw 'The controlled candidate must start from the early-write failure.'
}

$compiler = Find-RtlExecutable 'iverilog'
$simulator = Find-RtlExecutable 'vvp'
$project = Read-RtlProject $config
$summary = @{status='failed';initial=$fault.initial;inputSha256=$fault.inputSha256;runDirectory=(Join-Path $root 'repair');
    attempts=[Collections.Generic.List[object]]::new();applied=$false;validation=$null;stopReason=$null}
$null = [IO.Directory]::CreateDirectory($summary.runDirectory)
$protected = Get-FileHash -LiteralPath @((Get-ChildItem -LiteralPath $projectDirectory -File).FullName)
$nativeInvoker = (Get-Item -LiteralPath 'Function:Invoke-RtlProcess').ScriptBlock
$nativeFinder = (Get-Item -LiteralPath 'Function:Find-RtlExecutable').ScriptBlock
function Find-RtlExecutable([string]$Name) {
    if ($Name -ceq 'codex') { return 'ahb-fixture' }
    return & $nativeFinder $Name
}
function Invoke-RtlProcess([string]$Executable, [string[]]$Arguments, [string]$WorkingDirectory,
                          [string]$LogPrefix, [int]$TimeoutSeconds, [string]$InputText = '',
                          [System.Collections.IDictionary]$Environment) {
    if ($Executable -cne 'ahb-fixture') { return & $nativeInvoker @PSBoundParameters }
    if ($InputText -cmatch 'ahb_history_tb\.sv|AHB_HISTORY') { throw 'Repair received the independent validator.' }
    $candidate = @{explanation='Scripted public fix that mishandles global HREADY';edits=@(
        @{path='ahb_lite_bank.sv';before=$bad;after=$good},
        @{path='ahb_lite_bank.sv';before='if (HREADY) begin';after='if (HREADYOUT) begin'}
    )}
    $proposal = $Arguments[[array]::IndexOf($Arguments,'--output-last-message')+1]
    [IO.File]::WriteAllText($proposal,(ConvertTo-Json -InputObject $candidate -Depth 6))
    return @{timedOut=$false;exitCode=0;arguments=$Arguments}
}
function Write-RtlProgress([string]$Message,[string]$Stage) {}

Invoke-RtlRepair $project $summary (Join-Path $fault.runDirectory 'baseline') @('ahb_lite_bank.sv') $compiler $simulator `
    (Join-Path $kit 'repair-response.schema.json') 25 15 1 '' -Apply
$attempt = $summary.attempts[0]
$hidden = $summary.validation.cases[0].check.firstError
if ($summary.status -cne 'unresolved' -or $summary.applied -or $attempt.status -cne 'validation_failed' -or
    $attempt.check.status -cne 'passed' -or $summary.validation.failedCase -cne 'bus-history' -or
    $hidden.message -cne 'unaccepted address took effect expected idle ready=1 actual ready=0 global=0' -or
    $hidden.simulationTime -ne 25000) {
    throw 'Public success must not write back an AHB candidate that ignores global HREADY.'
}
Assert-Inputs $protected
Write-Host 'PASS Blocks a public repair with a global-ready bug before writing back the candidate'

$report = [ordered]@{healthy=Join-Path $healthy.runDirectory 'summary.json';matrix=Join-Path $matrix.runDirectory 'summary.json';
    detects=@($rows|ForEach-Object{@{id=$_.mutationId;outcomes=$_.outcomes}});validator=$independent;table=$wave.stimulusPath;
    ledger=$wave.handshakeLedgerPath;vcd=$wave.vcdPath;gtkw=$wave.gtkwPath;openCommand=$wave.openCommand;
    blockedWriteback=$attempt.status;failedCase=$summary.validation.failedCase;privateAssertion=$private.detection.assertion;
    overlapAssertion=$public.detection.assertion;localInputsPreserved=$true}
[IO.File]::WriteAllText((Join-Path $root 'evidence.json'),(ConvertTo-Json -InputObject $report -Depth 12))
"Evidence in $root"
