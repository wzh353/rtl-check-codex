#requires -Version 7.2
param([string]$EvidenceDir, [string]$ModelSimBin)
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3.0
$kit=Split-Path -Parent $PSScriptRoot
$project=Join-Path $kit 'examples/evaluation/symmetric-fir'
$base=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('fir-widths-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-JsonFile($File) { Get-Content -LiteralPath $File -Raw | ConvertFrom-Json -AsHashtable }
function Invoke-WidthCheck($Name,$Config) {
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Config -OutDir (Join-Path $root $Name) -TimeoutSeconds 180 -Json
    $code=$LASTEXITCODE
    $run=($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or $run.validation.status -cne 'passed' -or $run.attempts.Count) {
        throw "Unexpected $Name check in $($run.runDirectory). $($run.error)"
    }
    return $run
}

function Confirm-WidthSweep($Engine,$Config,$Scale,$Ticks) {
    $run=Invoke-WidthCheck $Engine $Config
    if ($run.initial.engine -cne $Engine -or $run.initial.regressionsPassed -ne 6 -or
        ($run.initial.regressions.id -join ',') -cne 'impulse,full-scale,ties,elastic,minimum,alternating' -or
        $run.validation.passedCount -ne 9 -or $run.validation.cases.Count -ne 9) {throw "Missing width checks on $Engine."}
    $counts=@('1460 retired=1454 discarded=6 stalls=475 gaps=215','1437 retired=1431 discarded=6 stalls=500 gaps=220','1468 retired=1462 discarded=6 stalls=471 gaps=209')
    $corners=@('1/5 half=42/40','2/1 half=38/35','3/2 half=40/30','3/1 half=48/32','3/2 half=49/24','1/2 half=35/35','5/3 half=34/46','4/3 half=33/40','3/4 half=37/33')
    foreach ($i in 0..8) {
        $width=4+$i
        $seed=@(3167,137,9511)[$i%3]
        $entry=$run.validation.cases[$i]
        $check=$entry.check
        $param=if($Engine -ceq 'icarus'){"-Pfir_reference_tb.WIDTH=$width"}else{"-g/fir_reference_tb/WIDTH=$width"}
        $summary=@(Select-String -LiteralPath $check.simulate.stdout -Pattern '^(# )?FIR_REF ' | ForEach-Object {$_.Line -replace '^# ',''})
        if ($entry.id -cne "width-$width" -or $check.status -cne 'passed' -or $check.engine -cne $Engine -or
            ($check.compile.arguments+$check.simulate.arguments) -cnotcontains $param -or
            ($check.simulate.arguments -clike '+FIR_SEED=*' -join ',') -cne "+FIR_SEED=$seed" -or
            $summary.Count -ne 1 -or $summary[0] -cne "FIR_REF width=$width windows=0 accepted=$($counts[$i%3]) clip=$($corners[$i])") {
            throw "Wrong seed, width or convolution coverage for $Engine W=$width."
        }
    }
    Write-Host "PASS $Engine runs all nine signed FIR widths with the expected seeds and clipping counts"

    $w=$run.waveformAcceptance
    if ($w.status -cne 'ready' -or $w.engine -cne $Engine -or $w.case -cne 'minimum' -or $w.timescale -cne $Scale -or
        $w.vcdValueChecks -ne 51 -or $w.vcdEdgeChecks -ne 12 -or $w.sampleCount -ne 12 -or $w.randomSeeds.status -cne 'not_used' -or
        $w.testParameters.passMarker -cne 'WIDTH_PASS width=5 alt=0 accepted=4 delivered=4') {throw "Incomplete width replay on $Engine."}
    $ledger=Read-JsonFile $w.orderedPipelineLedgerPath
    $h=Read-JsonFile $w.handshakeLedgerPath
    if ($ledger.samples.Count -ne 4 -or $ledger.counts.delivered -ne 4 -or $ledger.gaps.Count -or $h.samples.Count -ne 8 -or
        $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $w.vcdPath).Hash -or $h.vcdSha256 -cne $ledger.vcdSha256 -or
        $ledger.rtlSha256 -cne $w.rtlSha256 -or $ledger.testInputSha256 -cne $w.testInputSha256 -or
        $h.samples[0].channels.input -cne 'reset' -or $h.samples[7].channels.output -cne 'noTransfer') {throw "Incomplete pairing on $Engine."}
    foreach ($i in 0..3) {
        $s=$ledger.samples[$i]
        $bits=@('00001','11101','10011','10000')[$i]
        $in=$h.samples[$i+1]
        $out=$h.samples[$i+3]
        if ($s.status -cne 'delivered' -or $s.inputTick -ne (15+10*$i)*$Ticks -or $s.transferTick -ne (35+10*$i)*$Ticks -or
            $s.firstValidTick -ne $s.transferTick -or $s.transferCycles -ne 2 -or $s.stalledCycles -ne 0 -or
            $s.inputPayload.'fir_width_tb.in_sample' -cne '10000' -or $s.outputPayload.'fir_width_tb.out_sample' -cne $bits -or
            $in.tick -ne $s.inputTick -or $in.channels.input -cne 'transfer' -or $in.pins.'fir_width_tb.in_sample' -cne '10000' -or
            $out.tick -ne $s.transferTick -or $out.channels.output -cne 'transfer' -or $out.pins.'fir_width_tb.out_sample' -cne $bits) {
            throw "Bad pair $i in $Engine minimum probe."
        }
    }
    if (!(Select-String -LiteralPath $w.stimulusPath -Pattern '^\| negative saturation \| 60 ns \| 65 ns \| .* \| out_sample=-16 \| out_sample=-16 \|' -Quiet)) {
        throw "Missing saturation row in $($w.stimulusPath)."
    }
    Write-Host "PASS $Engine pairs four minima with 1, -3, -13 and -16 at 35 through 65 ns"
}

