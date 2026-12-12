$script:RtlGowinDspPrimitives = @('PADD9','PADD18','MULT9X9','MULT18X18','MULT36X36','MULTALU36X18',
    'MULTADDALU18X18','MULTALU18X18','ALU54D','MULTADDALU12X12','MULTALU27X18','MULT12X12','MULT27X36','MULTACC')

function Read-RtlGowinDspLimits($Value) {
    $field = 'synthesis.dspBlocks'
    if ($Value -isnot [Collections.IDictionary] -or -not $Value.Count) {
        throw "$field must map DSP or supported routed primitive names to ranges."
    }
    $limits = [ordered]@{}
    foreach ($name in $Value.Keys) {
        if ($name -cne 'DSP' -and $name -cnotin $script:RtlGowinDspPrimitives) {
            throw "$field resource '$name' must be DSP or a supported Gowin DSP primitive."
        }
        $range = $Value[$name]
        if ($range -isnot [Collections.IDictionary] -or -not $range.Count) { throw "$field.$name requires min or max." }
        $bounds = [ordered]@{min=$null;max=$null}
        foreach ($key in $range.Keys) {
            $number = $range[$key]
            if ($key -cnotin @('min','max')) {
                throw "$field.$name expects nonnegative min and max bounds."
            }
            if ($name -ceq 'DSP') { $bounds[$key] = ConvertTo-RtlResourceUsage $number "$field.$name.$key" }
            elseif (($number -is [int] -or $number -is [long]) -and $number -ge 0) { $bounds[$key] = [long]$number }
            else { throw "$field.$name expects nonnegative integer primitive counts." }
        }
        if ($null -ne $bounds.min -and $null -ne $bounds.max -and $bounds.min -gt $bounds.max) {
            throw "$field.$name.min exceeds max."
        }
        $limits[$name] = $bounds
    }
    return $limits
}

