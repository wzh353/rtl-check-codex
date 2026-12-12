#requires -Version 7.2
param([string]$QuartusMap,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
try { $mapper=Find-RtlQuartusMap $QuartusMap } catch { Write-Host 'SKIP RAM block integration requires Quartus.'; exit 0 }
$base=if($EvidenceDir){[IO.Path]::GetFullPath($EvidenceDir)}else{[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-bank-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$previousRoot=$env:QUARTUS_ROOTDIR
try{
    $env:QUARTUS_ROOTDIR=Split-Path -Parent (Split-Path -Parent $mapper)
    $examples=Join-Path $kit 'examples/evaluation'
    $raw=pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest (Join-Path $examples 'ram-blocks.json') -Mode check -ReuseControls -Parallelism 2 -TimeoutSeconds 120 -OutDir (Join-Path $root 'eval') -Json
    $code=$LASTEXITCODE
    $ev=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -or $ev.metrics.controlRuns -ne 1 -or $ev.metrics.faultsAtExpectedStage -ne 3){throw "RAM floorplan/behavior calibration failed: $($ev.runDirectory)"}
    $healthy=Get-Content -LiteralPath $ev.cases[0].control.reportPath -Raw|ConvertFrom-Json -AsHashtable
    $fit=$healthy.initial.fit
    $row=$fit.ramBlocks.counts.M9K
    if($row.used -ne 1 -or $row.available -ne 66 -or $null -ne $healthy.initial.timing -or
        ([IO.File]::ReadAllLines($fit.reportPath)[$row.line-1]).Trim() -cne $row.text){throw 'Missing fitted M9K evidence without a timing gate.'}
    Write-Host 'PASS Quartus runs the Fitter and binds one physical M9K to its native report row'
    $expected=@{'split-byte-banks'=2;'decoded-word-registers'=0}
    foreach($case in $ev.cases|Where-Object {$expected.Contains($_.id)}){
        $r=Get-Content -LiteralPath $case.fault.reportPath -Raw|ConvertFrom-Json -AsHashtable
        if($r.initial.fit.reason -cne 'ram_block_limit' -or $r.initial.fit.ramBlocks.counts.M9K.used -ne $expected[$case.id] -or
            -not (Select-String -LiteralPath $r.initial.simulate.stdout -Pattern '^BANK_PASS$' -Quiet)){throw "Missed fitted area violation $($case.id)."}
    }
    $behavior=$ev.cases|Where-Object id -ceq 'bypass-old-word'
    if($behavior.observedFailure.stage -cne 'simulate' -or $behavior.observedFailure.assertion.file -cne 'bank_tb.sv'){throw 'Expected located read-before-write failure.'}
    Write-Host 'PASS Two functionally passing organizations violate the physical range and a collision fault fails its original assertion'
    $w=$healthy.waveformAcceptance
    $table=Get-Content -LiteralPath $w.stimulusPath -Raw
    if($w.sampleCount -ne 10 -or $w.vcdValueChecks -ne 60 -or $w.unspecifiedExpectedBits -ne 32 -or
        -not $table.Contains('rd_data=10100101???????? | rd_data=10100101XXXXXXXX') -or
        $table -notmatch '\| Collision returns previous word \| 50 ns \| 56 ns [^\r\n]+rd_data=42413 \| rd_data=42413' -or
        $table -notmatch '\| Read replacement word \| 60 ns \| 66 ns [^\r\n]+rd_data=4660 \| rd_data=4660' -or
        -not (Select-String -LiteralPath $healthy.validation.cases[0].check.simulate.stdout -SimpleMatch 'BANK_MATRIX addresses=256 masks=4 checks=4352' -Quiet)){throw 'Incomplete RAM waveform or independent address/mask sweep.'}
    Write-Host 'PASS Independent word/byte sweep and final waveform distinguish unspecified, previous and updated bytes'
    $project=Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $examples 'ram-blocks') -Destination $project -Recurse
    $config=Join-Path $project 'rtlcheck.json'
    $c=Get-Content -LiteralPath $config -Raw|ConvertFrom-Json -AsHashtable
    $c.synthesis.ramBlocks=@{M9K=@{min=67}}
    [IO.File]::WriteAllText($config,($c|ConvertTo-Json -Depth 10))
    $raw=pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') repair -Config $config -OutDir (Join-Path $root 'impossible') -TimeoutSeconds 120 -Json
    $code=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if($code -ne 2 -or $r.initial.fit.reason -cne 'ram_block_capacity' -or $r.attempts.Count -ne 0){throw 'A physically impossible minimum should stop before model invocation.'}
    Write-Host 'PASS An impossible device requirement stops before a Codex call'
    if($EvidenceDir){[IO.File]::WriteAllText((Join-Path $root 'evidence.json'),(@{evaluation=$ev.runDirectory;healthy=$ev.cases[0].control.reportPath;waveform=$w.stimulusPath;impossible=Join-Path $r.runDirectory 'summary.json'}|ConvertTo-Json))}
}finally{
    $env:QUARTUS_ROOTDIR=$previousRoot
    if(-not $EvidenceDir -and [IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and [IO.Path]::GetFileName($root) -match '^rtl-bank-[0-9a-f]{8}$'){[IO.Directory]::Delete($root,$true)}
}
