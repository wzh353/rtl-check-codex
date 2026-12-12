#requires -Version 7.2
param([string]$GowinShell,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
if(-not $GowinShell){$tool=Get-Command gw_sh -CommandType Application -ErrorAction SilentlyContinue|Select-Object -First 1;if($tool){$GowinShell=$tool.Source}}
if(-not $GowinShell -or -not [IO.File]::Exists($GowinShell)){Write-Host 'SKIP Gowin RAM integration requires gw_sh.';exit 0}
$base=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-gwram-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$previousPath=$env:PATH
function Read-Json($File){Get-Content -LiteralPath $File -Raw|ConvertFrom-Json -AsHashtable}
function Invoke-Case($Config,$Id,$Expected,[string]$Mode='check'){
    $raw=pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') $Mode -Config $Config -OutDir (Join-Path $root $Id) -TimeoutSeconds 90 -Json
    $code=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne $Expected){throw "Unexpected $Mode result $code for $Id. $($r.error) $($r.runDirectory)"}
    $r
}
function Confirm-Fit($Fit,[int]$Used){
    $ram=$Fit.ramBlocks; $row=$ram.counts.BSRAM
    if($row.used -ne $Used -or $ram.placements.Count -ne $Used -or (Get-FileHash -LiteralPath $Fit.placementPath).Hash -cne $ram.placementSha256){throw 'Unbound Gowin placement evidence.'}
    if($Used){
        if($row.source -cne 'pnr_report' -or $row.available -ne 26 -or ([IO.File]::ReadAllLines($Fit.reportPath)[$row.line-1]).Trim() -cne $row.text){throw 'Unbound Gowin resource row.'}
        $lines=[IO.File]::ReadAllLines($Fit.placementPath)
        foreach($p in $ram.placements){if($lines[$p.line-1].Trim() -cne $p.text){throw 'Unbound placed site.'}}
    }elseif($row.source -cne 'post_place' -or $null -ne $row.line -or $null -ne $row.available -or $ram.ram16.used -ne 64){throw 'Missing sparse hardware evidence.'}
}
try{
    $env:PATH=(Split-Path -Parent $GowinShell)+[IO.Path]::PathSeparator+$previousPath
    $example=Join-Path $kit 'examples/evaluation/gowin-line-store'
    $raw=pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest (Join-Path $kit 'examples/evaluation/gowin-line-store.json') -Mode check -Parallelism 2 -ReuseControls -TimeoutSeconds 90 -OutDir (Join-Path $root 'evaluation') -Json
    $code=$LASTEXITCODE; $ev=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -or $ev.metrics.controlRuns -ne 1 -or $ev.metrics.faultsAtExpectedStage -ne 3){throw "Gowin RAM calibration failed at $($ev.runDirectory)."}
    $healthy=Read-Json $ev.cases[0].control.reportPath
    Confirm-Fit $healthy.initial.fit 1
    if($healthy.initial.stage -cne 'fit' -or $null -ne $healthy.initial.timing -or -not (Select-String -LiteralPath $healthy.validation.cases[0].check.simulate.stdout -SimpleMatch 'LINE_MATRIX bytes=512 writes=384 comparisons=1792' -Quiet)){throw 'Missing fitted line-store or full byte sweep.'}
    Write-Host 'PASS Fits a dual-clock word-write byte-read memory into one BSRAM without a timing policy'
    $w=$healthy.waveformAcceptance
    if($w.status -cne 'ready' -or $w.sampleCount -ne 5 -or $w.vcdValueChecks -ne 30 -or
       -not (Select-String -LiteralPath $w.stimulusPath -Pattern '^\| Disabled read holds the selected byte \| 71 ns \| 79 ns .*pixel_en=0, byte_addr=310 \| pixel=133 \| pixel=133' -Quiet)){throw 'Incorrect held pixel replay.'}
    Write-Host 'PASS Replays the disabled read at its actual 79 ns assertion with the previously selected high byte'
    $faults=@{}
    foreach($case in $ev.cases){
        $r=Read-Json $case.fault.reportPath
        $faults[$case.id]=$case.fault.reportPath
        if($case.id -ceq 'unregistered-byte-select'){
            if($case.observedFailure.assertion.file -cne 'line_tb.sv' -or $r.initial.stage -cne 'simulate'){throw 'Missing original pixel assertion.'}
            continue
        }
        $used=if($case.id -ceq 'split-word-space'){2}else{0}
        Confirm-Fit $r.initial.fit $used
        if($r.initial.fit.reason -cne 'ram_block_limit' -or -not (Select-String -LiteralPath $r.initial.simulate.stdout -Pattern '^LINE_PASS$' -Quiet)){throw 'Unexpected hardware classification.'}
        $copy=Join-Path $root ('copy-'+$case.id)
        Copy-Item -LiteralPath (Split-Path -Parent $case.faultConfig) -Destination $copy -Recurse
        $path=Join-Path $copy 'rtlcheck.json'; $cfg=Read-Json $path
        $cfg.synthesis.ramBlocks.BSRAM=@{min=$used;max=$used}
        [IO.File]::WriteAllText($path,($cfg|ConvertTo-Json -Depth 10))
        $same=Invoke-Case $path ('functional-'+$case.id) 0
        if(-not (Select-String -LiteralPath $same.validation.cases[0].check.simulate.stdout -SimpleMatch 'LINE_MATRIX bytes=512 writes=384 comparisons=1792' -Quiet)){throw 'Memory mutation changed the functional sweep.'}
    }
    Write-Host 'PASS Detects the native two-block and zero-block layouts although both pass 1792 output comparisons'
    Write-Host 'PASS A live byte-select wiring bug fails in the public RTL testbench'
    $project=Join-Path $root 'policy';Copy-Item -LiteralPath $example -Destination $project -Recurse
    $path=Join-Path $project 'rtlcheck.json';$cfg=Read-Json $path
    $cfg.synthesis.ramBlocks.BSRAM=@{min=27}
    [IO.File]::WriteAllText($path,($cfg|ConvertTo-Json -Depth 10))
    $over=Invoke-Case $path 'capacity' 2 repair
    if($over.initial.fit.reason -cne 'ram_block_capacity' -or $over.attempts.Count){throw 'The impossible budget should stop before model invocation.'}
    Write-Host 'PASS A minimum above the measured device capacity stops before repair'
    $cfg.synthesis.ramBlocks.BSRAM=@{max=0}
    $cfg.synthesis.constraintFiles=@('pixel.sdc')
    [IO.File]::WriteAllText((Join-Path $project 'pixel.sdc'),'create_clock -name pixel -period 14 [get_ports {pixel_clk}]')
    $cfg.synthesis.timing=@{clocks=@{pixel=14};minSetupSlackNs=0;minHoldSlackNs=0}
    [IO.File]::WriteAllText($path,($cfg|ConvertTo-Json -Depth 10))
    $ordered=Invoke-Case $path 'memory-before-timing' 1
    if($ordered.initial.stage -cne 'fit' -or $ordered.initial.fit.reason -cne 'ram_block_limit' -or $ordered.initial.timing){throw 'Timing overwrote a measured RAM failure.'}
    Write-Host 'PASS A failed RAM requirement keeps its fit verdict when timing is also requested'
    $cfg.synthesis.implementation=$false
    [IO.File]::WriteAllText($path,($cfg|ConvertTo-Json -Depth 10))
    $conflict=Invoke-Case $path 'conflict' 2
    if($conflict.initial -or $conflict.error -notmatch 'RAM block limits require place and route'){throw 'Explicit contradictory stage selection was dropped.'}
    Write-Host 'PASS Rejects an explicit synthesis-only flow paired with a placed-resource requirement'
    if($EvidenceDir){[IO.File]::WriteAllText((Join-Path $root 'evidence.json'),(@{healthy=$ev.cases[0].control.reportPath;faults=$faults;waveform=$w.stimulusPath;capacity=(Join-Path $over.runDirectory 'summary.json');combined=(Join-Path $ordered.runDirectory 'summary.json')}|ConvertTo-Json -Depth 6))}
}finally{
    $env:PATH=$previousPath
    if(-not $EvidenceDir -and [IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and [IO.Path]::GetFileName($root) -match '^rtl-gwram-[0-9a-f]{8}$'){[IO.Directory]::Delete($root,$true)}
}
