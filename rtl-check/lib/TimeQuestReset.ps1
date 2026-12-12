function Read-RtlResetPathSettings($Paths, $Clocks) {
    $field='synthesis.timing.resetPaths'
    if ($Paths -isnot [array] -or !$Paths.Count) { throw "$field requires a nonempty array." }
    $ids=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $keys=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $limits=@('minRecoverySlackNs','minRemovalSlackNs')
    $bounds=@('maxRecoveryRelationshipNs','minRemovalRelationshipNs')
    $allowed=@('id','from','to','clock')+$limits+$bounds
    foreach ($path in $Paths) {
        if ($path -isnot [Collections.IDictionary] -or $path.Keys.Where({$_ -cnotin $allowed}).Count -or
            $path['id'] -isnot [string] -or $path.id -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z' -or !$ids.Add($path.id)) {
            throw "$field needs distinct IDs and supported fields."
        }
        foreach ($name in 'from','to','clock') {
            $value=$path[$name]
            if ($value -isnot [string] -or [string]::IsNullOrWhiteSpace($value) -or $value.Trim() -cne $value -or
                $value -match '[\x00-\x1f;*?]' -or $value.StartsWith('-')) {
                throw "$field '$($path.id)' requires an exact $name name."
            }
        }
        if (!$Clocks.Contains($path.clock)) { throw "$field '$($path.id)' needs a declared clock." }
        if ($path.from -ceq $path.to -or !$keys.Add((@($path.from,$path.to,$path.clock) -join [char]9))) {
            throw "$field '$($path.id)' must identify a distinct register pair and clock."
        }
        $setting=[ordered]@{id=$path.id;from=$path.from;to=$path.to;clock=$path.clock
            minRecoverySlackNs=0.0;minRemovalSlackNs=0.0;maxRecoveryRelationshipNs=$Clocks[$path.clock];minRemovalRelationshipNs=0.0}
        foreach ($key in $limits) {
            if ($path.Contains($key)) { $setting[$key]=Read-RtlSlackMinimum $path[$key] "$field '$($path.id)'.$key" }
        }
        foreach ($key in $bounds) {
            if (!$path.Contains($key)) { continue }
            $n=$path[$key]
            if (($n -isnot [int] -and $n -isnot [long] -and $n -isnot [double]) -or ![double]::IsFinite($n)) {
                throw "$field '$($path.id)'.$key requires a finite edge relationship in ns."
            }
            $setting[$key]=[double]$n
        }
        $setting
    }
}

