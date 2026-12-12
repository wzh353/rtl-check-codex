function Read-RtlGowinIoSlackLimits($Value, $Clocks) {
    $field = 'synthesis.timing.ioSlack'
    $margins = @('minSetupSlackNs', 'minHoldSlackNs')
    $keys = @('direction', 'port', 'referenceClock', 'referenceEdge') + $margins
    if ($Value -isnot [array] -or -not $Value.Count) { throw "$field must be a nonempty array." }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $Value) {
        if ($entry -isnot [System.Collections.IDictionary] -or @($entry.Keys | Where-Object { $_ -cnotin $keys }).Count) {
            throw "$field entries require direction, port, referenceClock, referenceEdge, and setup or hold margins."
        }
        $direction = $entry['direction']
        $port = $entry['port']
        $clock = $entry['referenceClock']
        $edge = $entry['referenceEdge']
        if ($direction -isnot [string] -or $direction -cnotin @('input', 'output') -or
            $edge -isnot [string] -or $edge -cnotin @('rising', 'falling')) {
            throw "$field requires input or output and a rising or falling reference edge."
        }
        if ($port -isnot [string] -or $port -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*(?:\[-?\d+\])?\z') {
            throw "$field requires a literal top-level port name or bus bit."
        }
        if ($clock -isnot [string] -or -not $Clocks.psbase.Contains($clock)) {
            throw "$field referenceClock '$clock' must be named in synthesis.timing.clocks."
        }
        if (-not $seen.Add("$direction/$port/$clock/$edge")) { throw "Duplicate $field scope for '$port' and $edge '$clock'." }
        $rule = [ordered]@{direction=$direction;port=$port;referenceClock=$clock;referenceEdge=$edge}
        foreach ($margin in $margins) {
            if ($entry.Contains($margin)) { $rule[$margin] = Read-RtlSlackMinimum $entry[$margin] "$field.$margin" }
        }
        if ($rule.Count -eq 4) { throw "$field requires minSetupSlackNs or minHoldSlackNs." }
        $rule
    }
}

function Read-RtlGowinPadBindings([string]$Path, [string]$Top) {
    $identifier = '[A-Za-z_][A-Za-z0-9_$]*'
    $text = [IO.File]::ReadAllText($Path)
    $modules = [regex]::Matches($text, "(?ms)^[\t ]*module[\t ]+(?<name>$identifier)[\t ]*\((?<body>.*?)^[\t ]*endmodule\b")
    $matched = @($modules | Where-Object { $_.Groups['name'].Value -ceq $Top })
    if ($matched.Count -ne 1) { return }
    $body = $matched[0].Groups['body'].Value
    $declarations = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $range = '(?:\[(?<left>-?\d+)\s*:\s*(?<right>-?\d+)\]\s*)?'
    foreach ($match in [regex]::Matches($body, "(?m)^[\t ]*(?<dir>input|output)[\t ]+$range(?<name>$identifier)[\t ]*;")) {
        $port = $match.Groups['name'].Value
        if ($declarations.ContainsKey($port)) { return }
        $left = $match.Groups['left']
        $right = $match.Groups['right']
        $declarations[$port] = @{
            direction=$match.Groups['dir'].Value; vector=$left.Success
            low=if ($left.Success) { [Math]::Min([int]$left.Value, [int]$right.Value) }
            high=if ($left.Success) { [Math]::Max([int]$left.Value, [int]$right.Value) }
        }
    }
    $pads = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    foreach ($pad in [regex]::Matches($body, "(?ms)^[\t ]*(?<type>IBUF|OBUF)[\t ]+(?<cell>$identifier)\s*\((?<pins>[^;]+)\)\s*;")) {
        $isInput = $pad.Groups['type'].Value -ceq 'IBUF'
        $direction = if ($isInput) { 'input' } else { 'output' }
        $pin = if ($isInput) { 'I' } else { 'O' }
        $connections = [regex]::Matches($pad.Groups['pins'].Value, "\.$pin\s*\(\s*(?<name>$identifier)(?<bit>\[-?\d+\])?\s*\)")
        if ($connections.Count -ne 1) { continue }
        $connection = $connections[0]
        $name = $connection.Groups['name'].Value
        $bit = $connection.Groups['bit']
        if (-not $declarations.ContainsKey($name)) { continue }
        $declaration = $declarations[$name]
        if ($declaration.direction -cne $direction -or $declaration.vector -ne $bit.Success) { continue }
        if ($bit.Success) {
            $index = [int]$bit.Value.Trim('[', ']')
            if ($index -lt $declaration.low -or $index -gt $declaration.high) { continue }
        }
        $key = "$direction/$name$($bit.Value)"
        if (-not $pads.ContainsKey($key)) { $pads[$key] = [Collections.Generic.List[string]]::new() }
        $pads[$key].Add("$($pad.Groups['cell'].Value)/$pin")
    }
    return @{pads=$pads}
}

