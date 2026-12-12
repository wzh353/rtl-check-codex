function Read-RtlIntegerResourceRange($Value, [string]$Context, [switch]$AllowEntities) {
    if ($Value -isnot [Collections.IDictionary] -or -not $Value.Count) { throw "$Context must specify a nonempty resource range." }
    $bounds = [ordered]@{min=$null; max=$null}
    foreach ($key in $Value.Keys) {
        $n = $Value[$key]
        if ($key -ceq 'byEntity' -and $AllowEntities) {
            if ($n -isnot [Collections.IDictionary] -or -not $n.Count) { throw "$Context.byEntity must map Quartus Full Hierarchy Names to ranges." }
            $scopes = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            foreach ($path in $n.Keys) {
                if ($path -isnot [string] -or $path -cnotmatch '\A(?:\|[^|;\x00-\x1f\x7f]+)+\z' -or $path -match '\|\s*(?:\||$)') {
                    throw "$Context.byEntity requires a complete Quartus Full Hierarchy Name beginning with |."
                }
                $scopes.Add($path,(Read-RtlIntegerResourceRange $n[$path] "$Context.byEntity[$path]"))
            }
            $bounds.byEntity = $scopes
        } elseif ($key -cin @('min','max') -and ($n -is [int] -or $n -is [long]) -and $n -ge 0) {
            $bounds[$key] = [long]$n
        } else {
            throw "$Context expects nonnegative integer min and max bounds."
        }
    }
    if ($null -ne $bounds.min -and $null -ne $bounds.max -and $bounds.min -gt $bounds.max) { throw "$Context.min exceeds max." }
    return $bounds
}

function Read-RtlRamBlockLimits($Value, [string]$Engine = 'quartus') {
    if ($Value -isnot [Collections.IDictionary] -or -not $Value.Count) {
        throw 'synthesis.ramBlocks must map at least one supported RAM resource name to a range.'
    }
    $limits = [ordered]@{}
    foreach ($type in $Value.Keys) {
        if ($Engine -ceq 'gowin' -and $type -cne 'BSRAM') {
            throw 'Gowin synthesis.ramBlocks supports the physical resource BSRAM.'
        }
        if ($Engine -ceq 'quartus' -and $type -cnotmatch '^(?:M[1-9][0-9]*K?|MLAB)$') {
            throw "Expected a RAM resource such as M9K with min, max or both in synthesis.ramBlocks: $type"
        }
        $limits[$type] = Read-RtlIntegerResourceRange $Value[$type] "synthesis.ramBlocks.$type" -AllowEntities:($Engine -ceq 'quartus')
    }
    return $limits
}

function Add-RtlRamBlockEvidence($Fit, $Limits) {
    $evidence = [ordered]@{limits=$Limits; counts=[ordered]@{}; violations=@(); sectionLine=$null}
    $Fit.ramBlocks = $evidence
    $number = '(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)'
    $usage = "^(?<used>$number)\s*/\s*(?<available>$number)(?:\s*\(\s*<?\s*[0-9]+(?:\.[0-9]+)?\s*%\s*\))?$"
    $inPanel = $false
    $columns = $false
    $problem = $null
    $lineNo = 0
    if ([IO.File]::Exists($Fit.reportPath)) {
        $reader = [IO.File]::OpenText($Fit.reportPath)
        try {
              while ($null -ne ($line = $reader.ReadLine())) {
                $lineNo++
                if ($line -cmatch '^\s*;\s*Fitter Resource Usage Summary\s*;\s*$') {
                    if ($null -ne $evidence.sectionLine) { $problem = 'Duplicate Fitter Resource Usage Summary.'; break }
                    $evidence.sectionLine = $lineNo
                    $inPanel = $true
                    continue
                }
                if (-not $inPanel) { continue }
                if ([string]::IsNullOrWhiteSpace($line) -or $line -cmatch '^\s*;[^;]+;\s*$') { $inPanel = $false; continue }
                if ($line -cmatch '^\s*;\s*Resource\s*;\s*Usage\s*;\s*$') { $columns = $true; continue }
                if (-not $columns -or $line -cnotmatch '^\s*;\s*(?<type>M[1-9][0-9]*K?|MLAB)(?:s| blocks?)?\s*;\s*(?<cell>[^;]*?)\s*;\s*$') { continue }
                $type = $Matches.type
                $cell = $Matches.cell
                if (-not $Limits.Contains($type)) { continue }
                if ($evidence.counts.Contains($type) -or $cell -cnotmatch $usage) {
                    $problem = "Duplicate or malformed $type usage at line $lineNo."; break
                }
                $used = [long]0
                $available = [long]0
                if (-not [long]::TryParse($Matches.used.Replace(',',''), [ref]$used) -or
                    -not [long]::TryParse($Matches.available.Replace(',',''), [ref]$available) -or $used -gt $available) {
                    $problem = "Invalid $type usage at line $lineNo."; break
                }
                $evidence.counts[$type] = [ordered]@{used=$used; available=$available; line=$lineNo; text=$line.Trim()}
            }
        } finally { $reader.Dispose() }
    }
    $missing = @($Limits.Keys | Where-Object { -not $evidence.counts.Contains($_) })
    if ($problem -or $missing.Count) {
        if (-not $problem) { $problem = "Missing physical block count for $($missing -join ', ') in the Fitter Resource Usage Summary." }
        Set-RtlHardwareGateFailure $Fit 'error' 'unrecognized_ram_blocks' $problem
        return
    }
    Set-RtlResourceRangeResult $Fit $evidence 'Quartus Fitter' 'Fitter Resource Usage Summary' 'ram_block'
    if ($Fit.status -ne 'passed') { return }
    $entityTypes = @($Limits.Keys | Where-Object { $Limits[$_].Contains('byEntity') })
    if ($entityTypes.Count) { Add-RtlRamEntityEvidence $Fit $evidence $entityTypes }
}

