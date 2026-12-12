#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$fixture = Join-Path $kit 'examples/evaluation/spi-wire-rx'
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('spi-frames-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Run-SpiTrace([string]$Name, [int]$Mode, [int]$Bits=8, [switch]$LsbFirst, [scriptblock]$Edit, [switch]$ModelSim, [switch]$Compiled) {
    $copy = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $copy -Recurse
    $file = if ($Compiled) { 'icarus-frames-waveform.json' } else { 'rtlcheck.json' }
    $path = Join-Path $copy $file
    $config = Read-Data $path
    $config.parameters = [ordered]@{SPI_MODE=$Mode; WORD_BITS=$Bits; LSB_FIRST=[int]$LsbFirst.IsPresent}
    $config.validation.parameters = $config.parameters
    $spi = $config.waveformAcceptance.spi
    $spi.mode = $Mode
    $spi.wordBits = $Bits
    $spi.bitOrder = if ($LsbFirst) { 'lsb_first' } else { 'msb_first' }
    if ($Edit) { $null = & $Edit $config $copy }
    if ($ModelSim) { $config.simulator = @{engine='modelsim'; binDirectory=$ModelSimBin} }
    [IO.File]::WriteAllText($path,($config | ConvertTo-Json -Depth 18))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Name) -TimeoutSeconds 120 -Json
    $code = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or $run.validation.status -cne 'passed' -or
        ![IO.File]::ReadAllText($run.validation.simulate.stdout).Contains('SPI_MATRIX_PASS words=64')) {
        throw "$Name returned $code and $($run.status). $($run.error) $($run.initial.diagnostic) $($run.runDirectory)"
    }
    return $run
}
function Read-SpiCapture($Run,[string]$Scale) {
    $wave = $Run.waveformAcceptance
    $checksPerSample = if ($wave.sourceProgram) { 8 } else { 7 }
    if ($wave.status -cne 'ready' -or $wave.timescale -cne $Scale -or
        $wave.vcdValueChecks -ne $checksPerSample * $wave.sampleCount -or
        $wave.randomSeeds.status -cne 'not_used') {
        throw "Missing SPI capture. $($wave.diagnostic) $($Run.runDirectory)"
    }
    $ledger = Read-Data $wave.spiLedgerPath
    if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or $ledger.rtlSha256 -cne $wave.rtlSha256 -or
        $ledger.testInputSha256 -cne $wave.testInputSha256 -or $ledger.sampling -cne 'stable_before_edge') {
        throw 'SPI evidence does not belong to the accepted VCD and snapshot.'
    }
    foreach ($key in $ledger.counts.Keys) {
        if ($ledger.counts[$key] -ne $wave.spiCounts[$key]) { throw "SPI $key differs between report and ledger." }
    }
    return $ledger
}
function Assert-SpiCase($Run,[int]$Mode,[int]$Bits,[string]$Scale,[switch]$LsbFirst) {
    $ledger = Read-SpiCapture $Run $Scale
    $edge = if ($Mode -in 0,3) { 'posedge' } else { 'negedge' }
    $first = if ($Bits -eq 9) { '110010110' } else { '10010110' }
    $words = $ledger.words
    if ($ledger.settings.mode -ne $Mode -or $ledger.sampleEdge -cne $edge -or $ledger.settings.wordBits -ne $Bits -or
        $ledger.counts.frames -ne 7 -or $ledger.counts.words -ne 5 -or $ledger.counts.matched -ne 3 -or
        $ledger.counts.unknownBits -ne 4 -or $ledger.counts.ambiguousBits -ne 1 -or $ledger.counts.unavailable -ne 1 -or
        $ledger.counts.mismatched -ne 0 -or $ledger.counts.pendingWords -ne 0 -or $ledger.counts.publications -ne 5 -or
        $words[0].mosiBits -cne $first -or $words[0].publication.dataBits -cne $first -or
        $words[0].publication.tick -le $words[0].completeTick -or
        $words[0].misoBits -cne '01Z0X111'.PadLeft($Bits,'0') -or
        $words[1].mosiBits -cne '10X1Z010'.PadLeft($Bits,'0') -or
        $words[1].publication.status -cne 'matched') {
        throw "Incorrect SPI mode $Mode decoding or publication."
    }
    $expectedMasked = [Convert]::ToString(0xa5,2).PadLeft($Bits,'0').ToCharArray()
    $offset = if ($LsbFirst) { $Bits - 3 } else { 2 }
    $expectedMasked[$offset] = '?'
    if ($words[2].mosiBits -cne (-join $expectedMasked) -or $words[2].publication.status -cne 'unavailable' -or
        $words[2].bitSamples[2].mosiTransition.before -cne '0' -or $words[2].bitSamples[2].mosiTransition.after -cne '1' -or
        $words[3].state -cne 'unpaired' -or $words[3].reason -cne 'ambiguous_clock' -or
        $ledger.unpairedPublications.Count -ne 1 -or $ledger.unpairedPublications[0].dataBits -cne '01010011'.PadLeft($Bits,'0') -or
        $words[4].publication.status -cne 'matched') {
        throw 'SPI data ambiguity and unpaired publications must preserve the reset alignment.'
    }
    $frames = $ledger.frames
    if ($frames[0].wordCount -ne 2 -or $frames[1].endReason -cne 'deselected' -or $frames[1].trailingBits.Length -ne 3 -or
        $frames[2].endReason -cne 'reset' -or $frames[2].trailingBits.Length -ne ($Bits - 3) -or
        $frames[4].endReason -cne 'ambiguous_clock' -or $frames[6].status -cne 'complete' -or
        $frames[6].endTick -le $words[4].publication.tick) {
        throw 'Deselect, reset and late frame closure must be inferred from the pins.'
    }
    $named = @('spi_wire_tb.sclk','spi_wire_tb.mosi','spi_wire_tb.miso')
    $raw = Read-RtlWaveformAcceptanceVcd $Run.waveformAcceptance.vcdPath $named
    $checks = @(foreach ($word in $words) {
        foreach ($sample in $word.bitSamples) {
            $values = [ordered]@{}
            if ($sample.mosi -cne '?') { $values[$named[1]] = $sample.mosi }
            if ($sample.miso -cne '?') { $values[$named[2]] = $sample.miso }
            @{tick=$sample.tick;kind='SPI bit';values=$values;edge=@{signal=$named[0];edge=$edge}}
        }
    })
    if ((Confirm-RtlVcdRecords $Run.waveformAcceptance.vcdPath $raw $checks -TrackEdges) -ne 10 * $Bits - 1) {
        throw 'SPI bit positions do not agree with the recorded physical bus.'
    }
    return $ledger
}

