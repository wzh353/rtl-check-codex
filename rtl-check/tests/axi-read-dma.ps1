#requires -Version 7.2
param([string]$QuartusMap, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'axi-burst'
$config = Join-Path $fixture 'read-dma.json'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('read-dma-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Report([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }

function Invoke-DmaCheck([string]$Config, [string]$Name) {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Config -Json -TimeoutSeconds 120 `
        -OutDir (Join-Path $root $Name)
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $report.status -cne 'passed') {
        throw "$Name failed. $($report.error) $($report.initial.diagnostic) $($report.runDirectory)"
    }
    $report
}

$public = Invoke-DmaCheck $config 'portable'
$wave = $public.waveformAcceptance
if ($wave.status -cne 'ready' -or $wave.signals.Count -ne 26 -or $wave.displaySignals.Count -ne 16 -or
    $wave.vcdValueChecks -ne 676 -or $wave.sampleCount -ne 61 -or $wave.vcdEdgeChecks -ne 61 -or
    $wave.timescale -cne '1ps' -or $wave.randomSeeds.status -cne 'not_used') {
    throw "The DMA waveform did not certify the intended scope. $($wave.diagnostic)"
}
$view = @(Get-Content -LiteralPath $wave.gtkwPath | Select-Object -Skip 3 | ForEach-Object { $_ -replace '\[\d+:\d+\]$' })
$captured = Read-RtlWaveformAcceptanceVcd $wave.vcdPath $wave.signals
if (($view -join ',') -cne ($wave.displaySignals -join ',') -or
    $view -ccontains 'axi_read_dma_tb.rdata' -or -not $captured.variables.ContainsKey('axi_read_dma_tb.rdata') -or
    -not $captured.variables.ContainsKey('axi_read_dma_tb.status_resp')) {
    throw 'The GTKWave default view must preserve its explicit order without narrowing the captured signals.'
}
$checks = 1
Write-Host 'PASS Captures 26 real pins and uses the ordered 16-pin GTKWave view'

$ledger = Read-Report $wave.handshakeLedgerPath
if ($ledger.samples.Count -ne 38 -or $wave.handshakeCounts.request.transfers -ne 6 -or
    $wave.handshakeCounts.address.transfers -ne 5 -or $wave.handshakeCounts.response.transfers -ne 8 -or
    $wave.handshakeCounts.stream.transfers -ne 5 -or $wave.handshakeCounts.completion.transfers -ne 6 -or
    $wave.handshakeCounts.address.reset -ne 1 -or $wave.handshakeHolds.stream.held -ne 5 -or
    $wave.handshakeHolds.completion.held -ne 3 -or
    @($wave.handshakeHolds.Values | Where-Object { $_.violations -or $_.indeterminate }).Count) {
    throw 'The five-channel handshake ledger differs.'
}
foreach ($point in @(
    @{ns=45; pins=@{rlast='1'; rready='1'; rdata='11000011101100101010000111110000'; m_valid='0'}},
    @{ns=55; pins=@{araddr='00000000000000000001000000000000'; arlen='00000001'; m_valid='0'}},
    @{ns=75; pins=@{rlast='1'; rready='1'; m_last='0'; m_ready='0'; m_data='01010101110000111011001010100001'}},
    @{ns=115; pins=@{m_last='1'; m_ready='1'; m_data='10011001100010000111011101100110'; status_valid='0'}},
    @{ns=125; pins=@{status_valid='1'; status_ready='0'; status_code='00'; status_resp='00'}},
    @{ns=205; pins=@{status_valid='1'; status_code='01'; status_resp='10'}}
)) {
    $record = @($ledger.samples | Where-Object tick -EQ (1000 * $point.ns))
    if ($record.Count -ne 1) { throw "Expected exactly one edge at $($point.ns) ns." }
    $signals = @($point.pins.Keys | ForEach-Object { "axi_read_dma_tb.$_" })
    $value = Read-RtlVcdTrace $wave.vcdPath $signals 4 $point.ns 'ns'
    foreach ($pin in $point.pins.Keys) {
        $name = "axi_read_dma_tb.$pin"
        if ($record[0].pins[$name] -cne $point.pins[$pin] -or $value.valuesBeforeFailure[$name] -cne $point.pins[$pin]) {
            throw "The full VCD or ledger lost $pin at $($point.ns) ns."
        }
    }
}
$checks++
Write-Host 'PASS Verifies all five channel ledgers and the distinct RLAST, stream tail and completion edges'

$configDir = Join-Path $root 'config-input'
Copy-Item -LiteralPath $fixture -Destination $configDir -Recurse
$displayConfig = Join-Path $configDir 'read-dma.json'
$displayProject = Read-Report $displayConfig
$settings = $displayProject.waveformAcceptance
$settings.Remove('displaySignals')
[IO.File]::WriteAllText($displayConfig, ($displayProject | ConvertTo-Json -Depth 18))
$default = (Read-RtlProject $displayConfig).WaveformAcceptance
if (($default.displaySignals -join ',') -cne ($settings.signals -join ',')) {
    throw 'Without displaySignals, GTKWave should use the original capture order.'
}
foreach ($invalid in @(
    @{list=@(); expected='nonempty list'},
    @{list=@('axi_read_dma_tb.arlen','axi_read_dma_tb.arlen'); expected='Invalid or duplicate'},
    @{list=@('axi_read_dma_tb.not_captured'); expected='Invalid or duplicate'}
)) {
    $settings.displaySignals = $invalid.list
    [IO.File]::WriteAllText($displayConfig, ($displayProject | ConvertTo-Json -Depth 18))
    $rejected = $false
    try { $null = Read-RtlProject $displayConfig }
    catch { $rejected = $_.Exception.Message -match 'waveformAcceptance\.displaySignals' -and $_.Exception.Message.Contains($invalid.expected) }
    if (-not $rejected) { throw 'An invalid GTKWave display list was accepted.' }
}
$signals65 = @(1..65 | ForEach-Object { "axi_read_dma_tb.sig$_" })
$diagnosticRejected = $false
try { $null = Read-RtlWaveformSettings @{signals=@($signals65[0..16])} 'axi_read_dma_tb' }
catch { $diagnosticRejected = $_.Exception.Message -match 'one to sixteen' }
$acceptanceRejected = $false
try { $null = Read-RtlWaveformSettings @{signals=$signals65} 'axi_read_dma_tb' -Acceptance }
catch { $acceptanceRejected = $_.Exception.Message -match 'one to 64' }
if (-not $diagnosticRejected -or -not $acceptanceRejected) { throw 'Unexpected waveform signal limits.' }
$checks++
Write-Host 'PASS Validates display subsets and the separate diagnostic and capture limits'

if ($public.validation.status -cne 'passed' -or $public.validation.passedCount -ne 3) {
    throw 'Expected all three independent DMA scoreboards to pass.'
}
$expectedMarkers = @{
    'packed-and-throttled-32'='DMA_SCOREBOARD_PASS width=4 max=3 jobs=21 bytes=1785 ar=164 r=462 stream=454 r_stalls=510 max256=0'
    'packed-and-throttled-64'='DMA_SCOREBOARD_PASS width=8 max=5 jobs=21 bytes=1785 ar=61 r=240 stream=231 r_stalls=316 max256=0'
    'full-length-256'='DMA_SCOREBOARD_PASS width=4 max=256 jobs=21 bytes=1785 ar=28 r=462 stream=454 r_stalls=529 max256=1'
}
foreach ($case in $public.validation.cases) {
    if ([IO.File]::ReadAllLines($case.check.simulate.stdout) -cnotcontains $expectedMarkers[$case.id]) {
        throw "Unexpected scoreboard evidence for $($case.id)."
    }
}
$checks++
Write-Host 'PASS Independent scoreboards verify 5,355 transferred bytes, response throttling and the 256-beat length'

$raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -ReuseControls -Json `
    -Manifest (Join-Path $examples 'axi-read-dma.json') -OutDir (Join-Path $root 'matrix')
$code = $LASTEXITCODE
$matrix = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
if ($code -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 14) {
    throw "DMA fault matrix failed. $($matrix.error) $($matrix.runDirectory)"
}
foreach ($publicFault in ($matrix.cases | Where-Object profileId -CEQ 'public')) {
    $id = $publicFault.mutationId
    $other = $matrix.cases | Where-Object id -CEQ "independent.$id"
    if (-not ($publicFault.controlRtlMatched -and $other.controlRtlMatched -and
              $publicFault.faultRtlMatched -and $other.faultRtlMatched) -or $publicFault.faultRtlSha256 -cne $other.faultRtlSha256) {
        throw "The DUT snapshots differ across profiles for $id."
    }
    $expected = $publicFault.expectedFailure
    if ($expected.stage -ceq 'validation') {
        if ($publicFault.detection.outcome -cne 'survived' -or $other.detection.outcome -cne 'validation_only' -or
            $other.observedFailure.validation -cne $expected.validation -or
            -not $other.observedFailure.message.Contains($expected.messageContains)) {
            throw "The independent case must expose $id."
        }
    } elseif ($publicFault.detection.outcome -cne 'public_detected' -or $other.detection.outcome -cne 'public_detected' -or
        $publicFault.observedFailure.stage -cne 'simulate' -or -not $publicFault.observedFailure.message.Contains($expected.messageContains)) {
        throw "Wrong public assertion for $id."
    }
    $checks++
    Write-Host "PASS $id"
}

if ($QuartusMap) {
    $nativeDir = Join-Path $root 'quartus-input'
    Copy-Item -LiteralPath $fixture -Destination $nativeDir -Recurse
    $nativeConfig = Join-Path $nativeDir 'read-dma-quartus.json'
    $settings = Read-Report $nativeConfig
    $settings.synthesis.executable = (Resolve-Path -LiteralPath $QuartusMap).Path
    [IO.File]::WriteAllText($nativeConfig, ($settings | ConvertTo-Json -Depth 18))
    $native = Invoke-DmaCheck $nativeConfig 'quartus'
    if ($native.initial.synthesis.status -cne 'passed' -or $native.validation.passedCount -ne 3 -or
        $native.initial.netlist.status -cne 'passed' -or $native.initial.netlist.sourceStage -cne 'quartus_eda' -or
        -not (Select-String -LiteralPath $native.initial.netlist.check.simulate.stdout -Pattern 'DMA_DIRECT_PASS controls=38 status=7' -Quiet)) {
        throw "Quartus did not replay the directed DMA assertions. $($native.runDirectory)"
    }
    $checks++
    Write-Host 'PASS Quartus functional netlist passes the original read, stream and error scenarios'
}
Write-Host "All $checks AXI read DMA checks passed."
Write-Host "Evidence $root"
