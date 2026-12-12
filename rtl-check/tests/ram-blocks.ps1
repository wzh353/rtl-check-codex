#requires -Version 7.2
$ErrorActionPreference='Stop'
Set-StrictMode -Version 3.0
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$root=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('rtl-blocks-'+[guid]::NewGuid().ToString('N')))).FullName
$script:n=0
function Test-Panel([string]$Name,[string[]]$Lines,$Limits,[string]$Status,[scriptblock]$Check){
    $path=Join-Path $root 'revision.fit.rpt'
    [IO.File]::WriteAllLines($path,$Lines)
    $fit=@{status='passed';diagnostic=$null;reportPath=$path;process=@{stdout=$path;stderr=$path}}
    Add-RtlRamBlockEvidence $fit (Read-RtlRamBlockLimits $Limits)
    if($fit.status -cne $Status -or -not (& $Check $fit)){throw "$Name $(ConvertTo-Json $fit -Depth 9 -Compress)"}
    $script:n++
    Write-Host "PASS $Name"
}
$panel=@('; Fitter Resource Usage Summary ;','+-------------------+','; Resource ; Usage ;','+-------------------+')
$limits=@{M9K=@{min=1;max=1}}
try{
    Test-Panel 'Reads a physical block count, capacity and its native row' ($panel+@('; M9Ks ; 1 / 66 ( 2 % ) ;','; Total block memory bits ; 4,096 / 608,256 ( < 1 % ) ;')) $limits 'passed' {param($f) $f.ramBlocks.counts.M9K.used -eq 1 -and $f.ramBlocks.counts.M9K.available -eq 66 -and $f.ramBlocks.counts.M9K.line -eq 5}
    Test-Panel 'Detects excessive physical blocks despite identical logical memory bits' ($panel+@('; M9Ks ; 2 / 66 ( 3 % ) ;','; Total block memory bits ; 4,096 / 608,256 ( < 1 % ) ;')) $limits 'failed' {param($f) $f.reason -ceq 'ram_block_limit' -and $f.ramBlocks.violations.Count -eq 1 -and $f.ramBlocks.counts.M9K.used -eq 2}
    Test-Panel 'Zero blocks is valid evidence for a lower-bound violation' ($panel+@('; M9Ks ; 0 / 66 ( 0 % ) ;')) $limits 'failed' {param($f) $f.ramBlocks.counts.M9K.used -eq 0 -and $f.ramBlocks.counts.M9K.line -eq 5}
    Test-Panel 'Allows zero when only an upper bound is configured' ($panel+@('; M9Ks ; 0 / 66 ( 0 % ) ;')) @{M9K=@{max=0}} 'passed' {param($f) $f.ramBlocks.violations.Count -eq 0}
    Test-Panel 'Refuses missing evidence even when zero would satisfy the budget' ($panel+@('; Total block memory bits ; 0 / 608,256 ( 0 % ) ;','','; Other table ;','; M9Ks ; 0 / 66 ( 0 % ) ;')) @{M9K=@{min=0}} 'error' {param($f) $f.reason -ceq 'unrecognized_ram_blocks'}
    Test-Panel 'Does not combine rows from duplicate utilization panels' ($panel+@('; M9Ks ; 0 / 66 ( 0 % ) ;','')+$panel+@('; M9Ks ; 1 / 66 ( 2 % ) ;')) $limits 'error' {param($f) $f.reason -ceq 'unrecognized_ram_blocks'}
    Test-Panel 'Rejects duplicated or inconsistent native counts' ($panel+@('; M9Ks ; 1 / 66 ( 2 % ) ;','; M9Ks ; 2 / 66 ( 3 % ) ;')) $limits 'error' {param($f) $f.reason -ceq 'unrecognized_ram_blocks'}
    Test-Panel 'Rejects a damaged number instead of reading its prefix' ($panel+@('; M9Ks ; 1,2 / 66 ( 2 % ) ;')) $limits 'error' {param($f) $f.reason -ceq 'unrecognized_ram_blocks'}
    Test-Panel 'Rejects impossible usage greater than the device capacity' ($panel+@('; M9Ks ; 67 / 66 ( 100 % ) ;')) $limits 'error' {param($f) $f.reason -ceq 'unrecognized_ram_blocks'}
    Test-Panel 'An impossible minimum is a configuration issue before repair' ($panel+@('; M9Ks ; 1 / 66 ( 2 % ) ;')) @{M9K=@{min=67}} 'error' {param($f) $f.reason -ceq 'ram_block_capacity' -and $f.ramBlocks.counts.M9K.available -eq 66}
    Test-Panel 'Requires the native Resource and Usage column header' (@('; Fitter Resource Usage Summary ;','; Resource ; Estimate ;','; M9Ks ; 1 / 66 ( 2 % ) ;')) $limits 'error' {param($f) $f.reason -ceq 'unrecognized_ram_blocks'}
    Test-Panel 'A row in another report section cannot satisfy the limit' ($panel+@('; Fitter RAM Summary ;','; M9Ks ; 1 / 66 ( 2 % ) ;')) $limits 'error' {param($f) $f.reason -ceq 'unrecognized_ram_blocks'}
    Test-Panel 'Reads multiple explicitly requested resource types and comma-grouped counts' ($panel+@('; MLABs ; 1,024 / 2,000 ( 51 % ) ;','; M20K blocks ; 8 / 50 ( 16 % ) ;')) @{MLAB=@{min=1024};M20K=@{max=8}} 'passed' {param($f) $f.ramBlocks.counts.MLAB.used -eq 1024 -and $f.ramBlocks.counts.M20K.used -eq 8}
    foreach($bad in @(@{},@{M9K=@{}},@{M9K=@{min=-1}},@{M9K=@{max='1'}},@{M9K=@{min=2;max=1}},@{M9K=@{limit=2}},@{ALM=@{min=0}})){
        $ok=$false
        try{$null=Read-RtlRamBlockLimits $bad}catch{$ok=$true}
        if(-not $ok){throw 'Invalid RAM block range accepted.'}
    }
    $script:n++;Write-Host 'PASS Rejects malformed RAM block constraints'
    Write-Host "All $script:n RAM block report tests passed."
}finally{
    if([IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/') -and [IO.Path]::GetFileName($root) -match '^rtl-blocks-[0-9a-f]{32}$'){[IO.Directory]::Delete($root,$true)}
}
