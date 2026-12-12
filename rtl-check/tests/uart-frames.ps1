#requires -Version 7.2
param([string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$cli = Join-Path $kit 'rtl-check.ps1'
. (Join-Path $kit 'lib/Check.ps1')
$example = Join-Path $kit 'examples/evaluation/uart'
$base = if ($EvidenceDir) { [IO.Directory]::CreateDirectory($EvidenceDir).FullName } else { [IO.Path]::GetTempPath() }
$work = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-uart-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-TestJson([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Invoke-UartCheck([string]$Config, [string]$Name, [int]$Expected) {
    $output = & pwsh -NoProfile -File $cli check -Config $Config -OutDir (Join-Path $work $Name) -Json
    $exit = $LASTEXITCODE
    $report = ($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($exit -ne $Expected) { throw "Unexpected UART result for $Name. $($report.error) $($report.runDirectory)" }
    return $report
}

try {
    $project = Join-Path $work 'project'
    Copy-Item -LiteralPath $example -Destination $project -Recurse
    $hashes = @(Get-ChildItem -LiteralPath $project -File | Get-FileHash)
    $config = Join-Path $project 'frame-acceptance.json'
    $report = Invoke-UartCheck $config 'normal' 0
    $wave = $report.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.case -cne 'frames' -or $wave.sampleCount -ne 4 -or $wave.vcdValueChecks -ne 20) {
        throw "UART capture is incomplete. $($wave.diagnostic)"
    }
    $ledger = Read-TestJson $wave.uartLedgerPath
    $view = [IO.File]::ReadAllText($wave.gtkwPath)
    if ($ledger.case -cne 'frames' -or $ledger.format -cne '8N1' -or $ledger.bitPeriodTicks -ne 80000 -or
        $ledger.rtlSha256 -cne $wave.rtlSha256 -or $ledger.testInputSha256 -cne $wave.testInputSha256 -or
        $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or
        !$view.Contains('[dumpfile] "' + $wave.vcdPath.Replace('\','/') + '"') -or !$view.Contains('uart_frame_tb.serial_rx')) {
        throw 'UART artifacts must bind to the same replay and selected RX wire.'
    }
    'PASS UART artifacts bind to accepted replay, signal view and input digests'

    $frames = $ledger.frames
    if ($frames.Count -ne 7 -or ($frames.status -join ',') -cne 'false_start,framing_error,valid,valid,interrupted,indeterminate,truncated' -or
        $frames[0].startTick -ne 30000 -or $frames[0].decisionTick -ne 70000 -or
        $frames[1].decisionTick -ne 1600000 -or $frames[1].publication.tick -ne 1606000 -or
        $frames[1].publication.frameError -cne '1' -or $frames[1].publication.valid -cne '0' -or
        $frames[1].publication.status -cne 'matched') { throw 'UART pulse rejection or low-stop evidence differs.' }
    'PASS distinguishes short start pulse, low stop and prolonged low recovery'

    if ($frames[2].wireBits -cne '01101001' -or $frames[2].dataBits -cne '10010110' -or
        $frames[2].publication.tick -ne 3366000 -or $frames[3].dataBits -cne '00111101' -or
        $frames[3].publication.tick -ne 4166000 -or $frames[3].publication.source -cne 'uart_frame_tb.sv:23' -or
        $ledger.counts.matched -ne 3 -or $ledger.counts.mismatched -ne 0 -or $ledger.counts.missingPublications -ne 0) {
        throw 'UART bit order or actual testbench publication time differs.'
    }
    'PASS pairs adjacent LSB-first frames to original assertion times'

    if ($frames[4].decisionTick -ne 4440000 -or $frames[4].reason -cne 'reset' -or $frames[4].wireBits -cne '10' -or
        $frames[5].wireBits -cne '0110Z0X1' -or $frames[5].dataBits -cne '1X0Z0110' -or
        $frames[5].publication.dataBits -cne '1X0Z0110' -or $frames[5].publication.status -cne 'unavailable' -or
        $frames[6].decisionTick -ne 5500000 -or $frames[6].wireBits -cne '1') {
        throw 'UART reset, four-state or incomplete capture was lost.'
    }
    'PASS preserves X/Z samples, reset interruption and the final partial frame'

    $ambiguousVcd = Join-Path $work 'ambiguous.vcd'
    [IO.File]::WriteAllText($ambiguousVcd,@'
$timescale 1ns $end
$scope module dut $end
$var wire 1 ! rx $end
$upscope $end
$enddefinitions $end
#0
1!
#10
0!
#16
1!
#30
z!
#35
x!
#41
1!
#49
'@)
    $vcd = Read-RtlWaveformAcceptanceVcd $ambiguousVcd @('dut.rx')
    $settings = Read-RtlUartSettings @{rx='dut.rx';bitPeriodNs=4} @{} @('dut.rx')
    $window = New-RtlUartWindow $settings $vcd
    $null = Confirm-RtlVcdRecords $ambiguousVcd $vcd @() -TrackEdges -UartWindow $window
    Complete-RtlUartWindow $window @{samples=@()}
    $frame = $window.frames[0]
    $firstData = $frame.samples[1]
    if ($frame.wireBits -cne '?111ZXX1' -or $frame.status -cne 'indeterminate' -or
        $firstData.tick -ne 16 -or $firstData.before -cne '0' -or $firstData.settled -cne '1' -or
        $frame.samples[2].tick -ne 20 -or $frame.samples[2].value -cne '1') {
        throw 'UART center sampling must retain a settled value between timestamps and both values on an ambiguous tick.'
    }
    'PASS samples between VCD timestamps and preserves ambiguity at a simultaneous transition'

    $overlapConfig = Join-Path $project 'overlap.json'
    $overlap = Read-TestJson $config
    $overlap.waveformAcceptance.uart.publication.maxDelayNs = 2500
    [IO.File]::WriteAllText($overlapConfig, (ConvertTo-Json -InputObject $overlap -Depth 20))
    $wide = (Invoke-UartCheck $overlapConfig 'overlap' 0).waveformAcceptance
    $wideLedger = Read-TestJson $wide.uartLedgerPath
    if ($wide.status -cne 'ready' -or $wideLedger.counts.matched -ne 1 -or $wideLedger.counts.unavailable -ne 1 -or
        $wideLedger.counts.missingPublications -ne 2 -or $wideLedger.counts.unpairedPublications -ne 2 -or
        ($wideLedger.unpairedPublications.reason -join ',') -cne 'overlapping_frames,overlapping_frames' -or
        $wideLedger.frames[5].publication.tick -ne 5326000) { throw 'Window overlap or reset epoch separation is wrong.' }
    'PASS reports overlapping publication windows and pairs only within a reset epoch'

    $fst = Join-Path $work 'uart.fst'
    $roundTrip = Join-Path $work 'uart-roundtrip.vcd'
    & vcd2fst $wave.vcdPath $fst
    if ($LASTEXITCODE -ne 0) { throw 'GTKWave could not read the UART VCD.' }
    & fst2vcd -f $fst -o $roundTrip
    if ($LASTEXITCODE -ne 0) { throw 'GTKWave could not reread the UART FST.' }
    $capture = Read-RtlWaveformAcceptanceVcd $roundTrip $wave.signals
    $opts = (Read-RtlProject $config).WaveformAcceptance
    $trace = Read-RtlWaveformAcceptanceLog $wave.samplingLogPath $capture $opts.locations 'icarus'
    $uart = New-RtlUartWindow $opts.uart $capture
    $observation = Confirm-RtlWaveformAcceptanceVcd $roundTrip $capture $trace $opts.sampleEdges $capture.variables @() -UartWindow $uart
    Complete-RtlUartWindow $uart $trace
    if ($observation.values -ne 20 -or ($uart.frames.status -join ',') -cne ($frames.status -join ',') -or
        ($uart.frames.wireBits -join ',') -cne ($frames.wireBits -join ',') -or
        ($uart.frames.publication.tick -join ',') -cne ($frames.publication.tick -join ',')) {
        throw 'GTKWave readback changed UART values or assertion timestamps.'
    }
    'PASS GTKWave VCD to FST readback preserves frames and all 20 logged values'

    $mutant = Join-Path $work 'mutant'
    Copy-Item -LiteralPath $example -Destination $mutant -Recurse
    $rtl = Join-Path $mutant 'uart_rx.sv'
    [IO.File]::WriteAllText($rtl, [IO.File]::ReadAllText($rtl).Replace('                    state <= WAIT_IDLE;', '                    state <= IDLE;'))
    $legacy = Invoke-UartCheck (Join-Path $mutant 'rtlcheck.json') 'legacy-mutant' 0
    $failure = Invoke-UartCheck (Join-Path $mutant 'frame-acceptance.json') 'frames-mutant' 1
    if ($legacy.validation.status -cne 'passed' -or $failure.initial.failedRegression -cne 'frames' -or
        $failure.initial.firstError.simulationTime -ne 2376000 -or
        $failure.initial.firstError.simulationTimeUnit -cne 'ps' -or $failure.waveformAcceptance.status -ceq 'ready') {
        throw 'Extended low fault must be caught by the added check before acceptance export.'
    }
    'PASS catches repeated framing error at 2376 ns after the original project accepts the mutation'

    $validation = $report.validation.cases | Where-Object id -CEQ 'all-bytes'
    if ($report.validation.passedCount -ne 2 -or
        ![IO.File]::ReadAllText($validation.check.simulate.stdout).Contains('UART_VALIDATED frames=768 phases=3')) {
        throw 'Independent UART coverage is incomplete.'
    }
    foreach ($inputFile in $hashes) {
        if ((Get-FileHash -LiteralPath $inputFile.Path).Hash -cne $inputFile.Hash) { throw "Input changed: $($inputFile.Path)" }
    }
    'PASS preserves read-only inputs and independently checks all bytes at three phases'
    if ($EvidenceDir) { "Evidence $work" }
}
finally {
    if (!$EvidenceDir) {
        $resolved = Get-Item -LiteralPath $work
        if ($resolved.Parent.FullName -cne [IO.Path]::TrimEndingDirectorySeparator($base) -or
            ($resolved.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe UART test cleanup path: $work" }
        Remove-Item -LiteralPath $resolved.FullName -Recurse -Force
    }
}
