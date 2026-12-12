function Read-RtlPangoIoTimingLimits($Value, $Clocks, [switch]$InputSetupHold) {
    $field = if ($InputSetupHold) { 'synthesis.timing.inputSetupHold' } else { 'synthesis.timing.clockToOutput' }
    $direction = if ($InputSetupHold) { 'input' } else { 'output' }
    $bounds = if ($InputSetupHold) { 'maxSetupNs', 'maxHoldNs' } else { 'minNs', 'maxNs' }
    $keys = @('clock', 'port') + $bounds
    if ($Value -isnot [array] -or -not $Value.Count) { throw "$field must be a nonempty array." }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $Value) {
        if ($entry -isnot [System.Collections.IDictionary] -or
            @($entry.Keys | Where-Object { $_ -cnotin $keys }).Count) {
            throw "$field entries must contain clock, port, and $($bounds -join ' or ')."
        }
        $clock = $entry['clock']
        $port = $entry['port']
        if ($clock -isnot [string] -or -not $Clocks.psbase.Contains($clock)) {
            throw "$field clock '$clock' must be named in synthesis.timing.clocks."
        }
        if ($port -isnot [string] -or $port -cnotmatch '\A[A-Za-z_][A-Za-z0-9_.$]*(?:\[-?\d+\])*\z') {
            throw "$field requires a literal $direction port name or bus bit."
        }
        if (-not $seen.Add("$clock $port")) { throw "Duplicate $field limit for '$clock' and '$port'." }
        $limit = [ordered]@{ clock = $clock; port = $port }
        foreach ($bound in $bounds) {
            if (-not $entry.Contains($bound)) { continue }
            $number = $entry[$bound]
            if (($number -isnot [int] -and $number -isnot [long] -and $number -isnot [double]) -or
                -not [double]::IsFinite($number)) { throw "$field.$bound must be a finite number." }
            $limit[$bound] = [double]$number
        }
        if ($InputSetupHold -and $limit.Count -eq 2) { throw "$field requires maxSetupNs or maxHoldNs." }
        if (-not $InputSetupHold -and ($limit.Count -eq 2 -or
            ($limit.Contains('minNs') -and $limit.Contains('maxNs') -and $limit.minNs -gt $limit.maxNs))) {
            throw "$field requires at least one bound, and minNs must not exceed maxNs."
        }
        $limit
    }
}

function Read-RtlPangoClockToOutputLimits($Value, $Clocks) {
    Read-RtlPangoIoTimingLimits $Value $Clocks
}

function Read-RtlPangoIoTimingReport([string]$Path, [switch]$InputSetupHold) {
    $heading = if ($InputSetupHold) { 'Input Ports Setup/Hold' } else { 'Output Ports Clock-to-out' }
    $headingLine = 0
    $lineNumber = 0
    $borders = 0
    $header = $null
    $units = $false
    $scope = [ordered]@{ clock = $null; port = $null }
    $rows = [Collections.Generic.List[object]]::new()
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $namePattern = [regex]::new('\G\S+')
    $clockLabel = if ($InputSetupHold) { 'to Clk \(Edge\)' } else { 'to port\(ns\)' }
    $unitsPattern = "^\s*Clock\s+Port\s+Type\s+Type\s+$clockLabel\s+$clockLabel\s+Clock\s*$"
    $firstLabel, $secondLabel = if ($InputSetupHold) { 'Setup\(ns\)', 'Hold\(ns\)' }
        else { 'Max Clk \(Edge\)', 'Min Clk \(Edge\)' }
    $headerPattern = '^\s*(?<clock>Reference)\s+(?<port>Input|Output)\s+(?<reg>IO Reg)\s+Delay\s+' +
        "(?<first>$firstLabel)\s+(?<firstCorner>Process Corner)\s+" +
        "(?<second>$secondLabel)\s+(?<secondCorner>Process Corner)\s+(?<end>Internal)\s*$"
    $firstBound, $secondBound = if ($InputSetupHold) { 'setup', 'hold' } else { 'max', 'min' }
    $columns = [ordered]@{ first = $firstBound; second = $secondBound }
    foreach ($line in [IO.File]::ReadLines($Path)) {
        $lineNumber++
        if (-not $headingLine) {
            if ($line.Trim() -ceq $heading) { $headingLine = $lineNumber }
            continue
        }
        if ($line -match '^\s*-{8,}\s*$') {
            $borders++
            if ($borders -eq 2 -and (-not $header -or -not $units)) { return }
            if ($borders -eq 3) {
                if ($scope.clock -or $scope.port) { return }
                return @{ headingLine = $headingLine; rows = $rows.ToArray() }
            }
            continue
        }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($borders -eq 1) {
            if (-not $header) {
                $header = [regex]::Match($line, $headerPattern)
                if (-not $header.Success) { return }
            } elseif ($line -cmatch $unitsPattern) {
                $units = $true
            } else { return }
            continue
        }
        if ($borders -ne 2) { return }
        $offsets = $header.Groups
        $padded = $line.PadRight($offsets['end'].Index)
        # A long name can occupy the rest of its line, with the next column starting on the following line.
        $wrap = $false
        foreach ($column in @('clock', 'port')) {
            $start = $offsets[$column].Index
            $next = if ($column -ceq 'clock') { $offsets['port'].Index } else { $offsets['reg'].Index }
            if ($scope[$column]) {
                if ($padded.Substring($start, $next - $start).Trim()) { return }
                continue
            }
            $token = $namePattern.Match($padded, $start)
            if (-not $token.Success) { return }
            $scope[$column] = $token.Value
            if ($start + $token.Length -ge $next) {
                if ($start + $token.Length -ne $line.TrimEnd().Length) { return }
                $wrap = $true
                break
            }
        }
        if ($wrap) { continue }
        foreach ($column in $columns.Keys) {
            $start = $offsets[$column].Index
            $cornerStart = $offsets[$column + 'Corner'].Index
            $end = if ($column -ceq 'first') { $offsets['second'].Index } else { $offsets['end'].Index }
            $delay = $padded.Substring($start, $cornerStart - $start).Trim()
            $corner = $padded.Substring($cornerStart, $end - $cornerStart).Trim()
            if (-not ($delay -or $corner)) { continue }
            if ($corner -cnotin @('SLOW', 'FAST') -or $delay -cnotmatch '^(-?\d+(?:\.\d+)?) \(([rf])\)$') { return }
            $actual = [double]0
            if (-not [double]::TryParse($Matches[1], [Globalization.NumberStyles]::Float, $culture, [ref]$actual) -or
                -not [double]::IsFinite($actual)) { return }
            $rows.Add([ordered]@{
                clock = $scope.clock; port = $scope.port; bound = $columns[$column]; corner = $corner.ToLowerInvariant()
                clockEdge = if ($Matches[2] -ceq 'r') { 'rising' } else { 'falling' }
                actualNs = $actual; line = $lineNumber
            })
        }
        $scope.clock = $null
        $scope.port = $null
    }
}