foreach ($mode in 0,1,2,3) {
    $run = Run-SpiTrace "mode-$mode" $mode
    $null = Assert-SpiCase $run $mode 8 '1ps'
}
Write-Host 'PASS All four SPI modes reconstruct words and compare the assertion publications'
Write-Host 'PASS Preserves X/Z and distinguishes a same-tick data change from a stable serial bit'
Write-Host 'PASS Observes chip-select changes without clocks and fences uncertain framing until reset'

$lsb = Run-SpiTrace 'lsb-nine-bit' 3 9 -LsbFirst
$null = Assert-SpiCase $lsb 3 9 '1ps' -LsbFirst
Write-Host 'PASS Nine-bit LSB-first words retain the chronological physical edge list'

$clock = 'spi_wire_tb.sclk'
foreach ($mode in 0,1,2,3) {
    $run = Run-SpiTrace "compiled-mode-$mode" $mode -Compiled
    $ledger = Assert-SpiCase $run $mode 8 '1ps'
    $wave = $run.waveformAcceptance
    $drives = @(Read-Data $wave.driveEventsPath)
    $checks = @(Read-Data $wave.eventSamplesPath)
    if ($wave.observerSha256 -or $wave.sourceProgram.binding -cne 'icarus_compiled_assertion' -or
        $wave.sourceProgram.driveLocation -cne 'spi_wire_tb.sv:24' -or $wave.sourceProgram.assertionLocation -cne 'spi_wire_tb.sv:31' -or
        $drives.Count -ne 213 -or $checks.Count -ne 213 -or $wave.vcdDriveChecks -ne 213 -or $wave.vcdCompiledAssertionChecks -ne 213) {
        throw "Incomplete native SPI proof in mode $mode."
    }
    foreach ($word in $ledger.words | Where-Object { $_.publication }) {
        $drive = $word.publication.drive
        $source = $drives[$drive.sequence - 1]
        $check = $checks[$drive.sequence - 1]
        $level = if ($mode -in 0,3) { '1' } else { '0' }
        if ($drive.sequence -ne $word.driveSequence -or $drive.tick -ne $word.completeTick -or
            $source.sequence -ne $drive.sequence -or $source.values[$clock] -cne $level -or
            $check.drive.sequence -ne $drive.sequence -or $check.tick -ne $word.publication.tick -or
            $check.values.'spi_wire_tb.rx_word' -cne $word.publication.dataBits -or
            $check.expectedValues.'spi_wire_tb.rx_word' -cne $word.publication.dataBits) {
            throw "SPI mode $mode publication was paired to a different input drive."
        }
    }
}
Write-Host 'PASS All four native SPI modes pair 213 original drives and assertions with the physical word-closing drive'

