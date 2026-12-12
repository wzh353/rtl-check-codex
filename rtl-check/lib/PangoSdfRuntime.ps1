function Read-RtlPangoSdfRuntimeSettings($Value) {
    $field = 'netlistSimulation.sdfRuntime'
    if ($Value -isnot [System.Collections.IDictionary] -or -not $Value.Count -or
        @($Value.Keys | Where-Object { $_ -cnotin @('maxViolations', 'maxZeroedLimits') }).Count) {
        throw "$field requires maxViolations or maxZeroedLimits."
    }
    foreach ($key in $Value.Keys) {
        if (($Value[$key] -isnot [int] -and $Value[$key] -isnot [long]) -or $Value[$key] -lt 0) {
            throw "$field.$key must be a nonnegative integer."
        }
    }
    return $Value
}

function Add-RtlModelSimTimingInterval($Event) {
    $stamp = '\d+(?:\.\d+)?'
    $unit = 'fs|ps|ns|us|ms|sec|s'
    $pattern = "^\s*(?<first>[^:,]*):\s*(?<a>$stamp)\s*(?<au>$unit),\s*(?<second>[^:,]*):\s*(?<b>$stamp)\s*(?<bu>$unit),\s*(?<limit>[+-]?$stamp)\s*(?<lu>$unit)\s*$"
    $parsed = [regex]::Match($Event.arguments, $pattern)
    if (-not $parsed.Success) { return }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $first = [decimal]::Parse($parsed.Groups['a'].Value, $culture)
    $second = [decimal]::Parse($parsed.Groups['b'].Value, $culture)
    $limit = [decimal]::Parse($parsed.Groups['limit'].Value, $culture)
    try {
        $firstFs = ConvertTo-RtlVcdTick $first $parsed.Groups['au'].Value '1fs'
        $secondFs = ConvertTo-RtlVcdTick $second $parsed.Groups['bu'].Value '1fs'
        $limitFs = ConvertTo-RtlVcdTick ([Math]::Abs($limit)) $parsed.Groups['lu'].Value '1fs'
    } catch { return }
    $Event.edges = @(
        [ordered]@{ event=$parsed.Groups['first'].Value.Trim(); time=$first; unit=$parsed.Groups['au'].Value }
        [ordered]@{ event=$parsed.Groups['second'].Value.Trim(); time=$second; unit=$parsed.Groups['bu'].Value }
    )
    $Event.intervalFs = [decimal]$secondFs - [decimal]$firstFs
    $Event.limitFs = [decimal]$limitFs * [Math]::Sign($limit)
}

