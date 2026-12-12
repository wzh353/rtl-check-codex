function Read-RtlBusSkewSettings($Groups, $Clocks) {
    $field = 'synthesis.timing.busSkew'
    if ($Groups -isnot [array] -or $Groups.Count -eq 0) { throw "$field must be a nonempty array." }
    $ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($group in $Groups) {
        if ($group -isnot [Collections.IDictionary] -or $group.Keys.Where({ $_ -cnotin @('id','launchClock','latchClock','maxSkewNs','lanes') }).Count) {
            throw "Expected $field entries with id, launchClock, latchClock, maxSkewNs and lanes."
        }
        $id = $group['id']
        if ($id -isnot [string] -or [string]::IsNullOrWhiteSpace($id) -or $id -match '[\r\n\t]' -or -not $ids.Add($id)) {
            throw "$field needs a unique, single-line id for each bus."
        }
        foreach ($key in @('launchClock','latchClock')) {
            if ($group[$key] -isnot [string] -or -not $Clocks.Contains($group[$key])) { throw "$field '$id' needs a declared $key." }
        }
        $budget = Read-RtlSlackMinimum $group['maxSkewNs'] "$field '$id'.maxSkewNs"
        if ($group['lanes'] -isnot [array] -or $group.lanes.Count -lt 2) { throw "$field '$id' must identify at least two physical lanes." }
        $seen = @{ from = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                   to = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal) }
        $lanes = @(foreach ($lane in $group.lanes) {
            if ($lane -isnot [Collections.IDictionary] -or $lane.Count -ne 2) { throw "$field '$id' lanes require from and to." }
            foreach ($key in @('from','to')) {
                $node = $lane[$key]
                if ($node -isnot [string] -or [string]::IsNullOrWhiteSpace($node) -or $node.Trim() -cne $node -or
                    $node -match '[\x00-\x1f;*?]' -or -not $seen[$key].Add($node)) { throw "$field '$id' needs a distinct exact physical $key node per lane." }
            }
            [ordered]@{ from = $lane.from; to = $lane.to }
        })
        [ordered]@{ id = $id; launchClock = $group.launchClock; latchClock = $group.latchClock; maxSkewNs = $budget; lanes = $lanes }
    }
}

