#requires -Version 7.2
param([string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$fixture = Join-Path $kit 'examples/evaluation/uart'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('uart-receiver-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) {
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
}

function Invoke-UartCapture([string]$Name, [int]$ExpectedExit=0, [switch]$Late, [scriptblock]$Edit) {
    $project = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $project -Recurse
    $config = Join-Path $project 'receiver-sampling-waveform.json'
    $settings = Read-Data $config
    if ($Edit) { $null = & $Edit $settings }
    [IO.File]::WriteAllText($config,($settings | ConvertTo-Json -Depth 18))
    if ($Late) {
        $rtl = Join-Path $project 'uart_rx.sv'
        [IO.File]::WriteAllText($rtl,[IO.File]::ReadAllText($rtl).Replace("cycles_left <= 3'd3;","cycles_left <= 3'd4;"))
    }
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit -or $result.initial.status -cne 'passed' -or $result.initial.regressionsPassed -ne 2) {
        throw "$Name returned $code. $($result.error) $($result.runDirectory)"
    }
    return $result
}

function Read-ReceiverLedger($Run) {
    $wave = $Run.waveformAcceptance
    if ($Run.validation.status -cne 'passed' -or $wave.status -cne 'ready' -or $wave.vcdValueChecks -ne 20) {
        throw "Incomplete UART waveform. $($wave.diagnostic)"
    }
    $ledger = Read-Data $wave.uartLedgerPath
    if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or
        $ledger.rtlSha256 -cne $wave.rtlSha256 -or $ledger.testInputSha256 -cne $wave.testInputSha256 -or
        $ledger.receiverFrames.Count -ne 7 -or $ledger.counts.unpairedReceiverFrames -or $ledger.counts.receiverPhaseViolations) {
        throw 'UART receiver samples must belong to the accepted snapshot and observed UART frames.'
    }
    return $ledger
}

$healthy = Invoke-UartCapture 'healthy'
$ledger = Read-ReceiverLedger $healthy
$frame = $ledger.receiverFrames[1]
$publication = $ledger.frames[1].publication
$timing = $healthy.validation.cases | Where-Object id -CEQ 'receiver-timing'
if ($healthy.validation.passedCount -ne 3 -or $healthy.waveformAcceptance.uartCounts.receiverTimingViolations -ne 0 -or
    !(Select-String -LiteralPath $timing.check.simulate.stdout -Pattern '^UART_TIMING_PASS frames=4 phases=3' -Quiet) -or
    $frame.nominalFrame -ne 2 -or $frame.wireStartTick -ne 840000 -or $frame.detectTick -ne 845000 -or
    $frame.samples.Count -ne 10 -or $frame.samples[0].cycles -ne 4 -or $frame.samples[0].tick -ne 885000 -or
    ($frame.samples[1..9] | Where-Object cycles -NE 8) -or $frame.endTick -ne 1605000 -or
    $publication.tick -ne 1606000 -or $publication.receiverStopTick -ne 1605000 -or
    ![IO.File]::ReadAllText($healthy.waveformAcceptance.stimulusPath).Contains('| 840 ns | 845 ns | 885 ns | 4 / 4 | 1605 ns | 1606 ns |')) {
    throw 'The clock count, actual receiver sampling times or original publication differ.'
}
Write-Host 'PASS Checks the independent UART timing contract and preserves the distinct start, stop and original assertion times'

$unknown = $ledger.receiverFrames[5]
if (($ledger.receiverFrames.status -join ',') -cne 'false_start,complete,complete,complete,reset,complete,truncated' -or
    ($unknown.samples[1..8].rx -join '') -cne '0110Z0X1' -or $ledger.receiverFrames[4].endTick -ne 4440000 -or
    $ledger.receiverFrames[4].samples.Count -ne 3 -or $ledger.receiverFrames[6].endTick -ne 5500000) {
    throw 'The receiver trace lost false-start, reset, four-state or truncated-frame evidence.'
}
Write-Host 'PASS Retains real receiver samples around false starts, reset, X/Z payloads and incomplete frames'

$late = Invoke-UartCapture 'late-observed' -Late -Edit {
    param($settings)
    $settings.validation = @($settings.validation | Where-Object id -CNE 'receiver-timing')
}
$ledger = Read-ReceiverLedger $late
if ($ledger.counts.matched -ne 3 -or $ledger.counts.receiverTimingViolations -ne 7 -or
    $ledger.receiverFrames[1].samples[0].cycles -ne 5 -or $ledger.receiverFrames[1].samples[0].tick -ne 895000 -or
    $ledger.frames[1].publication.receiverStopTick -ne 1615000 -or $ledger.frames[1].publication.tick -ne 1616000) {
    throw 'The known late start should keep matching UART data while exposing its clock-cycle deviation.'
}
$rejected = Invoke-UartCapture 'late-independent' -Late -ExpectedExit 1
if ($rejected.validation.status -cne 'failed' -or $rejected.validation.failedCase -cne 'receiver-timing' -or
    $rejected.validation.cases[-1].check.firstError.simulationTime -ne 796000 -or
    $rejected.waveformAcceptance.status -cne 'not_run' -or $rejected.waveformAcceptance.uartLedgerPath) {
    throw 'Only the independent timing gate should stop the late receiver before waveform acceptance.'
}
Write-Host 'PASS Exposes a one-clock start delay that passes value checks and rejects it in independent validation'

$wrong = Invoke-UartCapture 'wrong-state-width' -Edit {
    param($settings)
    $settings.waveformAcceptance.uart.receiverSampling.state.start = '01'
}
$wave = $wrong.waveformAcceptance
if ($wrong.validation.status -cne 'passed' -or $wave.status -cne 'invalid_evidence' -or
    $wave.diagnostic -cne 'UART receiverSampling codes must match the VCD widths, with a scalar clock.' -or
    $wave.uartLedgerPath -or $wave.vcdPath -or ![IO.File]::Exists($wave.diagnosticVcdPath)) {
    throw 'An incompatible receiver selector must preserve diagnostic VCD without an accepted sampling ledger.'
}
Write-Host 'PASS Verifies receiver selector widths against the VCD before exporting evidence'
Write-Host "Evidence $root"
