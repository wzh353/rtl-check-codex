#requires -Version 7.2
param([string]$EvidenceDir,[string]$ModelSimBin)
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3.0
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$project=Join-Path $kit 'examples/evaluation/async-fifo-flags'
$base=if ($EvidenceDir) {[IO.Path]::GetFullPath($EvidenceDir)} else {[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('gray-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-GrayJson($Path) { Get-Content -LiteralPath $Path -Raw|ConvertFrom-Json -AsHashtable }
function Invoke-GrayCheck([string]$Name,[scriptblock]$Edit) {
    $folder=Join-Path $root "$Name-input"
    Copy-Item -LiteralPath $project -Destination $folder -Recurse
    $config=Join-Path $folder 'gray.json'
    if ($Edit) {
        $settings=Read-GrayJson $config
        $null=& $Edit $settings
        [IO.File]::WriteAllText($config,($settings | ConvertTo-Json -Depth 18))
    }
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -TimeoutSeconds 120 -OutDir (Join-Path $root $Name) -Json
    $code=$LASTEXITCODE
    $run=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if ($code -or $run.status -cne 'passed' -or $run.initial.regressionsPassed -ne 2 -or
        $run.validation.status -cne 'passed' -or $run.validation.passedCount -ne 1) {
        throw "Gray assertions failed in $Name. $($run.runDirectory)"
    }
    return $run.waveformAcceptance
}
function Confirm-GrayCheck($Wave,[long]$Scale,[string]$Case) {
    if ($Wave.status -cne 'ready' -or $Wave.case -cne $Case -or $Wave.sampleCount -ne 71 -or
        $Wave.vcdEdgeChecks -ne 71 -or $Wave.vcdValueChecks -ne 645) {throw "Incomplete Gray trace. $($Wave.diagnostic)"}
    $ledger=Read-GrayJson $Wave.grayCrossingLedgerPath
    if ($ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $Wave.vcdPath).Hash -or $ledger.rtlSha256 -cne $Wave.rtlSha256 -or
        $ledger.testInputSha256 -cne $Wave.testInputSha256 -or $ledger.case -cne $Case -or $ledger.timescale -cne $Wave.timescale -or
        $ledger.sampling -cne 'pre_edge_and_settled' -or $ledger.crossings.Count -ne 2) {throw 'Gray ledger does not identify its replay.'}
    foreach ($index in 0,1) {
        $path=$ledger.crossings[$index]
        $s=$path.summary
        if ($s.status -cne 'matched' -or $path.width -ne 3 -or $path.events.Count -ne 66 -or
            $s.sourceEdges -ne @(33,38)[$index] -or $s.destinationEdges -ne @(38,33)[$index] -or
            $s.accepted -ne @(15,13)[$index] -or $s.blocked -ne @(5,24)[$index] -or $s.coincidentEdges -ne 8 -or
            $s.wraps -ne 1 -or $s.resets -ne 2 -or $s.resetsBetweenEdges -ne 1 -or $s.unknownTicks -or $s.mismatchTicks -or
            $s.skippedSamples -ne @(4,3)[$index] -or $s.multiBitSamples -ne $s.skippedSamples) {throw "Bad counts on $($s.id)."}
        foreach ($key in $s.psbase.Keys) { if ($Wave.grayCrossingSummaries[$index][$key] -cne $s[$key]) {throw "Summary mismatch $key."} }
        $events=@{}
        foreach ($row in $path.events) {
            $events.Add([long]($row.tick/$Scale),$row)
            if (($row.expected -join ',') -cne ($row.after -join ',') -or $row.status -cne 'matched') {throw 'Expected and actual stages differ.'}
        }
        $jump=@(290,350)[$index]
        $next=$events[[long]($jump+10)]
        $first=$events[[long]$jump]
        if (!$first.legalSkip -or $first.changedBits -ne 3 -or $first.sourceSteps -ne 3 -or
            ($first.before -join ',') -cne '000,111,111' -or ($first.after -join ',') -cne '000,000,111' -or
            ($first.stagePositions -join ',') -cne '8,5' -or ($next.stagePositions -join ',') -cne '8,8' -or
            $next.stageCaptureTicks[1] -ne $jump*$Scale -or $next.stageCaptureTicks[0] -ne ($jump+10)*$Scale) {
            throw "Wrong destination skip chronology at $jump ns."
        }
        foreach ($t in 530L,540L) {
            $row=$events[$t]
            if (!$row.accepted -or !$row.destinationEdge -or $row.before[0] -ceq $row.after[0] -or
                $row.before[0] -cne $row.after[1] -or $row.before[1] -cne $row.after[2]) {throw 'Coincident edge consumed a new source value.'}
        }
        if ($events[550L].accepted -ne $false -or $events[555L].sourceEdge -or $events[555L].destinationEdge -or
            $events[555L].reset -cne '0' -or ($events[555L].after -join ',') -cne '000,000,000' -or
            ($events[555L].stageCaptureTicks -join ',') -cne ',' -or $events[557L].reset -cne '1' -or
            $events[570L].capturePosition -ne 0 -or $events[570L].epoch -ne 2 -or $null -ne $events[570L].previousCaptureTick) {
            throw 'Missing stopped-clock reset pulse or stale sampling history.'
        }
    }
    $lines=[IO.File]::ReadAllLines($Wave.stimulusPath)
    if (!($lines -clike '*290 ns*111 → 000*') -or !($lines -clike '*350 ns*111 → 000*') -or
        !($lines -clike '*](gray-crossings.json)*')) {throw 'Missing Gray explanation.'}
    return $ledger
}

$wave=Invoke-GrayCheck 'icarus'
$data=Confirm-GrayCheck $wave 1000 'gray-bursts'
Write-Host 'PASS Binds two directions, 71 edge checks, seven legal multi-bit jumps and a stopped-clock reset to the VCD'
$low=Invoke-GrayCheck 'low' {param($cfg) $cfg.waveformAcceptance.regression='gray-low'}
$lowData=Confirm-GrayCheck $low 1000 'gray-low'
if ($low.testInputSha256 -ceq $wave.testInputSha256) { throw 'The two parameter sets must have different digests.' }
Write-Host 'PASS Retains the reset pulse regardless of the level of both stopped clocks'
if ($ModelSimBin) {
    $native=Invoke-GrayCheck 'modelsim' {param($cfg) $cfg.simulator=@{engine='modelsim';binDirectory=(Resolve-Path $ModelSimBin).Path}}
    $other=Confirm-GrayCheck $native 1000000 'gray-bursts'
    if ($wave.timescale -cne '1ps' -or $native.timescale -cne '1fs') {throw 'Unexpected timescales.'}
    foreach ($index in 0,1) {
        $rows=$data.crossings[$index].events
        for ($i=0; $i -lt $rows.Count; $i++) {
            $a=$rows[$i]
            $b=$other.crossings[$index].events[$i]
            foreach ($key in $a.psbase.Keys) {
                if ($key -cin 'tick','previousCaptureTick','stageCaptureTicks') {
                    $ticks=@(foreach ($value in @($b[$key])) { if ($null -eq $value) {'-'} else {[decimal]$value/1000} })
                    $baseline=@(foreach ($value in @($a[$key])) {if ($null -eq $value) {'-'} else {[decimal]$value}})
                    if (($ticks -join ',') -cne ($baseline -join ',')) {throw "Time differs in $key at row $i."}
                } elseif ((ConvertTo-Json -InputObject $a[$key] -Compress) -cne (ConvertTo-Json -InputObject $b[$key] -Compress)) {
                    throw "Gray $key differs at row $i."
                }
            }
        }
    }
    Write-Host 'PASS Compares every timestamp, stage and origin in both simulators independently of same-tick assertion order'
}
$wrong=Invoke-GrayCheck 'reversed' {param($cfg)
    $rule=$cfg.waveformAcceptance.grayCrossings[0]
    [array]::Reverse($rule.stages)
    $cfg.waveformAcceptance.grayCrossings=@($rule)
}
$reverse=(Read-GrayJson $wrong.grayCrossingLedgerPath).crossings[0]
$first=$reverse.events|Where-Object status -eq 'mismatch'|Select-Object -First 1
if ($wrong.status -cne 'ready' -or $wrong.grayCrossingSummaries.Count -ne 1 -or $reverse.summary.status -cne 'mismatch' -or
    $first.tick -ne 70000 -or $first.legalSkip -or $first.expected[1] -cne '110' -or $first.after[1] -cne '000' -or
    $null -ne $first.stageCaptureTicks[0]) {throw 'Wrong chain order was silently accepted.'}
Write-Host 'PASS Reports a reversed synchronizer at its first wrong edge without changing testbench acceptance'
$truncated=Invoke-GrayCheck 'truncated' {param($cfg) $cfg.waveformAcceptance.grayCrossings[0].sourceEdges=34}
if ($truncated.status -cne 'invalid_evidence' -or $truncated.diagnostic -cnotlike '*sourceEdges expected 34 but observed 33*' -or
    $null -ne $truncated.grayCrossingLedgerPath -or $null -ne $truncated.grayCrossingSummaries) {throw 'Wrong edge count published a ledger.'}
Write-Host 'PASS Refuses incomplete observation windows'

$cfg=(Read-GrayJson (Join-Path $project 'gray.json')).waveformAcceptance
$edges=@{write=$cfg.locations.write.vcdSampleEdge;read=$cfg.locations.read.vcdSampleEdge}
foreach ($edit in @(
    {param($a) $a[0].request='missing'}, {param($a) $a[1].id=$a[0].id}, {param($a) $a[1].extra=1},
    {param($a) $a[0].destinationLocation='write'}, {param($a) $a[1].sourceLocation='missing'},
    {param($a) $a[0].stages=@($a[0].stages[0])}, {param($a) $a[1].stages[0]=$a[1].pointer},
    {param($a) $a[0].sourceEdges=0}, {param($a) $a[0].destinationEdges='38'}, {param($a) $a[0].reset.active=$false}
)) {
    $rules=(Read-GrayJson (Join-Path $project 'gray.json')).waveformAcceptance.grayCrossings
    & $edit $rules
    try { Assert-RtlGrayCrossings $rules $edges $cfg.signals; throw 'Malformed mapping was accepted.' }
    catch {if ($_.Exception.Message -cnotlike 'grayCrossings*') {throw}}
}
Write-Host 'PASS Rejects duplicated, aliased, missing and malformed Gray pin mappings'

foreach ($width in 1..8) {
    $period=1 -shl $width
    $last=Get-RtlGrayCode 0 $width
    $seen=[Collections.Generic.HashSet[string]]::new()
    for ($k=1; $k -le $period; $k++) {
        $word=Get-RtlGrayCode $k $width
        $changes=0
        for ($j=0; $j -lt $width; $j++){ if ($word[$j] -cne $last[$j]) { $changes++ } }
        if ($changes -ne 1 -or !$seen.Add($word) -or (Get-RtlNextGrayWord $last) -cne $word) {throw "Invalid Gray cycle for width $width."}
        $last=$word
    }
    if ($last -cne ('0'*$width)) {throw 'Gray wrap is not zero.'}
}
Write-Host 'PASS Checks source adjacency and wrap independently at widths one through eight'

# Synthetic pre/settled snapshots stress the diagnostic only. No replay is edited.
function New-GrayProbe {
    $rule=@{id='probe';sourceLocation='s';destinationLocation='d';request='req';blocked='full'
        reset=@{signal='rst';active=0};pointer='p';stages=@('q1','q2')}
    $clocks=@{s=@{signal='s';edge='posedge'};d=@{signal='d';edge='posedge'}}
    $vars=@{}
    $levels=@{}
    foreach ($pin in 's','d','req','full','rst','p','q1','q2') {
        $width=if ($pin -cin 'p','q1','q2') {3} else {1}
        $vars[$pin]=@{id=$pin;width=$width}
        $levels[$pin]='0'*$width
    }
    $samples=@(foreach ($k in 1..12) { @{site='s';sampleTick=$k}; @{site='d';sampleTick=$k} })
    $state=New-RtlGrayWindow $rule $clocks @{samples=$samples} @{variables=$vars}
    return @{window=$state;levels=$levels;tick=0}
}
function Send-GrayProbe($Probe,[string]$Clocks,[hashtable]$Pins) {
    $before=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $levels=$Probe.levels
    $Probe.tick++
    foreach ($clock in 's','d') {
        $levels[$clock]='0'
        if ($Clocks.Contains($clock)) { $before[$clock]='0';$levels[$clock]='1' }
    }
    foreach ($p in $Pins.GetEnumerator()) {
        # Driven controls have settled before the edge. Only model actual
        # timestamp changes for registers and asynchronous reset.
        if ($p.Key -cin 'req','full') { $levels[$p.Key]=$p.Value; continue }
        if ($levels[$p.Key] -cne $p.Value) { $before[$p.Key]=$levels[$p.Key]; $levels[$p.Key]=$p.Value }
    }
    Add-RtlGrayTick $Probe.window $Probe.tick $levels $before ([Collections.Generic.HashSet[string]]::new())
}
foreach ($symbol in 'X','Z') {
    foreach ($candidate in '000','001','110') {
        $probe=New-GrayProbe
        Send-GrayProbe $probe 'sd' @{}
        Send-GrayProbe $probe '' @{rst='1'}
        Send-GrayProbe $probe 's' @{req=$symbol;p=$candidate}
        $row=$probe.window.events[-1]
        $want=if ($candidate -ceq '110') {'mismatch'} else {'inconclusive'}
        if ($row.status -cne $want -or $row.alternatives.Count -ne 2 -or $null -ne $probe.window.position) {
            throw 'Unknown acceptance hid an impossible move or restored an absolute position.'
        }
        Send-GrayProbe $probe 's' @{req='1';p='100'}
        if ($probe.window.events[-1].status -cne 'mismatch') {throw 'Local adjacency check stopped after lost absolute position.'}
    }
}
Write-Host 'PASS Excludes impossible pointer updates under X/Z without inventing an absolute source position'

$probe=New-GrayProbe
Send-GrayProbe $probe 'sd' @{}
Send-GrayProbe $probe '' @{rst='1'}
Send-GrayProbe $probe 's' @{req='1';p='001'}
Send-GrayProbe $probe 'd' @{q1='001'}
if ((Complete-RtlGrayWindow $probe.window).summary.status -cne 'inconclusive') {throw 'The last synchronizer stage was never exercised.'}
Send-GrayProbe $probe 'd' @{q2='001'}
if ((Complete-RtlGrayWindow $probe.window).summary.status -cne 'matched') {throw 'A complete synchronizer transfer was lost.'}
Send-GrayProbe $probe '' @{rst='X';q1='000'}
if ($probe.window.events[-1].status -cne 'mismatch' -or $null -ne $probe.window.lastCapture -or
    ($probe.window.events[-1].stageCaptureTicks -join ',') -cne ',') {throw 'A partial clear cannot follow a shared reset.'}
Send-GrayProbe $probe '' @{rst='0';p='000';q2='000'}
Send-GrayProbe $probe '' @{rst='1'}
Send-GrayProbe $probe 'd' @{}
if ($probe.window.events[-1].status -cne 'matched' -or $probe.window.events[-1].epoch -ne 2) { throw 'Did not re-lock after reset.' }
Write-Host 'PASS Requires a delivered update and evaluates shared asynchronous reset across all stages together'

$probe=New-GrayProbe
Send-GrayProbe $probe 'sd' @{}
Send-GrayProbe $probe '' @{rst='1'}
Send-GrayProbe $probe '' @{q1='001'}
if ($probe.window.events[-1].status -cne 'mismatch') {throw 'Off-clock stage changes must not be ignored.'}
try {
    Send-GrayProbe $probe 's' @{rst='0'}
    throw 'An ambiguous reset edge was accepted.'
} catch { if ($_.Exception.Message -cnotlike 'Ambiguous Gray reset*') {throw} }
Write-Host 'PASS Rejects same-tick reset races and detects register changes without a clock'

$concrete='000','001','011','010','110','111','101','100'
$patterns=@(foreach($x in '0','1','X','Z'){foreach($y in '0','1','X','Z'){foreach($z in '0','1','X','Z'){"$x$y$z"}}})
$matchesByPattern=@{}
foreach($bits in $patterns) { $matchesByPattern[$bits]=@($concrete -clike ($bits -creplace '[XZ]','?')) }
$valid=0
foreach($a in $patterns) {
    foreach($b in $patterns) {
        $possible=$false
        foreach($candidate in $matchesByPattern[$a]) {
            $next=$concrete[([array]::IndexOf($concrete,$candidate)+1)%8]
            if ($next -cin $matchesByPattern[$b]) { $possible=$true; break }
        }
        if ((Test-RtlGraySuccessorPossible $a $b) -ne $possible) {throw "Wrong successor classification $a -> $b."}
        if ($possible) { $valid++ }
    }
}
if ($valid -ne 2984) {throw 'Incomplete four-state coverage.'}
$probe=New-GrayProbe
Send-GrayProbe $probe 'sd' @{}
Send-GrayProbe $probe '' @{rst='1'}
Send-GrayProbe $probe 's' @{req='X';p='X00'}
Send-GrayProbe $probe 'sd' @{req='1';p='001';q1='100'}
if ($probe.window.events[-1].status -cne 'mismatch') {throw 'Coincident capture must constrain the old unknown bit.'}
Write-Host 'PASS Enumerates 4096 four-state pairs and checks the shared pre-edge source on simultaneous clocks'
Write-Host "Evidence $root"