function Read-RtlSkewReport([string]$Path, [string]$Corner) {
    $assignments = [Collections.Generic.List[object]]::new()
    $expectedRows = -1
    $expectedViolations = -1
    $worstSlack = $null
    $limit = 0
    $rows = 0
    $violations = 0
    $model = $null
    $nextModel = $false
    $emptyHeader = $false
    $empty = $false
    $inside = $false
    $header = $false
    $group = $null
    $side = $null
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $reader = [IO.File]::OpenText($Path)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            if ($empty -and $line.Trim()) { throw "Unexpected data after an empty skew report at $Corner." }
            if ($line.Trim() -ceq '; Report Max Skew ;') { $emptyHeader = $true }
            if ($emptyHeader -and $line.Trim() -ceq 'Nothing to report.' -and $expectedRows -lt 0) { $empty = $true; continue }
            if ($line -cmatch '^Report Max Skew: Found (\d+) paths? \((\d+) violated\)\. Worst case slack is (-?\d+(?:\.\d+)?)\s*$') {
                $expectedRows = [int]$Matches[1]
                $expectedViolations = [int]$Matches[2]
                $worstSlack = [double]::Parse($Matches[3], $culture)
            }
            if ($line -cmatch '^\s*-npaths (\d+)\s*$') { $limit = [int]$Matches[1] }
            if ($nextModel) { $model = $line.Trim(); $nextModel = $false }
            if ($line.Trim() -ceq 'Delay Model:') { $nextModel = $true }
            if ($line -cmatch '^; Summary of Paths\s*;$') { $inside = $true; continue }
            if (-not $inside) { continue }
            if ([string]::IsNullOrWhiteSpace($line)) { break }
            if ($line.StartsWith('+')) { continue }
            $columns = @($line.Trim().Trim(';').Split(';').Trim())
            if ($columns.Count -ne 9) { throw "Unexpected skew table columns at $Corner in $Path." }
            $kind = $columns[0]
            if ($kind -ceq 'Name') {
                if (($columns -join '|') -cne 'Name|Slack|Required Skew|Actual Skew|From Node|To Node|Launch Clock|Latch Clock|Options') {
                    throw "Unrecognized skew table header at $Corner."
                }
                $header = $true
                continue
            }
            if ($kind -cin @('- Skew for the Latest Arrival','- Skew for the Earliest Arrival')) {
                if (-not $group) { throw "Skew arrival rows have no assignment at $Corner." }
                $side = if ($kind -ceq '- Skew for the Latest Arrival') { 'latest' } else { 'earliest' }
                continue
            }
            if ($kind -cnotin @('set_max_skew','--') -or ($columns[1..3] -notmatch '^-?\d+(?:\.\d+)?$')) {
                throw "Unrecognized skew evidence at $Corner in $Path."
            }
            $slack = [double]::Parse($columns[1], $culture)
            $required = [double]::Parse($columns[2], $culture)
            $actual = [double]::Parse($columns[3], $culture)
            # The three independently printed numbers can differ by one printed unit after rounding.
            $places = $columns[1].Length - $columns[1].IndexOf('.') - 1
            $unit = if ($columns[1].Contains('.')) { [Math]::Pow(10, -$places) } else { 1 }
            if ([Math]::Abs($required - $actual - $slack) -gt 1.51 * $unit) { throw "Inconsistent numeric skew evidence at $Corner." }
            if ($kind -ceq 'set_max_skew') {
                $group = @{ slackNs = $slack; requiredSkewNs = $required; actualSkewNs = $actual
                    fromExpression = $columns[4]; toExpression = $columns[5]; options = $columns[8]
                    latest = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                    earliest = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                    rowCounts = @{ latest = 0; earliest = 0 }; limit = $limit; worstLaneSlack = $null }
                $assignments.Add($group)
                $side = $null
            } else {
                if (-not $group -or -not $side -or $required -ne $group.requiredSkewNs -or $slack -lt $group.slackNs) {
                    throw "Skew lane rows disagree with their assignment at $Corner."
                }
                $null = $group[$side].Add(($columns[4..7] -join [char]9))
                $group.rowCounts[$side]++
                if ($null -eq $group.worstLaneSlack -or $slack -lt $group.worstLaneSlack) { $group.worstLaneSlack = $slack }
                if ($slack -lt 0) { $violations++ }
                $rows++
            }
        }
    }
    finally { $reader.Dispose() }
    if ($empty) { return }
    $reportedWorst = ($assignments | ForEach-Object { $_.slackNs } | Measure-Object -Minimum).Minimum
    if (-not $header -or $model -cne $Corner -or $rows -ne $expectedRows -or $rows -lt 1 -or $limit -lt 1 -or
        $violations -ne $expectedViolations -or $reportedWorst -ne $worstSlack -or
        ($assignments | Where-Object { -not $_.earliest.Count -or -not $_.latest.Count -or $_.worstLaneSlack -ne $_.slackNs })) {
        throw "Incomplete or inconsistent native skew report for $Corner in $Path."
    }
    $assignments.ToArray()
}

function Get-RtlSkewCheck($Bus, [array]$Assignments, [string]$Corner, [string]$ReportPath) {
    $check = [ordered]@{ id = $Bus.id; corner = $Corner; launchClock = $Bus.launchClock; latchClock = $Bus.latchClock
        maxSkewNs = $Bus.maxSkewNs; reason = 'not_analyzed'; coveredLanes = @(); missingLanes = $Bus.lanes
        requiredSkewNs = $null; actualSkewNs = $null; slackNs = $null; reportPath = $ReportPath }
    if (-not $Assignments.Count) { return $check }
    # Never combine complementary assignments or mix arrival directions to complete a bus.
    $candidates = foreach ($group in $Assignments) {
        $covered = [Collections.Generic.List[object]]::new()
        $missing = [Collections.Generic.List[object]]::new()
        foreach ($lane in $Bus.lanes) {
            $key = @($lane.from, $lane.to, $Bus.launchClock, $Bus.latchClock) -join [char]9
            if ($group.latest.Contains($key) -and $group.earliest.Contains($key)) { $covered.Add($lane) } else { $missing.Add($lane) }
        }
        $broader = $group.latest.Count -gt $covered.Count -or $group.earliest.Count -gt $covered.Count -or
            $group.rowCounts.latest -ge $group.limit -or $group.rowCounts.earliest -ge $group.limit
        $reason = if ($missing.Count) { 'missing_lanes' }
            elseif ($group.slackNs -lt 0 -or $group.actualSkewNs -gt $Bus.maxSkewNs) {
                if ($broader) { 'broader_constraint_violation' } else { 'skew_violation' }
            }
            elseif ($group.requiredSkewNs -gt $Bus.maxSkewNs) { 'weak_constraint' }
            else { 'covered' }
        [pscustomobject]@{ group = $group; covered = $covered.ToArray(); missing = $missing.ToArray(); reason = $reason
            rank = [array]::IndexOf(@('skew_violation','covered','broader_constraint_violation','weak_constraint','missing_lanes'), $reason) }
    }
    $best = $candidates | Sort-Object { $_.missing.Count }, rank, { $_.group.slackNs } | Select-Object -First 1
    $check.reason = $best.reason
    $check.coveredLanes = $best.covered
    $check.missingLanes = $best.missing
    if ($best.covered.Count) {
        foreach ($key in @('requiredSkewNs','actualSkewNs','slackNs','fromExpression','toExpression','options')) { $check[$key] = $best.group[$key] }
    }
    return $check
}

