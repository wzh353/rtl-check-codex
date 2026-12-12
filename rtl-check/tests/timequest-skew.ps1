#requires -Version 7.2
param([string]$QuartusMap)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$fixture = Join-Path $kit 'examples/evaluation/gray-pointer'
$profile = Get-Content -LiteralPath (Join-Path $fixture 'quartus-skew.json') -Raw | ConvertFrom-Json -AsHashtable
$settings = Read-RtlTimingSettings $fixture $profile.synthesis.timing
$bus = $settings.busSkew[0]
if ($bus.lanes.Count -ne 3 -or $bus.maxSkewNs -ne 5) { throw 'Expected the three-lane exercise contract.' }
foreach ($invalid in @('one lane', 'duplicate capture', 'unknown clock', 'wildcard source', 'negative budget')) {
    $copy = $profile.synthesis.timing | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
    $g = $copy.busSkew[0]
    switch ($invalid) {
        'one lane' { $g.lanes = @($g.lanes[0]) }
        'duplicate capture' { $g.lanes[1].to = $g.lanes[0].to }
        'unknown clock' { $g.launchClock = 'WCLOCK' }
        'wildcard source' { $g.lanes[0].from = '*' }
        'negative budget' { $g.maxSkewNs = -0.5 }
    }
    $message = try { $null = Read-RtlTimingSettings $fixture $copy; '' } catch { $_.Exception.Message }
    if ($message -notmatch 'busSkew') { throw "Invalid busSkew contract was accepted or misdiagnosed ($invalid)." }
}
Write-Host 'PASS Validates clocks, budget and distinct exact physical lanes'
if (-not $QuartusMap) {
    try { $QuartusMap = Find-RtlQuartusMap '' }
    catch { Write-Host 'SKIP TimeQuest bus skew integration. Provide -QuartusMap.'; exit 0 }
}
$root = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ('rtl-bus-skew-' + [guid]::NewGuid().ToString('N')))).FullName
try {
    $project = Join-Path $root 'gray-pointer'
    Copy-Item -LiteralPath $fixture -Destination $project -Recurse
    $profile.synthesis.executable = $QuartusMap
    $original = [IO.File]::ReadAllText((Join-Path $project 'quartus-skew.sdc'))
    $sdcPath = Join-Path $project 'quartus-skew.sdc'
    $config = Join-Path $project 'quartus-skew.json'
    function Run-SkewCase([string]$Sdc, [int]$Exit, [string]$Reason) {
        [IO.File]::WriteAllText($config, ($profile | ConvertTo-Json -Depth 15))
        [IO.File]::WriteAllText($sdcPath, $Sdc)
        $output = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -TimeoutSeconds 60 -Json
        $code = $LASTEXITCODE
        $run = ($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
        $time = $run.initial.timing
        if ($code -ne $Exit -or $time.busSkew.reason -ne $Reason -or $time.busSkew.process.exitCode -ne 0) {
            throw "Expected $Exit / '$Reason', got $code / '$($time.busSkew.reason)'. $($run.error) $($run.initial.diagnostic)"
        }
        return $run
    }
    $full = Run-SkewCase $original 0 'covered'
    $analysis = $full.initial.timing.busSkew
    $checks = @($analysis.checks)
    $corners = @($full.initial.timing.checks.corner | Sort-Object -Unique)
    if ($analysis.status -ne 'passed' -or $full.validation.status -ne 'passed' -or $checks.Count -ne $corners.Count -or
        ($checks | Where-Object { $_.coveredLanes.Count -ne 3 -or $_.actualSkewNs -lt 0 -or $_.requiredSkewNs -ne 5 -or
            $_.slackNs -lt 0 -or -not [IO.File]::Exists($_.reportPath) -or $_.corner -cnotin $corners })) {
        throw 'Expected native evidence for all three lanes in every analyzed corner and independent validation.'
    }
    Write-Host 'PASS Confirms the three routed Gray lanes in one constraint at every native corner'

    $first = $checks[0]
    $groups = @(Read-RtlSkewReport $first.reportPath $first.corner)
    $handle = [IO.File]::Open($first.reportPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
    $handle.Dispose()
    $wrongClock = $profile.synthesis.timing.busSkew[0].Clone()
    $wrongClock.launchClock = 'rclk'
    $unrelated = Get-RtlSkewCheck $wrongClock $groups $first.corner $first.reportPath
    if ($unrelated.coveredLanes.Count -or $unrelated.reason -ne 'missing_lanes' -or $null -ne $unrelated.slackNs) {
        throw 'Native results for a different launch clock must not supply measured slack for this bus.'
    }
    Write-Host 'PASS Binds measured lane values to both configured clock names'

    $text = [IO.File]::ReadAllText($first.reportPath)
    $broken = Join-Path $root 'inconsistent.rpt'
    foreach ($bad in @(
        ($text -creplace '(?m)^(Report Max Skew: Found \d+ paths \()\d+( violated\))', '${1}999${2}')
        ($text -creplace '(?m)^(Report Max Skew: Found .+Worst case slack is )-?[0-9.]+', '${1}-999.000')
        ($text -creplace '(?m)^;\s+--\s+;[^\r\n]*\r?\n', '')
    )) {
        if ($bad -ceq $text) { throw 'Could not build an inconsistent report control.' }
        [IO.File]::WriteAllText($broken, $bad)
        $caught = try { $null = @(Read-RtlSkewReport $broken $first.corner); $false } catch { $true }
        if (-not $caught) { throw 'Contradictory native skew headline and detailed rows were accepted.' }
    }
    Write-Host 'PASS Detects missing rows and inconsistent worst slack or violation counts'

    $partial = $original.Replace('set_max_skew -from $sources -to $captures', 'set_max_skew -from $sources -to [get_registers {first[0] first[1]}]')
    $partialRun = Run-SkewCase $partial 1 'missing_lanes'
    if ($partialRun.validation -or ($partialRun.initial.timing.busSkew.checks | Where-Object {
        $_.coveredLanes.Count -ne 2 -or $_.missingLanes[0].to -cne 'first[2]' -or $_.slackNs -lt 0
    })) { throw 'Positive two-lane slack must identify the omitted third lane.' }
    Write-Host 'PASS Identifies an uncovered lane despite positive native skew slack'

    $second = 'set_max_skew -from $sources -to [get_registers {first[1] first[2]}] -exclude {from_clock to_clock clock_uncertainty ccpp} 5.000'
    $split = Run-SkewCase ($partial + [Environment]::NewLine + $second) 1 'missing_lanes'
    if ($split.initial.timing.busSkew.checks | Where-Object { $_.coveredLanes.Count -ne 2 }) { throw 'Separate constraints were merged.' }
    Write-Host 'PASS Rejects two overlapping constraints that jointly list all bits'

    $empty = Run-SkewCase ([regex]::Replace($original, '(?m)^set_max_skew[^\r\n]*', '')) 1 'not_analyzed'
    if ($empty.initial.timing.busSkew.checks | Where-Object { $_.coveredLanes.Count -ne 0 }) { throw 'Empty native reports cannot certify any lane.' }
    Write-Host 'PASS Reports no skew evidence even when ordinary TimeQuest checks exit successfully'

    $tight = Run-SkewCase ($original.Replace('clock_uncertainty ccpp} 5.000', 'clock_uncertainty ccpp} 0.001')) 1 'skew_violation'
    if (-not @($tight.initial.timing.busSkew.checks | Where-Object { $_.slackNs -lt 0 -and $_.coveredLanes.Count -eq 3 }).Count) { throw 'Missing native negative slack.' }
    Write-Host 'PASS Separates a measured skew violation from a missing constraint'

    $tightCorner = $tight.initial.timing.busSkew.checks | Where-Object { $_.slackNs -lt 0 } | Select-Object -First 1
    $tightGroups = @(Read-RtlSkewReport $tightCorner.reportPath $tightCorner.corner)
    $subset = $profile.synthesis.timing.busSkew[0].Clone()
    $subset.lanes = @($subset.lanes[0], $subset.lanes[1])
    $subsetCheck = Get-RtlSkewCheck $subset $tightGroups $tightCorner.corner $tightCorner.reportPath
    if ($subsetCheck.reason -ne 'broader_constraint_violation' -or $subsetCheck.coveredLanes.Count -ne 2) {
        throw 'A violated three-lane assignment cannot establish that its two-lane subset violated the budget.'
    }
    Write-Host 'PASS Attributes a wider failing constraint to the native assignment'

    $profile.synthesis.timing.busSkew[0].maxSkewNs = 4
    $weak = Run-SkewCase $original 1 'weak_constraint'
    if ($weak.initial.timing.busSkew.checks | Where-Object { $_.requiredSkewNs -ne 5 -or $_.actualSkewNs -ge 4 }) { throw 'Expected a loose constraint on a currently fast bus.' }
    Write-Host 'PASS Rejects a weak SDC budget even when all reported skews fit the requested limit'
}
finally {
    $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $actual = (Resolve-Path -LiteralPath $root).ProviderPath
    if ([IO.Path]::GetDirectoryName($actual) -eq $temp -and [IO.Path]::GetFileName($actual) -cmatch '^rtl-bus-skew-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $actual -Recurse -Force
    }
}
