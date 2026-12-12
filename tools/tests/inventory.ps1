#requires -Version 7.2
# Inventory verification is portable. The fixture below never runs an EDA program.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3
$tools = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent $tools
$parent = [IO.Directory]::CreateDirectory((Join-Path $repo 'tmp')).FullName
if ((Get-Item -LiteralPath $parent -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected temporary root $parent" }
$id = 'suite inventory ' + [guid]::NewGuid().ToString('N')
$lab = Join-Path $parent $id
$runner = Join-Path $lab 'tools/test-local.ps1'
$catalog = Join-Path $lab 'tools/suites.csv'
$tests = Join-Path $lab 'rtl-check/tests'
$header = 'suite,tier,expected,options,purpose'
$alpha = 'alpha,release,1,,single pass'
$beta = 'beta,extended,1,EvidenceDir,evidence forwarding'
function Assert-Rejected([string]$Pattern, [scriptblock]$Command) {
    try { $null = & $Command }
    catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        return
    }
    throw "Expected failure matching $Pattern"
}
$null = New-Item -ItemType Directory -Path $lab
try {
    foreach ($file in 'tools/test-local.ps1','rtl-check/lib/Environment.ps1') {
        $target = Join-Path $lab $file
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $target))
        Copy-Item -LiteralPath (Join-Path $repo $file) -Destination $target
    }
    $null = [IO.Directory]::CreateDirectory($tests)
    Set-Content -LiteralPath "$tests/alpha.ps1" -Value "throw 'Listing must not execute the suite'"
    Set-Content -LiteralPath "$tests/beta.ps1" -Value 'param([string]$EvidenceDir)','if (!$EvidenceDir) { exit 3 }',"'PASS evidence'"
    Set-Content -LiteralPath $catalog -Value $header,$alpha,$beta
    if (@(& $runner -List).Count -ne 2 -or (& $runner -List -Tier release).suite -cne 'alpha' -or
        (& $runner -List -Suite beta).tier -cne 'extended') { throw 'Incorrect suite selection.' }
    Assert-Rejected 'Unknown suite' { & $runner -List -Tier release -Suite beta }
    'PASS Lists both tiers, filters by name, and rejects contradictory selections without running scripts'
    Set-Content -LiteralPath $catalog -Value $header,$alpha
    Assert-Rejected 'Missing, extra or duplicate' { & $runner -List }
    Set-Content -LiteralPath $catalog -Value $header,$alpha,$beta,$beta
    Assert-Rejected 'Missing, extra or duplicate' { & $runner -List }
    Set-Content -LiteralPath $catalog -Value $header,$alpha,($beta.Replace('EvidenceDir','Yosys'))
    Assert-Rejected 'Unknown option' { & $runner -List }
    Set-Content -LiteralPath $catalog -Value $header,$alpha,($beta.Replace(',1,',',0,'))
    Assert-Rejected 'Unverified count' { & $runner -List }
    'PASS Rejects missing and duplicate entries, invalid parameters and zero expected checks'

    Set-Content -LiteralPath $catalog -Value $header,$alpha,$beta
    Set-Content -LiteralPath "$tests/alpha.ps1" -Value "'PASS one'"
    $run = Join-Path $lab 'good'
    $null = & $runner -Suite 'alpha,beta' -OutDir $run -Jobs 2
    $receipt = Get-Content -Raw -LiteralPath "$run/summary.json" | ConvertFrom-Json
    if ($receipt.groups -ne 2 -or $receipt.passed -ne 2 -or $receipt.skipped -or $receipt.failedSuites.Count) { throw 'Invalid successful receipt' }
    foreach ($suite in $receipt.suites) {
        if ($suite.logSha256 -cne (Get-FileHash -LiteralPath "$run/logs/$($suite.suite).log").Hash) { throw 'Log digest mismatch' }
    }
    Assert-Rejected 'new output directory' { & $runner -Suite alpha -OutDir $run }
    'PASS Runs selected suites, forwards options, verifies both log hashes and refuses output reuse'
    foreach ($line in "'PASS unexpected'", "'SKIP ignored'", 'exit 3') {
        Set-Content -LiteralPath "$tests/alpha.ps1" -Value "'PASS one'",$line
        $out = Join-Path $lab ([guid]::NewGuid().ToString('N'))
        Assert-Rejected 'Failed suites: alpha' { & $runner -Suite alpha -OutDir $out }
        $receipt = Get-Content -Raw -LiteralPath "$out/summary.json" | ConvertFrom-Json
        if ($receipt.groups -ne 1 -or $receipt.suites[0].ok) { throw 'Invalid failed receipt' }
    }
    'PASS Fails on a changed count, a skip or a nonzero exit even after a PASS line'
} finally {
    $actual = Get-Item -LiteralPath $lab -Force
    if ($actual.Parent.FullName -ne $parent -or $actual.Name -cne $id -or
        ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unexpected test directory: $lab" }
    Remove-Item -LiteralPath $actual.FullName -Recurse -Force
}
$actualInventory = @(& "$tools/test-local.ps1" -List)
foreach ($tier in 'release','extended') {
    $rows = @($actualInventory | Where-Object tier -eq $tier)
    if (!$rows.Count) { throw "Empty regression tier: $tier" }
    "PASS $tier inventory: $($rows.Count) suites, $(($rows.expected | Measure-Object -Sum).Sum) expected checks"
}
