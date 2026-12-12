function Read-RtlGowinResourceUsage([string]$Path, [switch]$IncludeDsp) {
    if (-not [IO.File]::Exists($Path)) { throw [FormatException]::new('Missing Gowin PnR report.') }
    $meta = @{}
    $rows = @{}
    $dspTypes = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $section = ''
    $start = $null
    $columns = $false
    $complete = $false
    $insideDsp = $false
    $n = 0
    $number = '(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)'
    $resources = @('Logic','Register','BSRAM','--SSRAM(RAM16)')
    if ($IncludeDsp) { $resources += 'DSP' }
    $reader = [IO.File]::OpenText($Path)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            $n++
            $s = $line.Trim()
            if ($s -cmatch '^\d+\.\s+(.+)$') {
                $section = $Matches[1]
                if ($section -ceq 'Resource Usage Summary') {
                    if ($null -ne $start) { throw [FormatException]::new("Duplicate Gowin Resource Usage Summary at line $n.") }
                    $start = $n
                }
                continue
            }
            if ($section -ceq 'PnR Messages' -and $s -cmatch '^<(Report Title|Tool Version|Part Number|Device|Device Version)>:\s*(.+)$') {
                $label = $Matches[1]
                if ($meta.Contains($label)) { throw [FormatException]::new("Duplicate Gowin PnR metadata at line $n.") }
                $meta[$label] = $Matches[2]
            }
            if ($section -cne 'Resource Usage Summary' -or $complete) { continue }
            if ($s -cmatch '^Resources\s*\|\s*Usage\s*\|\s*Utilization$') {
                if ($columns) { throw [FormatException]::new("Duplicate Gowin resource columns at line $n.") }
                $columns = $true
                continue
            }
            if ($s -cmatch '^=+$') { $complete=$true; continue }
            if (-not $columns -or -not $s -or $s -cmatch '^-+$') { continue }
            $cells = @(($s -split '\|').Trim())
            $name = $cells[0]
            if ($IncludeDsp) {
                if ($name -cnotlike '--*') { $insideDsp = $name -ceq 'DSP' }
                elseif ($insideDsp) {
                    if ($name -cnotmatch '^--([A-Z][A-Z0-9_]*)$' -or
                        ($cells.Count -ne 2 -and ($cells.Count -ne 3 -or $cells[2] -cnotin @('', '-')))) {
                        throw [FormatException]::new("Malformed DSP primitive row at line $n.")
                    }
                    $kind = $Matches[1]
                    if ($dspTypes.ContainsKey($kind) -or $cells[1] -cnotmatch "^$number$") {
                        throw [FormatException]::new("Duplicate or invalid DSP primitive count at line $n.")
                    }
                    $dspTypes[$kind] = [ordered]@{used=[long]::Parse($cells[1].Replace(',',''), [cultureinfo]::InvariantCulture)
                        available=$null;line=$n;text=$s;source='pnr_report'}
                    continue
                } elseif ($name.Substring(2) -cin $script:RtlGowinDspPrimitives) {
                    throw [FormatException]::new("DSP primitive row outside the DSP section at line $n.")
                }
            }
            if (($name -cmatch '^BSRAM\b' -and $name -cne 'BSRAM') -or
                ($name -cmatch '^--(?:SP|SDP|DP|PROM|ROM)(?:X9)?B?$' -and -not $rows.Contains('BSRAM'))) {
                throw [FormatException]::new("Malformed or ungrouped BSRAM resource at line $n.")
            }
            if ($name -cnotin $resources) { continue }
            if ($rows.Contains($name) -or $cells.Count -ne 3) { throw [FormatException]::new("Duplicate or malformed $name resource at line $n.") }
            $row = [ordered]@{used=$null;available=$null;line=$n;text=$s}
            if ($name -ceq '--SSRAM(RAM16)') {
                if ($cells[1] -cnotmatch "^$number$" -or $cells[2] -cne '-') { throw [FormatException]::new("Invalid RAM16 usage at line $n.") }
                $row.used = [long]::Parse($cells[1].Replace(',',''),[cultureinfo]::InvariantCulture)
            } else {
                $units = if ($name -ceq 'DSP') { "$number(?:\.[0-9]+)?" } else { $number }
                if ($cells[1] -cnotmatch "^(?<used>$units)\s*/\s*(?<available>$number)$") { throw [FormatException]::new("Invalid $name routed usage at line $n.") }
                $used = $Matches.used.Replace(',','')
                $row.used = if ($name -ceq 'DSP') { [decimal]::Parse($used,[cultureinfo]::InvariantCulture) }
                    else { [long]::Parse($used,[cultureinfo]::InvariantCulture) }
                $row.available = [long]::Parse($Matches.available.Replace(',',''),[cultureinfo]::InvariantCulture)
                if ($row.used -gt $row.available -or $cells[2] -cnotmatch '^<?\s*\d+(?:\.\d+)?\s*%$') { throw [FormatException]::new("Invalid $name capacity or utilization at line $n.") }
            }
            $rows[$name] = $row
        }
    } finally { $reader.Dispose() }
    if ($meta['Report Title'] -cne 'PnR Report' -or -not $complete -or -not $columns -or -not $rows.Contains('Logic') -or -not $rows.Contains('Register')) {
        throw [FormatException]::new('Missing or incomplete Gowin PnR Resource Usage Summary.')
    }
    return @{identity=$meta;sectionLine=$start;blocks=$rows['BSRAM'];ram16=$rows['--SSRAM(RAM16)']
        logic=$rows['Logic'];dsp=$rows['DSP'];dspTypes=$dspTypes}
}

