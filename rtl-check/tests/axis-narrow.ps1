#requires -Version 7.2
param([string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('axis-narrow-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$examples = Join-Path $kit 'examples/evaluation'
$projectDirectory = Join-Path $root 'axis-narrow'
Copy-Item -LiteralPath (Join-Path $examples 'axis-narrow') -Destination $projectDirectory -Recurse
$manifest = Join-Path $root 'axis-narrow.json'
[IO.File]::Copy((Join-Path $examples 'axis-narrow.json'), $manifest)
$config = Join-Path $projectDirectory 'rtlcheck.json'
$source = Join-Path $projectDirectory 'axis_narrow.sv'

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Assert-Inputs($Hashes) {
    foreach ($file in $Hashes) {
        if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash) { throw "An input changed at $($file.Path)." }
    }
}
function Check-Design([string]$Name, [int]$ExpectedExit) {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $result = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "Unexpected $Name exit $code. $($result.error)" }
    $result
}

$inputs = Get-FileHash -LiteralPath (@((Get-ChildItem -LiteralPath $projectDirectory -File).FullName) + $manifest)
$control = Check-Design 'healthy' 0
$wave = $control.waveformAcceptance
$independent = $control.validation.cases[0].check.simulate.stdout
if ($control.status -cne 'passed' -or $control.validation.status -cne 'passed' -or $wave.status -cne 'ready' -or
    $wave.case -cne 'waveform' -or $wave.timescale -cne '1ps' -or $wave.handshakeCounts.output.transfers -ne 2 -or
    $wave.handshakeHolds.output.held -ne 2 -or $wave.handshakeHolds.output.violations -ne 0 -or
    -not (Select-String -LiteralPath $independent -Pattern '^PACKET_EVENTS inputs=42 bytes=40 ends=23 empty_ends=6 reset_tokens=3 stalled_edges=53$' -Quiet)) {
    throw "The healthy design must preserve byte and packet events through stalls and reset. $root"
}
$ledger = Read-Data $wave.handshakeLedgerPath
$offers = @($ledger.samples | Where-Object { $_.channels.input -ceq 'transfer' })
$accepted = @($ledger.samples | Where-Object { $_.channels.output -ceq 'transfer' })
if (($offers.tick -join ',') -cne '15000,55000' -or ($accepted.tick -join ',') -cne '45000,65000' -or
    ($offers.ForEach({$_.pins['axis_narrow_tb.s_data']}) -join ',') -cne 'ZZZZZZZZ00111110,01111100XXXXXXXX' -or
    ($accepted.ForEach({$_.pins['axis_narrow_tb.m_data']}) -join ',') -cne '00111110,01111100' -or
    ($accepted.ForEach({$_.pins['axis_narrow_tb.m_last']}) -join ',') -cne '1,1' -or
    ($ledger.samples[2].holds.output.status) -cne 'held' -or $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash) {
    throw "The observed AXI-Stream transfers and stalls differ from the same-run VCD. $root"
}
Write-Host 'PASS Checks packet events independently and records masked X/Z input bytes and held TLAST in the native waveform'

$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -ReuseControls -Parallelism 3 -OutDir (Join-Path $root 'matrix') -Json
$code = $LASTEXITCODE
$matrix = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
$rows = $matrix.profileComparison.rows
$expected = [ordered]@{
    'advance-on-stall' = 'survived,public_detected,survived,validation_only'
    'lose-low-byte-last' = 'survived,survived,public_detected,validation_only'
    'drop-empty-packet-end' = 'survived,survived,survived,validation_only'
}
if ($code -ne 0 -or $matrix.profileComparison.cellCount -ne 12 -or $matrix.metrics.controlRuns -ne 4 -or
    $matrix.metrics.controlsPassed -ne 12 -or $matrix.metrics.modelCalls -ne 0 -or $rows.Count -ne 3) {
    throw "The mutation matrix did not exercise all four testbench profiles. $root"
}
foreach ($row in $rows) {
    if (($row.outcomes.psbase.Values -join ',') -cne $expected[$row.mutationId]) { throw "Wrong detector for $($row.mutationId). $root" }
}
$empty = $matrix.cases | Where-Object id -CEQ 'independent-events.drop-empty-packet-end'
$hidden = (Read-Data $empty.fault.reportPath).validation.cases[0].check.firstError
if ($empty.detection.validation -cne 'packet-events' -or $hidden.inputFile -cne 'axis_packet_tb.sv' -or
    $hidden.message -cne 'packet event index=7 expected=100 actual=004' -or $hidden.simulationTimescale -cne '1ps') {
    throw "The next packet byte must expose the missing zero-byte packet end. $root"
}
Assert-Inputs $inputs
Write-Host 'PASS Measures the coverage of full-width, stall, masked-tail and independent tests over the same three RTL faults'

$goodLast = "assign m_last = frame_end && (pending != 2'b11);"
$badLast = "assign m_last = frame_end && (pending == 2'b10 || !m_keep);"
$goodSource = [IO.File]::ReadAllText($source)
if (-not $goodSource.Contains($goodLast)) { throw 'The public fault no longer matches the fixture RTL.' }
[IO.File]::WriteAllText($source, $goodSource.Replace($goodLast, $badLast))
$fault = Check-Design 'public-fault' 1
if ($fault.initial.failedRegression -cne 'masked-ends' -or $fault.initial.firstError.simulationTime -ne 25000 -or
    $fault.initial.firstError.simulationTimeUnit -cne 'ps') { throw "Wrong public failure at $($fault.runDirectory)." }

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
    if ($Name -ceq 'codex') { return 'axis-narrow-fixture' }
    return & $nativeFinder $Name
}
function Invoke-RtlProcess([string]$Executable, [string[]]$Arguments, [string]$WorkingDirectory,
                          [string]$LogPrefix, [int]$TimeoutSeconds, [string]$InputText = '',
                          [System.Collections.IDictionary]$Environment) {
    if ($Executable -cne 'axis-narrow-fixture') { return & $nativeInvoker @PSBoundParameters }
    if ($InputText -cmatch 'axis_packet_tb\.sv|PACKET_EVENTS') { throw 'Repair received the private validator.' }
    $proposal = @{explanation='Scripted public fix introducing a packet-boundary regression';edits=@(
        @{path='axis_narrow.sv';before=$badLast;after=$goodLast},
        @{path='axis_narrow.sv';before='frame_end <= s_last;';after='frame_end <= s_last && (|s_keep);'}
    )}
    $path = $Arguments[[array]::IndexOf($Arguments,'--output-last-message')+1]
    [IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $proposal -Depth 5))
    return @{timedOut=$false;exitCode=0;arguments=$Arguments}
}
function Write-RtlProgress([string]$Message,[string]$Stage) {}