# TimeQuest emits a path summary even for an excluded path. Bind each report
# to its own command, corner and detailed path before using any numeric value.
function Read-RtlResetPathReport([string]$Path, $Pair, [string]$Corner, [string]$Check, [bool]$Excluded) {
    $file=[IO.Path]::GetFileName($Path)
    $body=[IO.File]::ReadAllText($Path).Replace([string][char]13,'').Trim()
    if ($body -cmatch '\A-+\n; Report Timing ;\n-+\nNothing to report\.\z') { return }
    $which=if($Excluded){' false'}else{''}
    $flag=if($Excluded){' -false_path'}else{''}
    $src=ConvertTo-RtlResetQueryName $Pair.from
    $dst=ConvertTo-RtlResetQueryName $Pair.to
    $clock=ConvertTo-RtlResetQueryName $Pair.clock
    $command="report_timing -$Check$flag -file $file -from [get_registers -no_duplicates $src] -to [get_registers -no_duplicates $dst] -from_clock [get_clocks $clock] -to_clock [get_clocks $clock] -nworst 2 -npaths 2 -detail full_path"
    $header=[regex]::Match($body,"(?m)^Report Timing: Found ([12]) $Check$which paths \(([0-2]) violated\)\.\s+Worst case slack is (-?\d+\.\d+)\s*$")
    $model=[regex]::Match($body,'(?m)^Delay Model:\n[ \t]+(.+?) *$')
    $cmd=[regex]::Match($body,'(?m)^Tcl Command:\n[ \t]+(.+)$')
    if (!$header.Success -or $model.Groups[1].Value -cne $Corner -or
        $cmd.Groups[1].Value.TrimEnd() -cne $command -or
        ([regex]::Matches($body,'(?m)^Report Timing:')).Count -ne 1 -or
        ([regex]::Matches($body,'(?m)^Delay Model:')).Count -ne 1 -or
        ([regex]::Matches($body,'(?m)^Tcl Command:')).Count -ne 1) { throw "Inconsistent timing command, summary or corner in $file." }
    $rows=[regex]::Matches($body,'(?m)^; *(-?\d+\.\d+) *; *([^;\n]+?) *; *([^;\n]+?) *; *([^;\n]+?) *; *([^;\n]+?) *; *(-?\d+\.\d+) *; *-?\d+\.\d+ *; *-?\d+\.\d+ *; *$')
    $details=[regex]::Matches($body,'(?ms)^Path #(\d+): (\w+) slack is (-?\d+\.\d+) *(\(VIOLATED\))? *\n=+\n(.+?)(?=^\+-+\+\n; Statistics|^Path #|\z)')
    $arrival=[regex]::Matches($body,'(?ms)^; Data Arrival Path +;(.+?)^; Data Required Path +;(.+?)(?=^Path #|^-+\n; Extra Fitter Information ;)')
    $relations=[regex]::Matches($body,'(?m)^; (Recovery|Removal) Relationship(?: \(from (Max|Min) Delay\))? +; *(-?\d+\.\d+) *;')
    if ($rows.Count -ne [int]$header.Groups[1].Value -or $details.Count -ne $rows.Count -or $relations.Count -ne $rows.Count -or
        $arrival.Count -ne $rows.Count -or
        $rows[0].Groups[1].Value -cne $header.Groups[3].Value -or
        ![regex]::IsMatch($body,'(?m)^; Slack +; From Node +; To Node +; Launch Clock +; Latch Clock +; Relationship +;')) {
        throw "Missing or inconsistent native path rows in $file."
    }
    $negative=0
    for($i=0;$i -lt $rows.Count;$i++){
        $g=$rows[$i].Groups
        $d=$details[$i].Groups
        $negative += [int]$d[4].Success
        if ($g[2].Value -cne $Pair.from -or $g[3].Value -cne $Pair.to -or $g[4].Value -cne $Pair.clock -or
            $g[5].Value -cne $Pair.clock -or [int]$d[1].Value -ne $i+1 -or $d[2].Value -ine $Check -or $d[3].Value -cne $g[1].Value) {
            throw "Different endpoint, clock or slack in $file."
        }
        $relation=$relations[$i].Groups
        $override=if ($Check -ceq 'recovery') {'Max'} else {'Min'}
        if ($relation[1].Value -ine $Check -or ($relation[2].Success -and $relation[2].Value -cne $override) -or
            $relation[3].Value -cne $g[6].Value) { throw "Invalid edge relationship in $file." }
        $detailSlack=$g[1].Value + $(if ($d[4].Success){' (VIOLATED)'})
        $values=[ordered]@{'From Node'=$Pair.from;'To Node'=$Pair.to;'Launch Clock'=$Pair.clock;'Latch Clock'=$Pair.clock;'Slack'=$detailSlack}
        foreach ($label in $values.Keys) {
            $observed=[regex]::Matches($d[5].Value,"(?m)^; $label +; *([^;\n]+?) *; *$")
            $allowed=@($values[$label])
            if ($label -cin 'Launch Clock','Latch Clock') { $allowed+="$($Pair.clock) (INVERTED)" }
            if ($observed.Count -ne 1 -or $observed[0].Groups[1].Value -cnotin $allowed) { throw "Invalid $label in $file." }
        }
        $times=[regex]::Matches($d[5].Value,'(?m)^; Data (Arrival|Required) Time +; *(-?\d+\.\d+) *; *$')
        if ($times.Count -ne 2 -or $times[0].Groups[1].Value -cne 'Arrival' -or $times[1].Groups[1].Value -cne 'Required') {
            throw "Missing arrival or required time in $file."
        }
        $slack=[decimal]$times[1].Groups[2].Value - [decimal]$times[0].Groups[2].Value
        if ($Check -ceq 'removal') { $slack=-$slack }
        if ([math]::Abs($slack - [decimal]$g[1].Value) -gt 0.001d) {throw "Inconsistent slack arithmetic in $file."}
        $trace=$arrival[$i].Groups
        # TimeQuest retains entity:instance on cells but may use instance alone on pins.
        $sourceCell=[regex]::Escape($Pair.from)
        $targetCell=[regex]::Escape($Pair.to)
        $launch=Get-RtlResetPinPattern $Pair.from
        $capture=Get-RtlResetPinPattern $Pair.to
        $pins=[regex]::Matches($trace[1].Value,"(?m); ($capture\|(?:clrn|prn|aload)) +; *$")
        if ($trace[1].Value -cnotmatch "(?m); $sourceCell +; *$" -or
            $trace[1].Value -cnotmatch "(?m); $targetCell +; *$" -or
            $trace[2].Value -cnotmatch "(?m); $targetCell +; *$" -or
            $trace[1].Value -cnotmatch "(?m); $launch\|q +; *$" -or
            $pins.Count -ne 1 -or
            $trace[2].Value -cnotmatch "(?m); $capture\|clk +; *$") {
            throw "Missing physical launch or capture pins in $file."
        }
        [ordered]@{slack=$g[1].Value;relationship=$g[6].Value;capturePin=$pins[0].Groups[1].Value}
    }
    if ($negative -ne [int]$header.Groups[2].Value) {throw "Inconsistent violation count in $file."}
}