function Read-RtlPangoClockToOutputReport([string]$Path) {
    Read-RtlPangoIoTimingReport $Path
}

function Get-RtlPangoIoTimingEvidence([string]$Path, $Limits, $NativeReport, [switch]$InputSetupHold) {
    $table = if ($InputSetupHold) { 'Input Ports Setup/Hold' } else { 'Output Ports Clock-to-out' }
    $reason = if ($InputSetupHold) { 'input_setup_hold' } else { 'clock_to_output' }
    $bounds = if ($InputSetupHold) { [ordered]@{ setup = 'maxSetupNs'; hold = 'maxHoldNs' } }
        else { [ordered]@{ max = 'maxNs'; min = 'minNs' } }
    $evidence = [ordered]@{
        status = 'error'; reason = "unrecognized_$($reason)_report"; limits = $Limits
        checks = @(); missing = @(); violations = @()
        diagnostic = "PDS did not provide a readable $table table."
    }
    $report = if ($PSBoundParameters.ContainsKey('NativeReport')) { $NativeReport }
        else { Read-RtlPangoIoTimingReport $Path -InputSetupHold:$InputSetupHold }
    if (-not $report) { return $evidence }
    $evidence.reportSha256 = (Get-FileHash -LiteralPath $Path).Hash
    $evidence.headingLine = $report.headingLine
    $missing = [Collections.Generic.List[object]]::new()
    $evidence.checks = @(foreach ($limit in $Limits) {
        $rows = @($report.rows | Where-Object { $_.clock -ceq $limit.clock -and $_.port -ceq $limit.port })
        foreach ($bound in $bounds.Keys) {
            if (-not $limit.Contains($bounds[$bound])) { continue }
            $required = $limit[$bounds[$bound]]
            foreach ($corner in @('slow', 'fast')) {
                $matched = @($rows | Where-Object { $_.bound -ceq $bound -and $_.corner -ceq $corner })
                if (-not $matched.Count) {
                    $missing.Add([ordered]@{ clock = $limit.clock; port = $limit.port; bound = $bound; corner = $corner; limitNs = $required })
                    continue
                }
                foreach ($row in $matched) {
                    $row.limitNs = $required
                    $row.passed = if ($bound -ceq 'min') { $row.actualNs -ge $required } else { $row.actualNs -le $required }
                    $row
                }
            }
        }
    })
    $evidence.missing = $missing.ToArray()
    $evidence.violations = @($evidence.checks | Where-Object { -not $_.passed })
    if ($missing.Count -or $evidence.violations.Count) {
        $first = if ($missing.Count) { $missing[0] } else { $evidence.violations[0] }
        $measurement = if ($InputSetupHold) { "$($first.bound) requirement for '$($first.port)' relative to '$($first.clock)'" }
            else { "$($first.bound) clock-to-output delay from '$($first.clock)' to '$($first.port)'" }
        $scope = "$measurement at the $($first.corner) corner"
        if ($missing.Count) {
            $evidence.reason = "$($reason)_unmeasured"
            $evidence.diagnostic = "PDS reported no $scope."
        } else {
            $evidence.status = 'failed'
            $evidence.reason = "$($reason)_violation"
            $evidence.diagnostic = "PDS $scope ($($first.clockEdge) clock edge) is $($first.actualNs) ns, limit $($first.limitNs) ns."
        }
    } else {
        $evidence.status = 'passed'
        $evidence.reason = $null
        $evidence.diagnostic = $null
    }
    return $evidence
}

