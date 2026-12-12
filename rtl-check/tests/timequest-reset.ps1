#requires -Version 7.2
param([string]$QuartusMap,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$QuartusMap) {
    try { $QuartusMap=Find-RtlQuartusMap '' }
    catch { Write-Host 'SKIP Provide -QuartusMap to check post-fit reset timing.'; return }
}
$QuartusMap=(Resolve-Path -LiteralPath $QuartusMap).Path
$fixture=Join-Path $kit 'examples/evaluation/reset-timing'
$base=if ($EvidenceDir) {[IO.Path]::GetFullPath($EvidenceDir)} else {[IO.Path]::GetTempPath()}
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('reset timing '+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project=Join-Path $root 'project'
Copy-Item -LiteralPath $fixture -Destination $project -Recurse

function Confirm-ResetReport([string]$Path,[string]$Digest) {
    if (![IO.File]::Exists($Path) -or (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ine $Digest) {
        throw "Missing or changed reset timing evidence at '$Path'."
    }
}

function Invoke-ResetTiming([string]$Name,[string[]]$Reasons,[int]$Timed,[scriptblock]$Edit) {
    $source=if ($Edit) {'rtlcheck'} else {$Name}
    $config=Get-Content -LiteralPath "$project/$source.json" -Raw | ConvertFrom-Json -AsHashtable
    $config.synthesis.executable=$QuartusMap
    $pairs=$config.synthesis.timing.resetPaths
    if ($Edit) { & $Edit $pairs }
    $path=Join-Path $project "$Name.json"
    [IO.File]::WriteAllText($path,($config | ConvertTo-Json -Depth 15))
    $output=& ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir "$root/$Name" -TimeoutSeconds 120 -Json
    $code=$LASTEXITCODE
    $result=($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable -Depth 100
    $time=$result.initial.timing
    $audit=$time.resetPaths
    $pass=$Reasons -ccontains 'covered'
    $status=if ($pass) {'passed'} else {'failed'}
    $where="$Name in $($result.runDirectory)"
    if ($code -ne [int](!$pass) -or $result.status -cne $status -or $time.status -cne $status -or
        $audit.status -cne $status -or $audit.reason -cnotin $Reasons) {
        throw "Expected $status ($Reasons) for $where. Got exit $code, $($audit.reason). $($result.error) $($result.initial.diagnostic)"
    }
    if (!$time.constraintsComplete -or $time.worstSetupSlackNs -le 0 -or $time.worstHoldSlackNs -le 0 -or
        !(Select-String -LiteralPath $result.initial.simulate.stdout -SimpleMatch $config.passMarker -Quiet)) {
        throw "The ordinary setup/hold or functional control failed for $where."
    }
    if (!$pass) {
        $reason=if ($Name -cin 'recovery','removal') {'slack_violation'} else {'reset_path_'+$audit.reason}
        if ($time.reason -cne $reason -or !$audit.diagnostic) {throw "Wrong timing diagnostic for $where."}
    }
    $corners=@($time.checks.corner | Sort-Object -Unique)
    $expected=2*$corners.Count*$pairs.Count
    if ($corners.Count -ne 3 -or $audit.expected -ne $expected -or $audit.checks.Count -ne $expected -or
        $audit.timed -ne $Timed -or @($audit.checks | Where-Object kind -CEQ 'timed').Count -ne $Timed) {
        throw "Wrong reset timing coverage for $where."
    }
    Confirm-ResetReport $audit.reportPath $audit.reportSha256
    Confirm-ResetReport $audit.registersPath $audit.registersSha256
    foreach ($pair in $pairs) {
        foreach ($corner in $corners) {
            foreach ($type in 'recovery','removal') {
                $rows=@($audit.checks | Where-Object {
                    $_.id -ceq $pair.id -and $_.corner -ceq $corner -and $_.check -ceq $type
                })
                $row=$rows[0]
                if ($rows.Count -ne 1 -or $row.from -cne $pair.from -or $row.to -cne $pair.to -or $row.clock -cne $pair.clock) {
                    throw "Ambiguous or missing $type record for $($pair.id) at $corner in $where."
                }
                if ($row.kind -cne 'missing_endpoint') {
                    Confirm-ResetReport $row.timedReportPath $row.timedSha256
                    Confirm-ResetReport $row.excludedReportPath $row.excludedSha256
                }
                if ($row.kind -ceq 'timed') {
                    if ($null -eq $row.slackNs -or $null -eq $row.relationshipNs -or
                        $row.reportPath -cne $row.timedReportPath) {throw "Missing native timed path for $where."}
                } elseif ($null -ne $row.slackNs -or $null -ne $row.relationshipNs -or $row.reason -cne $row.kind -or
                    ($row.kind -ceq 'false_path' -and $row.reportPath -cne $row.excludedReportPath)) {
                    throw "Untimed check received numeric credit or the wrong report in $where."
                }
            }
        }
    }
    foreach ($type in 'recovery','removal') {
        $values=@($audit.checks | Where-Object { $_.check -ceq $type -and $_.kind -ceq 'timed' } | ForEach-Object {$_.slackNs})
        $minimum=if ($values.Count) {($values | Measure-Object -Minimum).Minimum}
        if ($minimum -cne $audit['worst'+$type.Substring(0,1).ToUpperInvariant()+$type.Substring(1)+'SlackNs']) {
            throw "Incorrect $type slack reduction in $where."
        }
    }
    $audit
}

$full=Invoke-ResetTiming 'rtlcheck' 'covered' 12
if ($full.checks | Where-Object { $_.reason -cne 'covered' -or $_.slackNs -le 0 -or
    $_.relationshipNs -ne $(if ($_.check -eq 'recovery') {20} else {0}) }) {throw 'Healthy path evidence is incomplete.'}
Write-Host 'PASS Confirms both reset pins for recovery and removal at every corner'

$single=Invoke-ResetTiming 'single-cut' 'false_path' 6
if ($single.checks | Where-Object {($_.kind -ceq 'false_path') -ne ($_.id -ceq 'lane1')}) {throw 'Wrong lane excluded.'}
Write-Host 'PASS Detects a cut to only one consumer despite positive setup and hold'

foreach ($part in 'setup','hold') {
    $affected=if ($part -eq 'setup') {'recovery'} else {'removal'}
    $cut=Invoke-ResetTiming "$part-cut" 'false_path' 9
    if ($cut.checks | Where-Object {($_.kind -ceq 'false_path') -ne ($_.id -ceq 'lane1' -and $_.check -ceq $affected)}) {
        throw "The -$part exception leaked into another lane or timing check."
    }
    Write-Host "PASS Restricts a -$part exception to lane 1 $affected"
}

# On this Cyclone IV E fit, excluding both lanes causes a launcher replica.
# The fixture names the fitted replica, not the original output register.
$all=Invoke-ResetTiming 'all-cut' 'false_path' 0
if ($all.checks | Where-Object kind -CNE 'false_path') {throw 'Expected positive evidence of every exclusion.'}
Write-Host 'PASS Distinguishes an entirely false-pathed reset from positive path coverage'

$stale=Invoke-ResetTiming 'stale-source' 'untimed' 0
if ($stale.checks | Where-Object kind -CNE 'untimed') {throw 'A different launcher satisfied the original register pair.'}
Write-Host 'PASS Preserves untimed when both named registers exist but no path connects the pair'

$retarget=Invoke-ResetTiming 'retarget' 'covered' 12
if ($retarget.checks | Where-Object { $_.from -ceq $stale.checks[0].from -or $_.reason -cne 'covered' }) {
    throw 'The expected fitted launcher was not independently checked.'
}
Write-Host 'PASS Recovers all local reset paths by targeting the actual registered copy'

foreach ($type in 'recovery','removal') {
    $affected=if ($type -ceq 'recovery') {'lane1'} else {'lane0'}
    $negative=Invoke-ResetTiming $type ($type+'_violation') 12
    $bad=@($negative.checks | Where-Object reason -CNE 'covered')
    if (!$bad.Count -or ($bad | Where-Object { $_.id -cne $affected -or $_.check -cne $type -or $_.slackNs -ge 0 })) {
        throw "Wrong lane or timing cause for $type violation."
    }
    Write-Host "PASS Keeps the ordinary timing failure and adds the native $type violation on $affected"
}

$alias=Invoke-ResetTiming 'alias-one' 'false_path' 21
if ($alias.checks | Where-Object {($_.kind -ceq 'false_path') -ne
    ($_.clock -ceq 'core' -and $_.id -ceq 'lane1' -and $_.check -ceq 'recovery')}) {throw 'Clock aliases supplied evidence for each other.'}
Write-Host 'PASS Selects the excluded core-to-core paths even when slow covers the same pins'

$groups=Invoke-ResetTiming 'alias-groups' 'covered' 24
if ($groups.checks | Where-Object { $_.reason -cne 'covered' -or ($_.check -ceq 'recovery' -and
    $_.relationshipNs -ne $(if ($_.clock -ceq 'slow') {40} else {20})) }) {throw 'A cross-mode exception masked a local clock path.'}
Write-Host 'PASS Separates local clock checks from cross-mode false paths'

$missing=Invoke-ResetTiming 'missing' 'missing_endpoint' 6 {param($paths) $paths[1].to='capture[9]~reg0'}
if ($missing.checks | Where-Object {($_.kind -ceq 'missing_endpoint') -ne ($_.id -ceq 'lane1') -or
    ($_.id -ceq 'lane1' -and ($_.missingEndpoints -join ',') -cne 'capture[9]~reg0')}) {throw 'Wrong missing consumer.'}
Write-Host 'PASS Separates an absent endpoint from an unmatched pair of existing registers'

$margins=Invoke-ResetTiming 'margins' @('recovery_violation','removal_violation') 12 {
    param($paths)
    $paths[0].minRemovalSlackNs=20
    $paths[1].minRecoverySlackNs=20
}
foreach ($row in $margins.checks) {
    $raised=($row.id -ceq 'lane0') -eq ($row.check -ceq 'removal')
    $reason=if ($raised) {$row.check+'_violation'} else {'covered'}
    if ($row.slackNs -le 0 -or $row.reason -cne $reason -or $row.requiredSlackNs -ne 20*[int]$raised) {
        throw 'Incorrect positive slack threshold or lane.'
    }
}
Write-Host 'PASS Enforces separate per-lane recovery and removal margins even on positive slack'

$bounds=Invoke-ResetTiming 'bounds' 'relaxed_relationship' 12 {
    param($paths)
    $paths[0].minRemovalRelationshipNs=0.1
    $paths[1].maxRecoveryRelationshipNs=19.9
}
if ($bounds.checks | Where-Object {($_.reason -ceq 'relaxed_relationship') -ne
    (($_.id -ceq 'lane0') -eq ($_.check -ceq 'removal'))}) {throw 'Wrong relationship policy evidence.'}
Write-Host 'PASS Checks declared relationships independently for each check and endpoint'
Write-Host "Evidence: $root"
