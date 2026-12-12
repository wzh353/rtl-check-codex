function Get-RtlQuartusRamColumns {
    return [ordered]@{
        type = 'Type'
        mode = 'Mode'
        clockMode = 'Clock Mode'
        portADepth = 'Implementation Port A Depth'
        portAWidth = 'Implementation Port A Width'
        portBDepth = 'Implementation Port B Depth'
        portBWidth = 'Implementation Port B Width'
        mixedPortReadDuringWrite = 'Mixed Width RDW Mode'
    }
}

function Read-RtlQuartusRamInstances($Value) {
    if ($Value -isnot [Collections.IDictionary] -or -not $Value.Count) {
        throw 'synthesis.ramInstances must map at least one Fitter RAM name or hierarchy prefix to its requirements.'
    }
    $columns = Get-RtlQuartusRamColumns
    $requirements = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($name in $Value.Keys) {
        if ($name -isnot [string] -or [string]::IsNullOrWhiteSpace($name) -or
            $name -cne $name.Trim() -or $name -match '[;\p{Cc}]|^\||\|$|\|\|') {
            throw 'Each synthesis.ramInstances key must be a literal Fitter RAM name or hierarchy prefix.'
        }
        $expected = $Value[$name]
        if ($expected -isnot [Collections.IDictionary] -or -not $expected.Count) {
            throw "synthesis.ramInstances '$name' must specify at least one field."
        }
        $fields = [ordered]@{}
        foreach ($field in $expected.Keys) {
            if ($field -cnotin $columns.Keys) { throw "Unsupported synthesis.ramInstances field '$field' for '$name'." }
            $item = $expected[$field]
            if ($field -cmatch '^port[AB](Width|Depth)$') {
                if (($item -isnot [int] -and $item -isnot [long]) -or $item -lt 1 -or $item -gt [int]::MaxValue) {
                    throw "synthesis.ramInstances '$name' $field must be a positive integer."
                }
                $fields[$field] = [int]$item
            } else {
                if ($item -isnot [string] -or [string]::IsNullOrWhiteSpace($item) -or
                    $item -cne $item.Trim() -or $item -match '[;\p{Cc}]') {
                    throw "synthesis.ramInstances '$name' $field must be the exact text from the Fitter column."
                }
                $fields[$field] = $item
            }
        }
        $requirements.Add($name, $fields)
    }
    return $requirements
}

function Add-RtlQuartusRamInstanceEvidence($Fit, $Requirements) {
    $columns = Get-RtlQuartusRamColumns
    $section = 'Fitter RAM Summary'
    $evidence = [ordered]@{ status='passed'; requirements=$Requirements; reportSha256=$null; panelLine=$null; instances=@(); mismatches=@() }
    $Fit.ramInstances = $evidence
    try {
        $evidence.reportSha256 = (Get-FileHash -LiteralPath $Fit.reportPath -Algorithm SHA256).Hash
        $panel = (Read-RtlQuartusFitterPanels $Fit.reportPath @($section))[$section]
        if (-not $panel -or -not $panel.rows.Count) {
            throw [FormatException]::new("Missing $section.")
        }
        $evidence.panelLine = $panel.line
        $header = $panel.rows[0].cells
        $index = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
        for ($i=0; $i -lt $header.Count; $i++) {
            if (-not $header[$i] -or -not $index.TryAdd($header[$i], $i)) {
                throw [FormatException]::new("Missing or duplicate $section column at line $($panel.rows[0].line).")
            }
        }
        if (-not $index.ContainsKey('Name')) {
            throw [FormatException]::new("Missing Name column in $section.")
        }
        $nameColumn = $index['Name']
        $rows = @($panel.rows | Select-Object -Skip 1)
        foreach ($row in $rows) {
            if ($row.cells.Count -ne $header.Count -or -not $row.cells[$nameColumn]) {
                throw [FormatException]::new("Malformed $section row at line $($row.line).")
            }
        }
        $selected = [Collections.Generic.HashSet[int]]::new()
        $evidence.instances = @(foreach ($entry in $Requirements.GetEnumerator()) {
            $selector = $entry.Key
            $matchingRows = @($rows | Where-Object {
                $_.cells[$nameColumn] -ceq $selector -or $_.cells[$nameColumn].StartsWith($selector + '|', [StringComparison]::Ordinal)
            })
            if ($matchingRows.Count -ne 1) {
                throw [FormatException]::new("$section matched $($matchingRows.Count) rows for '$selector'. Each key must select one physical RAM row.")
            }
            $row = $matchingRows[0]
            if (-not $selected.Add($row.line)) {
                throw [FormatException]::new("More than one RAM contract selected line $($row.line) in $section.")
            }
            $values = [ordered]@{}
            foreach ($field in $entry.Value.Keys) {
                $column = $columns[$field]
                if (-not $index.ContainsKey($column)) {
                    throw [FormatException]::new("Missing $section column '$column' for '$selector'.")
                }
                $text = $row.cells[$index[$column]]
                if ($field -cmatch '^port[AB](Width|Depth)$') {
                    $number = 0
                    if ($text -cnotmatch '^(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)$' -or
                        -not [int]::TryParse($text.Replace(',',''), [ref]$number)) {
                        throw [FormatException]::new("Invalid '$column' in $section at line $($row.line).")
                    }
                    $values[$field] = $number
                } else {
                    if (-not $text -or $text -ceq '--') {
                        throw [FormatException]::new("Missing '$column' value in $section at line $($row.line).")
                    }
                    $values[$field] = $text
                }
            }
            [ordered]@{selector=$selector; name=$row.cells[$nameColumn]; line=$row.line; text=$row.text; values=$values}
        })
    } catch {
        $evidence.status = 'error'
        Set-RtlHardwareGateFailure $Fit 'error' 'unrecognized_ram_instances' $_.Exception.Message
        return
    }
    $evidence.mismatches = @(foreach ($instance in $evidence.instances) {
        $expected = $Requirements[$instance.selector]
        foreach ($field in $expected.Keys) {
            $actual = $instance.values[$field]
            if ($actual -cne $expected[$field]) {
                [ordered]@{selector=$instance.selector; name=$instance.name; line=$instance.line;
                    field=$field; column=$columns[$field]; expected=$expected[$field]; actual=$actual}
            }
        }
    })
    if ($evidence.mismatches.Count) {
        $evidence.status = 'failed'
        $details = @($evidence.mismatches | Select-Object -First 8 | ForEach-Object {
            "'$($_.selector)' $($_.field) is '$($_.actual)'. Expected '$($_.expected)' at line $($_.line)."
        })
        Set-RtlHardwareGateFailure $Fit 'failed' 'ram_instance_mismatch' ("Quartus Fitter RAM instance requirements failed. " + ($details -join ' '))
    }
}
