#requires -Version 7.2
param([string]$ModelSimBin, [string]$Yosys, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\')
$root = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { Join-Path $temp ('rtl-cic-'+[guid]::NewGuid().ToString('N')) }
if (Test-Path -LiteralPath $root) { throw "Evidence directory exists: $root" }
$null = [IO.Directory]::CreateDirectory($root)
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $root 'cic-decimator'
$config = Join-Path $fixture 'rtlcheck.json'
$manifest = Join-Path $root 'cic-decimator.json'
Copy-Item -LiteralPath (Join-Path $examples 'cic-decimator') -Destination $fixture -Recurse
Copy-Item -LiteralPath (Join-Path $examples 'cic-decimator.json') -Destination $manifest
function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Save-Data([string]$Path, $Data) { [IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Data -Depth 18)) }
function Run-Check([string]$Path) {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Path -OutDir (Join-Path $root 'runs') -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $r.status -cne 'passed') { throw "Design failed: $($r.error) $($r.initial.diagnostic)" }
    $r
}
function Run-Matrix {
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -ReuseControls -Parallelism 2 -TimeoutSeconds 90 -OutDir (Join-Path $root 'matrix') -Json
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $r.metrics.controlsPassed -ne 30 -or $r.metrics.controlRuns -ne 6 -or $r.metrics.modelCalls) { throw "Invalid FIR matrix: $($r.error)" }
    $r
}
try {
    $good = Run-Check $config
    $w = $good.waveformAcceptance
    $h = Read-Data $w.handshakeLedgerPath
    if ($w.status -cne 'ready' -or $w.sampleCount -ne 136 -or $w.vcdValueChecks -ne 591 -or $w.vcdEdgeChecks -ne 136 -or
        $h.samples.Count -ne 91 -or $h.vcdSha256 -cne (Get-FileHash -LiteralPath $w.vcdPath).Hash -or
        $h.randomSeeds.values.CIC_SEED -cne '19' -or $h.counts.input.transfers -ne 48 -or $h.counts.output.transfers -ne 16 -or
        $h.holds.input.held -ne 23 -or $h.holds.output.held -ne 29 -or $h.holds.output.violations -or
        $h.holds.output.pending -cne 'none' -or $h.holds.output.firstViolation) { throw 'Healthy CIC edge or hold counts differ.' }
    $history = @($good.validation.cases | ForEach-Object { [IO.File]::ReadAllText($_.check.simulate.stdout) })
    if ($good.validation.status -cne 'passed' -or $history.Count -ne 3 -or
        $history[0] -notmatch 'gain=1000 bits=18 accepted=2048 retired=409 dropped=1 partial=1' -or
        $history[1] -notmatch 'gain=1 bits=7 accepted=2048 retired=2048 dropped=1 partial=0' -or
        $history[2] -notmatch 'gain=441 bits=18 accepted=2048 retired=292 dropped=1 partial=1') { throw 'Missing signed history, comb delay or reset coverage.' }
    Write-Host 'PASS Checks 6144 accepted samples in three configurations against direct finite convolution and observes 52 stalled input/output edges'

    $signed = [Collections.Generic.HashSet[string]]::new([string[]]@('s','one','wide','unknown','mixed','unset'),[StringComparer]::Ordinal)
    $below = '1'+('0'*78)
    $bits = @{s='1011';one='1';wide=$below;unknown='10XZ';mixed='01?1';unset='????';u='1011'}
    $str = Format-RtlWaveformAcceptanceValues $bits @('s','one','wide','unknown','mixed','unset','u') $signed
    if ($str -cne 's=-5, one=-1, wide=-302231454903657293676544, unknown=10XZ, mixed=01?1, unset=未指定, u=11' -or
        (ConvertFrom-RtlSignedWaveBits ('0'+('1'*79))) -cne '604462909807314587353087' -or
        ($w.signedSignals -join ',') -cne 'audio_tb.in_sample,audio_tb.out_sample' -or
        !(Select-String -LiteralPath $w.stimulusPath -SimpleMatch 'in_sample=-128 | out_sample=-1152 | out_sample=-1152' -Quiet)) { throw 'Signed display changed the bit width or the four-state evidence.' }
    $badPath = Join-Path $fixture 'bad-format.json'
    foreach ($badList in @(@{list='audio_tb.in_sample'},@{list=@('audio_tb.in_sample','audio_tb.in_sample')},@{list=@('missing')})) {
        $copy=Read-Data $config; $copy.waveformAcceptance.signedSignals=$badList.list; Save-Data $badPath $copy
        $diagnosis=''
        try { $null=Read-RtlProject $badPath } catch { $diagnosis=$_.Exception.Message }
        if ($diagnosis -notmatch 'signedSignals|signed waveform signal') { throw "Invalid signed selection: $diagnosis" }
    }
    Write-Host 'PASS Displays signed samples at their native widths while preserving unknown, masked and unsigned values'

    $weak = Read-Data $config
    $weak.Remove('validation')
    $weak.regressions = @($weak.regressions | Where-Object id -eq 'paced')
    $weak.waveformAcceptance.regression = 'paced'
    $weakPath = Join-Path $fixture 'retirement-only.json'
    Save-Data $weakPath $weak
    $rtl = Join-Path $fixture 'cic_stream.sv'
    $original = [IO.File]::ReadAllText($rtl)
    [IO.File]::WriteAllText($rtl,$original.Replace('assign out_sample = stored_sample;','assign out_sample = out_ready ? stored_sample : ~stored_sample;'))
    $weakRun = Run-Check $weakPath
    $bad = $weakRun.waveformAcceptance
    $ledger = Read-Data $bad.handshakeLedgerPath
    $v = $bad.handshakeHolds.output.firstViolation
    $affected = @($ledger.samples | Where-Object { $_['holds'] -and $_.holds['output'] -and $_.holds.output.status -ceq 'violation' })
    if ($bad.status -cne 'ready' -or $bad.handshakeCounts.output.transfers -ne 16 -or $bad.handshakeCounts.input.transfers -ne 48 -or
        $affected.Count -ne 9 -or $ledger.holds.output.held -ne 20 -or $ledger.holds.input.violations -or
        $v.fromTick -ne 135000 -or $v.tick -ne 145000 -or $v.reason -cne 'payload_changed' -or
        $v.changes.'audio_tb.out_sample'.before -cne '010001111111' -or $v.changes.'audio_tb.out_sample'.after -cne '101110000000' -or
        $affected[0].pins.'audio_tb.out_ready' -cne '1' -or $affected[0].holds.output.tick -ne $v.tick -or
        !(Select-String -LiteralPath $bad.stimulusPath -SimpleMatch '135 ns 至 145 ns' -Quiet)) { throw 'The held beat changed on release but the current or previous pins were lost.' }
    Write-Host 'PASS Exposes nine observed pin violations in a retirement-only passing design and preserves the first pair of clock edges'

    $weak.waveformAcceptance.handshakes.channels.input.holdWhileStalled = $false
    $weak.waveformAcceptance.handshakes.channels.output.Remove('holdWhileStalled')
    Save-Data $weakPath $weak
    $off = (Run-Check $weakPath).waveformAcceptance
    $old = Read-Data $off.handshakeLedgerPath
    if ($off.Contains('handshakeHolds') -or $old.Contains('holds') -or @($old.samples | Where-Object { $_.Contains('holds') }).Count -or
        $old.counts.output.transfers -ne $ledger.counts.output.transfers) { throw 'A disabled holder changed the legacy handshake contract.' }
    [IO.File]::WriteAllText($rtl,$original)
    Write-Host 'PASS Preserves the prior report and ledger schema when monitoring is absent or explicitly disabled'

    $settings = Read-Data $config
    $channel = $settings.waveformAcceptance.handshakes.channels.output
    $edges = @{control=$settings.waveformAcceptance.locations.control.vcdSampleEdge}
    foreach ($invalid in @('true',0,$null)) {
        $channel.holdWhileStalled = $invalid
        $errorText = ''
        try { $null = Read-RtlHandshakeSettings $settings.waveformAcceptance.handshakes $edges $settings.waveformAcceptance.signals } catch { $errorText = $_.Exception.Message }
        if ($errorText -notmatch 'holdWhileStalled must be a Boolean') { throw "Accepted invalid hold flag or wrong diagnosis: $errorText" }
    }
    $channel.holdWhileStalled = $true
    $probe = Join-Path $fixture 'audio_observer.sv'
    $originalProbe = [IO.File]::ReadAllText($probe)
    $marker = '$display("RTL_WAVE_SAMPLE|%0d|%0d|%s|control'
    [IO.File]::WriteAllText($probe,$originalProbe.Replace($marker,'if (audio_tb.cycle!=7) '+$marker))
    $missing = (Run-Check $config).waveformAcceptance
    if ($missing.status -cne 'invalid_evidence' -or $missing.diagnostic -notmatch 'Missing handshake sample' -or
        $missing.handshakeHolds -or $missing.handshakeLedgerPath -or $missing.stimulusPath -or !(Test-Path -LiteralPath $missing.diagnosticVcdPath)) { throw 'Incomplete edge evidence was published.' }
    [IO.File]::WriteAllText($probe,$originalProbe)
    Write-Host 'PASS Rejects non-Boolean options and withholds hold evidence when a native clock edge lacks its original sample'

    # All pins are driven between the rising edges. Fields are reset, valid, ready, data and tag.
    $vectors = @('010 10XZ Z','01X 10XZ Z','000 0000 0','010 10XZ 1','011 10ZX X','010 0010 0','000 ZZZZ X',
                 '010 1111 0','100 0000 0','010 0110 0','X10 0110 0','011 0110 0','010 11ZZ 1','0Z1 11ZZ 1','010 1111 Z')
    $rawVcd = [Collections.Generic.List[string]]::new()
    foreach ($line in '$timescale 1ns $end','$scope module bus $end','$var wire 1 c clk $end','$var wire 1 r reset $end',
                     '$var wire 1 v valid $end','$var wire 1 a ready $end','$var wire 4 d data [3:0] $end','$var wire 1 t tag $end',
                     '$upscope $end','$enddefinitions $end') { $rawVcd.Add($line) }
    $sites = @(for ($i=0;$i -lt $vectors.Count;$i++) {
        $control,$bits,$tag = $vectors[$i].Split(' ')
        $tick=10*$i
        foreach ($line in "#$tick",'0c',"$($control[0])r","$($control[1])v","$($control[2])a","b$bits d","${tag}t","#$(5+$tick)",'1c') { $rawVcd.Add($line) }
        @{sampleTick=(5+$tick);site='pins';scene='test';location='bench.sv:1'}
    })
    $native = Join-Path $root 'hold-fixture.vcd'
    [IO.File]::WriteAllLines($native,$rawVcd)
    $pins = @('bus.clk','bus.reset','bus.valid','bus.ready','bus.data','bus.tag')
    $header = Read-RtlWaveformAcceptanceVcd $native $pins
    $edge = @{signal='bus.clk';edge='posedge'}
    $channels = [ordered]@{Keys=@{valid='bus.valid';ready='bus.ready';payload=@('bus.data','bus.tag');holdWhileStalled=$true};
                             Count=@{valid='bus.valid';ready='bus.ready';holdWhileStalled=$true}}
    $decl = @{location='pins';reset=@{signal='bus.reset';active=1};channels=$channels}
    $win = New-RtlHandshakeWindow $decl $edge @{samples=$sites} $header
    $rec = @($sites | ForEach-Object { @{tick=$_.sampleTick;kind='Sample';edge=$edge;values=@{}} })
    $null = Confirm-RtlVcdRecords $native $header $rec -TrackEdges -Window $win
    $s = $win.holds['Keys']
    $holds = @($win.rows | Where-Object { $_.Contains('holds') } | ForEach-Object { $_.holds['Keys'] })
    if ($s.stalledEdges -ne 7 -or $s.possibleStallEdges -ne 2 -or $s.held -ne 1 -or $s.violations -ne 2 -or $s.indeterminate -ne 4 -or
        $s.resetAborts -ne 1 -or $s.pending -cne 'stalled' -or $win.holds['Count'].violations -ne 1 -or
        ($holds.status -join ',') -cne 'held,indeterminate,violation,violation,reset_abort,indeterminate,indeterminate,indeterminate' -or
        $s.firstViolation.fromTick -ne 35 -or $s.firstViolation.tick -ne 45 -or $s.firstViolation.changes.'bus.data'.before -cne '10XZ' -or
        $s.firstViolation.changes.'bus.tag'.after -cne 'X' -or $holds[3].reason -cne 'valid_dropped' -or
        $holds[3].changes.psbase.Count -ne 1 -or $holds[3].changes.'bus.valid'.after -cne '0' -or $holds[-1].reason -cne 'unknown_valid') {
        throw "Wrong four-state, reset or capture-boundary decisions: $($s|ConvertTo-Json -Compress -Depth 6)"
    }
    Write-Host 'PASS Distinguishes literal four-state payload changes, withdrawn VALID, uncertain controls, reset cancellation and a stall left open at the window end'

    $matrix = Run-Matrix
    $profiles = @('impulse,signed,gaps,holds','signed,gaps,holds','gaps,holds','holds','')
    for ($i=0;$i -lt $profiles.Count;$i++) {
        $outcomes = $matrix.profileComparison.rows[$i].outcomes
        $public = @($outcomes.psbase.Keys | Where-Object { $outcomes[$_] -ceq 'public_detected' })
        if ($outcomes.zeros -cne 'survived' -or $outcomes.history -cne 'validation_only' -or ($public -join ',') -cne $profiles[$i]) { throw "Wrong profile row $i." }
    }
    Write-Host 'PASS Separates five decimation defects across thirty public and held-out mutation/profile combinations'
    if ($ModelSimBin) {
        $settings.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
        Save-Data $config $settings
        $ms = Run-Matrix
        for ($i=0;$i -lt $matrix.cases.Count;$i++) {
            $a=$matrix.cases[$i];$b=$ms.cases[$i]
            if ($a.id -cne $b.id -or $a.detection.outcome -cne $b.detection.outcome -or $a.faultRtlSha256 -cne $b.faultRtlSha256 -or
                $a.observedFailure.message -cne $b.observedFailure.message -or (Read-Data $b.fault.reportPath).initial.engine -cne 'modelsim') { throw "ModelSim disagreed for $($a.id)." }
        }
        Write-Host 'PASS Reproduces every mutation classification and first failing assertion in native ModelSim'
    }
    if (!$Yosys) { try { $Yosys = Find-RtlYosys '' } catch { Write-Host 'SKIP CIC bounded FIR checks require Yosys' } }
    if ($Yosys) {
        $formalPath=Join-Path $fixture 'formal.json'
        $cfg=Read-Data $formalPath
        $cfg.formal.executable=$Yosys
        Save-Data $formalPath $cfg
        $formalRun=Run-Check $formalPath
        $proof=$formalRun.initial.formal
        if ($proof.reachedCount -ne 4 -or $proof.reachedCoverCount -ne 2 -or $proof.depth -ne 7) { throw 'Incomplete FIR proof or missing cover.' }
        $negative=$proof.covers|Where-Object id -eq 'retire_negative'
        $steps=Read-Data $negative.stepsPath
        if ($steps[-1].outputs.out_valid -cne '1' -or $steps[-1].inputs.out_ready -cne '1' -or $steps[-1].outputs.out_sample[0] -ne '1' -or
            $steps[-2].inputs.out_ready -cne '0' -or $steps[-2].outputs.out_sample -cne $steps[-1].outputs.out_sample) { throw 'Cover did not hold and release a negative output.' }
        [IO.File]::WriteAllText($rtl,$original.Replace('assign integrated[0] = $signed(in_sample);','assign integrated[0] = $unsigned(in_sample);'))
        $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $formalPath -OutDir (Join-Path $root 'runs') -TimeoutSeconds 90 -Json
        $exitCode=$LASTEXITCODE
        $counterexample=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
        $broken=$counterexample.initial.formal
        if ($exitCode -ne 1 -or $counterexample.initial.stage -cne 'formal' -or $broken.reason -cne 'assertion_failed' -or
            'signed_fir' -cnotin @($broken.violations.id) -or !(Test-Path -LiteralPath $broken.stepsPath)) { throw 'Wrong formal diagnosis for unsigned input.' }
        [IO.File]::WriteAllText($rtl,$original)
        Write-Host 'PASS Proves four rate-two properties for seven steps, witnesses a stalled negative retirement and refutes a zero-extension mutant'
    }
    if ($EvidenceDir) {
        Save-Data (Join-Path $root 'results.json') ([ordered]@{healthy=(Join-Path $good.runDirectory 'summary.json');weak=(Join-Path $weakRun.runDirectory 'summary.json');
            weakLedger=$bad.handshakeLedgerPath;fourState=$s;matrix=$matrix.profileComparison})
    }
} finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root) -ceq $temp -and (Split-Path -Leaf $root) -cmatch '^rtl-cic-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