function ConvertTo-RtlResourceUsage($Value, [string]$Context) {
    if (($Value -is [int] -or $Value -is [long]) -and $Value -ge 0) { return [long]$Value }
    if ($Value -is [double] -and [double]::IsFinite($Value) -and $Value -ge 0) {
        $number = [decimal]0
        $format = [cultureinfo]::InvariantCulture
        if ([decimal]::TryParse($Value.ToString('R',$format), [Globalization.NumberStyles]::Float, $format, [ref]$number)) { return $number }
        throw "$Context is outside the supported resource usage range."
    }
    throw "$Context expects a nonnegative resource usage value."
}

function Get-RtlResourceRangeBound($Range, $Used) {
    if ($null -ne $Range.min -and $Used -lt $Range.min) { return 'min' }
    if ($null -ne $Range.max -and $Used -gt $Range.max) { return 'max' }
}

function Set-RtlResourceRangeResult($Fit, $Evidence, [string]$Tool, [string]$Section, [string]$ReasonPrefix) {
    foreach ($type in $Evidence.limits.Keys) {
        $entry = $evidence.counts[$type]
        $range = $Evidence.limits[$type]
        if ($null -ne $range.min -and $null -ne $entry.available -and $range.min -gt $entry.available) {
            $unit = $entry['displayUnit'] ?? "$type blocks"
            $message = "Configured minimum of $($range.min) $unit exceeds the target capacity of $($entry.available) in $Section at line $($entry.line)."
            Set-RtlHardwareGateFailure $Fit 'error' "${ReasonPrefix}_capacity" $message
            return
        }
        $violation = Get-RtlResourceRangeBound $range $entry.used
        if ($violation) {
            $evidence.violations += [ordered]@{type=$type; used=$entry.used; bound=$violation; limit=$range[$violation]; line=$entry.line}
        }
    }
    if ($evidence.violations.Count) {
        $v = $evidence.violations[0]
        $where = if ($null -ne $v.line) { "$Section at line $($v.line)" } else { "the completed $Section and the Post-Place file recorded in fit.placementPath" }
        $unit = $Evidence.counts[$v.type]['displayUnit'] ?? "$($v.type) blocks"
        $message = "$Tool used $($v.used) $unit. Configured $($v.bound) is $($v.limit). See $where."
        Set-RtlHardwareGateFailure $Fit 'failed' "${ReasonPrefix}_limit" $message
    }
}