function Add-RtlBusSkewEvidence($Timing, $Settings, [string]$Qsf, [string]$Directory, [int]$Timeout, [int[]]$FailOnWarnings) {
    $work = [IO.Path]::GetDirectoryName($Qsf)
    $name = [IO.Path]::GetFileNameWithoutExtension($Qsf)
    $script = "$name.skew.tcl"
    [IO.File]::Copy((Join-Path $PSScriptRoot 'timequest-skew.tcl'), (Join-Path $work $script))
    $process = Invoke-RtlProcess $Settings.analyzer @('-t', $script, $name) $work (Join-Path $Directory 'quartus_skew') $Timeout
    $native = Get-RtlQuartusResult $process 'skew analysis' '\bTimeQuest Timing Analyzer was successful\.' $Timeout $FailOnWarnings
    $audit = [ordered]@{ status = 'error'; reason = 'native_error'; process = $process; checks = @(); diagnostic = $native.diagnostic }
    $Timing.busSkew = $audit
    if ($native.status -eq 'passed') {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $checks = [Collections.Generic.List[object]]::new()
        try {
            foreach ($marker in Select-String -LiteralPath $process.stdout -Pattern '^RTL_CHECK_SKEW\t(\d+)\t([^\t]+)$' -CaseSensitive) {
                $index = [int]$marker.Matches[0].Groups[1].Value
                $corner = $marker.Matches[0].Groups[2].Value
                if ($index -ne $seen.Count -or -not $seen.Add($corner)) { throw 'Duplicate or missing native skew corner index.' }
                $file = "$name.skew-$index.rpt"
                $assignments = @(Read-RtlSkewReport (Join-Path $work $file) $corner)
                $reportPath = Join-Path $Directory "work/$file"
                foreach ($bus in $Settings.busSkew) { $checks.Add((Get-RtlSkewCheck $bus $assignments $corner $reportPath)) }
            }
            if (-not $seen.Count -or @($Timing.checks | Where-Object { -not $seen.Contains($_.corner) }).Count) {
                throw 'At least one timing corner has no native skew report.'
            }
            $failed = $checks | Where-Object reason -cne 'covered' | Select-Object -First 1
            $audit.status = if ($failed) { 'failed' } else { 'passed' }
            $audit.reason = if ($failed) { $failed.reason } else { 'covered' }
            if ($failed) {
                $audit.diagnostic = "TimeQuest bus '$($failed.id)' at $($failed.corner): $($failed.reason). Covered $($failed.coveredLanes.Count) of $($failed.coveredLanes.Count + $failed.missingLanes.Count) lanes. See $($failed.reportPath)."
            }
        }
        catch {
            $audit.reason = 'unrecognized_report'
            $audit.diagnostic = $_.Exception.Message
        }
        $audit.checks = $checks.ToArray()
    }
    if ($audit.status -ne 'passed' -and ($Timing.status -eq 'passed' -or -not $Timing['violations'])) {
        Set-RtlHardwareGateFailure $Timing $audit.status ('bus_skew_' + $audit.reason) $audit.diagnostic
    }
}