function Get-RtlResetPinPattern([string]$Name) {
    $full=[regex]::Escape($Name)
    $short=[regex]::Escape(($Name -creplace '(^|\|)[^|:]+:(?=[^|]+\|)','$1'))
    if ($short -ceq $full) {return $full}
    return "(?:$full|$short)"
}

function ConvertTo-RtlResetQueryName([string]$Name) {
    if ($Name -match '[\s$\[\]{}\\"]') {return '{{'+$Name+'}}'}
    return '{'+$Name+'}'
}

function Get-RtlResetCheck($Pair, [string]$Corner, [string]$Check, $Fields, $Registers,
                           [string]$Prefix, [string]$Work, [string]$Published) {
    $kind=$Fields[4]
    $missing=@($Pair.from,$Pair.to | Where-Object { !$Registers.Contains($_) })
    $recovery=$Check -ceq 'recovery'
    $row=[ordered]@{id=$Pair.id;from=$Pair.from;to=$Pair.to;clock=$Pair.clock;corner=$Corner;check=$Check
        kind=$kind;reason=$kind;missingEndpoints=$missing;capturePin=$null;slackNs=$null;relationshipNs=$null
        requiredSlackNs=if($recovery){$Pair.minRecoverySlackNs}else{$Pair.minRemovalSlackNs}
        relationshipLimitNs=if($recovery){$Pair.maxRecoveryRelationshipNs}else{$Pair.minRemovalRelationshipNs}
        reportPath=$null;timedReportPath=$null;excludedReportPath=$null;timedSha256=$null;excludedSha256=$null}
    if ($missing.Count) {
        if ($kind -cne 'missing_endpoint' -or ($Fields[7..11] -join ',') -cne '-,-,-,-,-') {
            throw "Register inventory disagrees with $Prefix."
        }
        return $row
    }
    $file="$Prefix-$Check"
    $normal="$file-timed.rpt"
    $excluded="$file-false_path.rpt"
    $timedFile=Join-Path $Work $normal
    $cutFile=Join-Path $Work $excluded
    $timed=@(Read-RtlResetPathReport $timedFile $Pair $Corner $Check $false)
    $cut=@(Read-RtlResetPathReport $cutFile $Pair $Corner $Check $true)
    $row.timedReportPath=Join-Path $Published $normal
    $row.excludedReportPath=Join-Path $Published $excluded
    $row.timedSha256=(Get-FileHash -LiteralPath $timedFile).Hash
    $row.excludedSha256=(Get-FileHash -LiteralPath $cutFile).Hash
    $row.reportPath=$row.timedReportPath
    if ($timed.Count+$cut.Count -gt 1) { throw "Ambiguous $Check paths in $file." }
    if (!$timed.Count -and !$cut.Count) {
        if ($kind -cne 'untimed' -or ($Fields[7..10] -join ',') -cne '-,-,-,-' -or $Fields[11] -cne $normal) {
            throw "No native $Check path in $file."
        }
        return $row
    }
    $reference=if ($cut.Count) {$cut[0]}else{$timed[0]}
    $expected=if ($cut.Count) {'false_path'}else{'timed'}
    if ($kind -cne $expected -or $Fields[7] -cne $Pair.clock -or $Fields[8] -cne $Pair.clock -or
        $Fields[9] -cne $reference.slack -or $Fields[10] -cne $reference.relationship -or $Fields[11] -cne "$file-$expected.rpt") {
        throw "TimeQuest collection disagrees with the native $Check report for $Prefix."
    }
    # TimeQuest reports numeric slack even on paths excluded by an SDC
    # exception. Absence of a timed path is never a usable slack measurement.
    $row.capturePin=$reference.capturePin
    if ($cut.Count) { $row.reportPath=$row.excludedReportPath; return $row }
    $row.slackNs=[double]$reference.slack
    $row.relationshipNs=[double]$reference.relationship
    $row.reason=if ($row.slackNs -lt $row.requiredSlackNs) { $Check+'_violation' }
        elseif (($recovery -and $row.relationshipNs -gt $row.relationshipLimitNs+0.0005) -or
            (!$recovery -and $row.relationshipNs -lt $row.relationshipLimitNs-0.0005)) { 'relaxed_relationship' }
        else { 'covered' }
    return $row
}

