#requires -Version 7.2
param([string]$EvidenceDir,[string]$ModelSimBin)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
$source=Join-Path $kit 'examples/evaluation/cordic-phase'
$base=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('phase vectors '+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
function Read-PhaseJson($Path) {Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable -Depth 100}
function Invoke-PhaseReplay([string]$Name) {
    $inputDir="$root/$Name-project"
    Copy-Item -LiteralPath $source -Destination $inputDir -Recurse
    $path="$inputDir/rtlcheck.json"
    $cfg=Read-PhaseJson $path
    if ($Name -ceq 'modelsim') {$cfg.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}}
    if ($Name -ceq 'strict') {
        $cfg.waveformAcceptance.orderedPipeline.phaseVector.maxErrorCodes=0
        $cfg.validation=@($cfg.validation[0])
    }
    [IO.File]::WriteAllText($path,($cfg|ConvertTo-Json -Depth 20))
    $frozen=Get-ChildItem -LiteralPath $inputDir -File | Get-FileHash
    $text=& ([Environment]::ProcessPath) -NoProfile -File "$kit/rtl-check.ps1" check -Config $path -TimeoutSeconds 150 -OutDir "$root/$Name" -Json
    $exit=$LASTEXITCODE
    $run=($text -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 100
    $w=$run.waveformAcceptance
    if ($exit -ne 0 -or $run.status -cne 'passed' -or $run.validation.status -cne 'passed' -or
        $w.status -cne 'ready' -or $w.case -cne 'wrap12' -or $w.sampleCount -ne 225 -or $w.vcdValueChecks -ne 1500 -or
        $w.vcdEdgeChecks -ne 225 -or $w.randomSeeds.status -cne 'not_used' -or $w.handshakeHolds.input.violations -or
        $w.handshakeHolds.output.violations -or $w.handshakeHolds.output.resetAborts -ne 1) {
        throw "Failed phase replay at $($run.runDirectory) $($run.error) $($w.diagnostic)"
    }
    $ledger=Read-PhaseJson $w.orderedPipelineLedgerPath
    if ($ledger.vcdSha256 -ine (Get-FileHash -LiteralPath $w.vcdPath).Hash -or $ledger.rtlSha256 -cne $w.rtlSha256 -or
        $ledger.testInputSha256 -cne $w.testInputSha256 -or $ledger.sampling -cne 'pre_edge' -or
        $ledger.phaseVector.summary.status -cne $w.phaseVectorSummary.status -or $ledger.phaseVector.unitsPerTurn -ne 4096) {
        throw "Unbound ledger for $Name."
    }
    foreach ($file in $frozen) {
        if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash){throw "Changed input $($file.Path)"}
    }
    @{report=$run;wave=$w;ledger=$ledger;config=$path}
}

