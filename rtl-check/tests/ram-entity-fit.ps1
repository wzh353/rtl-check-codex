#requires -Version 7.2
param([string]$QuartusMap,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
try { $mapper = Find-RtlQuartusMap $QuartusMap } catch { Write-Host 'SKIP RAM hierarchy integration requires Quartus.'; exit 0 }
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-entity-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$previousRoot = $env:QUARTUS_ROOTDIR
$main = '|table_pair|table_bank:u_main'
$shadow = '|table_pair|table_bank:u_main_shadow'
function Read-Json($Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Confirm-Fit($Fit, [int]$MainBlocks, [int]$ShadowBlocks) {
    if ($Fit.ramBlocks.counts.M9K.used -ne 1 -or $Fit.resources.memoryBits -ne 1024) { throw 'Unexpected whole-project usage.' }
    $lines = [IO.File]::ReadAllLines($Fit.reportPath)
    foreach ($entry in @{ $main=$MainBlocks; $shadow=$ShadowBlocks }.GetEnumerator()) {
        $row = $Fit.ramBlocks.byEntity[$entry.Key]
        if ($null -eq $row -or $row.counts.M9K.used -ne $entry.Value -or $lines[$row.line-1].Trim() -cne $row.text) { throw "Incorrect hierarchy evidence for $($entry.Key)." }
    }
}
try {
    $env:QUARTUS_ROOTDIR = Split-Path -Parent (Split-Path -Parent $mapper)
    $manifest = Join-Path $kit 'examples/evaluation/ram-owners.json'
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $manifest -Mode check -ReuseControls -Parallelism 2 -TimeoutSeconds 120 -OutDir (Join-Path $root 'evaluation') -Json
    $code = $LASTEXITCODE
    $ev = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -or $ev.metrics.controlRuns -ne 1 -or $ev.metrics.faultsAtExpectedStage -ne 2) { throw "Hardware and functional failures did not calibrate at $($ev.runDirectory)." }
    $swap = $ev.cases | Where-Object id -ceq 'swapped-bank-owner'
    $port = $ev.cases | Where-Object id -ceq 'shared-read-address'
    $healthy = Read-Json $swap.control.reportPath
    $fault = Read-Json $swap.fault.reportPath
    Confirm-Fit $healthy.initial.fit 1 0
    Confirm-Fit $fault.initial.fit 0 1
    if ($healthy.validation.passedCount -ne 1 -or -not (Select-String -LiteralPath $healthy.validation.cases[0].check.simulate.stdout -Pattern '^TABLE_MATRIX addresses=128 comparisons=1024$' -Quiet)) { throw 'Missing independent control scoreboard.' }
    Write-Host 'PASS Native fit attributes the one M9K to the main table and the independent scoreboard checks both tables'
    if ($fault.initial.fit.reason -cne 'ram_entity_limit' -or $fault.initial.fit.ramBlocks.violations.Count -ne 2 -or
        -not (Select-String -LiteralPath $fault.initial.simulate.stdout -Pattern '^PAIR_PASS$' -Quiet)) { throw 'Missing calibrated ownership violation.' }
    Write-Host 'PASS Both swapped entity rows show opposite violations while all public RTL assertions pass'
    if ($port.observedFailure.stage -cne 'simulate' -or $port.observedFailure.assertion.file -cne 'table_tb.sv') { throw 'Shared address failed away from its testbench assertion.' }
    Write-Host 'PASS A shared-address wiring error fails at its original behavioral assertion'

    $copy = Join-Path $root 'global-only'
    Copy-Item -LiteralPath (Split-Path -Parent $swap.faultConfig) -Destination $copy -Recurse
    $configPath = Join-Path $copy 'rtlcheck.json'
    $config = Read-Json $configPath
    $config.synthesis.ramBlocks.M9K.Remove('byEntity')
    [IO.File]::WriteAllText($configPath,($config | ConvertTo-Json -Depth 10))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $configPath -OutDir (Join-Path $root 'global-report') -TimeoutSeconds 120 -Json
    $code = $LASTEXITCODE
    $globalRun = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -or $globalRun.initial.fit.ramBlocks.counts.M9K.used -ne 1 -or
        -not (Select-String -LiteralPath $globalRun.validation.cases[0].check.simulate.stdout -Pattern '^TABLE_MATRIX addresses=128 comparisons=1024$' -Quiet)) { throw 'Expected the swapped design to meet whole-design and functional requirements.' }
    Write-Host 'PASS Removing only the ownership requirement accepts exactly the same swapped RTL and exercises all addresses'
    if ($EvidenceDir) {
        $evidence = @{control=$swap.control.reportPath; swapped=$swap.fault.reportPath; wiring=$port.fault.reportPath; globalOnly=(Join-Path $globalRun.runDirectory 'summary.json')}
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'),($evidence | ConvertTo-Json))
    }
} finally {
    $env:QUARTUS_ROOTDIR = $previousRoot
    if (-not $EvidenceDir -and [IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and [IO.Path]::GetFileName($root) -match '^rtl-entity-[0-9a-f]{8}$') { [IO.Directory]::Delete($root,$true) }
}
