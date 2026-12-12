#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$root=[IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-profiles-'+[guid]::NewGuid().ToString('N')))).FullName
$examples=Join-Path $kit 'examples/evaluation'
$project=Join-Path $root 'gray-pointer'
Copy-Item -LiteralPath (Join-Path $examples 'gray-pointer') -Destination $project -Recurse
function Read-Data([string]$Path){Get-Content -LiteralPath $Path -Raw|ConvertFrom-Json -AsHashtable}
function Save-Data([string]$Path,$Data){[IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Data -Depth 40))}
function Settings {Read-Data (Join-Path $examples 'gray-pointer/rtlcheck.json')}
function Recipes {Read-Data (Join-Path $examples 'gray-pointer.json')}
function Measure-Suites($Definition,[int]$Code=0,[string]$Select,[string]$Mode='testbench'){
    $path=Join-Path $root 'manifest.json'
    Save-Data $path $Definition
    $extra=if($Select){@('-CaseId',$Select)}else{@()}
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $path -Mode $Mode -ReuseControls -Parallelism 2 -OutDir (Join-Path $root 'runs') @extra -Json
    $actual=$LASTEXITCODE
    $result=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($actual -ne $Code){throw "Expected exit $Code, got $actual ($($result.status), $($result.error))."}
    return $result
}
try {
    if(!$Yosys){try{$Yosys=Find-RtlYosys ''}catch{}}
    $cfg=Settings
    $definition=Recipes
    if($Yosys){$cfg.cdc.executable=$Yosys}else{
        $cfg.Remove('cdc')
        $definition.cases=@($definition.cases | Where-Object {$_.id -cne 'crossed-receiver-lanes'})
    }
    $config=Join-Path $project 'rtlcheck.json'
    Save-Data $config $cfg
    $originalFiles=@((Get-ChildItem -LiteralPath $project -File).Name | Sort-Object)
    $original=Get-RtlInputDigest $project $originalFiles
    $r=Measure-Suites $definition
    $matrix=$r.profileComparison
    if($matrix.mutationCount -ne $definition.cases.Count -or $matrix.profileCount -ne 4 -or $r.metrics.totalCases -ne 4*$definition.cases.Count -or
        $matrix.cellCount -ne $r.metrics.totalCases -or $r.metrics.modelCalls -ne 0 -or $r.metrics.controlRuns -ne 4 -or $r.metrics.controlsPassed -ne $matrix.cellCount){throw 'Incorrect matrix shape or control accounting.'}
    Write-Host 'PASS Expands one frozen mutation per row and reuses only matching healthy profile snapshots'
    $expected=@{
        'binary-encoded-pointer'='survived,public_detected,public_detected,validation_only'
        'permuted-gray-code'='survived,survived,public_detected,validation_only'
        'gray-stalls-on-wrap'='survived,public_detected,public_detected,validation_only'
        'advances-during-hold'='survived,public_detected,public_detected,validation_only'
        'crossed-receiver-lanes'='hardware_rejected,hardware_rejected,hardware_rejected,hardware_rejected'
    }
    foreach($row in $matrix.rows){
        if(($row.outcomes.psbase.Values -join ',') -cne $expected[$row.mutationId]){throw "Incorrect verdicts for $($row.mutationId)."}
    }
    if($matrix.profiles[1].detectionCounts.public_detected -ne 3 -or $matrix.profiles[2].detectionCounts.public_detected -ne 4 -or $matrix.profiles[3].detectionCounts.validation_only -ne 4){throw 'Bad profile totals.'}
    if($Yosys){
        $early=$r.cases | Where-Object id -CEQ 'decoded.binary-encoded-pointer'
        $wired=$r.cases | Where-Object id -CEQ 'wiring.binary-encoded-pointer'
        $earlyRun=Read-Data $early.fault.reportPath; $wiredRun=Read-Data $wired.fault.reportPath
        if($earlyRun.initial.stage -cne 'regression' -or $earlyRun.initial['cdc'] -or $wiredRun.initial.cdc.status -cne 'passed' -or
            $early.faultRtlSha256 -cne $wired.faultRtlSha256){throw 'Structural evidence must come from a cell which reached the CDC stage.'}
    }
    Write-Host 'PASS Separates per-bit wiring, source Hamming distance, exact code and independent validation'
    foreach($cell in $r.cases){
        $row=$matrix.rows | Where-Object mutationId -CEQ $cell.mutationId
        foreach($side in 'control','fault'){
            $run=Read-Data $cell[$side].reportPath
            $baseline=Join-Path $run.runDirectory 'baseline'
            if(!$cell[$side+'SnapshotMatched'] -or !$cell[$side+'RtlMatched'] -or
                (Get-RtlInputDigest $baseline $cell.rtlFiles) -cne $row[$side+'RtlSha256'] -or
                (Get-RtlInputDigest $baseline $cell.inputFiles) -cne $cell[$side+'InputSha256']){throw "Unbound $side input in $($cell.id)."}
        }
        $hasOracle=$cell.inputFiles -ccontains 'gray_histories_tb.sv'
        if($hasOracle -ne ($cell.profileId -ceq 'independent')){throw 'Unselected independent testbench in effective inputs.'}
    }
    if((Get-RtlInputDigest $project $originalFiles) -cne $original -or (Get-ChildItem -LiteralPath $project -File -Force).Count -ne $originalFiles.Count){throw 'Profiles modified the source project.'}
    Write-Host 'PASS Rehashes every calibrated RTL and effective test input while preserving the original project'
    $single=Recipes
    $single.testbenchProfiles=@(@{id='count';regressions=@('SOURCE-DISTANCE','source-code');validation=$false},@{id='values';regressions=$false;validation=@()})
    $one=Measure-Suites $single 0 'PERMUTED-GRAY-CODE'
    if($one.profileComparison.rows.Count -ne 1 -or $one.cases.Count -ne 2 -or $one.settings.caseIds[0] -cne 'permuted-gray-code' -or
        ($one.cases[0].profileSuites.regressions.id -join ',') -cne 'source-code,source-distance' -or
        $one.cases[0].detection.regression -cne 'source-code' -or $one.cases[1].detection.outcome -cne 'survived'){throw 'Case selection or configured suite order was lost.'}
    Write-Host 'PASS Selects base mutation IDs and keeps the original run order for named suite subsets'
    $bad=Recipes
    foreach($invalid in @(@{id='bad';sources=@()},@{id='bad';validation='false'},@{id='bad';cdc='false'},@{id='bad';cdc=@()},@{id='bad';regressions=@('source-code','SOURCE-CODE')})){
        $bad.testbenchProfiles=@($invalid)
        $rejected=Measure-Suites $bad 2 'permuted-gray-code'
        if($rejected.runDirectory -or !$rejected.error){throw 'Malformed selector reached the runner.'}
    }
    $bad.testbenchProfiles=@(@{id='A'},@{id='a'})
    if((Measure-Suites $bad 2 'permuted-gray-code').error -cnotmatch 'distinct'){throw 'Duplicate profile accepted.'}
    Write-Host 'PASS Rejects ambiguous IDs, malformed selectors and attempts to replace design inputs'
    if ($Yosys) {
        $probe=Recipes
        $probe.testbenchProfiles=@(@{id='sim';cdc=$false},@{id='net';cdc=$true})
        $contrast=Measure-Suites $probe 0 'crossed-receiver-lanes'
        $sim,$net=$contrast.cases
        if ($sim.profileSuites.cdc -or !$net.profileSuites.cdc -or $sim.faultRtlSha256 -cne $net.faultRtlSha256 -or
            $sim.detection.outcome -cne 'validation_only' -or $net.detection.outcome -cne 'hardware_rejected' -or
            (Read-Data $sim.faultConfig).Contains('cdc') -or !(Read-Data $net.faultConfig).Contains('cdc') -or
            (Get-RtlInputDigest $project $originalFiles) -cne $original) {throw 'CDC contrast did not preserve the mutation and original inputs.'}
        Write-Host 'PASS Distinguishes CDC rejection from independent detection on the same frozen RTL'
    }
    $bad.testbenchProfiles=@(@{id='test';regressions=@('absent')})
    $rejected=Measure-Suites $bad 2 'permuted-gray-code'
    if($rejected.error -cnotmatch 'absent' -or $rejected.calibrationReport){throw 'Unknown named suite silently disabled.'}
    Write-Host 'PASS Diagnoses missing named suites before any checker runs'
    $legacy=Settings; $legacy.Remove('cdc'); $legacy.validation=$legacy.validation[0]; $legacy.validation.Remove('id')
    $legacy.supportFiles=@('.rtlcheck-profile-1.json')
    $reserved=Join-Path $project '.rtlcheck-profile-1.json'; [IO.File]::WriteAllText($reserved,'fixture data')
    Save-Data $config $legacy
    $single.testbenchProfiles=@(@{id='inherited';regressions=$false},@{id='disabled';regressions=$false;validation=$false})
    $legacyRun=Measure-Suites $single 0 'permuted-gray-code'
    if($legacyRun.cases[0].detection.outcome -cne 'validation_only' -or $legacyRun.cases[1].detection.outcome -cne 'survived' -or
        $legacyRun.cases[0].profileSuites.validation[0].top -cne 'gray_histories_tb' -or
        [IO.File]::ReadAllText((Join-Path (Split-Path -Parent $legacyRun.cases[0].controlConfig) '.rtlcheck-profile-1.json')) -cne 'fixture data'){throw 'Legacy validation or colliding project filename was lost.'}
    $single.testbenchProfiles=@(@{id='invalid';validation=@('histories')})
    if((Measure-Suites $single 2 'permuted-gray-code').error -cnotmatch 'no named validation'){throw 'Named selector for unnamed validation was accepted.'}
    Write-Host 'PASS Supports unnamed legacy validation and preserves colliding frozen filenames'
    $broken='module broken_tb; initial begin #1; $fatal(1,"invalid healthy control"); end endmodule'
    [IO.File]::WriteAllText((Join-Path $project 'broken.sv'),$broken)
    $legacy.regressions+=@(@{id='broken';top='broken_tb';testbenches=@('broken.sv')})
    Save-Data $config $legacy
    $single.testbenchProfiles=@(@{id='short';regressions=$false;validation=$false},@{id='broken';regressions=@('broken');validation=$false})
    $mixed=Measure-Suites $single 1 'permuted-gray-code'
    if($mixed.status -cne 'inconclusive' -or $mixed.cases[0].detection.outcome -cne 'survived' -or $mixed.cases[1].detection.reason -cne 'control_failed'){throw 'An invalid control was treated as a detection.'}
    Write-Host 'PASS Preserves the measured sibling verdict when one profile fails its healthy control'
    Copy-Item -LiteralPath (Join-Path $examples 'i2c-bit') -Destination (Join-Path $root 'i2c-bit') -Recurse
    $i2c=(Read-Data (Join-Path $examples 'i2c-bit.json')).cases[0]
    $absent=Measure-Suites @{cases=@($i2c);testbenchProfiles=@(@{id='net';cdc=$true})} 2
    if ($absent.error -notmatch 'no cdc contract') {throw 'Claimed CDC coverage without a contract.'}
    Write-Host 'PASS Rejects an explicit CDC request on a project without a declared structural contract'
    $wave=Measure-Suites @{cases=@($i2c);testbenchProfiles=@(@{id='short';regressions=@()},@{id='lines';regressions=@('four-state-lines')})}
    $shortCtrl=Read-Data $wave.cases[0].control.reportPath
    $longCtrl=Read-Data $wave.cases[1].control.reportPath
    if($wave.cases[0].omittedWaveformRegression -cne 'four-state-lines' -or $wave.cases[1].Contains('omittedWaveformRegression') -or
        $shortCtrl['waveformAcceptance'] -or $longCtrl.waveformAcceptance.status -cne 'ready' -or
        !(Test-Path -LiteralPath $longCtrl.waveformAcceptance.vcdPath)){throw 'Waveform export selection does not match the effective regression.'}
    Write-Host 'PASS Keeps the accepted waveform with its named public regression and records its omission elsewhere'
    $human=& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest (Join-Path $root 'manifest.json') -Mode testbench -ReuseControls -Parallelism 2 -OutDir (Join-Path $root 'text-runs')
    if($LASTEXITCODE -ne 0 -or $human -cnotcontains 'Mutation | short | lines' -or $human -cnotcontains 'actively-drives-high | public_detected | public_detected'){throw 'Missing mutation matrix in terminal output.'}
    Write-Host 'PASS Prints the profile comparison through the standard text entry point'
    if($Yosys){
        Copy-Item -LiteralPath (Join-Path $examples 'add-carry') -Destination (Join-Path $root 'add-carry') -Recurse
        $eq=(Read-Data (Join-Path $examples 'equivalence.json')).cases[1]
        $eq.equivalence.executable=$Yosys
        $eq.id='keys'
        $eqRun=Measure-Suites @{cases=@($eq);testbenchProfiles=@(@{id='first'},@{id='second'})}
        $left=$eqRun.cases[0].equivalence; $right=$eqRun.cases[1].equivalence
        if($eqRun.profileComparison.rows[0].mutationId -cne 'keys' -or $left.outcome -cne 'different' -or $right.outcome -cne 'different' -or
            $left.counterexamplePath -ceq $right.counterexamplePath -or !(Test-Path -LiteralPath $left.counterexamplePath) -or !(Test-Path -LiteralPath $right.counterexamplePath)){throw 'Per-cell solver evidence was shared.'}
        Write-Host 'PASS Retains distinct native equivalence witnesses for independent profile cells'
    }
    if($Yosys -and $ModelSimBin){
        $cfg=Settings; $cfg.cdc.executable=$Yosys; $cfg.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}
        Save-Data $config $cfg
        $cal=Measure-Suites (Recipes) 0 'permuted-gray-code,crossed-receiver-lanes' 'check'
        $control=Read-Data $cal.cases[0].control.reportPath
        if($cal.Contains('profileComparison') -or $cal.metrics.faultsAtExpectedStage -ne 2 -or $control.initial.engine -cne 'modelsim' -or
            !(Select-String -LiteralPath $control.validation.cases[0].check.simulate.stdout -Pattern '^# COINCIDENT_EDGES 16 ADVANCES 8 HOLDS 8$' -Quiet)){throw 'Full calibration on ModelSim changed.'}
        Write-Host 'PASS Runs the complete ModelSim checks for calibration and exercises both clock edges together'
    }
    $readOnlyDir=Join-Path $root 'read-only'
    Copy-Item -LiteralPath (Join-Path $examples 'gray-pointer') -Destination $readOnlyDir -Recurse
    $lockedCfg=Settings; $lockedCfg.Remove('cdc')
    Save-Data (Join-Path $readOnlyDir 'rtlcheck.json') $lockedCfg
    $lockedFiles=@(Get-ChildItem -LiteralPath $readOnlyDir -File)
    foreach($f in $lockedFiles){$f.IsReadOnly=$true}
    $before=Get-RtlInputDigest $readOnlyDir $lockedFiles.Name
    $lockedCase=(Recipes).cases[1]; $lockedCase.config='read-only/rtlcheck.json'
    $lockedRun=Measure-Suites @{cases=@($lockedCase);testbenchProfiles=@(@{id='exact'},@{id='short';regressions=$false;validation=$false})}
    $lockedReport=Read-Data $lockedRun.cases[0].fault.reportPath
    $testInBaseline=Get-Item -LiteralPath (Join-Path (Join-Path $lockedReport.runDirectory 'baseline') 'gray_cycle_tb.sv')
    if($lockedRun.cases[0].detection.outcome -cne 'public_detected' -or $lockedRun.cases[1].detection.outcome -cne 'survived' -or !$testInBaseline.IsReadOnly -or
        @((Get-ChildItem -LiteralPath $readOnlyDir -File)|Where-Object {!$_.IsReadOnly}).Count -or (Get-RtlInputDigest $readOnlyDir $lockedFiles.Name) -cne $before){throw 'Read-only original or frozen testbench changed.'}
    Write-Host 'PASS Compares a read-only project while preserving its files and frozen testbench attributes'
    $shadow=Join-Path $root 'candidate-overlay';$p=Read-RtlProject (Join-Path $readOnlyDir 'rtlcheck.json')
    Copy-RtlInputs $p $readOnlyDir $shadow -WithValidation
    $newText=[Text.Encoding]::UTF8.GetBytes([IO.File]::ReadAllText((Join-Path $readOnlyDir 'gray_ptr.sv'))+[Environment]::NewLine)
    Write-RtlFiles $shadow @{'gray_ptr.sv'=$newText}
    if((Get-FileHash -LiteralPath (Join-Path $shadow 'gray_ptr.sv')).Hash -cne [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($newText)) -or
        !(Get-Item -LiteralPath (Join-Path $shadow 'gray_histories_tb.sv')).IsReadOnly -or (Get-RtlInputDigest $readOnlyDir $lockedFiles.Name) -cne $before){throw 'Candidate overlay affected the original or independent oracle.'}
    Write-Host 'PASS Writes candidate RTL only in its private copy when the original RTL is read-only'
} finally {
    $target=[IO.Path]::GetFullPath($root)
    if([IO.Path]::GetDirectoryName($target) -ceq $temp -and [IO.Path]::GetFileName($target) -cmatch '^rtl-profiles-[0-9a-f]{32}$'){Remove-Item -LiteralPath $target -Recurse -Force}
}