function Get-RtlPangoClockToOutputEvidence([string]$Path, $Limits, $NativeReport) {
    Get-RtlPangoIoTimingEvidence @PSBoundParameters
}

function Read-RtlPangoOutputBusSkewLimits($Value, $Clocks) {
    Read-RtlOutputBusSkewLimits $Value $Clocks
}

function Get-RtlPangoOutputBusSkewEvidence([string]$Path, $Groups, $NativeReport) {
    $evidence = [ordered]@{
        status = 'error'; reason = 'unrecognized_output_bus_skew_report'; limits = $Groups
        checks = @(); missing = @(); violations = @()
        diagnostic = 'PDS did not provide a readable Output Ports Clock-to-out table for output bus skew.'
    }
    if (-not $NativeReport) { return $evidence }
    $evidence.headingLine = $NativeReport.headingLine
    $evidence.reportSha256 = (Get-FileHash -LiteralPath $Path).Hash
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $numberStyle = [Globalization.NumberStyles]::Float
    $missing = [Collections.Generic.List[object]]::new()
    $evidence.checks = @(foreach ($group in $Groups) {
        $clockRows = @($NativeReport.rows | Where-Object { $_.clock -ceq $group.clock -and $_.clockEdge -ceq $group.clockEdge })
        foreach ($corner in @('slow', 'fast')) {
            $cornerRows = @($clockRows | Where-Object corner -CEQ $corner)
            $lanes = @(foreach ($port in $group.ports) {
                $rows = @($cornerRows | Where-Object port -CEQ $port)
                $min = @($rows | Where-Object bound -CEQ 'min')
                $max = @($rows | Where-Object bound -CEQ 'max')
                $issue = if (-not $min.Count -or -not $max.Count) { 'missing_bounds' }
                    elseif ($min.Count -ne 1 -or $max.Count -ne 1) { 'ambiguous_bounds' }
                    elseif ($min[0].actualNs -gt $max[0].actualNs) { 'reversed_bounds' }
                if ($issue) {
                    $missing.Add([ordered]@{ id = $group.id; clock = $group.clock; clockEdge = $group.clockEdge
                        corner = $corner; port = $port; reason = $issue; minRows = $min.Count; maxRows = $max.Count })
                    continue
                }
                # Subtract decimal report values before comparing an exact nanosecond limit.
                $minNs = [decimal]::Parse($min[0].actualNs.ToString('R', $culture), $numberStyle, $culture)
                $maxNs = [decimal]::Parse($max[0].actualNs.ToString('R', $culture), $numberStyle, $culture)
                [ordered]@{ port = $port; minNs = $minNs; minLine = $min[0].line; maxNs = $maxNs; maxLine = $max[0].line }
            })
            if ($lanes.Count -ne $group.ports.Count) { continue }

            $worst = Get-RtlDistinctOutputBusSkew $lanes
            $early = $worst.earliest
            $late = $worst.latest
            [ordered]@{ id = $group.id; clock = $group.clock; clockEdge = $group.clockEdge; corner = $corner
                limitNs = $group.maxSkewNs; actualNs = $worst.actualNs; passed = $worst.actualNs -le $group.maxSkewNs
                earliest = [ordered]@{port=$early.port; actualNs=$early.minNs; line=$early.minLine}
                latest = [ordered]@{port=$late.port; actualNs=$late.maxNs; line=$late.maxLine}
                lanes = $lanes }
        }
    })
    $evidence.missing = $missing.ToArray()
    $evidence.violations = @($evidence.checks | Where-Object { -not $_.passed })
    if ($missing.Count) {
        $first = $missing[0]
        $evidence.reason = 'output_bus_skew_unmeasured'
        $evidence.diagnostic = "PDS output bus '$($first.id)' has $($first.reason) for '$($first.port)' at the $($first.corner) corner ($($first.clock) $($first.clockEdge) edge). Found $($first.minRows) minimum and $($first.maxRows) maximum rows."
    } elseif ($evidence.violations.Count) {
        $first = $evidence.violations[0]
        $evidence.status = 'failed'
        $evidence.reason = 'output_bus_skew_violation'
        $evidence.diagnostic = "PDS output bus '$($first.id)' at the $($first.corner) corner ($($first.clock) $($first.clockEdge) edge) has $($first.actualNs) ns of skew between '$($first.earliest.port)' and '$($first.latest.port)', limit $($first.limitNs) ns."
    } else {
        $evidence.status = 'passed'
        $evidence.reason = $null
        $evidence.diagnostic = $null
    }
    return $evidence
}