function Read-RtlGowinIoPathDetails($Section) {
    $paths = [Collections.Generic.Dictionary[int, object]]::new()
    $number = '[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?'
    $delay = [regex]::new("^\s*$number\s+(?<delay>$number)\s+(?<type>tIn|tOut)\s+.*\s+(?<node>\S+)\s*$")
    $edge = [regex]::new("^\s*(?<time>$number)\s+$number\s+active clock edge time\s*$")
    $output = [regex]::new("^\s*(?<time>$number)\s+$number\s+\S+\s+[RF]{2}\s+\d+\s+\S+\s+(?<node>\S+/O)\s*$")
    $detail = $null
    $phase = $null
    foreach ($entry in $Section) {
        $text = $entry.text
        if ($text -cmatch '^\s*Path([0-9]+)\s*$') {
            $id = [int]$Matches[1]
            if ($paths.ContainsKey($id)) { return }
            $detail = @{ line=$entry.line; fields=@{}; delays=[Collections.Generic.List[object]]::new()
                launches=[Collections.Generic.List[object]]::new(); outputs=[Collections.Generic.List[object]]::new() }
            $paths[$id] = $detail
            $phase = 'summary'
        } elseif ($detail -and $text -cmatch '^(Data Arrival Path|Data Required Path|Path Statistics):\s*$') {
            $phase = $Matches[1]
        } elseif ($detail -and $phase -ceq 'summary' -and
            $text -cmatch '^(Slack|Data Arrival Time|Data Required Time|From|To|Launch Clk|Latch Clk)\s*:\s*(.*?)\s*$') {
            if ($detail.fields.ContainsKey($Matches[1])) { return }
            $detail.fields[$Matches[1]] = $Matches[2]
        } elseif ($detail -and $phase -cin @('Data Arrival Path', 'Data Required Path')) {
            $match = $delay.Match($text)
            if ($match.Success) {
                $detail.delays.Add(@{phase=$phase; type=$match.Groups['type'].Value; node=$match.Groups['node'].Value
                    ns=(ConvertFrom-RtlGowinDecimal $match.Groups['delay'].Value); line=$entry.line})
            }
            if ($phase -ceq 'Data Arrival Path') {
                $origin = $edge.Match($text)
                if ($origin.Success) {
                    $detail.launches.Add(@{ns=(ConvertFrom-RtlGowinDecimal $origin.Groups['time'].Value -Exact);line=$entry.line})
                }
                $arrival = $output.Match($text)
                if ($arrival.Success) {
                    $detail.outputs.Add(@{node=$arrival.Groups['node'].Value
                        ns=(ConvertFrom-RtlGowinDecimal $arrival.Groups['time'].Value -Exact);line=$entry.line})
                }
            }
        }
    }
    return @{paths=$paths}
}

function Get-RtlGowinIoMeasurement($Path, $Detail, [string]$Pad, [string]$Direction) {
    if (-not $Detail) { return }
    $fields = $Detail.fields
    $slack = ConvertFrom-RtlGowinDecimal $fields['Slack']
    $arrival = ConvertFrom-RtlGowinDecimal $fields['Data Arrival Time']
    $required = ConvertFrom-RtlGowinDecimal $fields['Data Required Time']
    if ($null -eq $slack -or $null -eq $arrival -or $null -eq $required -or $slack -ne $Path.slackNs -or
        $fields['From'] -cne ($Path.from -creplace '/[^/]+$', '') -or $fields['To'] -cne ($Path.to -creplace '/[^/]+$', '') -or
        $fields['Launch Clk'] -cne $Path.launchLabel -or $fields['Latch Clk'] -cne $Path.captureLabel) { return }
    $measuredSlack = if ($Path.type -ceq 'setup') { $required - $arrival } else { $arrival - $required }
    if ([Math]::Abs($measuredSlack - $slack) -gt 0.0015) { return }
    $wanted = if ($Direction -ceq 'input') { @{ phase='Data Arrival Path'; type='tIn'; node=$Pad } }
        else { @{ phase='Data Required Path'; type='tOut'; node=($Pad -creplace '/O$', '') } }
    $matches = @($Detail.delays | Where-Object { $_.phase -ceq $wanted.phase -and $_.type -ceq $wanted.type -and $_.node -ceq $wanted.node })
    if ($matches.Count -ne 1 -or $null -eq $matches[0].ns) { return }
    return @{arrivalNs=$arrival; requiredNs=$required; detailLine=$Detail.line
        constraintDelayNs=$matches[0].ns; constraintLine=$matches[0].line}
}