Confirm-WidthSweep 'icarus' (Join-Path $project 'widths.json') '1ps' 1000
if ($ModelSimBin) {
    $copy=Join-Path $root 'ms-input'
    Copy-Item -LiteralPath $project -Destination $copy -Recurse
    $path=Join-Path $copy 'widths.json'
    $cfg=Read-JsonFile $path
    $cfg.simulator=@{engine='modelsim';binDirectory=(Resolve-Path -LiteralPath $ModelSimBin).Path}
    [IO.File]::WriteAllText($path,($cfg|ConvertTo-Json -Depth 20))
    Confirm-WidthSweep 'modelsim' $path '1fs' 1000000
}

$raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest "$project-widths.json" -ReuseControls -Parallelism 3 -TimeoutSeconds 120 -OutDir (Join-Path $root 'matrix') -Json
$code=$LASTEXITCODE
$audit=($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
$metrics=$audit.metrics
$matrix=$audit.profileComparison
$profiles='public-8,all-minimum,alternating,independent'
if ($code -ne 0 -or $audit.status -cne 'completed' -or $metrics.controlsPassed -ne 12 -or $metrics.controlRuns -ne 4 -or
    $metrics.controlReuses -ne 8 -or $metrics.modelCalls -or $metrics.errors -or $metrics.faultsAtExpectedStage -ne 3 -or
    $matrix.mutationCount -ne 3 -or $matrix.cellCount -ne 12 -or ($matrix.profiles.id -join ',') -cne $profiles -or
    @($audit.cases.controlRtlSha256 | Select-Object -Unique).Count -ne 1 -or
    @($audit.cases.faultRtlSha256 | Select-Object -Unique).Count -ne 3) {throw "Incomplete odd width matrix in $root."}
$pub=(Select-String -LiteralPath (Join-Path $project 'fir_width_tb.sv') -SimpleMatch -Pattern '$fatal(1,"Width probe ').LineNumber
$priv=(Select-String -LiteralPath (Join-Path $project 'fir_reference_tb.sv') -SimpleMatch -Pattern '$fatal(1,"Reference FIR ').LineNumber
foreach ($id in 'odd-accumulator','odd-pair','odd-both') {
    $cells=@($audit.cases | Where-Object mutationId -CEQ $id)
    if (($cells.profileId -join ',') -cne $profiles -or @($cells.faultRtlSha256|Select-Object -Unique).Count -ne 1) {throw "Wrong profiles for $id."}
    $acc=$id -ceq 'odd-accumulator'
    foreach ($cell in $cells) {
        if (!$cell.controlSnapshotMatched -or !$cell.faultSnapshotMatched -or !$cell.controlRtlMatched -or !$cell.faultRtlMatched) {throw "Snapshot changed in $($cell.id)."}
        $d=$cell.detection
        $alt=$cell.profileId -ceq 'alternating'
        if ($cell.profileId -ceq 'public-8' -or ($alt -and $acc)) {
            if ($d.outcome -cne 'survived' -or $cell.fault.status -cne 'passed') {throw "Unexpected detection in $($cell.id)."}
            continue
        }
        $a=$d.assertion
        if ($d.stage -cne 'simulate' -or $a.simulationTimeUnit -cne 'ps') {throw "Missing assertion in $($cell.id)."}
        if ($cell.profileId -ceq 'independent') {
            $actual=if ($acc){-13}else{9}
            if ($d.outcome -cne 'validation_only' -or $d.validation -cne 'width-5' -or $a.simulationTime -ne 104000 -or
                $a.file -cne 'fir_reference_tb.sv' -or $a.line -ne $priv -or $a.scope -cne 'fir_reference_tb.tick' -or
                $cell.observedFailure.message -cne "Reference FIR width=5 cycle=10 expected=15 actual=$actual") {throw "Wrong independent failure for $id."}
        } else {
            $actual=if ($acc){15}else{-9}
            $message=if ($alt){'Width probe W=5 alt=1 item=4 expected=-8 actual=0'}else{"Width probe W=5 alt=0 item=4 expected=-16 actual=$actual"}
            $which=if($alt){'alternating'}else{'minimum'}
            if ($d.outcome -cne 'public_detected' -or $d.regression -cne $which -or $a.simulationTime -ne 65000 -or
                $a.file -cne 'fir_width_tb.sv' -or $a.line -ne $pub -or $a.scope -cne 'fir_width_tb.step' -or
                $cell.observedFailure.message -cne $message) {throw "Wrong public failure in $($cell.id)."}
        }
    }
}
Write-Host 'PASS Checks all twelve fault outcomes and the first assertions at 65 ns and 104 ns'
$groups=$matrix.samePublicFailures
if (($groups.profileId -join ',') -cne 'all-minimum,alternating') {throw 'Unexpected public failure groups.'}
foreach ($group in $groups) {
    if (($group.mutationIds -join ',') -cne 'odd-pair,odd-both' -or $group.contrasts.Count) {throw 'A masked accumulator must not be reported as distinguishable.'}
}
Write-Host 'PASS Both five-bit probes observe the same symptoms for a narrow pair and the combined fault'

foreach ($cell in $audit.cases | Where-Object profileId -CEQ 'public-8') {
    $copy=Join-Path $root $cell.mutationId
    Copy-Item -LiteralPath $project -Destination $copy -Recurse
    $fault=Join-Path (Split-Path -Parent $cell.faultConfig) 'symmetric_fir.sv'
    [IO.File]::Copy($fault,(Join-Path $copy 'symmetric_fir.sv'),$true)
    $old=Invoke-WidthCheck "legacy-$($cell.mutationId)" (Join-Path $copy 'rtlcheck.json')
    if ($old.initial.regressionsPassed -ne 4 -or $old.validation.passedCount -ne 3 -or
        ($old.validation.cases.id -join ',') -cne 'width-4,width-8,width-12' -or $old.waveformAcceptance.status -cne 'ready' -or
        $old.waveformAcceptance.rtlSha256 -cne $cell.faultRtlSha256) {throw "Wrong original control on $($cell.mutationId)."}
}
Write-Host 'PASS All three faulty snapshots survive the original public checks and all three even-width scoreboards'
Write-Host "Evidence $root"
