function Read-RtlPangoSdfCoverageSettings($Value) {
    $field = 'netlistSimulation.sdfCoverage'
    if ($Value -isnot [System.Collections.IDictionary] -or -not $Value.Count -or
        @($Value.Keys | Where-Object { $_ -cnotin @('maxUnannotated', 'requiredSetupHold', 'requiredHold') }).Count) {
        throw "$field requires maxUnannotated, requiredSetupHold or requiredHold."
    }
    $result = [ordered]@{}
    if ($Value.Contains('maxUnannotated')) {
        $limits = $Value['maxUnannotated']
        if ($limits -isnot [System.Collections.IDictionary] -or -not $limits.Count -or
            @($limits.Keys | Where-Object { $_ -cnotin @('paths', 'checks', 'transitions') }).Count) {
            throw "$field.maxUnannotated must give limits for paths, checks or transitions."
        }
        foreach ($key in $limits.Keys) {
            if (($limits[$key] -isnot [int] -and $limits[$key] -isnot [long]) -or $limits[$key] -lt 0) {
                throw "$field.maxUnannotated.$key must be a nonnegative integer."
            }
        }
        $result.maxUnannotated = $limits
    }
    if ($Value.Contains('requiredSetupHold')) {
        $rules = $Value['requiredSetupHold']
        if ($rules -isnot [array] -or -not $rules.Count) { throw "$field.requiredSetupHold must be a nonempty array." }
        $event = '\A(?:posedge|negedge) [A-Za-z_][A-Za-z0-9_.$]*(?:\[-?\d+\])*\z'
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($rule in $rules) {
            if ($rule -isnot [System.Collections.IDictionary] -or $rule.Count -ne 3 -or
                @($rule.Keys | Where-Object { $_ -cnotin @('cellType', 'data', 'clock') }).Count -or
                $rule['cellType'] -isnot [string] -or $rule.cellType -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z' -or
                $rule['data'] -isnot [string] -or $rule.data -cnotmatch $event -or
                $rule['clock'] -isnot [string] -or $rule.clock -cnotmatch $event) {
                throw "$field.requiredSetupHold entries need a cellType and explicit data and clock edges."
            }
            if (-not $seen.Add("$($rule.cellType) $($rule.data) $($rule.clock)")) { throw "Duplicate $field.requiredSetupHold entry." }
        }
        $result.requiredSetupHold = $rules
    }
    if ($Value.Contains('requiredHold')) {
        $rules = $Value['requiredHold']
        if ($rules -isnot [array] -or -not $rules.Count) { throw "$field.requiredHold must be a nonempty array." }
        $pin = '[A-Za-z_][A-Za-z0-9_$]*(?:\[-?\d+\])*'
        $segment = '(?:[A-Za-z0-9_$-]|\\[.\[\]|~])+'
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($rule in $rules) {
            if ($rule -isnot [System.Collections.IDictionary] -or $rule.Count -ne 4 -or
                @($rule.Keys | Where-Object { $_ -cnotin 'cellType','instance','data','clock' }).Count -or
                $rule['cellType'] -isnot [string] -or $rule.cellType -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z' -or
                $rule['instance'] -isnot [string] -or $rule.instance -cnotmatch ('\A' + $segment + '(?:\.' + $segment + ')*\z') -or
                $rule['data'] -isnot [string] -or $rule.data -cnotmatch "\A(?:(?:posedge|negedge) )?$pin\z" -or
                $rule['clock'] -isnot [string] -or $rule.clock -cnotmatch "\A(?:posedge|negedge) $pin\z") {
                throw "$field.requiredHold entries need a cellType, exact SDF instance, data event and explicit clock edge."
            }
            if (-not $seen.Add("$($rule.cellType) $($rule.instance) $($rule.data) $($rule.clock)")) { throw "Duplicate $field.requiredHold entry." }
        }
        $result.requiredHold = $rules
    }
    return $result
}

