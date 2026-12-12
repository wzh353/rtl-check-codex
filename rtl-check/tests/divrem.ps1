#requires -Version 7.2
param([string]$EvidenceDir,[string]$ModelSimBin)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
$source=Join-Path $kit 'examples/evaluation/divrem'
$base=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('integer division '+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
function Read-DivisionJson($Path) {Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable -Depth 100}
function Invoke-DivisionReplay([string]$Name) {
    $inputDir="$root/$Name-project"
    Copy-Item -LiteralPath $source -Destination $inputDir -Recurse
    $path="$inputDir/rtlcheck.json"
    $cfg=Read-DivisionJson $path
    if ($Name -ceq 'modelsim') {$cfg.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}}
    if ($Name -ceq 'swapped') {
        $pins=$cfg.waveformAcceptance.orderedPipeline.division
        $pins.dividend,$pins.divisor=$pins.divisor,$pins.dividend
        $cfg.validation=@($cfg.validation[0])
    }
    [IO.File]::WriteAllText($path,($cfg|ConvertTo-Json -Depth 20))
    $frozen=Get-ChildItem -LiteralPath $inputDir -File | Get-FileHash
    $text=& ([Environment]::ProcessPath) -NoProfile -File "$kit/rtl-check.ps1" check -Config $path -TimeoutSeconds 150 -OutDir "$root/$Name" -Json
    $exit=$LASTEXITCODE
    $run=($text -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 100
    $w=$run.waveformAcceptance
    if ($exit -ne 0 -or $run.status -cne 'passed' -or $run.validation.status -cne 'passed' -or
        $w.status -cne 'ready' -or $w.case -cne 'primary' -or $w.sampleCount -ne 181 -or $w.vcdValueChecks -ne 1334 -or
        $w.vcdEdgeChecks -ne 181 -or $w.randomSeeds.status -cne 'not_used' -or $w.handshakeHolds.input.violations -or
        $w.handshakeHolds.output.violations -or $w.handshakeHolds.output.resetAborts -ne 1) {
        throw "Failed division replay at $($run.runDirectory) $($run.error) $($w.diagnostic)"
    }
    $ledger=Read-DivisionJson $w.orderedPipelineLedgerPath
    if ($ledger.vcdSha256 -ine (Get-FileHash -LiteralPath $w.vcdPath).Hash -or $ledger.rtlSha256 -cne $w.rtlSha256 -or
        $ledger.testInputSha256 -cne $w.testInputSha256 -or $ledger.sampling -cne 'pre_edge' -or
        $ledger.division.summary.status -cne $w.divisionSummary.status -or $ledger.division.rounding -cne 'toward_zero') {
        throw "Unbound ledger for $Name."
    }
    foreach ($file in $frozen) {
        if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash){throw "Changed input $($file.Path)"}
    }
    @{report=$run;wave=$w;ledger=$ledger;config=$path}
}

function Confirm-DivisionReplay($run) {
    $w=$run.wave
    $l=$run.ledger
    $s=$w.divisionSummary
    $unit=switch ($w.timescale){ '1fs'{1000000} '1ps'{1000} default{throw "Unexpected timescale $($w.timescale)"} }
    if ($s.status -cne 'matched' -or $s.width -ne 8 -or $s.matched -ne 14 -or $s.divideByZero -ne 3 -or
        $s.signedOverflow -ne 1 -or $s.discardedOnReset -ne 2 -or $l.counts.stalledCycles -ne 4 -or
        $run.report.validation.passedCount -ne 3 -or ($l.division.checks.index -join ',') -cne '1,2,3,4,5,7,8,9,10,11,13,14,15,16') {
        throw "Unexpected division totals in $($w.orderedPipelineLedgerPath)"
    }
    $a,$b,$c,$d,$overflow,$zero=$l.division.checks[0..5]
    if ($a.inputTick -ne 25*$unit -or $a.firstValidTick -ne 115*$unit -or $a.transferTick -ne 135*$unit -or
        $a.dividendBits -cne $b.dividendBits -or $a.dividend -cne '-7' -or $a.actualQuotient -cne '-2' -or
        $a.actualRemainder -cne '-1' -or $b.dividend -cne '249' -or $b.actualQuotient -cne '83' -or
        $b.actualRemainder -cne '0' -or $c.actualRemainder -cne '1' -or $d.actualRemainder -cne '-1' -or
        $overflow.operation -cne 'signed_overflow' -or $overflow.expectedQuotient -cne '-128' -or
        $zero.operation -cne 'divide_by_zero' -or $zero.actualQuotient -cne '-1' -or $zero.actualRemainder -cne '-7' -or
        $null -ne $overflow.identity -or $null -ne $zero.identity -or $l.samples[5].status -cne 'reset' -or
        $l.samples[11].status -cne 'reset' -or $l.samples[11].firstValidTick -ne 1205*$unit -or
        $l.samples[11].resetTick -ne 1215*$unit -or
        ![IO.File]::ReadAllText($w.stimulusPath).Contains('| 1 | 有符号 | -7 | 3 | -2 / -2 | -1 / -1 | -7 | normal | exact |')) {
        throw "Incorrect division trace in $($w.stimulusPath)"
    }
    foreach ($item in $l.division.checks) {
        foreach ($key in 'inputTick','firstValidTick','transferTick') { $item[$key]=[decimal]$item[$key]/$unit }
    }
}
$first=Invoke-DivisionReplay 'icarus'
Confirm-DivisionReplay $first
Write-Host 'PASS Exhaustive 4/8-bit and directed + seeded 64-bit division suites with a bound 8-bit replay'
Write-Host 'PASS Captured signed mode, negative remainders, exceptions, two reset cancellations and stalls'
$project=Read-RtlProject $first.config
$prompt=New-RtlRepairPrompt $project 'divrem.sv' (Split-Path -Parent $first.config) 'review' -Check $first.report.initial
$context=($prompt -split 'Project inputs and diagnostic data:',2)[1] | ConvertFrom-Json -AsHashtable -Depth 100
if ($context.division.case -cne 'primary' -or $context.division.pins.signedMode -cne 'div_tb.signed_mode' -or
    $prompt.Contains('DIV_ORACLE_RESULT') -or $prompt.Contains('9c5147eb7d5a1083')) {throw 'Incorrect public repair context.'}
Write-Host 'PASS Public repair context maps pins without disclosing validation arithmetic or seed'
$swapped=Invoke-DivisionReplay 'swapped'
if ($swapped.wave.divisionSummary.status -cne 'mismatch' -or $swapped.ledger.division.checks[0].expectedQuotient -cne '0' -or
    $swapped.ledger.division.checks[0].actualQuotient -cne '-2') {throw 'Swapped pin mapping was not detected'}
Write-Host 'PASS Swapped operand interpretation changes only the diagnostic and leaves acceptance intact'
if ($ModelSimBin) {
    $second=Invoke-DivisionReplay 'modelsim'
    Confirm-DivisionReplay $second
    if ((ConvertTo-Json $first.ledger.division.checks -Compress -Depth 6) -cne (ConvertTo-Json $second.ledger.division.checks -Compress -Depth 6)) {
        throw 'Division ledgers differ between simulators'
    }
    Write-Host 'PASS ModelSim agrees with Icarus on every delivered value and time'
}
Write-Host "Evidence: $root"