function Confirm-PhaseReplay($Case) {
    $w=$Case.wave
    $l=$Case.ledger
    $summary=$w.phaseVectorSummary
    $unit=switch ($w.timescale){ '1fs'{1000000} '1ps'{1000} default{throw "Unexpected timescale $($w.timescale)"} }
    $a=$l.phaseVector.checks[0]
    $b=$l.phaseVector.checks[1]
    $origin=$l.phaseVector.checks|Where-Object index -eq 9
    if ($l.samples.Count -ne 12 -or $l.phaseVector.checks.Count -ne 10 -or $summary.status -cne 'matched' -or
        $summary.discardedOnReset -ne 2 -or $summary.matched -ne 10 -or $summary.wrapped -ne 1 -or $summary.zeroVectors -ne 1 -or
        $summary.maxAbsErrorCodes -ne 1 -or $l.counts.stalledCycles -ne 4 -or $a.inputTick -ne 25*$unit -or
        $a.firstValidTick -ne 195*$unit -or $a.transferTick -ne 215*$unit -or $l.samples[0].firstValidCycles -ne 17 -or
        $l.samples[0].transferCycles -ne 19 -or $a.x -ne -1304 -or $a.y -ne 1 -or $a.expectedPhase -ne -2048 -or
        $a.actualPhase -ne 2047 -or $a.linearErrorCodes -ne 4095 -or $a.errorCodes -ne -1 -or !$a.wrapped -or
        $b.x -ne -1303 -or $b.errorCodes -ne 0 -or $b.expectedPhase -ne 2047 -or $origin.reason -cne 'zero_vector' -or
        $origin.definedBits -cne '0' -or $origin.actualPhase -ne 0 -or $l.samples[4].status -cne 'reset' -or
        $l.samples[7].status -cne 'reset' -or $l.phaseVector.checks.index -contains 5 -or $l.phaseVector.checks.index -contains 8 -or
        !(Select-String -LiteralPath $w.stimulusPath -SimpleMatch '| 1 | -1304 | 1 | 1 / 1 | -2048 | 2047 | 4095 | -1 | 1 | within_tolerance |' -Quiet)) {
        throw "Bad timing or phase for $($Case.report.runDirectory)"
    }
    if ($Case.report.validation.cases.Count -ne 3) {throw 'Missing independent suite.'}
    foreach($v in $Case.report.validation.cases) {
        $marker=switch($v.id){small{'width=4 directed=256'} full8{'width=8 directed=65536'} seam12{'width=12 directed=32771 random=8192'} default{throw $v.id}}
        $lines=Get-Content -LiteralPath $v.check.simulate.stdout
        $line=@($lines|Where-Object {$_ -like "*ORACLE_STATS $marker*"})
        if ($line.Count -ne 1 -or $line[0] -notmatch 'cancelled=5 .*max_error=1' -or
            ($v.id -ceq 'seam12' -and $line[0] -notmatch 'wrapped=38 ')){throw "Missing coverage at $($v.id)"}
    }
}
$first=Invoke-PhaseReplay 'icarus'
Confirm-PhaseReplay $first
Write-Host 'PASS Checks atan2 on 4/8/12-bit independent suites and binds the 12-bit VCD at original scale'
Write-Host 'PASS Distinguishes the -1304 seam vector from -1303 on the stalled output and preserves two cancellations'
$project=Read-RtlProject $first.config
$prompt=New-RtlRepairPrompt $project 'phase_vector.sv' (Split-Path -Parent $first.config) 'review' -Check $first.report.initial
$context=($prompt -split 'Project inputs and diagnostic data:',2)[1] | ConvertFrom-Json -AsHashtable -Depth 100
if ($context.phaseVector.case -cne 'wrap12' -or $context.phaseVector.pinsAndLimits.phase -cne 'phase_tb.phase' -or
    $context.phaseVector.pinsAndLimits.maxErrorCodes -ne 1 -or $prompt.Contains('ORACLE_WRAP')) {throw 'Incorrect public repair context.'}
Write-Host 'PASS Supplies the selected phase replay limits without leaking independent oracle assertions'
$strict=Invoke-PhaseReplay 'strict'
$s=$strict.wave.phaseVectorSummary
if ($s.status -cne 'mismatch' -or $s.mismatched -ne 2 -or $s.matched -ne 8 -or
    ($strict.ledger.phaseVector.checks.Where({$_.status -ceq 'mismatch'}).index -join ',') -cne '1,3') {
    throw 'Strict diagnostic must isolate both one-code offsets.'
}
Write-Host 'PASS Tightening only the waveform tolerance identifies two offsets without changing testbench acceptance'
if ($ModelSimBin) {
    $second=Invoke-PhaseReplay 'modelsim'
    Confirm-PhaseReplay $second
    if ($second.wave.engine -cne 'modelsim' -or $second.wave.rtlSha256 -cne $first.wave.rtlSha256) {throw 'Simulator mismatch.'}
    for($i=0;$i -lt 10;$i++) {
        $a=$first.ledger.phaseVector.checks[$i]
        $b=$second.ledger.phaseVector.checks[$i]
        foreach($field in 'xBits','yBits','phaseBits','definedBits','index','expectedPhase','errorCodes','status','reason'){
            if ($a[$field] -cne $b[$field]) {throw "Different $field on vector $i."}
        }
    }
    Write-Host 'PASS ModelSim and Icarus agree on accepted inputs, phase codes, flags and circular errors'
}
Write-Host "Evidence: $root"