function Read-RtlGowinPlacements([string]$Path, $Identity, [string]$Resource) {
    if (-not [IO.File]::Exists($Path)) { throw [FormatException]::new('Missing Gowin Post-Place file (.posp).') }
    $meta = @{}
    $body = $false
    $instances = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $sites = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $n = 0
    foreach ($line in [IO.File]::ReadAllLines($Path)) {
        $n++
        $s = $line.Trim()
        if (-not $s) {
            if ($meta.Contains('Created Time')) { $body=$true }
            continue
        }
        if (-not $body -and $s.StartsWith('//')) {
            if ($s -cmatch '^//\s*(File Title|Tool Version|Part Number|Device|Device Version|Created Time):\s*(.+)$') {
                $field = $Matches[1]
                if ($meta.Contains($field)) { throw [FormatException]::new("Duplicate Post-Place metadata at line $n.") }
                $meta[$field] = $Matches[2]
            }
            continue
        }
        if ($body -and $s -cmatch '^(?<instance>\S+)\s+(?<site>PLACE_BSRAM_R\d+\[\d+\])$') {
            $kind = 'BSRAM'
        } elseif ($body -and $s -cmatch '^(?<instance>\S+)\s+(?<site>PLACE_DSP_R\d+\[\d+\](?:\[[A-Z0-9]+\])*)\s+//(?<location>R\d+C\d+(?:\[[A-Z0-9]+\])*)$') {
            $kind = 'DSP'
        } else {
            throw [FormatException]::new("Unrecognized Post-Place record at line $n.")
        }
        $instance = if ($kind -ceq 'DSP') { $Matches.instance.TrimStart('\') } else { $Matches.instance }
        $site = $Matches.site
        $location = if ($kind -ceq 'DSP') { $Matches.location } else { $site }
        if (-not $instances.Add($instance) -or -not $sites.Add("$kind/$location")) {
            throw [FormatException]::new("Duplicate placed instance or location at Post-Place line $n.")
        }
        if ($kind -ceq $Resource) {
            $record = [ordered]@{instance=$instance;site=$site;line=$n;text=$s}
            if ($kind -ceq 'DSP') { $record.location = $location }
            $record
        }
    }
    if (-not $body -or $meta['File Title'] -cne 'Post-Place file') { throw [FormatException]::new('Incomplete Gowin Post-Place file header.') }
    foreach ($key in 'Tool Version','Part Number','Device','Device Version') {
        if (-not $Identity[$key] -or $meta[$key] -cne $Identity[$key]) { throw [FormatException]::new("Gowin Post-Place and PnR reports disagree on '$key'.") }
    }
}

function Add-RtlGowinRamEvidence($Fit, $Limits, [string]$Part) {
    $evidence = [ordered]@{limits=$Limits;counts=[ordered]@{};violations=@();sectionLine=$null;ram16=$null;placements=@();placementSha256=$null}
    $Fit.ramBlocks = $evidence
    try {
        $report = Read-RtlGowinResourceUsage $Fit.reportPath
        if ($report.identity['Part Number'] -cne $Part) { throw [FormatException]::new('Gowin PnR part number differs from the configured device.') }
        $evidence.sectionLine = $report.sectionLine
        $evidence.ram16 = $report.ram16
        $evidence.placements = @(Read-RtlGowinPlacements $Fit.placementPath $report.identity 'BSRAM')
        $evidence.placementSha256 = (Get-FileHash -LiteralPath $Fit.placementPath -Algorithm SHA256).Hash
        $row = $report.blocks
        if ($row) { $row.source = 'pnr_report' }
        else { $row = [ordered]@{used=0;available=$null;line=$null;text=$null;source='post_place'} }
        if ($row.used -ne $evidence.placements.Count) {
            throw [FormatException]::new("Gowin PnR Resource Usage Summary and Post-Place disagree. Summary implies $($row.used) BSRAMs, Post-Place lists $($evidence.placements.Count).")
        }
        $evidence.counts.BSRAM = $row
    } catch [FormatException],[OverflowException],[IO.IOException],[UnauthorizedAccessException] {
        Set-RtlHardwareGateFailure $Fit 'error' 'unrecognized_ram_blocks' $_.Exception.Message
        return
    }
    Set-RtlResourceRangeResult $Fit $evidence 'Gowin place and route' 'PnR Resource Usage Summary' 'ram_block'
}