function Read-RtlModelSimSdfCoverage([string]$Path, [string]$Dut) {
    $scope = '/' + $Dut.Replace('.', '/')
    $kinds = @{UASP='paths'; UATC='checks'; IATE='transitions'}
    $counts = [ordered]@{paths=0; checks=0; transitions=0}
    $nativeCounts = [ordered]@{paths=0; checks=0; transitions=0}
    $gaps = [Collections.Generic.List[object]]::new()
    $heading = [regex]::new('^(?<instance>/.*?)\s*:\s*\(\s*\[(?<type>[^\s():]+)(?:\([^)]*\))?:(?<file>.*)\((?<line>\d+)\)\]\):\s*$')
    $entry = [regex]::new('^\s+(?:(?<line>\d+):\s*)?(?<text>.+?)\s+:\s+\((?<kind>UASP|UATC|IATE)(?::(?<mask>[01]+))?\)\s*$')
    $checkPattern = [regex]::new('^(?<kind>[A-Z][A-Z0-9_]*):')
    $events = [regex]::new('\((?<event>(?:posedge|negedge)\s+[A-Za-z_][A-Za-z0-9_.$]*(?:\[-?\d+\])*)\)')
    $instances = 0
    $rowsInSection = 0
    $lineNumber = 0
    $closed = $false
    foreach ($line in [IO.File]::ReadLines($Path)) {
        $lineNumber++
        if ($lineNumber -eq 1) {
            if ($line.Trim() -cne 'Unannotated Specify Objects Report:') { throw 'Unknown ModelSim SDF report header.' }
            continue
        }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($closed) { throw "Unexpected data after the ModelSim SDF report summary at line $lineNumber." }
        if ($line -cmatch '^(?:[=-]{8,}|\((?:UASP|UATC|IATE)\)\s*=.*)$') { continue }
        if ($line -ceq 'All instances with specify block objects were completely annotated.') {
            if ($instances) { throw 'The ModelSim SDF report says there are no gaps after providing gap details.' }
            $closed = $true
            continue
        }
        if ($line -cmatch '^Found (\d+) instances? with unannotated or incompletely annotated specify block objects\.$') {
            if ([int]$Matches[1] -ne $instances -or ($instances -and -not $rowsInSection)) {
                throw 'The ModelSim SDF report instance total does not match its entries.'
            }
            $closed = $true
            continue
        }
        $newSection = $heading.Match($line)
        if ($newSection.Success) {
            if ($instances -and -not $rowsInSection) { throw "ModelSim did not report any gap rows for an instance before line $lineNumber." }
            $instances++
            $rowsInSection = 0
            $instance = $newSection.Groups['instance'].Value
            $cellType = $newSection.Groups['type'].Value
            $modelFile = $newSection.Groups['file'].Value
            continue
        }
        $row = $entry.Match($line)
        if (-not $instances -or -not $row.Success) { throw "Unrecognized ModelSim SDF report entry at line $lineNumber." }
        $rowsInSection++
        $kind = $row.Groups['kind'].Value
        if ($row.Groups['mask'].Success -and $kind -cne 'IATE') { throw "Unexpected transition mask at report line $lineNumber." }
        $category = $kinds[$kind]
        $nativeCounts[$category]++
        if ($instance -cne $scope -and -not $instance.StartsWith("$scope/", [StringComparison]::Ordinal)) { continue }
        $counts[$category]++
        $description = $row.Groups['text'].Value.TrimEnd()
        $check = $checkPattern.Match($description)
        $gaps.Add([ordered]@{
            line=$lineNumber; instance=$instance; cellType=$cellType; kind=$kind; text=$description
            modelFile=$modelFile; modelLine=if ($row.Groups['line'].Success) { [int]$row.Groups['line'].Value }
            transitionMask=if ($row.Groups['mask'].Success) { $row.Groups['mask'].Value }
            check=if ($check.Success) { $check.Groups['kind'].Value }
            events=@(foreach ($event in $events.Matches($description)) { $event.Groups['event'].Value -replace '\s+', ' ' })
        })
    }
    if (-not $closed) { throw 'The ModelSim SDF report has no complete summary.' }
    return @{counts=$counts; nativeCounts=$nativeCounts; gaps=$gaps.ToArray()}
}

