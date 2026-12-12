#requires -Version 7.2
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'lib/Check.ps1')
$reportPath = [IO.Path]::GetTempFileName()
$scope = '|cache|bank:u_tag'
$other = '|cache|bank:u_tag_shadow'
$policy = @{M9K=@{byEntity=@{$scope=@{min=1;max=1};$other=@{max=0}}}}
$globalPanel = @('; Fitter Resource Usage Summary ;','+----------+','; Resource ; Usage ;','+----------+','; M9Ks ; 1 / 66 ( 2 % ) ;','+----------+','')
$title = '; Fitter Resource Utilization by Entity ;'
$header = '; M9Ks ; Full Hierarchy Name ; Compilation Hierarchy Node ;'
function Confirm-Panel([string]$Name, [string[]]$Data, $Config, [string]$Expected, [scriptblock]$Assert) {
    [IO.File]::WriteAllLines($reportPath, [string[]]($globalPanel + $Data))
    $fit = @{status='passed';reason=$null;diagnostic=$null;reportPath=$reportPath;process=@{stdout=$reportPath;stderr=$reportPath}}
    Add-RtlRamBlockEvidence $fit (Read-RtlRamBlockLimits $Config)
    if ($fit.status -cne $Expected -or -not (& $Assert $fit)) { throw "$Name failed: $($fit | ConvertTo-Json -Depth 10 -Compress)" }
    Write-Host "PASS $Name"
}
function New-Panel([string[]]$Rows) { @($title,'+----+',$header,'+----+') + $Rows + '+----+' }
$main = "; 1 (0) ; $scope ; |bank:u_tag| ;"
$shadow = "; 0 ; $other ; |bank:u_tag_shadow| ;"
$rootRow = '; 1 ; |cache ; |cache ;'
$child = "; 1 ; $scope|altsyncram:inner ; |altsyncram:inner| ;"
try {
    Confirm-Panel 'Uses the exact full path and inclusive count without adding nested RAM again' (New-Panel @($rootRow,$shadow,$main,$child)) $policy 'passed' {
        param($f)
        $row = $f.ramBlocks.byEntity[$scope]
        $row.counts.M9K.used -eq 1 -and $row.counts.M9K.self -eq 0 -and $row.text -ceq $main -and [IO.File]::ReadAllLines($reportPath)[$row.line-1] -ceq $main -and $f.ramBlocks.byEntity.Count -eq 2
    }
    Confirm-Panel 'Detects swapped ownership with unchanged global count and a prefix-sharing sibling' (New-Panel @($rootRow,"; 1 ; $other ; |bank:u_tag_shadow| ;","; 0 ; $scope ; |bank:u_tag| ;")) $policy 'failed' {
        param($f) $f.reason -ceq 'ram_entity_limit' -and $f.ramBlocks.counts.M9K.used -eq 1 -and $f.ramBlocks.violations.Count -eq 2
    }
    Confirm-Panel 'Missing hierarchy has no measurable zero even for a maximum of zero' (New-Panel @($rootRow,$shadow)) @{M9K=@{byEntity=@{$scope=@{max=0}}}} 'error' {
        param($f) $f.reason -ceq 'ram_entity_missing' -and -not $f.ramBlocks.byEntity.Contains($scope)
    }
    $capital = '|cache|bank:U_tag'
    $both = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $both.Add($scope,@{min=1}); $both.Add($capital,@{max=0})
    Confirm-Panel 'Differentiates two native entity paths differing only by letter case' (New-Panel @($rootRow,$main,"; 0 ; $capital ; |bank:U_tag| ;")) @{M9K=@{byEntity=$both}} 'passed' {
        param($f) $f.ramBlocks.byEntity[$scope].counts.M9K.used -eq 1 -and $f.ramBlocks.byEntity[$capital].counts.M9K.used -eq 0
    }
    $indexed = '|cache|gen[3].ram:u'
    Confirm-Panel 'Treats generated instance brackets literally' (New-Panel @($rootRow,"; 1 ; $indexed ; |ram:u| ;")) @{M9K=@{byEntity=@{$indexed=@{min=1}}}} 'passed' {
        param($f) $f.ramBlocks.byEntity[$indexed].counts.M9K.used -eq 1
    }
    $multiple = @('; Fitter Resource Usage Summary ;','+----+','; Resource ; Usage ;','+----+','; M20K blocks ; 1,234 / 2,000 ;','; MLABs ; 3 / 50 ;','+----+','')
    $table = @($title,'+----+','; Compilation Hierarchy Node ; MLAB ; Full Hierarchy Name ; Memory Bits ; M20K blocks ;','+----+',"; |bank:u_tag| ; 2 ; $scope ; 16,384 ; 1,200 ( 30 ) ;",'+----+')
    $multiLimits = @{M20K=@{byEntity=@{$scope=@{min=1200}}}; MLAB=@{byEntity=@{$scope=@{max=2}}}}
    $savedGlobal = $globalPanel
    $globalPanel = $multiple
    Confirm-Panel 'Keeps multiple resource types and grouped counts separate on the same row' $table $multiLimits 'passed' {
        param($f) $c=$f.ramBlocks.byEntity[$scope].counts; $c.M20K.used -eq 1200 -and $c.M20K.self -eq 30 -and $c.MLAB.used -eq 2 -and $null -eq $c.MLAB.self
    }
    $globalPanel = $savedGlobal
    $good = New-Panel @($rootRow,$main,$shadow)
    $invalid = [ordered]@{
        'Rejects missing native entity panel' = @('; Analysis & Synthesis Resource Utilization by Entity ;',$header,$main,$shadow)
        'Rejects duplicate entity panels' = @($good + '' + $good)
        'Rejects duplicate entity rows' = (New-Panel @($rootRow,$main,$shadow,$main))
        'Rejects truncated tables without an ending border' = @($good[0..($good.Count-2)])
        'Rejects a missing physical resource column' = @($good -replace 'M9Ks ; Full','Memory Bits ; Full')
        'Rejects ambiguous physical resource columns' = @($title,'+----+','; M9Ks ; Full Hierarchy Name ; M9Ks ; Compilation Hierarchy Node ;','+----+',"; 1 ; $scope ; 0 ; |bank:u_tag| ;",'+----+')
        'Rejects invalid grouped numerical data' = (New-Panel @($rootRow,$main.Replace('1 (0)','1,2'),$shadow))
        'Rejects a subtree using more than the whole design' = (New-Panel @($rootRow,$main.Replace('1 (0)','2'),$shadow))
        'Rejects exclusive counts larger than inclusive counts' = (New-Panel @($rootRow,$main.Replace('1 (0)','0 (1)'),$shadow))
    }
    foreach ($case in $invalid.GetEnumerator()) {
        Confirm-Panel $case.Key $case.Value $policy 'error' { param($f) $f.reason -ceq 'unrecognized_ram_entities' }
    }
    Confirm-Panel 'Flags a subtree minimum above device capacity before requesting RTL edits' $good @{M9K=@{byEntity=@{$scope=@{min=67}}}} 'error' {
        param($f) $f.reason -ceq 'ram_block_capacity'
    }
    Confirm-Panel 'Global-only policy remains independent of hierarchy reporting' @() @{M9K=@{min=1}} 'passed' {
        param($f) -not $f.ramBlocks.Contains('byEntity')
    }
    foreach ($invalidConfig in @(@{},@{'relative'=@{min=1}},@{'|cache||x'=@{min=1}},@{$scope=@{}},@{$scope=@{min=2;max=1}},@{$scope=@{byEntity=@{$scope=@{max=0}}}})) {
        $caught = $false
        try { $null = Read-RtlRamBlockLimits @{M9K=@{byEntity=$invalidConfig}} } catch { $caught=$true }
        if (-not $caught) { throw 'Malformed entity policy accepted.' }
    }
    Write-Host 'PASS Invalid paths, empty limits, nested scopes and inverted ranges are rejected'
} finally {
    [IO.File]::Delete($reportPath)
}
