#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (-not $PdsShell) {
    $PdsShell = (Get-Command pds_shell -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $PdsShell -or -not $ModelSimBin) { Write-Host 'SKIP Pango SDF coverage requires PDS and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$ExpectedExit) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 12))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pds-coverage-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$priorPath = $env:PATH
try {
    $env:PATH = ((Split-Path -Parent $PdsShell), $ModelSimBin, $priorPath) -join [IO.Path]::PathSeparator
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/pango-ddr-capture') -Destination $project -Recurse
    $config = Join-Path $project 'coverage.json'
    $settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
    $scope = $settings.synthesis.netlistSimulation.sdfCoverage
    $scope.maxUnannotated = [ordered]@{ paths=9; checks=46; transitions=0 }
    $good = Invoke-Case 'read-clock' 0
    $curves = $good.initial.netlist.cornerRuns
    if (($curves.sdf.coverage.status -join ',') -cne 'passed,passed' -or $good.validation.status -cne 'passed') {
        throw 'The two RCLK requirements and equal gap budgets must pass at both corners.'
    }
    foreach ($run in $curves) {
        $audit = Get-Content -LiteralPath $run.sdf.coverage.path -Raw | ConvertFrom-Json -AsHashtable
        if ($audit.requiredSetupHold.Count -ne 2 -or $audit.requiredSetupHold.Where({ $_.status -ne 'passed' }).Count -or
            $audit.gaps.Count -ne 55 -or $audit.counts.checks -ne 46 -or $audit.counts.paths -ne 9 -or
            $audit.reportSha256 -cne (Get-FileHash -LiteralPath $audit.reportPath).Hash -or
            $audit.sdfSha256 -cne $run.sdf.sha256 -or $audit.corner -cne $run.sdf.corner) {
            throw 'The per-corner coverage audit lost its native file or exact requested setup/hold records.'
        }
        $native = [IO.File]::ReadAllLines($audit.reportPath)
        $one = $audit.gaps | Where-Object { $_.cellType -ceq 'V_ISERDES' -and $_.text -like '*SETUP: (posedge DI), (posedge ICLK)*' } | Select-Object -First 1
        if (-not $one -or $one.instance -cnotlike '/ddr_input_tb/dut/*' -or $native[$one.line - 1] -cnotlike "*$($one.text)*") {
            throw 'The named ICLK setup gap could not be located in the native file.'
        }
    }
    Write-Host 'PASS Binds required RCLK records and native report lines to both applied SDF files'

    $scope.requiredSetupHold[0].clock = 'posedge ICLK'
    $blocked = Invoke-Case 'capture-clock' 1
    if ($blocked.initial.netlist.reason -cne 'netlist_sdf_coverage_failed' -or $blocked.validation) {
        throw 'The missing input capture clock check must prevent independent acceptance.'
    }
    foreach ($run in $blocked.initial.netlist.cornerRuns) {
        $audit = Get-Content -LiteralPath $run.sdf.coverage.path -Raw | ConvertFrom-Json -AsHashtable
        $failure = $audit.violations[0]
        if ($run.status -cne 'failed' -or $run.sdf.status -cne 'applied' -or $run.check.status -cne 'passed' -or
            $run.waveform.status -cne 'captured' -or $failure.reason -cne 'required_setuphold_uncovered' -or
            $failure.clock -cne 'posedge ICLK' -or $failure.missingInstances.Count -ne 1 -or
            ($failure.unannotated.check -join ',') -cne 'SETUP,HOLD') {
            throw 'The gate confused the passing testbench, applied SDF, or reversed HOLD argument order.'
        }
    }
    Write-Host 'PASS Refuses the ICLK setup/hold pair independently of passing assertions and retains both waveforms'

    $sdf = $curves[0].sdf
    $budget = Get-RtlPangoSdfCoverageAudit $sdf @{maxUnannotated=@{checks=45}}
    if ($budget.status -cne 'failed' -or $budget.violations[0].reason -cne 'unannotated_limit' -or
        $budget.violations[0].actual -ne 46 -or $budget.violations[0].limit -ne 45) {
        throw 'One gap above the declared limit must fail.'
    }
    if ((Get-RtlPangoSdfCoverageAudit $sdf @{}).status -cne 'reported') {
        throw 'An audit without a coverage policy should remain informational.'
    }
    Write-Host 'PASS Enforces the unannotated limit for the actual DUT scope'

    $badFile = Join-Path $root 'incomplete.txt'
    $lines = [IO.File]::ReadAllLines($sdf.coverageReport)
    [IO.File]::WriteAllLines($badFile, [string[]]$lines[0..($lines.Length - 2)])
    $copy = @{} + $sdf
    $copy.coverageReport = $badFile
    $bad = Get-RtlPangoSdfCoverageAudit $copy @{maxUnannotated=@{checks=46}}
    if ($bad.status -cne 'unavailable' -or $bad.counts) { throw 'An incomplete report cannot certify zero gaps.' }
    Write-Host 'PASS Rejects truncated or unreadable native coverage evidence'

    $emptyFile = Join-Path $root 'complete.txt'
    [IO.File]::WriteAllLines($emptyFile, @('Unannotated Specify Objects Report:', '===================================',
        'All instances with specify block objects were completely annotated.'))
    $copy.coverageReport = $emptyFile
    $proof = Get-RtlPangoSdfCoverageAudit $copy $scope
    if ($proof.status -cne 'failed' -or $proof.counts.checks -ne 0 -or $proof.violations[0].missingInstances.Count -ne 1) {
        throw 'A zero-gap message does not supply a missing SETUPHOLD record.'
    }
    Write-Host 'PASS Requires a native SETUPHOLD record even with a complete coverage message'

    $otherScope = Join-Path $root 'outside.txt'
    [IO.File]::WriteAllLines($otherScope, @('Unannotated Specify Objects Report:', '===================================',
        '(UATC) = Unannotated timing check.', '(IATE) = Incompltely annotated specify path transition edges.',
        '-------------------------------------------------------------',
        '/ddr_input_tb/shadow: ( [V_ISERDES(fast):model.v(10)]):',
        '  SETUP: (posedge DI), (posedge ICLK): 0 : (UATC)',
        '/ddr_input_tb/dut/BUF: ( [V_BUF(fast):model.v(9)]):',
        '  (I => O) = (0, 0) : (IATE:10)',
        'Found 2 instances with unannotated or incompletely annotated specify block objects.'))
    $copy.coverageReport = $otherScope
    $unrelated = Get-RtlPangoSdfCoverageAudit $copy @{maxUnannotated=@{checks=0}}
    if ($unrelated.status -cne 'passed' -or $unrelated.nativeCounts.checks -ne 1 -or $unrelated.counts.checks -ne 0) {
        throw 'The selected DUT budget counted the unrelated instance or missed an unnumbered native row.'
    }
    $partial = Get-RtlPangoSdfCoverageAudit $copy @{maxUnannotated=@{transitions=0}}
    if ($partial.status -cne 'failed' -or $partial.counts.transitions -ne 1 -or $partial.gaps[0].transitionMask -cne '10') {
        throw 'The native IATE record or its transition mask was lost.'
    }
    Write-Host 'PASS Keeps outside rows out of the DUT budget and preserves native IATE masks'

    $invalid = @(
        @{maxUnannotated=@{checks=-1}}
        @{maxUnannotated=@{missing=1}}
        @{requiredSetupHold=@(@{cellType='V_ISERDES';data='DI';clock='posedge ICLK'})}
        @{requiredSetupHold=@()}
        @{}
    )
    foreach ($setting in $invalid) {
        $message = try { $null = Read-RtlPangoSdfCoverageSettings $setting } catch { $_.Exception.Message }
        if ($message -notmatch 'sdfCoverage') { throw 'Accepted an invalid coverage policy.' }
    }
    $annotation = try {
        $null = Read-RtlNetlistSimulationSettings @{Synthesis=@{engine='pango'}} @{sdfCoverage=@{maxUnannotated=@{paths=0}}}
    } catch { $_.Exception.Message }
    if ($annotation -notmatch 'sdfCoverage requires Pango SDF') { throw 'A functional run may not claim SDF coverage.' }
    Write-Host 'PASS Validates selected setup/hold events and nonnegative gap limits'

    if ($EvidenceDir) {
        $evidence = [ordered]@{ good=(Join-Path $good.runDirectory 'summary.json'); blocked=(Join-Path $blocked.runDirectory 'summary.json') }
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $evidence))
        Write-Host "Evidence in $root"
    }
} finally {
    $env:PATH = $priorPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Apds-coverage-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
