#requires -Version 7.2
param([string]$QuartusMap,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
$fixture=Join-Path $kit 'examples/evaluation/reset-timing'
$rawConfig=Get-Content -LiteralPath "$fixture/alias-one.json" -Raw
$config=$rawConfig | ConvertFrom-Json -AsHashtable
$settings=$config.synthesis.timing
$clocks=(Read-RtlTimingLimits $settings -PerClockSlack).clocks
$pairs=@(Read-RtlResetPathSettings $settings.resetPaths $clocks)
if ($pairs.Count -ne 4 -or $pairs[0].maxRecoveryRelationshipNs -ne 20 -or
    $pairs[2].maxRecoveryRelationshipNs -ne 40 -or $pairs[1].minRemovalRelationshipNs -ne 0) {
    throw 'A repeated pair on different clocks must retain independent default bounds.'
}
$valid=($rawConfig | ConvertFrom-Json -AsHashtable).synthesis.timing.resetPaths
$valid[0].minRemovalRelationshipNs=-0.25
$valid[0].maxRecoveryRelationshipNs=10.5
$valid[0].minRecoverySlackNs=0.125
$valid[0].minRemovalSlackNs=1
$bounded=@(Read-RtlResetPathSettings $valid $clocks)[0]
if ($bounded.minRemovalRelationshipNs -ne -0.25 -or $bounded.maxRecoveryRelationshipNs -ne 10.5 -or
    $bounded.minRecoverySlackNs -ne 0.125 -or $bounded.minRemovalSlackNs -ne 1) {
    throw 'Explicit reset path bounds were lost.'
}
$invalid=[ordered]@{
    nullArray={ $s.resetPaths=$null }
    oneObject={ $s.resetPaths=$p[0] }
    emptyArray={ $s.resetPaths=@() }
    missingId={ $p[0].Remove('id') }
    unsafeId={ $p[0].id='../other' }
    duplicateId={ $p[1].id=$p[0].id }
    duplicateTuple={ $p[1].to=$p[0].to }
    sameNode={ $p[0].from=$p[0].to }
    undeclaredClock={ $p[1].clock='CORE' }
    unknownField={ $p[0].minRecoverySlack=1 }
    wildcard={ $p[0].to='capture*' }
    questionMark={ $p[0].from='release?' }
    paddedName={ $p[0].clock='core ' }
    delimiter={ $p[0].to='dest'+[char]9+'slow' }
    option={ $p[0].from='-all' }
    command={ $p[0].from='src;exit' }
    badSlack={ $p[1].minRemovalSlackNs=-0.01 }
    stringSlack={ $p[1].minRecoverySlackNs='2' }
    badRecovery={ $p[0].maxRecoveryRelationshipNs=[double]::NaN }
    badRemoval={ $p[0].minRemovalRelationshipNs=[double]::NegativeInfinity }
    stringBound={ $p[0].maxRecoveryRelationshipNs='1' }
}
foreach ($item in $invalid.GetEnumerator()) {
    $s=($rawConfig | ConvertFrom-Json -AsHashtable).synthesis.timing
    $p=$s.resetPaths
    & $item.Value
    try { $null=@(Read-RtlResetPathSettings $s.resetPaths $clocks) }
    catch { if ($_.Exception.Message -notmatch 'synthesis\.timing\.resetPaths') { throw }; continue }
    throw "Accepted invalid resetPaths setting $($item.Key)."
}
Write-Host "PASS resetPaths configuration ($($invalid.Count) invalid inputs rejected)."

if (!$QuartusMap) {
    try { $QuartusMap=Find-RtlQuartusMap '' }
    catch { Write-Host 'SKIP Provide -QuartusMap for the native reset evidence tests.'; return }
}
$base=if ($EvidenceDir) {$EvidenceDir} else {[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('reset evidence '+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
Copy-Item -LiteralPath $fixture -Destination "$root/project" -Recurse
$config.synthesis.executable=(Resolve-Path -LiteralPath $QuartusMap).Path
$path="$root/project/alias-one.json"
[IO.File]::WriteAllText($path,($config | ConvertTo-Json -Depth 15))
$output=& ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir "$root/alias-one" -TimeoutSeconds 120 -Json
$code=$LASTEXITCODE
$result=($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 100
$time=$result.initial.timing
$audit=$time.resetPaths
$corners=@($time.checks.corner | Sort-Object -CaseSensitive -Unique)
if ($code -ne 1 -or $result.status -cne 'failed' -or $time.reason -cne 'reset_path_false_path' -or
    !$time.constraintsComplete -or $time.worstSetupSlackNs -le 0 -or $time.worstHoldSlackNs -le 0 -or
    $audit.status -cne 'failed' -or $audit.reason -cne 'false_path' -or $corners.Count -ne 3 -or
    $audit.expected -ne 24 -or $audit.timed -ne 21) {
    throw "Unexpected alias-one result in $root. $($result.error) $($time.diagnostic)"
}

$project=Read-RtlProject $path
$prompt=New-RtlRepairPrompt $project 'local_release.sv' "$root/project" $result.initial.diagnostic -Check $result.initial
$context=($prompt -split 'Project inputs and diagnostic data:',2)[1] | ConvertFrom-Json -AsHashtable -Depth 100
$reset=$context.hardwareContext.resetPaths
if ($reset.expected -ne 24 -or $reset.timed -ne 21 -or $reset.failures.Count -ne 3 -or
    ($reset.failures | Where-Object { $_.clock -cne 'core' -or $_.id -cne 'lane1' -or $_.check -cne 'recovery' -or
        $_.to -cne 'capture[1]~reg0' -or $_.from -cne 'release_n~reg0' -or $_.reason -cne 'false_path' -or $null -ne $_.slackNs })) {
    throw 'The repair prompt lost the reset endpoints, check type or exclusion.'
}
Write-Host 'PASS Sends the three excluded checks and no fictitious slack to the repair model'
$replay=@{replayOnTimingFailure=$true}
foreach($reason in 'recovery_violation','removal_violation','false_path','untimed','missing_endpoint','relaxed_relationship','unrecognized_report'){
    $failed=@{stage='timing';status='failed';timing=@{reason="reset_path_$reason"}}
    if ((Test-RtlReplayAfterTimingFailure $replay $failed) -ne ($reason -cin 'recovery_violation','removal_violation')) {
        throw "Incorrect diagnostic replay decision for $reason."
    }
}
Write-Host 'PASS Restricts diagnostic netlist replay to measured reset slack failures'

# Run every mutation against a private copy, including the collector log.
$copy=[IO.Directory]::CreateDirectory("$root/replay").FullName
$name=[IO.Path]::GetFileName($audit.reportPath).Replace('.reset-results.tsv','')
$source=Split-Path -Parent $audit.reportPath
$log=Join-Path $copy 'collector.log'
[IO.File]::Copy($audit.process.stdout,$log)
foreach ($file in Get-ChildItem -LiteralPath $source -File -Filter "$name.reset*") {
    [IO.File]::Copy($file.FullName,(Join-Path $copy $file.Name))
}
function Read-ResetReplay {
    Read-RtlResetPathEvidence $pairs $corners $log $copy $copy $name
}
function Confirm-ResetReplay {
    $checks=@(Read-ResetReplay)
    if ($checks.Count -ne 24) { throw 'Incomplete baseline replay.' }
    for ($i=0;$i -lt 24;$i++) {
        $check=$checks[$i]
        $original=$audit.checks[$i]
        $cut=$check.id -ceq 'lane1' -and $check.check -ceq 'recovery'
        if ($check.timedSha256 -cne $original.timedSha256 -or $check.excludedSha256 -cne $original.excludedSha256 -or
            ($cut -and ($check.reason -cne 'false_path' -or $null -ne $check.slackNs -or $null -ne $check.relationshipNs)) -or
            (!$cut -and ($check.reason -cne 'covered' -or $check.slackNs -le 0))) {
            throw "Baseline check $i lost its identity, hash or timing status."
        }
    }
}
Confirm-ResetReplay
$rejected=[Collections.Generic.List[string]]::new()
function Deny-ResetMutation([string]$Label,[string]$File,$Content,[string]$Expected='.') {
    if ((Split-Path -Parent $File) -cne $copy) {throw "Mutation outside replay directory: $File"}
    $bytes=[IO.File]::ReadAllBytes($File)
    if ($null -ne $Content -and $Content -ceq [IO.File]::ReadAllText($File)) { throw "No change for $Label." }
    if ($null -eq $Content) { [IO.File]::Delete($File) }
    else { [IO.File]::WriteAllText($File,$Content) }
    try {
        try { $null=@(Read-ResetReplay) }
        catch {
            if ($_.Exception.Message -notmatch $Expected) {throw}
            $rejected.Add($Label)
            return
        }
        throw "Reset evidence mutation accepted: $Label."
    } finally { [IO.File]::WriteAllBytes($File,$bytes) }
}
$tab=[char]9
$nl=[Environment]::NewLine
$results=Join-Path $copy "$name.reset-results.tsv"
$registers=Join-Path $copy "$name.reset-registers.tsv"
$request=Join-Path $copy "$name.reset.tsv"
$lines=[IO.File]::ReadAllLines($results)
$table=[IO.File]::ReadAllText($results)
$first=$lines[1].Split($tab)
$second=$lines[9].Split($tab)
$stdout=[IO.File]::ReadAllText($log)
$inventory=[IO.File]::ReadAllText($registers)
$declared=[IO.File]::ReadAllText($request)
$done=@('RTL_CHECK_RESET_DONE',3,4,24) -join $tab
Deny-ResetMutation 'missing done' $log ($stdout.Replace($done,''))
Deny-ResetMutation 'duplicate done' $log ($stdout+$nl+$done)
Deny-ResetMutation 'wrong expected count' $log ($stdout.Replace($done,$done.Replace('24','21')))
Deny-ResetMutation 'duplicate operating condition' $log ($stdout.Replace($second[1],$first[1]))
Deny-ResetMutation 'unknown operating condition' $log ($stdout.Replace($second[1],'Unknown model'))
Deny-ResetMutation 'changed request' $request ($declared.Replace('core','slow'))
Deny-ResetMutation 'unknown register' $registers ($inventory.Replace($first[5],'other'))
Deny-ResetMutation 'duplicate register' $registers ($inventory.Replace($first[5],$first[6]))
Deny-ResetMutation 'wrong TSV header' $results ($table.Replace('slackNs','delayNs'))
Deny-ResetMutation 'missing row' $results ($lines[0..23] -join $nl)
Deny-ResetMutation 'duplicated combination' $results ($table.Replace($lines[2],$lines[1]))
Deny-ResetMutation 'extra field' $results ($table.Replace($lines[1],$lines[1]+$tab+'extra'))
function Deny-ResetField([string]$Label,[int]$Index,[int]$Column,[string]$Value) {
    $fields=$lines[$Index].Split($tab)
    $fields[$Column]=$Value
    Deny-ResetMutation $Label $results ($table.Replace($lines[$Index],($fields -join $tab)))
}
Deny-ResetField 'wrong corner' 1 1 $second[1]
Deny-ResetField 'wrong pair' 1 2 '2'
Deny-ResetField 'wrong source' 1 5 'other_source'
Deny-ResetField 'different capture' 1 6 $pairs[1].to
Deny-ResetField 'wrong launch clock' 1 7 'slow'
Deny-ResetField 'wrong latch clock' 1 8 'slow'
Deny-ResetField 'different slack' 1 9 '999.000'
Deny-ResetField 'different relationship' 1 10 '99.000'
Deny-ResetField 'redirected report' 1 11 ('../'+$first[11])
Deny-ResetField 'invented missing endpoint' 1 4 'missing_endpoint'
Deny-ResetField 'exclusion as timed' 3 4 'timed'
Deny-ResetField 'timed as exclusion' 1 4 'false_path'

$timed=Join-Path $copy $first[11]
$empty=Join-Path $copy $first[11].Replace('-timed.rpt','-false_path.rpt')
$cutFile=Join-Path $copy ($lines[3].Split($tab)[11])
$body=[IO.File]::ReadAllText($timed)
$blank=[IO.File]::ReadAllText($empty)
foreach ($file in $timed,$empty,$cutFile,$registers,$request,$results,$log) {
    Deny-ResetMutation "missing $([IO.Path]::GetFileName($file))" $file $null
}
Deny-ResetMutation 'missing native path' $timed $blank
Deny-ResetMutation 'missing excluded path' $cutFile $blank
Deny-ResetMutation 'empty report damaged' $empty ($blank.Replace('Nothing to report.',''))
Deny-ResetMutation 'cross corner report' $timed ($body.Replace($first[1],$second[1]))
Deny-ResetMutation 'cross clock command' $timed ($body.Replace('-to_clock [get_clocks {core}]','-to_clock [get_clocks {slow}]'))
Deny-ResetMutation 'duplicate model' $timed ($body+$nl+'Delay Model:'+$nl+'    '+$second[1])
Deny-ResetMutation 'duplicate command' $timed ($body+$nl+'Tcl Command:'+$nl+'    report_timing -setup')
Deny-ResetMutation 'wrong violation count' $timed ($body.Replace('(0 violated)','(1 violated)'))
Deny-ResetMutation 'two paths claimed' $timed ($body.Replace('Found 1 recovery','Found 2 recovery'))
Deny-ResetMutation 'summary only' $timed ($body.Substring(0,$body.IndexOf('Path #1:')))
Deny-ResetMutation 'wrong detail check' $timed ($body.Replace('Path #1: Recovery','Path #1: Removal'))
Deny-ResetMutation 'wrong detail clock' $timed ($body -creplace '(?m)^(; Launch Clock +; *)core','$1slow')
Deny-ResetMutation 'wrong detail endpoint' $timed ($body -creplace '(?m)^(; To Node +; *)capture\[0\]','$1capture[1]')
Deny-ResetMutation 'wrong relationship label' $timed ($body.Replace('Recovery Relationship','Removal Relationship'))
Deny-ResetMutation 'wrong relationship value' $timed ($body -creplace '(?m)^(; Recovery Relationship +; *)[\d.]+','${1}99.000')
Deny-ResetMutation 'broken slack arithmetic' $timed ($body -creplace '(?m)^(; Data Arrival Time +; *)[\d.]+','${1}99.000') 'arithmetic'
Deny-ResetMutation 'missing launch pin' $timed ($body.Replace($first[5]+'|q','wrong|q'))
Deny-ResetMutation 'data pin as async control' $timed ($body.Replace($first[6]+'|clrn',$first[6]+'|d')) 'physical'
Deny-ResetMutation 'cross hierarchy pin' $timed ($body.Replace($first[6]+'|clrn','other|'+$first[6]+'|clrn')) 'physical'
Deny-ResetMutation 'wrong clock pin' $timed ($body.Replace($first[6]+'|clk',$pairs[1].to+'|clk')) 'physical'
$other=$body.Replace('-timed.rpt','-false_path.rpt').Replace('1 recovery paths','1 recovery false paths').Replace('report_timing -recovery -file','report_timing -recovery -false_path -file')
Deny-ResetMutation 'simultaneously timed and excluded' $empty $other 'Ambiguous'
Confirm-ResetReplay
Write-Host "PASS $($rejected.Count) native evidence mutations rejected. Original and restored reports agree. $root"

$nestedPath="$root/project/nested/rtlcheck.json"
$nested=Get-Content -LiteralPath $nestedPath -Raw | ConvertFrom-Json -AsHashtable
$nested.synthesis.executable=$config.synthesis.executable
[IO.File]::WriteAllText($nestedPath,($nested | ConvertTo-Json -Depth 15))
$output=& ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $nestedPath -OutDir "$root/nested" -TimeoutSeconds 120 -Json
$nestedCode=$LASTEXITCODE
$run=($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 100
$paths=$run.initial.timing.resetPaths
if ($nestedCode -ne 0 -or $run.status -cne 'passed' -or $paths.timed -ne 12 -or $paths.checks.Count -ne 12) {
    throw "Nested release failed in $root. $($run.initial.diagnostic)"
}
foreach ($row in $paths.checks) {
    $body=[IO.File]::ReadAllText($row.reportPath)
    $lane=$row.id.Substring(4)
    $basePin="block|lanes[$lane].u|state"
    if (!$body.Contains('block|domain|stages[1]|q ') -or !$body.Contains("$($row.capturePin) ") -or
        $row.capturePin -cnotin "$basePin|clrn","$basePin|aload","$basePin|prn" -or
        !$body.Contains("block|lanes[$lane].u|state|clk ") -or ([regex]::Matches($body,'clock\[2\] \(INVERTED\)')).Count -ne 2 -or
        $row.relationshipNs -ne $(if($row.check -eq 'recovery'){20}else{0})){throw "Missing nested reset pins in $($row.reportPath)"}
}
Write-Host 'PASS Checks both falling clock edges and full register names with shortened hierarchical pin names'
