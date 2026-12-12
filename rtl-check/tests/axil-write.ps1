#requires -Version 7.2
param([string]$ModelSimBin,[string]$Yosys)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\')
$root=[IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-axil-'+[guid]::NewGuid().ToString('N')))).FullName
$source=Join-Path $kit 'examples/evaluation'
$fixture=Join-Path $root 'axil-write'
Copy-Item -LiteralPath (Join-Path $source 'axil-write') -Destination $fixture -Recurse
$manifest=Join-Path $root 'axil-write.json'
Copy-Item -LiteralPath (Join-Path $source 'axil-write.json') -Destination $manifest
$config=Join-Path $fixture 'rtlcheck.json'
function Read-Data([string]$Path){Get-Content -Raw -LiteralPath $Path|ConvertFrom-Json -AsHashtable}
function Run-Check([string]$Path,[int]$ExitCode=0){
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Path -OutDir (Join-Path $root 'runs') -TimeoutSeconds 90 -Json
    $code=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne $ExitCode){throw "Unexpected check exit $code. $($r.error) $($r.initial.diagnostic)"}
    $r
}
function Run-Matrix {
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -ReuseControls -Parallelism 2 -OutDir (Join-Path $root 'audits') -Json
    $code=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne 0 -or $r.metrics.controlsPassed -ne 30 -or $r.metrics.controlRuns -ne 6 -or $r.metrics.modelCalls){throw "Invalid split-channel profiles: $($r.error)"}
    $r
}
function Assert-Invalid($Run,[string]$Pattern){
    $w=$Run.waveformAcceptance
    if($Run.status -cne 'passed' -or $w.status -cne 'invalid_evidence' -or $w.handshakeLedgerPath -or $w.handshakeCounts -or
        $w.vcdPath -or $w.gtkwPath -or $w.stimulusPath -or $w.diagnostic -notmatch $Pattern -or !(Test-Path -LiteralPath $w.diagnosticVcdPath)){
        throw "Invalid evidence published or wrong diagnosis: $($w.diagnostic)"
    }
}
try{
    $good=Run-Check $config
    $w=$good.waveformAcceptance
    $hidden=$good.validation.cases[0].check.simulate.stdout
    if($good.validation.status -cne 'passed' -or !(Select-String -LiteralPath $hidden -SimpleMatch 'writes=1024 resets_with_pending=64' -Quiet)){throw 'Independent scoreboard did not drain.'}
    $ledger=Read-Data $w.handshakeLedgerPath
    $b=@($ledger.samples|Where-Object {$_.channels.B -ceq 'transfer'})
    if($w.status -cne 'ready' -or $w.sampleCount -ne 15 -or $w.vcdEdgeChecks -ne 15 -or $w.vcdValueChecks -ne 195 -or
        $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $w.vcdPath).Hash -or $ledger.rtlSha256 -cne $w.rtlSha256 -or
        $ledger.testInputSha256 -cne $w.testInputSha256 -or $ledger.timescale -cne '1ps' -or $ledger.firstTick -ne 15000 -or $ledger.lastTick -ne 155000 -or
        ($b.ForEach({$_.tick}) -join ',') -cne '85000,95000,155000' -or ($b.ForEach({$_.pins.'axil_tb.bresp'}) -join ',') -cne '00,10,00' -or
        $ledger.counts.AW.transfers -ne 4 -or $ledger.counts.W.transfers -ne 3 -or $ledger.counts.B.transfers -ne 3 -or
        $ledger.samples[10].channels.W -cne 'reset' -or $ledger.samples[10].pins.'axil_tb.wvalid' -cne '1' -or
        !(Select-String -LiteralPath $w.stimulusPath -SimpleMatch '(handshakes.json)' -Quiet)){throw 'Incorrect split-channel edge evidence.'}
    $table=@(Get-Content -LiteralPath $w.stimulusPath|Where-Object {$_ -match '^\| [^|]+ \| \d+ ns \| \d+ ns \|'})
    if($table.Count -ne 15){throw 'Expected fifteen assertion rows in stimulus.md.'}
    for($i=0;$i -lt $table.Count;$i++){
        $row=$ledger.samples[$i]
        $fields=$table[$i].Split('|')
        $measured=[Convert]::ToInt32($row.pins.'axil_tb.bresp',2)
        $expected=if($row.pins.'axil_tb.bvalid' -ceq '1'){$measured}else{'未指定'}
        if(!$fields[5].Trim().EndsWith("bresp=$expected") -or !$fields[6].Trim().EndsWith("bresp=$measured")){
            throw "Response expectation or measurement missing at tick $($row.tick)."
        }
    }
    Write-Host 'PASS Checks 1024 writes and 64 resets with pending traffic; binds every response expectation and the fifteen-edge ledger to the VCD'

    $tb=Join-Path $fixture 'axil_tb.sv'
    $original=[IO.File]::ReadAllText($tb)
    $fourState=$original.Replace('input bit reset_n, av','input logic reset_n, av').Replace('input bit wv','input logic wv')
    $fourState=$fourState.Replace('step("AW1 buffered",1,0,8,0','step("AW1 buffered",1,1''bx,8,1''bz')
    $fourState=$fourState.Replace('step("W1 joins",1,0,8,1,D,5','step("W1 joins",1,0,8,1,32''hzz22xx44,5')
    $fourState=$fourState.Replace('step("B1 retires commit second",1,','step("B1 retires commit second",1''bx,')
    [IO.File]::WriteAllText($tb,$fourState)
    $unknown=Read-Data (Run-Check $config).waveformAcceptance.handshakeLedgerPath
    if($unknown.samples[1].channels.AW -cne 'noTransfer' -or $unknown.samples[1].channels.W -cne 'indeterminate' -or
       $unknown.samples[1].pins.'axil_tb.wvalid' -cne 'Z' -or $unknown.samples[2].channels.W -cne 'transfer' -or
       $unknown.samples[2].pins.'axil_tb.wdata' -cne 'ZZZZZZZZ00100010XXXXXXXX01000100' -or
       $unknown.samples[7].channels.B -cne 'indeterminate' -or $unknown.counts.B.transfers -ne 2 -or $unknown.counts.B.indeterminate -ne 1){throw 'Unknown controls or masked payload were coerced.'}
    [IO.File]::WriteAllText($tb,$original)
    Write-Host 'PASS Preserves X/Z on transferred payload, distinguishes a known zero from an ambiguous handshake and handles unknown reset'

    $obs=Join-Path $fixture 'axil_observer.sv'
    $observer=[IO.File]::ReadAllText($obs)
    [IO.File]::WriteAllText($obs,$observer.Replace('always @(axil_tb.checked) begin','always @(axil_tb.checked) if (axil_tb.scene != "second pair waits") begin'))
    Assert-Invalid (Run-Check $config) 'Missing handshake sample.*75000'
    $duplicate=[regex]::Replace($observer,'(?s)\$display\("RTL_WAVE_SAMPLE.*?\);',{param($m) $m.Value+[Environment]::NewLine+$m.Value})
    [IO.File]::WriteAllText($obs,$duplicate)
    Assert-Invalid (Run-Check $config) 'Duplicate handshake sample at tick 15000'
    [IO.File]::WriteAllText($obs,$observer)
    Write-Host 'PASS Withholds all acceptance artifacts when a sample between the first and last edges is missing or duplicated'

    $settings=Read-Data $config
    $settings.waveformAcceptance.handshakes.channels.AW.ready='axil_tb.awaddr'
    [IO.File]::WriteAllText($config,($settings|ConvertTo-Json -Depth 15))
    Assert-Invalid (Run-Check $config) 'awaddr.*must be scalar'
    $settings.waveformAcceptance.handshakes.channels.AW.ready='axil_tb.awready'
    $settings.waveformAcceptance.handshakes.channels.AW.payload=@('axil_tb.awaddr','axil_tb.awaddr')
    [IO.File]::WriteAllText($config,($settings|ConvertTo-Json -Depth 15))
    if((Run-Check $config 2).error -notmatch 'duplicate handshake payload'){throw 'Duplicate payload accepted.'}
    $settings.waveformAcceptance.handshakes.channels.AW.Remove('payload')
    $settings.waveformAcceptance.handshakes.channels['Keys']=$settings.waveformAcceptance.handshakes.channels.AW
    $settings.waveformAcceptance.handshakes.channels.Remove('AW')
    $settings.waveformAcceptance.handshakes.Remove('reset')
    [IO.File]::WriteAllText($config,($settings|ConvertTo-Json -Depth 15))
    $free=Read-Data (Run-Check $config).waveformAcceptance.handshakeLedgerPath
    if($free.samples[10].channels.W -cne 'transfer' -or $free.counts.W.transfers -ne 4 -or $free.counts['Keys'].transfers -ne 4 -or $free.samples[0].pins.Contains('axil_tb.awaddr')){throw 'Optional reset or payload ignored.'}
    Copy-Item -LiteralPath (Join-Path $source 'axil-write/rtlcheck.json') -Destination $config -Force
    Write-Host 'PASS Rejects non-scalar controls and duplicate payloads; accepts channels without reset or payload'

    $matrix=Run-Matrix
    $detectors=@('address-leads','data-leads','b-stalled','address-leads,data-leads','zero')
    for($j=0;$j -lt $detectors.Count;$j++){
        $row=$matrix.profileComparison.rows[$j].outcomes
        $public=@($row.Keys|Where-Object {$row[$_] -ceq 'public_detected'})
        if($row.together -cne 'survived' -or $row.independent -cne 'validation_only' -or ($public -join ',') -cne $detectors[$j]){throw "Unexpected profile $j."}
    }
    Write-Host 'PASS Classifies all five mutants across simultaneous, split, backpressured, zero-strobe and independent profiles'
    if($ModelSimBin){
        $settings=Read-Data $config
        $settings.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}
        [IO.File]::WriteAllText($config,($settings|ConvertTo-Json -Depth 15))
        $ms=Run-Matrix
        for($j=0;$j -lt 30;$j++){
            $a=$matrix.cases[$j];$b=$ms.cases[$j]
            if($a.id -cne $b.id -or $a.detection.outcome -cne $b.detection.outcome -or $a.faultRtlSha256 -cne $b.faultRtlSha256 -or
                $a.observedFailure.message -cne $b.observedFailure.message -or (Read-Data $b.fault.reportPath).initial.engine -cne 'modelsim'){throw "ModelSim mismatch on $($a.id)."}
        }
        Write-Host 'PASS Reproduces all thirty mutation/profile classifications and first assertion messages on ModelSim'
    }
    if(!$Yosys){try{$Yosys=Find-RtlYosys ''}catch{Write-Host 'SKIP AXI write properties require Yosys';return}}
    $proofFile=Join-Path $fixture 'formal.json'
    $proofConfig=Read-Data $proofFile
    $proofConfig.formal.executable=$Yosys
    [IO.File]::WriteAllText($proofFile,($proofConfig|ConvertTo-Json -Depth 12))
    $proof=(Run-Check $proofFile).initial.formal
    if($proof.reachedCount -ne 6 -or $proof.reachedCoverCount -ne 2 -or $proof.depth -ne 8){throw 'Incomplete properties or covers.'}
    foreach($c in $proof.covers){
        $steps=Read-Data $c.stepsPath
        $last=$steps[-1]
        if($c.id -ceq 'w_before_aw'){
            if($last.outputs.wready -cne '0' -or $last.outputs.awready -cne '1' -or $last.inputs.awvalid -cne '1' -or $steps[-2].inputs.awvalid -cne '0'){throw 'No stored-W witness.'}
        }elseif($last.outputs.bvalid -cne '1' -or $last.outputs.bresp -cne '00' -or $last.inputs.bready -cne '1' -or $steps[-2].inputs.bready -cne '0'){throw 'No replacement-after-stall witness.'}
    }
    Write-Host 'PASS Reaches six bounded safety assertions for arbitrary byte lane and witnesses W-first and response replacement'
    $design=Join-Path $fixture 'axil_write.sv'
    $gold=[IO.File]::ReadAllText($design)
    foreach($case in (Read-Data $manifest).cases){
        $m=$case.mutations[0]
        [IO.File]::WriteAllText($design,$gold.Replace($m.before,$m.after))
        $bad=(Run-Check $proofFile 1).initial.formal
        if($bad.reason -cne 'assertion_failed' -or !$bad.violations.Count -or !(Test-Path -LiteralPath $bad.stepsPath)){throw "No concrete counterexample for $($case.id)."}
    }
    Write-Host 'PASS Finds a native counterexample for every design that passed the simultaneous-only test'
}finally{
    $path=[IO.Path]::GetFullPath($root)
    if([IO.Path]::GetDirectoryName($path) -ceq $temp -and [IO.Path]::GetFileName($path) -cmatch '^rtl-axil-[0-9a-f]{32}$'){Remove-Item -LiteralPath $path -Recurse -Force}
}
