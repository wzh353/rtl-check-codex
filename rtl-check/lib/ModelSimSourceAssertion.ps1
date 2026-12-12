function Get-RtlModelSimFatalEnd([string[]]$Text, [int]$Line, [int]$Before, [string]$Tail, [string]$Location) {
    $body = @($Tail) + @(if ($Before -gt $Line + 1) { $Text[$Line..($Before-2)] })
    $quoted = '"(?:[^"\\\r\n]|\\[^\r\n])*"'
    $code = [regex]::Replace(($body -join "`n"), "$quoted|//[^\r\n]*|(?s:/\*.*?\*/)", {
        param($token)
        if ($token.Value[0] -ceq '"') { $token.Value } else { $token.Value -creplace '[^\r\n]', ' ' }
    })
    $fatal = [regex]::Match($code, ('\A\s*(?<block>begin\b\s*)?\$fatal\s*\((?:{0}|[^";])*?\)\s*;(?(block)\s*end\b)[ \t]*(?=\n|\z)' -f $quoted))
    if (!$fatal.Success) {
        throw "ModelSim cannot follow the selected checks through $Location. Use a standalone fatal action before the next comparison."
    }
    return $Line + [regex]::Matches($fatal.Value,"`n").Count
}

function New-RtlModelSimSourceAssertionPlan($Plan, $Settings, $Locations, $Suite, [string]$Work) {
    $drive = $Plan.sites['@drive']
    $file = $Settings.locations['@drive'].file
    $points = @(foreach ($id in $Settings.sampleEvents.Keys) {
        if ($Settings.locations[$id].file -cne $file) {
            throw 'modelsimAssertion requires the original drive and checks in the same public testbench file.'
        }
        @{id=$id; line=[int]($Locations[$id].Substring($file.Length + 1))}
    })
    $points = @($points | Sort-Object line)
    $writeLine = [int]($Locations['@drive'].Substring($file.Length + 1))
    $text = [IO.File]::ReadAllLines((Join-Path $Work $file))
    $identifier = '[A-Za-z_][A-Za-z0-9_$]*'
    $value = "(?:$identifier|\d[\d_]*|(?:\d[\d_]*)?'(?:[sS]?[bBoOdDhH][0-9A-Fa-fXxZz?_]+|[01XxZz]))"
    $assignment = '\A\s*(?<target>{0})\s*=\s*{1}(?:\s*[+-]\s*{1})?\s*;\s*(?://.*)?\z' -f $identifier,$value
    if ($writeLine -ge $points[0].line -or $text[$writeLine-1] -cnotmatch $assignment) {
        throw "modelsimAssertion requires a whole-signal blocking assignment before the check at $($Locations['@drive'])."
    }
    $target = $Matches.target
    $assignedSignal = "$($Suite.Top).$target"
    if ($assignedSignal -cnotin $drive.signals) { throw "ModelSim assignment at $($Locations['@drive']) must write a selected input." }
    $empty = '\A\s*(?://.*)?\z'
    $wait = '\A\s*(?:#\s*[0-9]+(?:fs|ps|ns|us|ms|s)?|@\s*\(\s*(?:posedge|negedge)\s+{0}\s*\))\s*;\s*(?://.*)?\z' -f $identifier
    $lhs = "(?:$identifier|\{\s*$identifier(?:\s*,\s*$identifier)+\s*\})"
    $comparison = '\A\s*if\s*\(\s*(?<actual>{0})\s*!==\s*(?<expected>{1})\s*\)(?<tail>.*)\z' -f $lhs,$identifier
    $checkLines = @($points.line)
    if (@($checkLines | Sort-Object -Unique).Count -ne $points.Count) {
        throw 'modelsimAssertion needs a distinct source line for each original check.'
    }
    $completion = $points[0].line
    $cursor = $writeLine
    $checks = @(for ($i = 0; $i -lt $points.Count; $i++) {
        $point = $points[$i]
        $id = $point.id
        $check = $Plan.sites[$id]
        for ($n = $cursor + 1; $n -lt $point.line; $n++) {
            $line = $text[$n-1]
            if ($line -cmatch $empty) { continue }
            $safeAssignment = $line -cmatch $assignment -and "$($Suite.Top).$($Matches.target)" -cnotin $drive.signals
            if (!$safeAssignment -and $line -cnotmatch $wait) {
                throw "modelsimAssertion cannot bind drive to check through '$file' line $n. Select the final input assignment on a straight-line path to the checks."
            }
            if ($i -eq 0 -and $completion -eq $point.line) { $completion = $n }
        }
        if ($text[$point.line-1] -cnotmatch $comparison) {
            throw "modelsimAssertion requires a direct !== comparison to a stored value at $($Locations[$id])."
        }
        $point.expected = $Matches.expected
        $point.actual = @($Matches.actual.Trim('{','}').Split(',') | ForEach-Object { $_.Trim() })
        $tail = $Matches.tail
        if ((@($point.actual | ForEach-Object { "$($Suite.Top).$_" }) -join ',') -cne ($check.signals -join ',')) {
            throw "ModelSim comparison at $($Locations[$id]) must use the selected outputs in order."
        }
        if ($i + 1 -lt $points.Count) {
            $cursor = Get-RtlModelSimFatalEnd $text $point.line $points[$i+1].line $tail $Locations[$id]
        } elseif ($tail -cnotmatch '\A\s*(?:begin\s*)?(?://.*)?\z') {
            $null = Get-RtlModelSimFatalEnd $text $point.line ($text.Length + 1) $tail $Locations[$id]
        }
        $check.assertionLocation = $Locations[$id]
        $check.triggerLocation = $check.assertionLocation
        $check.binding = 'modelsim_source_assertion'
        [ordered]@{id=$id; assertionLocation=$check.assertionLocation; actualSignals=$check.signals; expectedOperand=$point.expected}
    })
    if (!$Settings.sourceAssertion.values.Count) {
        foreach ($inputFile in $Suite.InputFiles) {
            if ([IO.Path]::GetExtension($inputFile) -notin @('.sv','.v','.svh','.vh')) { continue }
            $source = [IO.File]::ReadAllText((Join-Path $Work $inputFile))
            $source = [regex]::Replace($source, '(?s)/\*.*?\*/|//[^\r\n]*|"(?:[^"\\]|\\.)*"', ' ')
            if ($source -cmatch '\$(?:random|urandom|urandom_range|dist_\w+|srandom)\b|\brandomize\s*\(') {
                throw "An HDL random call appears in '$inputFile'. Declare the original seed arguments in modelsimAssertion.randomSeeds."
            }
        }
    }

    $drive.assignmentLocation = $Locations['@drive']
    $drive.completionLocation = '{0}:{1}' -f $file,$completion
    $drive.triggerLocation = $drive.completionLocation
    $drive.assignedSignal = $assignedSignal
    $drive.binding = 'modelsim_source_assignment'
    $Plan.sourceAssertionOrder = [string[]]$points.id
    $Plan.sourceAssertion = [ordered]@{binding='modelsim_source_assertion'; driveLocation=$drive.assignmentLocation
        driveCompletionLocation=$drive.completionLocation}
    if ($checks.Count -eq 1) {
        foreach ($key in 'assertionLocation','actualSignals','expectedOperand') { $Plan.sourceAssertion[$key] = $checks[0][$key] }
    } else { $Plan.sourceAssertion.checks = $checks }
    'set rtl_event_marker ' + (ConvertTo-RtlModelSimTclString $Plan.marker)
    'set rtl_event_paths {}'
    [IO.File]::ReadAllLines((Join-Path $PSScriptRoot 'modelsim-assertion-events.tcl'))
    [IO.File]::ReadAllLines((Join-Path $PSScriptRoot 'modelsim-source-assertion.tcl'))
    foreach ($siteId in $Plan.sites.Keys) { New-RtlModelSimEventSiteCommand $siteId $Plan.sites[$siteId] }
    $arguments = @("./$file", "/$($Suite.Top)", $writeLine, $completion, $target)
    $tuples = @(foreach ($point in $points) {
        $latch = '/' + $Plan.sites[$point.id].expectedSignal.Replace('.','/')
        $values = @($point.line, $point.id, $point.expected, ($point.actual -join ' '), $latch)
        '[list ' + (($values | ForEach-Object { ConvertTo-RtlModelSimTclString "$_" }) -join ' ') + ']'
    })
    'rtl_source_install ' + (($arguments | ForEach-Object { ConvertTo-RtlModelSimTclString "$_" }) -join ' ') +
        ' [list ' + ($tuples -join ' ') + ']'
}

