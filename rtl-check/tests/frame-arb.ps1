#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$root=[IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-frame-'+[guid]::NewGuid().ToString('N')))).FullName
function Read-Data([string]$File){Get-Content -LiteralPath $File -Raw|ConvertFrom-Json -AsHashtable}
function Invoke-Check([string]$Config,[int]$Expected){
    $raw=pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Config -OutDir $root -TimeoutSeconds 60 -Json
    $rc=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($rc -ne $Expected){throw "Unexpected check exit $rc for $Config. $($r.error) $($r.initial.diagnostic)"}
    $r
}
function Invoke-Matrix {
    $raw=pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -ReuseControls -Parallelism 2 -OutDir $root -Json
    $rc=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($rc -ne 0 -or $r.metrics.controlsPassed -ne 20 -or $r.metrics.controlRuns -ne 5 -or $r.metrics.modelCalls){throw "Invalid receiver profiles: $($r.error)"}
    $r
}
try {
    $source=Join-Path $kit 'examples/evaluation'
    $fixture=Join-Path $root 'frame-arb'
    Copy-Item -LiteralPath (Join-Path $source 'frame-arb') -Destination $fixture -Recurse
    $manifest=Join-Path $root 'frame-arb.json'
    Copy-Item -LiteralPath (Join-Path $source 'frame-arb.json') -Destination $manifest
    $config=Join-Path $fixture 'rtlcheck.json'
    $check=Invoke-Check $config 0
    $w=$check.waveformAcceptance
    $table=Get-Content -LiteralPath $w.stimulusPath -Raw
    $ledger=$check.validation.cases[0].check.simulate.stdout
    if($check.validation.passedCount -ne 2 -or !(Select-String -LiteralPath $ledger -Pattern 'HISTORIES 128 BEATS 1536 FRAMES 768 GAPS [1-9]\d* BLOCKED_TAILS [1-9]\d* CONTESTED [1-9]\d*' -Quiet)){
        throw 'Independent packet ledger or in-frame reset did not execute.'
    }
    Write-Host 'PASS Drains 128 distinct schedules through a per-packet ledger and resets a stalled partial frame'
    if($w.status -cne 'ready' -or $w.vcdValueChecks -ne 99 -or $w.vcdEventChecks -ne 9 -or $w.vcdDriveChecks -ne 9 -or
       $w.maskedExpectedValues -ne 4 -or $w.unspecifiedExpectedBits -ne 5 -or
       $table -notmatch '\| A gap B waiting \| 20 ns \| 25 ns \|[^\r\n]*m_data=未指定, s_ready=0\? \|' -or
       $table -notmatch '\| idle \|[^\r\n]*s_ready=未指定 \|' -or !(Test-Path -LiteralPath $w.gtkwPath)){throw 'Bad bit mask or waveform accounting.'}
    $events=Read-Data $w.eventSamplesPath
    $tail=$events|Where-Object tick -EQ 65000
    if($tail.values.'frame_arb_tb.m_src' -cne '0' -or $tail.values.'frame_arb_tb.m_data' -cne '00110010' -or
       $tail.settledDifferences.'frame_arb_tb.m_src' -cne '1' -or $tail.settledDifferences.'frame_arb_tb.m_data' -cne '11000001'){
        throw 'Accepted tail and the next owner presented at the same timestamp were confused.'
    }
    Write-Host 'PASS Checks all nine assertion events, their partial ready expectations and the accepted tail before owner handoff'
    $icarus=Invoke-Matrix
    $rows=@('survived,public_detected,public_detected,public_detected,validation_only',
        'survived,survived,survived,public_detected,validation_only',
        'survived,survived,public_detected,survived,validation_only',
        'survived,public_detected,public_detected,public_detected,validation_only')
    for($i=0;$i -lt $rows.Count;$i++){if(($icarus.profileComparison.rows[$i].outcomes.psbase.Values -join ',') -cne $rows[$i]){throw "Unexpected packet detection profile $i."}}
    Write-Host 'PASS Distinguishes per-source order, packet continuity, valid gaps, stalled last and independent detection on four faults'
    if($ModelSimBin){
        $settings=Read-Data $config
        $settings.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}
        [IO.File]::WriteAllText($config,($settings|ConvertTo-Json -Depth 14))
        $ms=Invoke-Matrix
        for($i=0;$i -lt 20;$i++){
            $a=$icarus.cases[$i];$b=$ms.cases[$i]
            if($a.id -cne $b.id -or $a.detection.outcome -cne $b.detection.outcome -or $a.observedFailure.message -cne $b.observedFailure.message -or
               $a.faultRtlSha256 -cne $b.faultRtlSha256 -or (Read-Data $b.fault.reportPath).initial.engine -cne 'modelsim'){throw "ModelSim disagrees on $($a.id)."}
        }
        Write-Host 'PASS ModelSim reproduces all twenty Icarus classifications on the same mutated source snapshots'
    }
    if(!$Yosys){try{$Yosys=Find-RtlYosys ''}catch{Write-Host 'SKIP Frame properties require Yosys';return}}
    $formalConfig=Join-Path $fixture 'formal.json'
    $s=Read-Data $formalConfig;$s.formal.executable=$Yosys
    [IO.File]::WriteAllText($formalConfig,($s|ConvertTo-Json -Depth 12))
    $proof=(Invoke-Check $formalConfig 0).initial.formal
    if($proof.reachedCount -ne 6 -or $proof.reachedCoverCount -ne 2){throw 'Missing packet property or scenario.'}
    foreach($cover in $proof.covers){
        $steps=Read-Data $cover.stepsPath
        if($steps.Count -lt 5 -or $steps[-1].inputs.s_valid -cne '11' -or $steps[-1].inputs.m_ready -cne '1' -or $steps[-1].outputs.m_valid -cne '1'){
            throw "Incomplete frame witness $($cover.id)."
        }
        if($cover.id -ceq 'returns_after_gap'){
            if($steps[-2].outputs.m_valid -cne '0' -or $steps[-3].outputs.m_valid -cne '0' -or $steps[-1].outputs.m_last -cne '1'){throw 'Missing the two gap frames.'}
        }else{
            if($steps[-3].inputs.m_ready -cne '0' -or $steps[-3].outputs.m_last -cne '1' -or $steps[-2].inputs.m_ready -cne '1' -or
               $steps[-2].outputs.m_last -cne '1' -or $steps[-1].outputs.m_src -ceq $steps[-2].outputs.m_src){throw 'No accepted last before handoff.'}
        }
    }
    Write-Host 'PASS Reaches six safety assertions and witnesses a two-cycle frame gap and a stalled multi-beat tail'
    foreach($case in (Read-Data $manifest).cases){
        $file=Join-Path $fixture 'frame_arb.sv'
        $rtl=[IO.File]::ReadAllText((Join-Path $source 'frame-arb/frame_arb.sv'))
        foreach($change in $case.mutations){$rtl=$rtl.Replace($change.before,$change.after)}
        [IO.File]::WriteAllText($file,$rtl)
        $bad=(Invoke-Check $formalConfig 1).initial.formal
        if($bad.reason -cne 'assertion_failed' -or !$bad.violations.Count -or !(Test-Path -LiteralPath $bad.stepsPath)){throw "Missing native assertion counterexample for $($case.id)."}
    }
    Write-Host 'PASS Produces native assertion counterexamples for all four designs that passed per-source word accounting'
} finally {
    $path=[IO.Path]::GetFullPath($root)
    if([IO.Path]::GetDirectoryName($path) -ceq $temp -and [IO.Path]::GetFileName($path) -cmatch '^rtl-frame-[0-9a-f]{32}$'){Remove-Item -LiteralPath $path -Recurse -Force}
}
