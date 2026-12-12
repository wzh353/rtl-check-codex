#requires -Version 7.2
param([string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$fixture = Join-Path $kit 'examples/evaluation/i2c-bit'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('i2c-clock-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Capture([string]$Path) {
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
}

function Invoke-I2cCapture([string]$Name, [scriptblock]$Edit) {
    $project = Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $fixture -Destination $project -Recurse
    $config = Join-Path $project 'clock-stretch-waveform.json'
    $settings = Read-Capture $config
    if ($Edit) { $null = & $Edit $settings $project }
    [IO.File]::WriteAllText($config,($settings | ConvertTo-Json -Depth 18))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $result.status -cne 'passed' -or $result.validation.status -cne 'passed') {
        throw "The public I2C checks or independent reset check failed for $Name. $($result.error) $($result.runDirectory)"
    }
    return $result.waveformAcceptance
}

function Read-I2cLedger($Wave) {
    if ($Wave.status -cne 'ready') { throw "I2C replay failed. $($Wave.diagnostic)" }
    $ledger = Read-Capture $Wave.i2cLedgerPath
    if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $Wave.vcdPath).Hash -or
        $ledger.rtlSha256 -cne $Wave.rtlSha256 -or $ledger.testInputSha256 -cne $Wave.testInputSha256 -or
        $ledger.timescale -cne '1ps' -or $ledger.sampling -cne 'pre_edge') {
        throw 'The I2C ledger must be bound to its original snapshot and VCD.'
    }
    return $ledger
}

function Assert-RejectedCapture($Wave, [string]$Diagnostic) {
    if ($Wave.status -cne 'invalid_evidence' -or $Wave.diagnostic -cne $Diagnostic -or
        $Wave.i2cLedgerPath -or $Wave.stimulusPath -or $Wave.vcdPath -or $Wave.gtkwPath -or
        ![IO.File]::Exists($Wave.diagnosticVcdPath)) {
        throw "Expected diagnostic evidence only. Got $($Wave.status) $($Wave.diagnostic)."
    }
}

$stretch = Invoke-I2cCapture 'stretch'
$ledger = Read-I2cLedger $stretch
$bit = $ledger.bits[0]
if ($stretch.case -cne 'clock-stretch' -or $stretch.vcdValueChecks -ne 5 -or $ledger.counts.releases -ne 1 -or
    $ledger.counts.captured -ne 1 -or $ledger.counts.stretched -ne 1 -or $ledger.counts.incomplete -or
    $bit.releaseTick -ne 35000 -or $bit.highTick -ne 70000 -or $bit.waitTicks -ne 35000 -or
    ($bit.lowClockTicks -join ',') -cne '45000,55000,65000' -or $bit.peerAtRelease -cne '1' -or $bit.peerAtHigh -cne '0' -or
    $bit.captureTick -ne 75000 -or $bit.validUntilTick -ne 85000 -or $bit.wireSda -cne '0' -or $bit.sampledSda -cne '0' -or
    $bit.assertion.tick -ne 76000 -or $bit.assertion.driveTick -ne 20000 -or $bit.assertion.location -cne 'i2c_bit_tb.sv:59' -or
    $bit.assertion.expectedSda -cne '0' -or $bit.assertion.actualSda -cne '0' -or
    ![IO.File]::ReadAllText($stretch.stimulusPath).Contains('| 35 ns | 70 ns | 35 ns | 3 | 75 ns | 0 | 76 ns | 0 | 0 |')) {
    throw 'I2C clock stretch or the original assertion time differs.'
}
Write-Host 'PASS Measures 35 ns of resolved SCL wait and associates the 75 ns capture with the 76 ns original assertion'

$fourState = Invoke-I2cCapture 'four-state' { param($settings) $settings.waveformAcceptance.regression = 'four-state-lines' }
$ledger = Read-I2cLedger $fourState
if ($fourState.vcdValueChecks -ne 15 -or $ledger.counts.releases -ne 3 -or $ledger.counts.captured -ne 3 -or
    $ledger.counts.stretched -or $ledger.counts.unknownData -ne 2 -or
    ($ledger.bits.wireSda -join ',') -cne '1,Z,X' -or ($ledger.bits.assertion.expectedSda -join ',') -cne '1,Z,X' -or
    ($ledger.bits.assertion.actualSda -join ',') -cne '1,Z,X' -or ($ledger.bits.assertion.tick -join ',') -cne '46000,86000,126000') {
    throw 'I2C four-state values must come from the original capture and expected values.'
}
Write-Host 'PASS Preserves floating Z and conflicting X from the resolved pin through the original output check'

$driver = Invoke-I2cCapture 'explicit-z-release' {
    param($settings, $project)
    $rtl = Join-Path $project 'i2c_bit.sv'
    $source = [IO.File]::ReadAllText($rtl)
    [IO.File]::WriteAllText($rtl,$source.Replace("assign scl = state == WAIT_HIGH ? 1'bz : 1'b0;",
        "wire scl_driver = state == WAIT_HIGH ? 1'bz : 1'b0;`n    assign scl = scl_driver;"))
    $settings.waveformAcceptance.signals += 'i2c_bit_tb.dut.scl_driver'
    $settings.waveformAcceptance.i2c.release = @{signal='i2c_bit_tb.dut.scl_driver';value='Z'}
}
$ledger = Read-I2cLedger $driver
if ($ledger.bits[0].releaseTick -ne 35000 -or $ledger.bits[0].waitTicks -ne 35000 -or $ledger.bits[0].captureTick -ne 75000) {
    throw 'An explicit high-impedance SCL driver must identify the same release and sample.'
}
Write-Host 'PASS Accepts a named open-drain SCL driver reaching Z as the release selector'

Assert-RejectedCapture (Invoke-I2cCapture 'wrong-release' {
    param($settings)
    $settings.waveformAcceptance.i2c.release.value = '01'
}) 'I2C bit published at tick 75000 without a confirmed released SCL high at the sample clock.'
Assert-RejectedCapture (Invoke-I2cCapture 'wrong-sda' {
    param($settings)
    $settings.waveformAcceptance.regression = 'four-state-lines'
    $settings.waveformAcceptance.i2c.sda = 'i2c_bit_tb.tx_bit'
}) 'I2C publication at tick 46000 differs from the captured SDA or its valid pulse.'
Write-Host 'PASS Rejects mismatched release and data evidence despite passing public and independent assertions'
Write-Host "Evidence $root"
