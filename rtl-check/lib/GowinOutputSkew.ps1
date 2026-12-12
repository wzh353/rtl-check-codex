function Get-RtlGowinOutputArrivals($Native, $Group, [string]$Port, [string]$Pad, [string]$Analysis) {
    $paths = @($Native.paths[$Analysis] | Where-Object {
        $_.to -ceq $Pad -and $_.launchClock -ceq $Group.clock -and $_.launchEdge -ceq $Group.clockEdge
    })
    $model = if ($Analysis -ceq 'setup') { $Native.setupDelayModel } else { $Native.holdDelayModel }
    $records = @(foreach ($path in $paths) {
        $detail = $Native.ioDetails[$Analysis].paths[$path.number]
        $timing = Get-RtlGowinIoMeasurement $path $detail $Pad 'output'
        if (-not $timing -or $detail.launches.Count -ne 1 -or $null -eq $detail.launches[0].ns) { continue }
        $padRows = @($detail.outputs | Where-Object node -CEQ $Pad)
        if ($padRows.Count -ne 1 -or $null -eq $padRows[0].ns -or [double]$padRows[0].ns -ne $timing.arrivalNs) { continue }
        $origin = $detail.launches[0]
        [ordered]@{
            port=$Port; pad=$Pad; actualNs=($padRows[0].ns - $origin.ns)
            launchNs=$origin.ns; arrivalNs=$padRows[0].ns; analysis=$Analysis; delayModel=$model
            line=$path.line; pathNumber=$path.number; launchLine=$origin.line; arrivalLine=$padRows[0].line
            constraintLine=$timing.constraintLine; constraintDelayNs=$timing.constraintDelayNs
            captureClock=$path.captureClock; captureEdge=$path.captureEdge
        }
    })
    return @{count=$paths.Count;records=$records}
}

function Get-RtlGowinOutputBusSkewEvidence($Native, [string]$ReportPath, [string]$NetlistPath, [string]$Top, $Groups) {
    $basis = 'setup_hold_envelope'
    $result = [ordered]@{
        status='error'; reason='invalid_io_netlist'; basis=$basis; limits=$Groups
        netlistPath=$NetlistPath; netlistSha256=$null; reportSha256=$Native['reportSha256']
        checks=@(); missing=@(); violations=@(); diagnostic="Gowin did not provide a routed I/O netlist for '$Top'."
    }
    if (-not [IO.File]::Exists($NetlistPath) -or [IO.FileInfo]::new($NetlistPath).Length -eq 0) { return $result }
    $result.netlistSha256 = (Get-FileHash -LiteralPath $NetlistPath).Hash
    $binding = Read-RtlGowinPadBindings $NetlistPath $Top
    if (-not $binding) { return $result }
    if (-not $Native['ioDetails'] -or -not $result.reportSha256) {
        $result.reason = 'unrecognized_output_bus_skew_report'
        $result.diagnostic = 'Gowin did not provide the setup and hold path details needed for output skew.'
        return $result
    }

    $missing = [Collections.Generic.List[object]]::new()
    $result.checks = @(foreach ($group in $Groups) {
        $scope = @{id=$group.id;clock=$group.clock;clockEdge=$group.clockEdge;basis=$basis}
        $lanes = @(foreach ($port in $group.ports) {
            $pads = $binding.pads["output/$port"]
            $minRows = $maxRows = 0
            $issue = $null
            if (-not $pads -or $pads.Count -ne 1) {
                $issue = if ($pads) { 'ambiguous_pad' } else { 'pad_unmeasured' }
            } else {
                $hold = Get-RtlGowinOutputArrivals $Native $group $port $pads[0] 'hold'
                $setup = Get-RtlGowinOutputArrivals $Native $group $port $pads[0] 'setup'
                $minRows = $hold.count
                $maxRows = $setup.count
                if (-not $minRows -or -not $maxRows) { $issue = 'missing_bounds' }
                elseif ($minRows -ne $hold.records.Count -or $maxRows -ne $setup.records.Count) { $issue = 'invalid_bounds' }
                else {
                    $early = $hold.records | Sort-Object actualNs,pathNumber | Select-Object -First 1
                    $late = $setup.records | Sort-Object @{Expression='actualNs';Descending=$true},pathNumber | Select-Object -First 1
                    if ($early.actualNs -gt $late.actualNs) { $issue = 'reversed_bounds' }
                    else {
                        [ordered]@{port=$port; minNs=$early.actualNs; maxNs=$late.actualNs; min=$early; max=$late}
                    }
                }
            }
            if ($issue) { $missing.Add($scope + @{port=$port;reason=$issue;minRows=$minRows;maxRows=$maxRows}) }
        })
        if ($lanes.Count -eq $group.ports.Count) {
            $worst = Get-RtlDistinctOutputBusSkew $lanes
            $scope + @{limitNs=$group.maxSkewNs; actualNs=$worst.actualNs; passed=($worst.actualNs -le $group.maxSkewNs)
                earliest=$worst.earliest.min; latest=$worst.latest.max; lanes=$lanes}
        }
    })
    $result.missing = $missing.ToArray()
    $result.violations = @($result.checks | Where-Object { -not $_.passed })
    if (-not [IO.File]::Exists($NetlistPath) -or -not [IO.File]::Exists($ReportPath) -or
        (Get-FileHash -LiteralPath $NetlistPath).Hash -cne $result.netlistSha256 -or
        (Get-FileHash -LiteralPath $ReportPath).Hash -cne $result.reportSha256) {
        $result.reason = 'output_bus_skew_input_changed'
        $result.diagnostic = 'The routed netlist or timing report changed while checking output skew.'
    } elseif ($missing.Count) {
        $item = $missing[0]
        $result.reason = 'output_bus_skew_unmeasured'
        $result.diagnostic = "Gowin output bus '$($item.id)' has $($item.reason) for '$($item.port)' at the $($item.clockEdge) '$($item.clock)' launch. Found $($item.minRows) hold and $($item.maxRows) setup rows."
    } elseif ($result.violations.Count) {
        $item = $result.violations[0]
        $result.status = 'failed'
        $result.reason = 'output_bus_skew_violation'
        $result.diagnostic = "Gowin output bus '$($item.id)' has a $($item.actualNs) ns skew bound between '$($item.earliest.port)' and '$($item.latest.port)' at the $($item.clockEdge) '$($item.clock)' launch, limit $($item.limitNs) ns."
    } else {
        $result.status = 'passed'
        $result.reason = $null
        $result.diagnostic = $null
    }
    return $result
}