function Read-RtlSdfTimingChecks([string]$Path, [string[]]$CellTypes, [string]$Selection, [switch]$StandaloneHold,
                                 [ref]$InstanceDivider, [switch]$InstancesOnly) {
    $pin = '[A-Za-z_][A-Za-z0-9_.$]*(?:\[-?\d+\])*'
    $event = "(?:posedge|negedge)\s+$pin"
    $number = '[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?'
    $triplet = "(?:$number)?\s*:\s*(?:$number)?\s*:\s*(?:$number)?"
    $delay = "(?:$number|$triplet)"
    $member = @{minimum=0;typical=1;maximum=2}[$Selection]
    $combined = [regex]::new("^\s*\(\s*SETUPHOLD\s+\(\s*(?<data>$event)\s*\)\s+\(\s*(?<clock>$event)\s*\)\s+\(\s*(?<setup>$delay)\s*\)\s+\(\s*(?<hold>$delay)\s*\)\s*\)\s*$")
    $holdPattern = [regex]::new("^\s*\(\s*HOLD\s+(?:(?<data>$pin)|\(\s*(?<data>$event)\s*\))\s+\(\s*(?<clock>$event)\s*\)\s+\(\s*(?<hold>$delay)\s*\)\s*\)\s*$")
    $divider = $null
    $cell = $null
    $lineNumber = 0
    foreach ($line in [IO.File]::ReadLines($Path)) {
        $lineNumber++
        if ($line -cmatch '^\s*\(\s*DIVIDER\s+([^\s()]+)\s*\)\s*$') { $divider = $Matches[1] }
        elseif ($line -cmatch '^\s*\(\s*CELL\s*$') {
            if ($cell) { $cell }
            $cell = $null
        } elseif ($line -cmatch '^\s*\(\s*CELLTYPE\s+"([^"]+)"\s*\)\s*$' -and $Matches[1] -cin $CellTypes) {
            $cell = [ordered]@{cellType=$Matches[1]; instance=$null; records=[Collections.Generic.List[object]]::new()}
        } elseif ($cell) {
            if ($line -cmatch '^\s*\(\s*INSTANCE(?:\s+([^\s()]+))?\s*\)\s*$') {
                $cell.instance = if ($Matches[1]) { $Matches[1] } else { '.' }
                continue
            }
            if ($InstancesOnly) { continue }
            $record = $combined.Match($line)
            $kind = 'SETUPHOLD'
            if (-not $record.Success -and $StandaloneHold) {
                $record = $holdPattern.Match($line)
                $kind = 'HOLD'
            }
            if ($record.Success) {
                $setup = $record.Groups['setup'].Value
                $hold = $record.Groups['hold'].Value
                $setupValues = $setup.Split(':')
                $holdValues = $hold.Split(':')
                $selectedSetup = if ($setupValues.Count -eq 1) { $setup } else { $setupValues[$member].Trim() }
                $selectedHold = if ($holdValues.Count -eq 1) { $hold } else { $holdValues[$member].Trim() }
                if (($kind -ceq 'SETUPHOLD' -and -not $selectedSetup) -or -not $selectedHold) { continue }
                $cell.records.Add([ordered]@{
                    kind=$kind; line=$lineNumber; data=($record.Groups['data'].Value -replace '\s+', ' ')
                    clock=($record.Groups['clock'].Value -replace '\s+', ' ')
                    setup=$setup; hold=$hold; selectedSetup=$selectedSetup; selectedHold=$selectedHold
                })
            }
        }
    }
    if ($StandaloneHold -and $divider -cne '.') { throw 'Quartus HOLD coverage requires a dot-separated SDF instance hierarchy.' }
    if ($InstanceDivider) { $InstanceDivider.Value = $divider }
    if ($cell) { $cell }
}

function Get-RtlSdfInstanceParts([string]$Instance, [char]$Divider) {
    if ($Instance -ceq '.') { return }
    $parts = [Collections.Generic.List[string]]::new()
    $part = [Text.StringBuilder]::new()
    for ($index = 0; $index -lt $Instance.Length; $index++) {
        $character = $Instance[$index]
        if ($character -ceq [char]92) {
            $index++
            if ($index -ge $Instance.Length) { return }
            $null = $part.Append($Instance[$index])
        } elseif ($character -ceq $Divider) {
            if (-not $part.Length) { return }
            $parts.Add($part.ToString())
            $null = $part.Clear()
        } else { $null = $part.Append($character) }
    }
    if ($part.Length) { $parts.Add($part.ToString()); $parts.ToArray() }
}

function Get-RtlModelSimInstanceParts([string]$Instance) {
    $part = [regex]::new('\G/(?:\\(?<name>[^\s]+)(?:[ \t]+(?=/)|$)|(?<name>[^/\\\s]+))')
    $matches = $part.Matches($Instance)
    if ($matches.Count -and $matches[$matches.Count - 1].Index + $matches[$matches.Count - 1].Length -eq $Instance.Length) {
        $matches | ForEach-Object { $_.Groups['name'].Value }
    }
}