$stableOnBothEdges = {
    param($config, [string]$project)
    $config.waveformAcceptance.spi.mode = 0
    $tb = Join-Path $project 'spi_wire_tb.sv'
    $text = [IO.File]::ReadAllText($tb).Replace('TRAILING ? ~data : setup_bit', 'TRAILING ? data : setup_bit').
        Replace('TRAILING ? ~data : data', 'data').Replace('TRAILING ? setup_bit : ~data', 'TRAILING ? setup_bit : data').
        Replace('TRAILING ? data : ~data', 'data')
    [IO.File]::WriteAllText($tb,$text)
}
$relaxed = Run-SpiTrace 'identical-bits-wrong-edge-ordered' 1 -Compiled -Edit {
    param($config, $project)
    & $stableOnBothEdges $config $project
    $config.waveformAcceptance.spi.publication.requireSameDrive = $false
}
$oldMatch = Read-SpiCapture $relaxed '1ps'
if ($oldMatch.words[0].completeTick -ne 320000 -or $oldMatch.words[0].mosiBits -cne '10010110' -or
    $oldMatch.words[0].publication.tick -ne 346000 -or $oldMatch.words[0].publication.status -cne 'matched') {
    throw 'The identical-edge data fixture must reproduce a misleading ordered association.'
}
$strict = (Run-SpiTrace 'identical-bits-wrong-edge-native' 1 -Compiled -Edit $stableOnBothEdges).waveformAcceptance
if ($strict.status -cne 'invalid_evidence' -or
    $strict.diagnostic -cne 'SPI word ending at tick 320000 has no later valid publication for original drive #32.' -or
    $strict.spiLedgerPath -or $strict.vcdPath -or $strict.gtkwPath -or $strict.stimulusPath -or
    ![IO.File]::Exists($strict.diagnosticVcdPath)) {
    throw "An equal value at the wrong edge must reject same-drive evidence. $($strict.diagnostic)"
}
Write-Host 'PASS Rejects the wrong mode when identical bits would allow a misleading ordered publication match'

$wrong = Run-SpiTrace 'wrong-phase' 1 -Edit { param($config) $config.waveformAcceptance.spi.mode = 0 }
$diagnostic = Read-SpiCapture $wrong '1ps'
if (!$diagnostic.counts.mismatched -or $diagnostic.words[0].publication.status -cne 'mismatched' -or
    $diagnostic.words[0].mosiBits -cne '01101001' -or $diagnostic.words[0].publication.dataBits -cne '10010110') {
    throw 'A wrong declared phase must diagnose disagreement without weakening the original assertions.'
}
Write-Host 'PASS Wrong phase is visible as a separate waveform comparison'

$decode = Run-SpiTrace 'decode-only' 0 -Edit { param($config) $config.waveformAcceptance.spi.Remove('publication') }
$decoded = Read-SpiCapture $decode '1ps'
if ($decoded.counts.words -ne 5 -or $decoded.counts.publications -ne 0 -or $decoded.words[0].state -cne 'decoded') {
    throw 'Decode-only configuration must publish physical words without inferring receiver output.'
}
$wrongWidth = (Run-SpiTrace 'width-mismatch' 0 -Edit { param($config) $config.waveformAcceptance.spi.wordBits=7 }).waveformAcceptance
if ($wrongWidth.status -cne 'invalid_evidence' -or $wrongWidth.diagnostic -cne 'SPI publication requires scalar valid and data matching wordBits.' -or
    $wrongWidth.spiLedgerPath -or $wrongWidth.vcdPath -or ![IO.File]::Exists($wrongWidth.diagnosticVcdPath)) {
    throw 'An incompatible publication width must retain diagnostic VCD without publishing an accepted ledger.'
}
Write-Host 'PASS Decodes without publication and rejects mismatched publication width'

$arguments = @('-Mode','testbench','-ReuseControls','-Manifest',(Join-Path $kit 'examples/evaluation/spi-wire-rx.json'),
    '-OutDir',(Join-Path $root 'matrix'),'-Json')
$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @arguments
$code = $LASTEXITCODE
$matrix = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.cases.Count -ne 2 -or
    ($matrix.cases.detection.outcome -join ',') -cne 'public_detected,public_detected' -or
    ($matrix.cases.observedFailure.assertion.simulationTime -join ',') -cne '326000,1006000') {
    throw "SPI calibration must detect both the wrong edge and retained partial bits. $($matrix.runDirectory)"
}
Write-Host 'PASS The exercise detects a wrong sample edge and partial data leaking across chip select'

if ($ModelSimBin) {
    $native = Run-SpiTrace 'modelsim-mode-one' 1 -ModelSim
    $null = Assert-SpiCase $native 1 8 '1fs'
    $native = Run-SpiTrace 'modelsim-lsb' 3 9 -LsbFirst -ModelSim
    $null = Assert-SpiCase $native 3 9 '1fs' -LsbFirst
    Write-Host 'PASS ModelSim reproduces the physical decoding and receiver samples at its native timebase'
}
Write-Host "Evidence $root"