function Read-RtlGowinDspNetlist([string]$Path, [string]$Top, [string]$ToolVersion, [string[]]$Primitives) {
    $header = @{}
    $instances = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $topSeen = $false
    $insideTop = $false
    $complete = $false
    $line = 0
    foreach ($text in [IO.File]::ReadLines($Path)) {
        $line++
        if (-not $topSeen -and $text -cmatch '^//\s*(File Title|Tool Version):\s*(.+?)\s*$') {
            if ($header.ContainsKey($Matches[1])) { throw [FormatException]::new("Duplicate Gowin netlist header at line $line.") }
            $header[$Matches[1]] = $Matches[2]
        } elseif ($text -cmatch '^\s*module\s+([A-Za-z_][A-Za-z0-9_$]*)\s*\(' -and $Matches[1] -ceq $Top) {
            if ($topSeen) { throw [FormatException]::new("Duplicate '$Top' module in Gowin netlist.") }
            $topSeen = $insideTop = $true
        } elseif ($insideTop -and $text -cmatch '^\s*endmodule\b') {
            $insideTop = $false
            $complete = $true
        } elseif ($insideTop -and $text -cmatch '^\s*(?<primitive>[A-Za-z_][A-Za-z0-9_$]*)\s+(?<instance>\\\S+|[A-Za-z_][A-Za-z0-9_$]*)\s*\(') {
            $primitive = $Matches.primitive
            if ($primitive -cnotin $Primitives) { continue }
            $instance = $Matches.instance.TrimStart('\')
            if ($instances.ContainsKey($instance)) { throw [FormatException]::new("Duplicate DSP instance in Gowin netlist at line $line.") }
            $instances[$instance] = @{primitive=$primitive;line=$line}
        }
    }
    if (-not $complete -or $header['File Title'] -cne 'Post-PnR Verilog Simulation Model file' -or $header['Tool Version'] -cne $ToolVersion) {
        throw [FormatException]::new("Gowin DSP evidence needs the routed netlist for '$Top' and the same tool version.")
    }
    return @{instances=$instances}
}

function Add-RtlGowinDspEvidence($Fit, $Limits, [string]$Part, [string]$NetlistPath, [string]$Top) {
    $evidence = [ordered]@{status='error';reason='unrecognized_dsp_blocks';limits=$Limits;counts=[ordered]@{};violations=@()
        sectionLine=$null;logic=$null;placements=@();primitiveCounts=[ordered]@{};reportSha256=$null
        placementSha256=$null;netlistPath=$NetlistPath;netlistSha256=$null}
    $Fit.dspBlocks = $evidence
    try {
        foreach ($path in $Fit.reportPath, $Fit.placementPath, $NetlistPath) {
            if (-not [IO.File]::Exists($path)) { throw [FormatException]::new('Missing Gowin PnR report, Post-Place file or routed Verilog netlist.') }
        }
        $evidence.reportSha256 = (Get-FileHash -LiteralPath $Fit.reportPath).Hash
        $evidence.placementSha256 = (Get-FileHash -LiteralPath $Fit.placementPath).Hash
        $evidence.netlistSha256 = (Get-FileHash -LiteralPath $NetlistPath).Hash
        $report = Read-RtlGowinResourceUsage $Fit.reportPath -IncludeDsp
        if ($report.identity['Part Number'] -cne $Part) {
            throw [FormatException]::new('Gowin PnR part number differs from the configured DSP target.')
        }
        $evidence.sectionLine = $report.sectionLine
        $evidence.logic = $report.logic
        $placed = @(Read-RtlGowinPlacements $Fit.placementPath $report.identity 'DSP')
        $kinds = @($script:RtlGowinDspPrimitives) + @($report.dspTypes.Keys)
        $routed = Read-RtlGowinDspNetlist $NetlistPath $Top $report.identity['Tool Version'] $kinds
        if ($placed.Count -ne $routed.instances.Count -or
            (($placed.Count -gt 0) -ne ($report.dsp -and $report.dsp.used -gt 0))) {
            throw [FormatException]::new('Gowin DSP Resource Usage Summary, Post-Place, and routed netlist disagree about DSP use.')
        }
        $byType = @{}
        $evidence.placements = @(foreach ($entry in $placed) {
            $cell = $routed.instances[$entry.instance]
            if (-not $cell) { throw [FormatException]::new("Placed DSP '$($entry.instance)' is missing from the Gowin netlist.") }
            $entry.primitive = $cell.primitive
            $entry.netlistLine = $cell.line
            $byType[$cell.primitive]++
            $entry
        })
        foreach ($primitive in @($byType.Keys) + @($report.dspTypes.Keys) | Sort-Object -CaseSensitive -Unique) {
            $row = $report.dspTypes[$primitive]
            if (-not $row -or $row.used -ne [long]$byType[$primitive]) {
                throw [FormatException]::new("Gowin DSP primitive count mismatch for '$primitive'.")
            }
            $evidence.primitiveCounts[$primitive] = $row
        }
        if ((Get-FileHash -LiteralPath $Fit.reportPath).Hash -cne $evidence.reportSha256 -or
            (Get-FileHash -LiteralPath $Fit.placementPath).Hash -cne $evidence.placementSha256 -or
            (Get-FileHash -LiteralPath $NetlistPath).Hash -cne $evidence.netlistSha256) {
            throw [FormatException]::new('Gowin DSP artifacts changed while checking placed resource usage.')
        }
        $zero = [ordered]@{used=0;available=$null;line=$null;text=$null;source='post_place'}
        $evidence.counts.DSP = $report.dsp ?? $zero
        if ($report.dsp) { $evidence.counts.DSP.source = 'pnr_report' }
        foreach ($name in $Limits.Keys) {
            if ($name -cne 'DSP') { $evidence.counts[$name] = $report.dspTypes[$name] ?? $zero }
        }
    } catch [FormatException],[OverflowException],[IO.IOException],[UnauthorizedAccessException] {
        Set-RtlHardwareGateFailure $Fit 'error' $evidence.reason $_.Exception.Message
        return
    }
    Set-RtlResourceRangeResult $Fit $evidence 'Gowin place and route' 'PnR Resource Usage Summary' 'dsp_block'
    $evidence.status = $Fit.status
    $evidence.reason = $Fit['reason']
}
