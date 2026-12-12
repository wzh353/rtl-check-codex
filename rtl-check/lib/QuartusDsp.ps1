function Read-RtlQuartusDspLimits($Value) {
    if ($Value -isnot [Collections.IDictionary] -or -not $Value.Count) {
        throw 'synthesis.dspBlocks must map at least one native Quartus DSP resource to a range.'
    }
    $limits = [ordered]@{}
    foreach ($name in $Value.Keys) {
        if ($name -cnotin 'DSP','MULT9_ELEMENT','MULT9X9','MULT18X18') { throw "Unsupported Quartus DSP resource '$name'." }
        $limits[$name] = Read-RtlIntegerResourceRange $Value[$name] "synthesis.dspBlocks.$name"
    }
    return $limits
}

function Find-RtlQuartusDspRow($Panel, [string]$Label, [switch]$Optional) {
    $rows = @(if ($Panel) { $Panel.rows | Where-Object { $_.cells[0] -ceq $Label } })
    if ($Optional -and -not $rows.Count) { return }
    if ($rows.Count -ne 1 -or $rows[0].cells.Count -lt 2) {
        throw [FormatException]::new("Missing or ambiguous Fitter row '$Label'.")
    }
    return $rows[0]
}

function ConvertFrom-RtlQuartusDspCount($Row, [switch]$Statistic) {
    $number = '(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)'
    $ratio = "^($number)\s*/\s*($number)(?:\s*\(\s*<?\s*[0-9]+(?:\.[0-9]+)?\s*%\s*\))?$"
    if ($Statistic) {
        if ($Row.cells.Count -ne 4 -or $Row.cells[1] -cnotmatch "^$number$" -or $Row.cells[3] -cnotmatch "^$number$") {
            throw [FormatException]::new("Malformed Fitter DSP statistic at line $($Row.line).")
        }
        $usedText = $Row.cells[1]
        $availableText = $Row.cells[3]
    } elseif ($Row.cells[1] -cmatch $ratio) {
        $usedText = $Matches[1]
        $availableText = $Matches[2]
    } else { throw [FormatException]::new("Malformed Fitter usage at line $($Row.line).") }
    $used = [long]0
    $available = [long]0
    if (-not [long]::TryParse($usedText.Replace(',',''), [ref]$used) -or
        -not [long]::TryParse($availableText.Replace(',',''), [ref]$available) -or $used -gt $available) {
        throw [FormatException]::new("Invalid Fitter usage at line $($Row.line).")
    }
    return [ordered]@{used=$used; available=$available; line=$Row.line; text=$Row.text; source='fit_report'; displayUnit=$Row.cells[0]}
}

function Read-RtlQuartusMultiplierPlacements($Panel) {
    $columns = $Panel.rows[0].cells
    $name = [array]::IndexOf($columns, 'Name')
    $mode = [array]::IndexOf($columns, 'Mode')
    $location = [array]::IndexOf($columns, 'Location')
    $sign = [array]::IndexOf($columns, 'Sign Representation')
    if ($name -lt 0 -or $mode -lt 0 -or $location -lt 0 -or $sign -lt 0) {
        throw [FormatException]::new("Unrecognized DSP Block Details at line $($Panel.line).")
    }
    $sites = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $atoms = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $parent = $null
    foreach ($row in ($Panel.rows | Select-Object -Skip 1)) {
        $cells = $row.cells
        if ($cells.Count -ne $columns.Count -or -not $cells[$name]) { throw [FormatException]::new("Incomplete DSP detail at line $($row.line).") }
        $site = $cells[$location]
        if (-not $parent -and $cells[$mode] -cmatch '^Simple Multiplier \((?:9-bit|18-bit)\)$' -and
            $site -cmatch '^DSPOUT_(X[0-9]+_Y[0-9]+)_N[0-9]+$' -and $sites.Add($site)) {
            $parent = @{site=$site; coordinate=$Matches[1]; mode=$cells[$mode]}
            continue
        }
        if (-not $parent -or $cells[$mode] -or $site -cnotmatch '^DSPMULT_(X[0-9]+_Y[0-9]+)_N[0-9]+$' -or
            $Matches[1] -cne $parent.coordinate -or -not $atoms.Add($site) -or -not $cells[$sign]) {
            throw [FormatException]::new("DSP output and multiplier locations disagree at line $($row.line).")
        }
        [ordered]@{instance=$cells[$name]; mode=$parent.mode; sign=$cells[$sign]; site=$parent.site; location=$site
            line=$row.line; text=$row.text; primitive=$null; netlistLine=$null}
        $parent = $null
    }
    if ($parent) { throw [FormatException]::new('The final DSP output has no matching multiplier placement.') }
}