function Read-RtlRamEntityRows([string]$ReportPath, $Evidence, $Wanted, [string[]]$Types) {
    $Evidence.byEntity = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $Evidence.entitySectionLine = $null
    $number = '(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)'
    $cellPattern = "^(?<total>$number)(?:\s*\(\s*(?<self>$number)\s*\))?$"
    $inPanel = $false
    $complete = $false
    $rows = 0
    $columns = $null
    $n = 0
    $problem = $null
    $reader = [IO.File]::OpenText($ReportPath)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            $n++
            $s = $line.Trim()
            if ($s -cmatch '^;\s*Fitter Resource Utilization by Entity\s*;$') {
                if ($null -ne $Evidence.entitySectionLine) { $problem = "Duplicate Fitter Resource Utilization by Entity at line $n."; break }
                $Evidence.entitySectionLine = $n
                $inPanel = $true
                continue
            }
            if (-not $inPanel) { continue }
            if ($s -cmatch '^\+(?:[-]+\+)+$') {
                if ($rows) { $inPanel = $false; $complete = $true }
                continue
            }
            if ($s -cnotmatch '^;(.+);$') { $problem = "Incomplete entity table at line $n."; break }
            $cells = @(($Matches[1] -split ';').Trim())
            if ($null -eq $columns) {
                $columns = @{}
                $width = $cells.Count
                foreach ($name in @('Compilation Hierarchy Node','Full Hierarchy Name') + $types) {
                    $indices = @(for ($i=0; $i -lt $width; $i++) {
                        if ($cells[$i] -ceq $name -or ($name -cin $types -and $cells[$i] -cmatch "^$name(?:s| blocks?)$")) { $i }
                    })
                    if ($indices.Count -ne 1) { $problem = "Missing or ambiguous '$name' column in Fitter entity table at line $n."; break }
                    $columns[$name] = $indices[0]
                }
                if ($problem) { break }
                continue
            }
            if ($cells.Count -ne $width -or -not $cells[$columns['Full Hierarchy Name']].StartsWith('|')) { $problem = "Unrecognized entity table row at line $n."; break }
            $rows++
            $path = $cells[$columns['Full Hierarchy Name']]
            if (-not $wanted.Contains($path)) { continue }
            if ($Evidence.byEntity.Contains($path)) { $problem = "Duplicate hierarchy '$path' at line $n."; break }
            $counts = [ordered]@{}
            foreach ($type in $wanted[$path].Keys) {
                if ($cells[$columns[$type]] -cnotmatch $cellPattern) { $problem = "Malformed $type count for '$path' at line $n."; break }
                $total = [long]0
                $self = [long]0
                $direct = $Matches['self']
                if (-not [long]::TryParse($Matches.total.Replace(',',''),[ref]$total) -or $total -gt $Evidence.counts[$type].used -or
                    ($null -ne $direct -and (-not [long]::TryParse($direct.Replace(',',''),[ref]$self) -or $self -gt $total))) {
                    $problem = "Inconsistent $type count for '$path' at line $n."; break
                }
                $counts[$type] = [ordered]@{used=$total; self=if ($null -ne $direct) { $self }}
            }
            if ($problem) { break }
            $Evidence.byEntity.Add($path,[ordered]@{line=$n; text=$s; counts=$counts})
        }
    } finally { $reader.Dispose() }
    if ($problem -or -not $complete) {
        if (-not $problem) { $problem = 'Missing or incomplete Fitter Resource Utilization by Entity.' }
        return $problem
    }
}

function Add-RtlRamEntityEvidence($Fit, $Evidence, [string[]]$Types) {
    $wanted = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($type in $Types) {
        $scopes = $Evidence.limits[$type]['byEntity']
        foreach ($path in $scopes.Keys) {
            if (-not $wanted.Contains($path)) { $wanted.Add($path,[ordered]@{}) }
            $wanted[$path][$type] = $scopes[$path]
            if ($scopes[$path].min -gt $Evidence.counts[$type].available) {
                $msg = "Configured minimum for '$path' exceeds the target capacity of $($Evidence.counts[$type].available) $type blocks at Fitter report line $($Evidence.counts[$type].line)."
                Set-RtlHardwareGateFailure $Fit 'error' 'ram_block_capacity' $msg
                return
            }
        }
    }
    $problem = Read-RtlRamEntityRows $Fit.reportPath $Evidence $wanted $Types
    if ($problem) {
        Set-RtlHardwareGateFailure $Fit 'error' 'unrecognized_ram_entities' $problem
        return
    }
    foreach ($path in $wanted.Keys) {
        if (-not $Evidence.byEntity.Contains($path)) {
            $msg = "No exact Full Hierarchy Name '$path' in Fitter Resource Utilization by Entity at line $($Evidence.entitySectionLine). Check the fitted name and whether the instance survived synthesis."
            Set-RtlHardwareGateFailure $Fit 'error' 'ram_entity_missing' $msg
            return
        }
        $row = $Evidence.byEntity[$path]
        foreach ($type in $wanted[$path].Keys) {
            $range = $wanted[$path][$type]
            $used = $row.counts[$type].used
            $bound = if ($null -ne $range.min -and $used -lt $range.min) { 'min' } elseif ($null -ne $range.max -and $used -gt $range.max) { 'max' }
            if ($bound) {
                $Evidence.violations += [ordered]@{entity=$path;type=$type;used=$used;bound=$bound;limit=$range[$bound];line=$row.line}
            }
        }
    }
    if ($Evidence.violations.Count) {
        $v = $Evidence.violations[0]
        $msg = "Quartus Fitter hierarchy '$($v.entity)' used $($v.used) $($v.type) blocks, including descendants. Configured $($v.bound) is $($v.limit). See Fitter report line $($v.line)."
        Set-RtlHardwareGateFailure $Fit 'failed' 'ram_entity_limit' $msg
    }
}