function Test-RtlQuartusHoldCoverage($Rule, $Cells, $Gaps, [string]$Dut) {
    $segments = @($Dut -csplit '\.') + @(Get-RtlSdfInstanceParts $Rule.instance '.')
    $modelInstance = '/' + ($segments -join '/')
    $instanceKey = $segments -join [char]0
    $records = @(foreach ($cell in $Cells) {
        if ($cell.cellType -cne $Rule.cellType -or $cell.instance -cne $Rule.instance) { continue }
        $cell.records | Where-Object { $_.kind -ceq 'HOLD' -and $_.data -ceq $Rule.data -and $_.clock -ceq $Rule.clock }
    })
    $pin = '[A-Za-z_][A-Za-z0-9_.$]*(?:\[-?\d+\])*'
    $edge = '(?:posedge|negedge)\s+'
    $condition = '(?:\s+&&&\s+.*?)?'
    # ModelSim reports clock first and can expand an SDF bus event into individual pins.
    $hold = [regex]::new("^HOLD:\s*\((?<clock>(?:$edge)?$pin)$condition\),\s*\((?<data>(?:$edge)?$pin)$condition\):")
    $data = [regex]::Escape($Rule.data)
    if (-not $Rule.data.EndsWith(']')) { $data += '(?:\[-?\d+\])*' }
    $unannotated = @(foreach ($gap in $Gaps) {
        if ($gap.check -cne 'HOLD') { continue }
        $instance = (Get-RtlModelSimInstanceParts $gap.instance) -join [char]0
        if ($instance -cne $instanceKey) { continue }
        $event = $hold.Match($gap.text)
        if (-not $event.Success -or $gap.cellType -cne $Rule.cellType -or
            (($event.Groups['clock'].Value -replace '\s+', ' ') -ceq $Rule.clock -and
             ($event.Groups['data'].Value -replace '\s+', ' ') -cmatch ('\A' + $data + '\z'))) { $gap }
    })
    $check = [ordered]@{ cellType=$Rule.cellType; instance=$Rule.instance; modelInstance=$modelInstance; data=$Rule.data; clock=$Rule.clock;
        record=if ($records.Count -eq 1) { $records[0] }; unannotated=$unannotated; status='passed' }
    if ($records.Count -ne 1 -or $unannotated.Count) {
        $check.status = 'failed'
        $check.reason = 'required_hold_uncovered'
        $check.message = "SDF coverage could not confirm HOLD $($Rule.data) to $($Rule.clock) at '$modelInstance' ($($records.Count) exported records, $($unannotated.Count) matching ModelSim gaps)."
    }
    return $check
}