function Get-RtlModelSimTimingAudit($Process, $Sdf, $Settings) {
    $Settings = $Settings ?? @{}
    $audit = [ordered]@{status='unavailable'; instance=$Sdf.instance; corner=$Sdf.corner; selection=$Sdf['selection']; sdfSha256=$Sdf.sha256
        logs=[ordered]@{}; settings=$Settings; counts=$null; violations=@(); zeroedLimits=@(); diagnostic=$null}
    if ($Process['arguments'] | Where-Object { $_ -cin @('+notimingchecks', '+no_tchk_msg') }) {
        $audit.diagnostic = 'The ModelSim invocation disables timing checks or their diagnostics.'
        return $audit
    }
    $scope = '/' + $Sdf.instance.Replace('.', '/')
    $prefix = '^\s*(?:#\s*)?\*\*\s+'
    $source = '(?<file>.+?)\((?<line>\d+)\):\s*'
    $checks = 'setup|hold|setuphold|recovery|removal|recrem|width|period|skew|timeskew|fullskew|nochange'
    $violation = [regex]::new($prefix + '(?<severity>Warning|Error|Fatal)(?: \([^)]+\))?:\s*(?:\((?<code>vsim-\d+)\)\s*)?' +
        "(?:$source)?\`$(?<check>$checks)\(\s*(?<args>.*?)\s*\);\s*$")
    $location = [regex]::new('^\s*(?:#\s*)?Time:\s*(?<time>\d+(?:\.\d+)?)\s*(?<unit>fs|ps|ns|us|ms|sec|s)\s+' +
        '(?:Iteration:\s*\d+\s+)?(?:Instance|Scope):\s*(?<scope>/.*?)(?:\s+File:\s+.*)?\s*$')
    $zeroed = [regex]::new($prefix + 'Warning:\s*\(vsim-3004\)\s*' + $source +
        "Instance '(?<instance>[^']+)'\s*-\s*No solution possible for delayed timing check nets\.\s*Setting negative limit to zero\.\s*$")
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $events = [Collections.Generic.List[object]]::new()
    $limits = [Collections.Generic.List[object]]::new()
    $totalDetailed = 0
    $totalAggregate = 0
    try {
        foreach ($stream in @('stdout','stderr')) {
            $path = $Process[$stream]
            if (-not [IO.File]::Exists($path)) { throw "The native ModelSim $stream log is missing." }
            $digest = (Get-FileHash -LiteralPath $path).Hash
            $audit.logs[$stream] = [ordered]@{path=$path;sha256=$digest}
            $lineNumber = 0
            $pending = $null
            foreach ($line in [IO.File]::ReadLines($path)) {
                $lineNumber++
                if ($pending) {
                    $site = $location.Match($line)
                    if (-not $site.Success) { throw "The ModelSim timing check at $stream line $($pending.logLine) has no native time and instance." }
                    $instance = $site.Groups['scope'].Value.TrimEnd()
                    if ($instance -ceq $scope -or $instance.StartsWith("$scope/", [StringComparison]::Ordinal)) {
                        $pending.instance = $instance
                        $pending.simulationTime = [decimal]::Parse($site.Groups['time'].Value, $culture)
                        $pending.simulationTimeUnit = $site.Groups['unit'].Value
                        $pending.timeFs = ConvertTo-RtlVcdTick $pending.simulationTime $pending.simulationTimeUnit '1fs'
                        Add-RtlModelSimTimingInterval $pending
                        $events.Add($pending)
                    }
                    $pending = $null
                    continue
                }
                $entry = $violation.Match($line)
                if ($entry.Success) {
                    $pending = [ordered]@{
                        log=$path; logLine=$lineNumber; severity=$entry.Groups['severity'].Value
                        code=if ($entry.Groups['code'].Success) { $entry.Groups['code'].Value }
                        check=$entry.Groups['check'].Value; arguments=$entry.Groups['args'].Value
                        modelFile=if ($entry.Groups['file'].Success) { $entry.Groups['file'].Value.Trim('"') }
                        modelLine=if ($entry.Groups['line'].Success) { [int]$entry.Groups['line'].Value }
                        text=$line; textHash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($line)))
                    }
                    continue
                }
                $change = $zeroed.Match($line)
                if ($change.Success) {
                    $totalDetailed++
                    $instance = $change.Groups['instance'].Value.TrimEnd()
                    if ($instance -ceq $Sdf.instance -or $instance.StartsWith("$($Sdf.instance).", [StringComparison]::Ordinal)) {
                        $limits.Add([ordered]@{
                            code='vsim-3004'; log=$path; logLine=$lineNumber; instance=$instance; text=$line
                            modelFile=$change.Groups['file'].Value.Trim('"'); modelLine=[int]$change.Groups['line'].Value
                        })
                    }
                } elseif ($line -cmatch '\(vsim-3316\).*\b(\d+) negative limits? (?:was|were) zeroed') {
                    $totalAggregate += [int]$Matches[1]
                }
            }
            if ($pending) { throw "The ModelSim timing check at $stream line $($pending.logLine) has no native time and instance." }
            if ((Get-FileHash -LiteralPath $path).Hash -cne $digest) { throw "The native ModelSim $stream log changed during reading." }
        }
    } catch [OperationCanceledException] { throw }
    catch { $audit.diagnostic = $_.Exception.Message; return $audit }

    $audit.violations = @($events | Sort-Object -Stable { $_.timeFs })
    $audit.zeroedLimits = $limits.ToArray()
    $completeZeroedLimits = $totalAggregate -le $totalDetailed
    $audit.counts = [ordered]@{violations=$events.Count;zeroedLimits=if ($completeZeroedLimits) { $limits.Count }}
    $audit.status = if ($Settings.Count) { 'passed' } else { 'reported' }
    if ($Settings.Contains('maxViolations') -and $events.Count -gt $Settings.maxViolations) {
        $audit.status = 'failed'
        $audit.diagnostic = "ModelSim reported $($events.Count) timing violations in '$($Sdf.instance)', limit $($Settings.maxViolations)."
    } elseif ($Settings.Contains('maxZeroedLimits') -and -not $completeZeroedLimits) {
        $audit.status = 'unavailable'
        $audit.diagnostic = 'ModelSim gave an aggregate zeroed-limit count without enough instance details.'
    } elseif ($Settings.Contains('maxZeroedLimits') -and $limits.Count -gt $Settings.maxZeroedLimits) {
        $audit.status = 'failed'
        $audit.diagnostic = "ModelSim reported $($limits.Count) zeroed timing limits in '$($Sdf.instance)', limit $($Settings.maxZeroedLimits)."
    }
    return $audit
}

function Add-RtlSdfRuntime($Result, $Check, $Settings, [string]$Logs) {
    $sdf = $Result.sdf
    $audit = Get-RtlModelSimTimingAudit $Check.simulate $sdf $Settings
    $path = Join-Path $Logs 'sdf-runtime.json'
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $audit -Depth 10))
    $sdf.runtime = [ordered]@{status=$audit.status; path=$path; counts=$audit.counts; diagnostic=$audit.diagnostic
        firstViolation=$audit.violations | Select-Object -First 1
        firstZeroedLimit=$audit.zeroedLimits | Select-Object -First 1
        primaryError=if ($Check.firstError) {
            $audit.violations | Where-Object textHash -CEQ $Check.firstError.textHash | Select-Object -First 1
        }}
}
