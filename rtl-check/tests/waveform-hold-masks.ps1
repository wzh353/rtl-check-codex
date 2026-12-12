#requires -Version 7.2
param([string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$parent=if ($EvidenceDir) {[IO.Path]::GetFullPath($EvidenceDir)} else {[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-hold-mask-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project=Join-Path $root 'fixture'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/axis-keep-hold') -Destination $project -Recurse
$base=Join-Path $project 'rtlcheck.json'
$data='hold_word_tb.out_data'
$keep='hold_word_tb.out_keep'
$last='hold_word_tb.out_last'
function Read-Data($Path) { [IO.File]::ReadAllText($Path)|ConvertFrom-Json -AsHashtable }

function Invoke-Case([string]$Name,$Config,[int]$Expected=0) {
    $path=Join-Path $project "$Name.json"
    [IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $Config -Depth 14))
    $raw=& ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Name) -Json
    $code=$LASTEXITCODE
    $report=($raw -join "`n")|ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) { throw "$Name expected exit $Expected, received $code. $($report.error) $($report.runDirectory)" }
    $report
}

try {
    $inputs='hold_word.sv','hold_word_tb.sv','hold_word_observer.sv'
    $digest=Get-RtlInputDigest $project $inputs
    foreach ($engine in @('icarus')+@(if ($ModelSimBin) {'modelsim'})) {
        $config=Read-Data $base
        if ($engine -ceq 'modelsim') { $config.simulator=@{engine=$engine;binDirectory=$ModelSimBin} }
        $runs=@{}
        $ledgers=@{}
        foreach ($mode in 0..10) {
            $config.parameters=@{MODE=$mode}
            $r=Invoke-Case "$engine-$mode" $config
            $wave=$r.waveformAcceptance
            if ($r.status -cne 'passed' -or $wave.status -cne 'ready' -or $wave.engine -cne $engine -or
                $wave.handshakeCounts.output.transfers -ne 1 -or $wave.sampleCount -ne 3 -or $wave.vcdEdgeChecks -ne 3 -or
                $wave.randomSeeds.status -cne 'not_used' -or !(Test-Path -LiteralPath $wave.gtkwPath)) {
                throw "$engine mode $mode lost the bound replay. $($r.runDirectory) $($wave.diagnostic)"
            }
            $ledger=Read-Data $wave.handshakeLedgerPath
            if ($ledger.settings.channels.output.payloadMasks[$data].mask -cne $keep -or
                $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash -or
                $ledger.rtlSha256 -cne $wave.rtlSha256 -or $ledger.testInputSha256 -cne $wave.testInputSha256) {
                throw "$engine mode $mode did not bind diagnostics to the original wave and inputs."
            }
            $runs[$mode]=$r
            $ledgers[$mode]=$ledger
        }
        if ((Get-RtlInputDigest $project $inputs) -cne $digest) { throw 'A test input changed during replay.' }

        $healthy=$ledgers[0]
        $event=$healthy.samples[1].holds.output
        $state=$event.maskStates[$data]
        $legacy=Read-Data $base
        $legacy.parameters=@{MODE=0}
        if ($engine -ceq 'modelsim') { $legacy.simulator=@{engine=$engine;binDirectory=$ModelSimBin} }
        [void]$legacy.waveformAcceptance.handshakes.channels.output.Remove('payloadMasks')
        $old=Invoke-Case "$engine-unqualified" $legacy
        if ($healthy.holds.output.held -ne 2 -or $healthy.holds.output.violations -ne 0 -or
            $healthy.holds.output.indeterminate -ne 0 -or $state.mask -cne $keep -or
            $state.before -cne '01' -or $state.after -cne '01' -or $state.comparedLanes -cne '01' -or
            $healthy.samples[1].pins[$data] -cne '10XZ001110100001' -or
            $old.waveformAcceptance.handshakeHolds.output.violations -ne 2 -or
            $old.waveformAcceptance.testInputSha256 -cne $runs[0].waveformAcceptance.testInputSha256) {
            throw "$engine failed to scope the same captured word to its selected byte."
        }
        Write-Host "PASS $engine qualifies the same original hold samples by TKEEP and preserves raw X/Z"

        $broken=$ledgers[1].holds.output.firstViolation
        $maskChange=$ledgers[2].holds.output.firstViolation
        $empty=$ledgers[6].holds.output.firstViolation
        if ($ledgers[1].holds.output.violations -ne 2 -or ($broken.changes[$data].lanes -join ',') -cne '0' -or
            $broken.changes[$data].before -cne '1101000110100001' -or $broken.changes[$data].after -cne '10XZ001110100000' -or
            !$maskChange.changes.Contains($keep) -or $maskChange.changes.Contains($data) -or
            $empty.maskStates[$data].comparedLanes -cne '00' -or !$empty.changes.Contains($last)) {
            throw "$engine failed to distinguish a selected data change, mask change, or empty-word TLAST change."
        }
        Write-Host "PASS $engine locates selected lanes and checks TKEEP and TLAST even on empty data"

        foreach ($pair in @(@{mode=3;reason='unknown_payload_mask'},@{mode=4;reason='unknown_masked_payload'})) {
            $item=$ledgers[$pair.mode]
            if ($item.holds.output.indeterminate -ne 2 -or $item.holds.output.violations -ne 0 -or
                $item.samples[1].holds.output.reason -cne $pair.reason -or $item.samples[2].holds.output.reason -cne $pair.reason) {
                throw "$engine gave a definite result for an unresolved mask or selected byte."
            }
        }
        if ($ledgers[3].samples[1].holds.output.maskStates[$data].after -cne 'Z1' -or
            $ledgers[9].holds.output.violations -ne 2 -or $ledgers[10].holds.output.violations -ne 2 -or
            !$ledgers[10].holds.output.firstViolation.changes.Contains($keep) -or
            $ledgers[8].holds.output.resetAborts -ne 1 -or $ledgers[8].holds.output.indeterminate -ne 0 -or
            $ledgers[8].samples[1].holds.output.status -cne 'reset_abort') {
            throw "$engine lost four-state qualifiers, known failures, or reset precedence."
        }
        Write-Host "PASS $engine distinguishes X/Z and still detects known changes, with reset taking precedence"

        $release=$ledgers[5].samples[2]
        $settled=$ledgers[7].samples[2]
        $wave=$runs[7].waveformAcceptance
        $from=ConvertTo-RtlVcdTick 15000 'ps' $wave.timescale
        $to=ConvertTo-RtlVcdTick 25000 'ps' $wave.timescale
        if ($release.channels.output -cne 'transfer' -or $release.holds.output.status -cne 'violation' -or
            $release.holds.output.fromTick -ne $from -or $release.holds.output.tick -ne $to -or
            $release.holds.output.changes[$data].lanes[0] -ne 0 -or
            $settled.channels.output -cne 'transfer' -or $settled.holds.output.status -cne 'held' -or
            $settled.pins[$data] -cne '1110001010100001' -or
            !(Select-String -LiteralPath $runs[5].waveformAcceptance.stimulusPath -Pattern '15 ns 至 25 ns.*字段 0' -Quiet)) {
            throw "$engine did not compare the READY edge before nonblocking updates."
        }
        $header=Read-RtlWaveformAcceptanceVcd $wave.vcdPath @($data)
        $record=@{tick=$to;kind='Capture';values=@{$data='0111100110101111'}}
        if ((Confirm-RtlVcdRecords $wave.vcdPath $header @($record)) -ne 1) { throw 'Missing settled update after the comparison edge.' }
        Write-Host "PASS $engine checks the READY recovery edge and distinguishes a later value in the same VCD tick"
    }

    foreach ($kind in 'disabled','mask-not-payload','self','control','recursive','noninteger') {
        $config=Read-Data $base
        $ch=$config.waveformAcceptance.handshakes.channels.output
        switch ($kind) {
            'disabled' {$ch.holdWhileStalled=$false}
            'mask-not-payload' {$ch.payload=@($last,$data)}
            'self' {$ch.payloadMasks[$data].mask=$data}
            'control' {$ch.payload+=@($ch.ready);$ch.payloadMasks[$data].mask=$ch.ready}
            'recursive' {$ch.payloadMasks[$keep]=@{mask=$last;bitsPerLane=2}}
            'noninteger' {$ch.payloadMasks[$data].bitsPerLane='8'}
        }
        if ((Invoke-Case "invalid-$kind" $config 2).error -cnotmatch 'payloadMasks') { throw "The mask configuration error was not precise for $kind." }
    }
    Write-Host 'PASS Rejects invalid payload mask bindings before simulation'

    $config=Read-Data $base
    $config.waveformAcceptance.handshakes.channels.output.payloadMasks[$data].bitsPerLane=4
    $r=Invoke-Case 'wrong-width' $config
    $wave=$r.waveformAcceptance
    if ($r.status -cne 'passed' -or $wave.status -cne 'invalid_evidence' -or $wave.diagnostic -cnotmatch 'payloadMasks.*width.*bitsPerLane' -or
        $wave.handshakeLedgerPath -or $wave.gtkwPath -or $wave.stimulusPath -or !(Test-Path -LiteralPath $wave.diagnosticVcdPath)) {
        throw 'A width mismatch did not preserve only diagnostic waveform evidence.'
    }
    Write-Host 'PASS Refuses an invalid mask width while preserving the original assertion result'
} finally {
    if ($EvidenceDir) { Write-Host "Evidence at $root" }
    elseif ((Split-Path -Parent (Resolve-Path -LiteralPath $root).Path) -ceq [IO.Path]::TrimEndingDirectorySeparator($parent)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