function Get-RtlGowinIoSlackEvidence($Native, [string]$ReportPath, [string]$NetlistPath, [string]$Top, $Limits) {
    $result = [ordered]@{status='error'; reason='invalid_io_netlist'; netlistPath=$NetlistPath; netlistSha256=$null
        reportSha256=$Native['reportSha256']; limits=$Limits; checks=@(); missing=@(); violations=@()
        diagnostic="Gowin did not provide a routed I/O netlist for '$Top'."}
    if (-not [IO.File]::Exists($NetlistPath) -or [IO.FileInfo]::new($NetlistPath).Length -eq 0) { return $result }
    $result.netlistSha256 = (Get-FileHash -LiteralPath $NetlistPath).Hash
    $binding = Read-RtlGowinPadBindings $NetlistPath $Top
    if (-not $binding) { return $result }
    if (-not $Native['ioDetails'] -or -not $result.reportSha256) {
        $result.reason = 'unrecognized_io_timing_report'
        $result.diagnostic = 'Gowin did not provide the numbered setup and hold path details.'
        return $result
    }

    $missing = [Collections.Generic.List[object]]::new()
    $bounds = [ordered]@{setup='minSetupSlackNs';hold='minHoldSlackNs'}
    $result.checks = @(foreach ($rule in $Limits) {
        $padKey = "$($rule.direction)/$($rule.port)"
        $pads = $binding.pads[$padKey]
        $isInput = $rule.direction -ceq 'input'
        foreach ($type in $bounds.Keys) {
            $field = $bounds[$type]
            if (-not $rule.Contains($field)) { continue }
            $base = @{direction=$rule.direction;port=$rule.port;referenceClock=$rule.referenceClock;referenceEdge=$rule.referenceEdge
                type=$type;minimumNs=$rule[$field]}
            $reason = $null
            if (-not $pads -or $pads.Count -ne 1) {
                $reason = if ($pads) { 'ambiguous_pad' } else { 'pad_unmeasured' }
            } else {
                $pad = $pads[0]
                $reportedPaths = @($Native.paths[$type] | Where-Object {
                    if ($isInput) {
                        $_.from -ceq $pad -and $_.launchClock -ceq $rule.referenceClock -and $_.launchEdge -ceq $rule.referenceEdge
                    } else {
                        $_.to -ceq $pad -and $_.captureClock -ceq $rule.referenceClock -and $_.captureEdge -ceq $rule.referenceEdge
                    }
                })
                if (-not $reportedPaths) { $reason = 'path_unmeasured' }
                else {
                    $path = $reportedPaths | Sort-Object slackNs,number | Select-Object -First 1
                    $detail = $Native.ioDetails[$type].paths[$path.number]
                    $measurement = Get-RtlGowinIoMeasurement $path $detail $pad $rule.direction
                    if (-not $measurement) { $reason = 'external_delay_unmeasured' }
                    else {
                        $model = if ($type -ceq 'setup') { $Native.setupDelayModel } else { $Native.holdDelayModel }
                        $base + $measurement + @{ pad=$pad; pathNumber=$path.number; line=$path.line; delayModel=$model
                            slackNs=$path.slackNs; passed=($path.slackNs -ge $base.minimumNs); from=$path.from; to=$path.to
                            launchClock=$path.launchClock; launchEdge=$path.launchEdge
                            captureClock=$path.captureClock; captureEdge=$path.captureEdge }
                    }
                }
            }
            if ($reason) { $missing.Add($base + @{reason=$reason}) }
        }
    })
    $result.missing = $missing.ToArray()
    $result.violations = @($result.checks | Where-Object { -not $_.passed })
    if ((Get-FileHash -LiteralPath $NetlistPath).Hash -cne $result.netlistSha256 -or
        (Get-FileHash -LiteralPath $ReportPath).Hash -cne $result.reportSha256) {
        $result.reason = 'io_timing_input_changed'
        $result.diagnostic = 'The routed netlist or timing report changed while checking I/O slack.'
    } elseif ($missing.Count) {
        $item = $missing[0]
        $result.reason = 'io_slack_unmeasured'
        $result.diagnostic = "Gowin could not verify $($item.type) slack for $($item.direction) '$($item.port)' relative to $($item.referenceEdge) '$($item.referenceClock)' ($($item.reason))."
    } elseif ($result.violations.Count) {
        $item = $result.violations[0]
        $result.status = 'failed'
        $result.reason = 'io_slack_violation'
        $result.diagnostic = "Gowin $($item.type) slack for $($item.direction) '$($item.port)' relative to $($item.referenceEdge) '$($item.referenceClock)' is $($item.slackNs) ns, minimum $($item.minimumNs) ns."
    } else {
        $result.status = 'passed'
        $result.reason = $null
        $result.diagnostic = $null
    }
    return $result
}