function Add-RtlQuartusDspEvidence($Fit, $Limits, $Synthesis, [string]$Revision) {
    $evidence = [ordered]@{status='error'; reason='unrecognized_dsp_blocks'; limits=$Limits; counts=[ordered]@{}; violations=@()
        primitiveCounts=[ordered]@{}; placements=@(); logic=$null; reportSha256=$null; summarySha256=$null; sectionLine=$null}
    $Fit.dspBlocks = $evidence
    try {
        foreach ($path in $Fit.reportPath, $Fit.summaryPath) {
            if (-not [IO.File]::Exists($path)) { throw [FormatException]::new('Missing native Quartus Fitter report or summary for DSP evidence.') }
        }
        $evidence.reportSha256 = (Get-FileHash -LiteralPath $Fit.reportPath).Hash
        $evidence.summarySha256 = (Get-FileHash -LiteralPath $Fit.summaryPath).Hash
        $panels = Read-RtlQuartusFitterPanels $Fit.reportPath @('Fitter Summary', 'Fitter Resource Usage Summary', 'Fitter DSP Block Usage Summary', 'DSP Block Details')
        $summaryLine = 0
        $summary = @{
            rows = @(foreach ($line in [IO.File]::ReadLines($Fit.summaryPath)) {
                $summaryLine++
                if ($line -cmatch '^\s*([^:]+?)\s*:\s*(.+?)\s*$') {
                    @{cells=@($Matches[1], $Matches[2]); line=$summaryLine; text=$line.Trim()}
                }
            })
        }
        $identity = $panels['Fitter Summary']
        $usage = $panels['Fitter Resource Usage Summary']
        $stats = $panels['Fitter DSP Block Usage Summary']
        $details = $panels['DSP Block Details']
        if (-not $identity -or -not $usage) { throw [FormatException]::new('Missing Fitter identity or resource usage panel.') }
        $versions = @($identity.rows | Where-Object { $_.cells[0] -cmatch '^Quartus(?: II| Prime)?(?: [0-9]+-Bit)? Version$' })
        if ($versions.Count -ne 1 -or (Find-RtlQuartusDspRow $usage 'Resource').cells[1] -cne 'Usage' -or
            ($stats -and ((Find-RtlQuartusDspRow $stats 'Statistic').cells -join ';') -cne 'Statistic;Number Used;Available per Block;Maximum Available')) {
            throw [FormatException]::new('Unrecognized Quartus Fitter identity or DSP resource table headers.')
        }
        $target = [ordered]@{'Revision Name'=$Revision; 'Top-level Entity Name'=$Synthesis.top; Family=$Synthesis.family; Device=$Synthesis.device}
        foreach ($label in @($target.Keys) + @('Fitter Status', $versions[0].cells[0])) {
            $actual = (Find-RtlQuartusDspRow $identity $label).cells[1]
            $companion = (Find-RtlQuartusDspRow $summary $label).cells[1]
            if (-not $actual -or $actual -cne $companion -or ($target.Contains($label) -and $target[$label] -cne $actual) -or
                ($label -ceq 'Fitter Status' -and $actual -cnotmatch '^Successful(?:\s|$)')) {
                throw [FormatException]::new("Fitter report and summary disagree on '$label' for the successful target revision.")
            }
        }
        $evidence.sectionLine = $usage.line
        $blocks = Find-RtlQuartusDspRow $usage 'Total DSP Blocks' -Optional
        $elements = Find-RtlQuartusDspRow $usage 'Embedded Multiplier 9-bit elements' -Optional
        $native = $blocks ?? $elements
        if (-not $native -or ($blocks -and $elements)) { throw [FormatException]::new('Missing or ambiguous native Quartus DSP usage unit.') }
        $label = $native.cells[0]
        $amount = ConvertFrom-RtlQuartusDspCount $native
        foreach ($panel in $identity, $summary) {
            $other = ConvertFrom-RtlQuartusDspCount (Find-RtlQuartusDspRow $panel $label)
            if ($amount.used -ne $other.used -or $amount.available -ne $other.available) {
                throw [FormatException]::new("Fitter DSP counts disagree on '$label'.")
            }
        }
        $logic = Find-RtlQuartusDspRow $identity 'Total logic elements' -Optional
        if (-not $logic) { $logic = Find-RtlQuartusDspRow $identity 'Logic utilization (in ALMs)' -Optional }
        if ($logic) { $evidence.logic = ConvertFrom-RtlQuartusDspCount $logic }
        if ($blocks) {
            if ($stats) {
                $physical = ConvertFrom-RtlQuartusDspCount (Find-RtlQuartusDspRow $stats 'DSP Block') -Statistic
                if ($physical.used -ne $amount.used -or $physical.available -ne $amount.available) {
                    throw [FormatException]::new('Fitter DSP summary disagrees with its physical block count.')
                }
            }
            $evidence.counts.DSP = $amount
        } else {
            $evidence.counts.MULT9_ELEMENT = $amount
            if (-not $stats -and -not $details -and $amount.used -eq 0) {
                $omitted = [ordered]@{ DSP='physical DSP blocks'; MULT9X9='Simple Multipliers (9-bit)'; MULT18X18='Simple Multipliers (18-bit)' }
                foreach ($entry in $omitted.GetEnumerator()) {
                    $evidence.counts[$entry.Key] = [ordered]@{used=0; available=$null; line=$amount.line; text=$amount.text; source='fit_report'; displayUnit=$entry.Value}
                }
            } else {
                $embedded = ConvertFrom-RtlQuartusDspCount (Find-RtlQuartusDspRow $stats $label) -Statistic
                $physical = ConvertFrom-RtlQuartusDspCount (Find-RtlQuartusDspRow $stats 'Embedded Multiplier Blocks') -Statistic
                $short = ConvertFrom-RtlQuartusDspCount (Find-RtlQuartusDspRow $stats 'Simple Multipliers (9-bit)') -Statistic
                $wide = ConvertFrom-RtlQuartusDspCount (Find-RtlQuartusDspRow $stats 'Simple Multipliers (18-bit)') -Statistic
                if (-not $details) { throw [FormatException]::new('Missing Fitter DSP Block Details for reported embedded multipliers.') }
                $evidence.placements = @(Read-RtlQuartusMultiplierPlacements $details)
                $placedShort = @($evidence.placements | Where-Object mode -CEQ 'Simple Multiplier (9-bit)').Count
                $placedWide = @($evidence.placements | Where-Object mode -CEQ 'Simple Multiplier (18-bit)').Count
                if ($embedded.used -ne $amount.used -or $embedded.available -ne $amount.available -or
                    $placedShort -ne $short.used -or $placedWide -ne $wide.used -or $placedShort + 2 * $placedWide -ne $amount.used -or
                    $physical.used -lt $placedWide -or $physical.used -gt $evidence.placements.Count -or
                    2 * $physical.used -lt $amount.used) {
                    throw [FormatException]::new('Fitter usage, mode counts and placed embedded multipliers disagree.')
                }
                $evidence.counts.DSP = $physical
                $evidence.counts.MULT9X9 = $short
                $evidence.counts.MULT18X18 = $wide
            }
        }
        foreach ($name in $Limits.Keys) {
            if (-not $evidence.counts.Contains($name)) { throw [FormatException]::new("Quartus did not report DSP resource '$name' for this target.") }
        }
        if ((Get-FileHash -LiteralPath $Fit.reportPath).Hash -cne $evidence.reportSha256 -or
            (Get-FileHash -LiteralPath $Fit.summaryPath).Hash -cne $evidence.summarySha256) {
            throw [FormatException]::new('Quartus DSP artifacts changed while checking fitted resource usage.')
        }
    } catch [FormatException],[OverflowException],[IO.IOException],[UnauthorizedAccessException] {
        Set-RtlHardwareGateFailure $Fit 'error' $evidence.reason $_.Exception.Message
        return
    }
    Set-RtlResourceRangeResult $Fit $evidence 'Quartus Fitter' 'Fitter DSP resource report' 'dsp_block'
    $evidence.status = $Fit.status
    $evidence.reason = $Fit['reason']
}
