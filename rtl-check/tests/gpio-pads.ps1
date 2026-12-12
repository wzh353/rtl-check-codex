#requires -Version 7.2
param([string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
$examples=Join-Path $kit 'examples/evaluation'
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$base=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{$temp}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-pad-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
try {
    $project=Join-Path $root 'gpio-pads'
    Copy-Item -LiteralPath (Join-Path $examples 'gpio-pads') -Destination $project -Recurse
    $file=Join-Path $project 'rtlcheck.json'
    $engines=@('icarus');if($ModelSimBin){$engines+='modelsim'}
    $controls=@(foreach($engine in $engines){
        $active=$file
        if($engine -ceq 'modelsim'){
            $cfg=Get-Content -Raw -LiteralPath $file|ConvertFrom-Json -AsHashtable
            $cfg.simulator=@{engine=$engine;binDirectory=$ModelSimBin}
            $active=Join-Path $project 'modelsim.json'
            [IO.File]::WriteAllText($active,($cfg|ConvertTo-Json -Depth 12))
        }
        $raw=pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $active -OutDir (Join-Path $root 'r') -TimeoutSeconds 90 -Json
        $code=$LASTEXITCODE
        $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
        if($code -or $r.status -cne 'passed' -or $r.validation.passedCount -ne 1 -or $r.validation.cases[0].check.engine -cne $engine){throw "Inadequate independent $engine check. $($r.runDirectory)"}
        $score=$r.validation.cases[0].check.simulate.stdout
        if(!(Select-String -LiteralPath $score -SimpleMatch 'GPIO_PIN_MATRIX pairs=8 states_per_pin=32 rows=8192 pins=65536 floating=20992 opposed=13824' -Quiet)){
            throw "Missing coverage of released and opposed pins on $engine"
        }
        if($engine -ceq 'icarus'){
            $w=$r.waveformAcceptance
            if($w.status -cne 'ready' -or $w.sampleCount -ne 7 -or $w.vcdValueChecks -ne 49 -or $w.expectedSource -cne 'testbench'){throw 'Incomplete final-snapshot GPIO waveform'}
            $table=[IO.File]::ReadAllText($w.stimulusPath)
            foreach($row in @(@('Both released',4,6,'ZZZZZZZZ'),@('Open-drain ones released',16,18,'Z0Z00Z0Z'),@('Opposing push-pull drivers',28,30,'X010010X'),@('Mixed pin modes',34,36,'Z1Z10110'))){
                $match=($table -split '\r?\n')|Where-Object {$_.StartsWith("| $($row[0]) | $($row[1]) ns | $($row[2]) ns |")}
                $pins="pad=$($row[3]), rx=$($row[3])"
                if(!$match -or !$match.Contains("| $pins | $pins | gpio_pad_bus_tb.sv:")){throw "Wrong GPIO wave sample for $($row[0])"}
            }
        }
        Write-Host "PASS $engine checks 8192 adjacent-pin combinations against the independent four-state pad and readback model"
        @{engine=$engine;report=Join-Path $r.runDirectory 'summary.json';matrix=$score}
    })
    $manifest=Join-Path $examples 'gpio-pads.json'
    $raw=pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode check -Manifest $manifest -ReuseControls -Parallelism 2 -TimeoutSeconds 90 -OutDir (Join-Path $root 'e') -Json
    $code=$LASTEXITCODE;$ev=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -or $ev.metrics.faultsAtExpectedStage -ne 3 -or $ev.metrics.controlRuns -ne 1){throw 'Incomplete GPIO mutations'}
    $messages=@{ 'driven-open-drain-one'='Open-drain ones released expected=z0z00z0z pad=10100101 rx=10100101';
        'shared-pin-mode'='Mixed pin modes expected=z1z10110 pad=11110110 rx=11110110';
        'push-pull-latch-readback'='Opposing push-pull drivers expected=x010010x pad=x010010x rx=10100101' }
    foreach($c in $ev.cases){
        if($c.observedFailure.message -cne $messages[$c.id] -or $c.observedFailure.regression -cne 'resolved-pads' -or $c.observedFailure.assertion.file -cne 'gpio_pad_bus_tb.sv'){
            throw "Wrong source or resolved four-state diagnostic for $($c.id)"
        }
    }
    Write-Host 'PASS Three GPIO driver and readback faults trigger their expected original four-state assertions'
    if($EvidenceDir){[IO.File]::WriteAllText((Join-Path $root 'evidence.json'),(@{controls=$controls;calibration=$ev.runDirectory}|ConvertTo-Json -Depth 8))}
}finally{
    if(!$EvidenceDir -and [IO.Path]::GetDirectoryName($root) -ceq $temp -and [IO.Path]::GetFileName($root) -cmatch '^rtl-pad-[0-9a-f]{8}$'){Remove-Item -LiteralPath $root -Recurse -Force}
}