function Read-RtlModelSimSourceCompletion($Plan, [string]$LogPath) {
    $errorPrefix = $Plan.marker + '_ERROR|'
    $endPrefix = $Plan.marker + '_SOURCE_END|'
    $end = $null
    foreach ($line in [IO.File]::ReadLines($LogPath)) {
        if ($line.StartsWith($errorPrefix,[StringComparison]::Ordinal)) { throw $line.Substring($errorPrefix.Length) }
        if (!$line.StartsWith($endPrefix,[StringComparison]::Ordinal)) { continue }
        $fields = $line.Substring($endPrefix.Length).Split('|')
        $ids = @('@drive') + @($Plan.sourceAssertionOrder)
        if ($end -or $fields.Count -ne $ids.Count) { throw 'Invalid ModelSim source breakpoint completion.' }
        $end = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        for ($i = 0; $i -lt $ids.Count; $i++) {
            $total = [long]0
            if (![long]::TryParse($fields[$i], [ref]$total) -or $total -lt 1 -or ($i -gt 0 -and $total -ne $end['@drive'])) {
                throw "ModelSim source breakpoint '$($ids[$i])' did not complete once per drive."
            }
            $end.Add($ids[$i],$total)
        }
    }
    if (!$end) { throw 'ModelSim did not complete paired original drive and assertion breakpoints.' }
    return $end
}