function Read-RtlResetPathEvidence($Pairs, [string[]]$Corners, [string]$Log, [string]$Work, [string]$Published, [string]$Name) {
    $tab=[char]9
    $markers=@([IO.File]::ReadLines($Log) | Where-Object { $_.StartsWith('RTL_CHECK_RESET',[StringComparison]::Ordinal) })
    $header='cornerId','corner','pathId','check','kind','from','to','launchClock','latchClock','slackNs','relationshipNs','report' -join $tab
    $rows=[IO.File]::ReadAllLines((Join-Path $Work "$Name.reset-results.tsv"))
    $inventory=[IO.File]::ReadAllLines((Join-Path $Work "$Name.reset-registers.tsv"))
    $request=[IO.File]::ReadAllLines((Join-Path $Work "$Name.reset.tsv"))
    $expected=$Corners.Count*$Pairs.Count*2
    $done=@('RTL_CHECK_RESET_DONE',$Corners.Count,$Pairs.Count,$expected) -join $tab
    if (!$Corners.Count -or $request.Count -ne $Pairs.Count -or $rows.Count -ne 1+$expected -or $rows[0] -cne $header -or
        $markers.Count -ne $Corners.Count+2 -or $markers[-1] -cne $done -or !$inventory.Count -or
        $inventory[0] -cne ('index'+$tab+'register') -or $markers[0] -cne ('RTL_CHECK_RESET_REGISTERS'+$tab+($inventory.Count-1))) {
        throw 'Inconsistent reset coverage, collection markers or report headers.'
    }
    $known=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for($i=0;$i -lt $Pairs.Count;$i++){
        $p=$Pairs[$i]
        if ($request[$i] -cne (@($p.from,$p.to,$p.clock) -join $tab)) {throw "Path declaration changed at index $i."}
        $null=$known.Add($p.from)
        $null=$known.Add($p.to)
    }
    $found=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    for($i=1;$i -lt $inventory.Count;$i++){
        $entry=$inventory[$i].Split($tab)
        if ($entry.Count -ne 2 -or $entry[0] -cne [string]($i-1) -or !$known.Contains($entry[1]) -or !$found.Add($entry[1])) {
            throw "Invalid register inventory row $i."
        }
    }
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $index=0
    for ($i=0;$i -lt $Corners.Count;$i++){
        $marker=$markers[$i+1].Split($tab)
        if ($marker.Count -ne 3 -or $marker[0] -cne 'RTL_CHECK_RESET' -or $marker[1] -cne [string]$i -or
            $marker[2] -cnotin $Corners -or !$seen.Add($marker[2])) {throw "Invalid operating condition $i."}
        $corner=$marker[2]
        for ($j=0;$j -lt $Pairs.Count;$j++){
            $path=$Pairs[$j]
            foreach ($check in 'recovery','removal'){
                $index++
                $fields=$rows[$index].Split($tab)
                if ($fields.Count -ne 12 -or $fields[0] -cne [string]$i -or $fields[1] -cne $corner -or $fields[2] -cne [string]$j -or
                    $fields[3] -cne $check -or $fields[5] -cne $path.from -or $fields[6] -cne $path.to) {
                    throw "Invalid reset report row $index."
                }
                Get-RtlResetCheck $path $corner $check $fields $found "$Name.reset-$i-$j" $Work $Published
            }
        }
    }
}