function Get-RtlPangoSdfCoverageAudit($Sdf, $Settings) {
    $Settings = $Settings ?? @{}
    $selection = $Sdf['selection'] ?? 'maximum'
    $audit = [ordered]@{ status='unavailable'; corner=$Sdf.corner; selection=$selection; instance=$Sdf.instance; reportPath=$Sdf.coverageReport
        reportSha256=$null; sdfPath=$Sdf.path; sdfSha256=$Sdf.sha256; settings=$Settings; counts=$null; nativeCounts=$null
        gaps=@(); requiredSetupHold=@(); violations=@(); diagnostic=$null }
    try {
        if (-not [IO.File]::Exists($Sdf.coverageReport)) { throw 'ModelSim did not write the SDF coverage report.' }
        $digest = (Get-FileHash -LiteralPath $Sdf.coverageReport).Hash
        $native = Read-RtlModelSimSdfCoverage $Sdf.coverageReport $Sdf.instance
        if ((Get-FileHash -LiteralPath $Sdf.coverageReport).Hash -cne $digest) { throw 'The SDF coverage report changed during reading.' }
        $rules = $Settings['requiredSetupHold']
        $holdRules = $Settings['requiredHold']
        $types = @((@($rules) + @($holdRules)) | Where-Object { $_ } | ForEach-Object { $_.cellType } | Sort-Object -Unique)
        $cells = @(if ($types.Count) { Read-RtlSdfTimingChecks $Sdf.path $types $selection -StandaloneHold:([bool]$holdRules) })
        if ($holdRules -and (Get-FileHash -LiteralPath $Sdf.path).Hash -cne $Sdf.sha256) { throw 'The SDF differs from the annotated input.' }
    } catch [OperationCanceledException] { throw }
    catch { $audit.diagnostic = $_.Exception.Message; return $audit }

    $audit.reportSha256 = $digest
    $audit.counts = $native.counts
    $audit.nativeCounts = $native.nativeCounts
    $audit.gaps = $native.gaps
    $violations = [Collections.Generic.List[object]]::new()
    $limits = $Settings['maxUnannotated'] ?? @{}
    foreach ($key in $limits.Keys) {
        $limit = $limits[$key]
        $actual = $audit.counts[$key]
        if ($actual -gt $limit) {
            $violations.Add([ordered]@{
                reason='unannotated_limit'; category=$key; actual=$actual; limit=$limit
                message="ModelSim reported $actual unannotated $key in '$($Sdf.instance)', limit $limit."
            })
        }
    }
    $audit.requiredSetupHold = @(foreach ($rule in $rules) {
        $matchingCells = @($cells | Where-Object cellType -CEQ $rule.cellType)
        $missing = [Collections.Generic.List[string]]::new()
        $records = @(foreach ($cell in $matchingCells) {
            $checked = @($cell.records | Where-Object { $_.kind -ceq 'SETUPHOLD' -and $_.data -ceq $rule.data -and $_.clock -ceq $rule.clock })
            if ($checked.Count -ne 1 -or -not $cell.instance) { $missing.Add($cell.instance ?? '(unnamed)'); continue }
            [ordered]@{instance=$cell.instance; line=$checked[0].line; setup=$checked[0].setup; hold=$checked[0].hold
                selectedSetup=$checked[0].selectedSetup; selectedHold=$checked[0].selectedHold}
        })
        $unannotated = @($native.gaps | Where-Object {
            if ($_.cellType -cne $rule.cellType -or $_.check -cnotin @('SETUP', 'HOLD', 'SETUPHOLD')) { return $false }
            if ($_.events.Count -ne 2) { return $true }
            $direct = $_.events[0] -ceq $rule.data -and $_.events[1] -ceq $rule.clock
            $reverse = $_.events[0] -ceq $rule.clock -and $_.events[1] -ceq $rule.data
            ($_.check -cne 'HOLD' -and $direct) -or ($_.check -cne 'SETUP' -and $reverse)
        })
        $check = [ordered]@{cellType=$rule.cellType; data=$rule.data; clock=$rule.clock; sdfCells=$matchingCells.Count
            records=$records; missingInstances=$missing.ToArray(); unannotated=$unannotated; status='passed'}
        if (-not $matchingCells.Count -or $missing.Count -or $unannotated.Count) {
            $check.status = 'failed'
            $check.reason = 'required_setuphold_uncovered'
            $check.message = "SDF coverage could not confirm $($rule.cellType) SETUPHOLD $($rule.data) to $($rule.clock) ($($records.Count)/$($matchingCells.Count) exported records, $($unannotated.Count) matching ModelSim gaps)."
            $violations.Add($check)
        }
        $check
    })
    if ($holdRules) {
        $audit.requiredHold = @(foreach ($rule in $holdRules) {
            $check = Test-RtlQuartusHoldCoverage $rule $cells $native.gaps $Sdf.instance
            if ($check.status -ceq 'failed') { $violations.Add($check) }
            $check
        })
    }
    $audit.violations = $violations.ToArray()
    $audit.status = if ($violations.Count) { 'failed' } elseif ($Settings.Count) { 'passed' } else { 'reported' }
    if ($violations.Count) { $audit.diagnostic = $violations[0].message }
    return $audit
}

function Add-RtlSdfCoverage($Result, $Settings, [string]$Logs) {
    $sdf = $Result.sdf
    $audit = Get-RtlPangoSdfCoverageAudit $sdf $Settings
    $path = Join-Path $Logs 'sdf-coverage.json'
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $audit -Depth 10))
    if ($audit.nativeCounts) { $sdf.unannotated = $audit.nativeCounts }
    $sdf.coverage = [ordered]@{ status=$audit.status; path=$path; reportSha256=$audit.reportSha256; counts=$audit.counts
        violations=$audit.violations.Count; diagnostic=$audit.diagnostic }
    if ($audit['requiredHold']) {
        $sdf.coverage.requiredHold = @(foreach ($rule in $audit.requiredHold) {
            [ordered]@{ instance=$rule.modelInstance; data=$rule.data; clock=$rule.clock; status=$rule.status; timescale=$sdf.timescale;
                line=if ($rule.record) { $rule.record.line }; value=if ($rule.record) { $rule.record.selectedHold };
                gapLines=@($rule.unannotated | ForEach-Object { $_.line }) }
        })
    }
    if ($audit.violations.Count) {
        $first = $audit.violations[0]
        $sdf.coverage.firstViolation = [ordered]@{reason=$first.reason; message=$first.message}
    }
}