Invoke-RtlRepair $project $summary (Join-Path $fault.runDirectory 'baseline') @('axis_narrow.sv') $compiler $simulator `
    (Join-Path $kit 'repair-response.schema.json') 20 15 1 '' -Apply
$rejected = $summary.attempts[0]
if ($summary.status -cne 'unresolved' -or $summary.applied -or $rejected.status -cne 'validation_failed' -or
    $rejected.check.status -cne 'passed' -or $summary.validation.failedCase -cne 'packet-events' -or
    $summary.validation.cases[0].check.firstError.message -cne $hidden.message) {
    throw "A candidate passing public checks must be rejected before writeback when it drops the empty tail. $root"
}
Assert-Inputs $protected
Write-Host 'PASS Rejects a public repair that introduces an empty-TLAST regression and protects the original RTL and tests'

$receipt = [ordered]@{control=Join-Path $control.runDirectory 'summary.json';matrix=Join-Path $matrix.runDirectory 'summary.json';
    ledger=$wave.handshakeLedgerPath;table=$wave.stimulusPath;gtkw=$wave.gtkwPath;vcd=$wave.vcdPath;correctSignatures=$rows;
    rawGateLog=$independent;privateFailure=$hidden;blockedWriteback=$rejected.status;allInputsUnchanged=$true}
[IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt -Depth 12))
"Evidence in $root"