function Add-RtlResetPathEvidence($Timing, $Settings, [string]$Qsf, [string]$Directory, [int]$Timeout, [int[]]$FailOnWarnings) {
    $work=[IO.Path]::GetDirectoryName($Qsf)
    $name=[IO.Path]::GetFileNameWithoutExtension($Qsf)
    $script="$name.reset.tcl"
    $published=Join-Path $Directory 'work'
    $pairs=$Settings.resetPaths
    $corners=@($Timing.checks | ForEach-Object { $_.corner } | Sort-Object -CaseSensitive -Unique)
    $lines=@(foreach ($pair in $pairs) { @($pair.from,$pair.to,$pair.clock) -join [char]9 })
    [IO.File]::Copy((Join-Path $PSScriptRoot 'timequest-reset.tcl'),(Join-Path $work $script))
    [IO.File]::WriteAllLines((Join-Path $work "$name.reset.tsv"),[string[]]$lines)
    $process=Invoke-RtlProcess $Settings.analyzer @('-t',$script,$name) $work (Join-Path $Directory 'quartus_reset') $Timeout
    $native=Get-RtlQuartusResult $process 'reset analysis' '\bTimeQuest Timing Analyzer was successful\.' $Timeout $FailOnWarnings
    $audit=[ordered]@{status='error';reason='native_error';process=$process;diagnostic=$native.diagnostic
        expected=$pairs.Count*$corners.Count*2;timed=0;checks=@();worstRecoverySlackNs=$null;worstRemovalSlackNs=$null
        reportPath=$null;registersPath=$null;reportSha256=$null;registersSha256=$null}
    $Timing.resetPaths=$audit
    if ($native.status -ceq 'passed') {
        try {
            $checks=@(Read-RtlResetPathEvidence $pairs $corners $process.stdout $work $published $name)
            if ($checks.Count -ne $audit.expected) {throw 'Incomplete reset-path evidence.'}
            $audit.reportPath=Join-Path $published "$name.reset-results.tsv"
            $audit.registersPath=Join-Path $published "$name.reset-registers.tsv"
            $audit.reportSha256=(Get-FileHash -LiteralPath (Join-Path $work "$name.reset-results.tsv")).Hash
            $audit.registersSha256=(Get-FileHash -LiteralPath (Join-Path $work "$name.reset-registers.tsv")).Hash
            $timed=@($checks|Where-Object kind -ceq 'timed')
            $audit.checks=$checks
            $audit.timed=$timed.Count
            foreach($mode in 'Recovery','Removal'){
                $measured=@($timed|Where-Object check -eq $mode)
                if ($measured.Count) { $audit["worst$($mode)SlackNs"]=($measured.slackNs|Measure-Object -Minimum).Minimum }
            }
            $first=$checks|Where-Object reason -cne 'covered'|Select-Object -First 1
            if (!$first) { $audit.status='passed';$audit.reason='covered' }
            else {
                $audit.status='failed'
                $audit.reason=$first.reason
                $detail=switch ($first.reason) {
                    'missing_endpoint' { "Missing physical registers: $($first.missingEndpoints -join ', ')." }
                    'untimed' { 'Both registers exist but neither a timed nor an excluded path was found for this clock.' }
                    'false_path' { 'The requested path was excluded by a timing exception.' }
                    'relaxed_relationship' { "Clock relationship $($first.relationshipNs) ns violates the $($first.relationshipLimitNs) ns bound." }
                    default { "Slack $($first.slackNs) ns, required $($first.requiredSlackNs) ns." }
                }
                $audit.diagnostic="TimeQuest reset '$($first.id)' $($first.check) on $($first.clock) at $($first.corner), $($first.from) to $($first.to). $detail Timed $($audit.timed) of $($audit.expected) checks."
            }
        } catch {
            $audit.status='error'
            $audit.reason='unrecognized_report'
            $audit.diagnostic=$_.Exception.Message
        }
    }
    if ($audit.status -ceq 'passed') { return }
    if ($Timing.status -ceq 'passed' -or $audit.status -ceq 'error') {
        $reason='reset_path_'+$audit.reason
        Set-RtlHardwareGateFailure $Timing $audit.status $reason $audit.diagnostic
    } else {
        $Timing.diagnostic += [Environment]::NewLine+$audit.diagnostic
    }
}
