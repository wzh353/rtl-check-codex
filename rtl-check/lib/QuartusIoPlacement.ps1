# Quartus reports the same limitation through two different files. Only attach
# counts that can be traced to both the current Fitter messages and stdout.
function Read-RtlPlacementMessages([string]$Path,[switch]$Report) {
    $number=0
    $inside=!$Report
    $found=$false
    foreach ($line in [IO.File]::ReadLines($Path)) {
        $number++
        if ($Report -and $line -cmatch '^;\s*([^;]+?)\s*;$') {
            $inside=$Matches[1] -ceq 'Fitter Messages'
            if ($inside -and $found) {throw 'Repeated Fitter Messages section.'}
            if ($inside) {$found=$true}
        }
        if ($inside -and $line -cmatch '^\s*(?:Critical Warning|Info|Error) \((169085|16928[126]|17620[58]|17621[01235])\): (.+?)\s*$') {
            [ordered]@{line=$number;code=[int]$Matches[1];message=$Matches[2];text=$line.Trim()}
        }
    }
    if ($Report -and !$found) {throw 'Missing Fitter Messages section.'}
}

function Read-RtlPlacementSummary($Fit,$Synthesis,[string]$Revision) {
    $panel=(Read-RtlQuartusFitterPanels $Fit.reportPath @('Fitter Summary'))['Fitter Summary']
    if (!$panel) {throw 'Missing Fitter Summary.'}
    $values=@{}
    $numbers=@{}
    foreach ($row in $panel.rows) {
        if ($row.cells.Count -ne 2) {continue}
        $key=$row.cells[0]
        if ($key -cnotin 'Fitter Status','Revision Name','Top-level Entity Name','Device','Total pins') {continue}
        if ($values.ContainsKey($key)) {throw 'Repeated Fitter Summary field.'}
        $values[$key]=$row.cells[1]
        $numbers[$key]=$row.line
    }
    $ended=if ($Fit.process.exitCode -eq 0) {'Successful'} else {'Failed'}
    if (!$Revision -or $values['Revision Name'] -cne $Revision -or $values['Top-level Entity Name'] -cne $Synthesis.top -or
        $values.Device -ine $Synthesis.device -or $values['Fitter Status'] -cnotlike "$ended -*" -or
        $values['Total pins'] -cnotmatch '^([\d,]+)\s*/\s*([\d,]+)\s*\(\s*\d+\s*%\s*\)$') {
        throw 'Fitter summary does not match the run, or pin utilization is missing.'
    }
    $used=[int]$Matches[1].Replace(',','')
    $capacity=[int]$Matches[2].Replace(',','')
    if ($used -lt 0 -or $capacity -le 0 -or ($ended -ceq 'Successful' -and $used -gt $capacity)) {
        throw 'Invalid package counts.'
    }
    $other=@{}
    foreach ($line in [IO.File]::ReadLines($Fit.summaryPath)) {
        if ($line -cmatch '^(Fitter Status|Revision Name|Top-level Entity Name|Device|Total pins)\s*:\s*(.+?)\s*$') {
            $other.Add($Matches[1],$Matches[2])
        }
    }
    foreach ($key in $values.Keys) {
        if ($other[$key] -cne $values[$key]) {throw 'Fitter Summary differs from the native summary file.'}
    }
    [ordered]@{status=if ($ended -ceq 'Successful'){'placed'}else{'limited'}
        revision=$Revision;device=$values.Device;top=$Synthesis.top;totalPins=$used;packagePins=$capacity
        pinsLine=$numbers['Total pins'];noExactLocation=$null;groups=@();bankWindows=@();limits=@();unplacedPins=@();bankTrials=@()}
}

function Read-RtlQuartusIoPlacement($Fit,$Synthesis) {
    $stdout=$Fit.process.stdout
    $rev=$Fit.process.arguments[0]
    if ($Fit.process.timedOut -or !$rev -or [IO.Path]::GetFileName($Fit.reportPath) -cne "$rev.fit.rpt" -or
        [IO.Path]::GetFileName($Fit.summaryPath) -cne "$rev.fit.summary") {throw 'Missing run identity.'}
    $cmd='^Info: Command: quartus_fit '+[regex]::Escape($rev)+'(?:\s|$)'
    $commands=@(Select-String -LiteralPath $stdout -Pattern '^Info: Command: quartus_fit ' -CaseSensitive)
    if ($commands.Count -ne 1 -or $commands[0].Line -cnotmatch $cmd) {throw 'Fitter command does not match revision.'}
    $a=Read-RtlPlacementSummary $Fit $Synthesis $rev
    $log=@(Read-RtlPlacementMessages $stdout)
    $report=@(Read-RtlPlacementMessages $Fit.reportPath -Report)
    if ($log.Count -ne $report.Count) {throw 'Different I/O message counts.'}
    $groups=[Collections.Generic.List[object]]::new()
    $limits=[Collections.Generic.List[object]]::new()
    $windows=[Collections.Generic.List[object]]::new()
    $trial=[Collections.Generic.List[object]]::new()
    $pins=[Collections.Generic.List[object]]::new()
    $targets=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $window=$null
    $port=$null
    for ($i=0;$i -lt $report.Count;$i++) {
        $entry=$report[$i]
        if ($entry.text -cne $log[$i].text -or $log[$i].line -le $commands[0].LineNumber) {
            throw 'The I/O report and the current Fitter output disagree.'
        }
        $msg=$entry.message
        $ref=[ordered]@{code=$entry.code;reportLine=$entry.line;stdoutLine=$log[$i].line}
        if ($entry.code -ne 176213) {$window=$null}
        if ($entry.code -ne 169286) {$port=$null}
        switch ($entry.code) {
            169085 {
                if ($a.noExactLocation -or $msg -cnotmatch '^No exact pin location assignment\(s\) for (\d+) pins? of (\d+) total pins?$' -or
                    [int]$Matches[2] -ne $a.totalPins -or [int]$Matches[1] -gt $a.totalPins) {throw 'Invalid location warning.'}
                $a.noExactLocation=$ref+@{count=[int]$Matches[1]}
            }
            176211 {
                if ($msg -cnotmatch '^Number of I/O pins in group: (\d+) \(([^,]+), ([^,]+), (\d+) input, (\d+) output, (\d+) bidirectional\)$') {
                    throw 'Unrecognized I/O group.'
                }
                $group=$ref+@{count=[int]$Matches[1];vref=$Matches[2];vccio=$Matches[3];inputs=[int]$Matches[4]
                    outputs=[int]$Matches[5];bidirectional=[int]$Matches[6];standards=$null}
                if ($group.count -ne $group.inputs+$group.outputs+$group.bidirectional -or $group.count -gt $a.totalPins) {throw 'Invalid I/O group count.'}
                $groups.Add($group)
            }
            176212 {
                if (!$i -or $report[$i-1].code -ne 176211 -or $msg -cnotmatch '^I/O standards used: (.+)\.$') {throw 'Unpaired I/O standards.'}
                $groups[$groups.Count-1].standards=$ref+@{description=$Matches[1]}
            }
            176215 {
                if ($msg -cnotmatch '^I/O bank details (before|after) I/O pin placement$' -or
                    ($windows.Count -and $Matches[1] -cin $windows.phase)) {
                    throw 'Ambiguous I/O bank snapshot.'
                }
                $window=$ref+@{phase=$Matches[1];banks=[Collections.Generic.List[object]]::new();reportedFree=0}
                $windows.Add($window)
            }
            176213 {
                if (!$window -or $msg -cnotmatch '^I/O bank number ([A-Za-z0-9]+) (.+)\. (\d+) total pin\(s\) used --\s+(\d+) pins? available$' -or
                    ($window.banks.Count -and $Matches[1] -cin $window.banks.bank)) {throw 'Missing or repeated bank in snapshot.'}
                $bank=$ref+@{bank=$Matches[1];description=$Matches[2];used=[int]$Matches[3];free=[int]$Matches[4]}
                $window.banks.Add($bank)
                $window.reportedFree+=$bank.free
            }
            {$_ -in 169281,169282} {
                $direction=if ($entry.code -eq 169281){'input'}else{'output'}
                if ($msg -cnotmatch "^There are (\d+) IO $direction pads in the design, but only (\d+) IO $direction pad locations available on the device\.$") {
                    throw 'Unrecognized I/O direction limit.'
                }
                $limits.Add($ref+@{kind=$direction;requested=[int]$Matches[1];available=[int]$Matches[2];standard=$null})
            }
            176205 {
                if ($msg -cnotmatch "^Can't place (\d+) pins with (.+?) I/O standard because Fitter has only (\d+) such free pins available for general purpose I/O placement$") {
                    throw 'Unrecognized I/O standard limit.'
                }
                $limits.Add($ref+@{kind='standard';requested=[int]$Matches[1];standard=$Matches[2];available=[int]$Matches[3]})
            }
            176208 {
                if ($msg -cnotmatch "^Design has (\d+) pins, but Fitter can't place (\d+) pins?$" -or [int]$Matches[1] -ne $a.totalPins) {
                    throw 'Unrecognized unplaced pin count.'
                }
                $limits.Add($ref+@{kind='unplaced';requested=$a.totalPins;available=$null;shortfall=[int]$Matches[2];standard=$null})
            }
            176210 {
                if ($msg -cnotmatch "^Can't place pin (.+?) with I/O standard (.+?), Termination setting " -or !$targets.Add($Matches[1])) {
                    throw 'Unknown or repeated unplaced pin.'
                }
                $port=$Matches[1]
                $pins.Add($ref+@{port=$port;standard=$Matches[2]})
            }
            169286 {
                if (!$port -or $msg -cnotmatch '^Too many output or bidirectional pins \((\d+)\) are assigned in I/O bank ([A-Za-z0-9]+)\. The I/O bank has only (\d+) pin location\(s\) supporting output operation\.(?: File: .+)?$' -or
                    [int]$Matches[1] -le [int]$Matches[3]) {throw 'Invalid output bank trial.'}
                $trial.Add($ref+@{port=$port;bank=$Matches[2];attempted=[int]$Matches[1];available=[int]$Matches[3]})
            }
        }
    }
    foreach ($w in $windows) {
        if (!$w.banks.Count -or $w.reportedFree -gt $a.packagePins) {throw 'Invalid bank snapshot.'}
        $w.banks=$w.banks.ToArray()
    }
    if ($windows.Count -eq 2 -and ($windows[0].phase -cne 'before' -or
        ($windows[0].banks.bank -join ',') -cne ($windows[1].banks.bank -join ','))) {throw 'The bank snapshots do not cover the same banks.'}
    foreach ($limit in $limits) {
        if ($null -ne $limit.available) {$limit.shortfall=$limit.requested-$limit.available}
        if ($limit.shortfall -lt 1 -or $limit.requested -gt $a.totalPins -or $limit.shortfall -gt $limit.requested -or
            ($limit.kind -eq 'unplaced' -and $pins.Count -ne $limit.shortfall)) {throw 'Inconsistent pin demand.'}
    }
    if ($a.status -eq 'limited') {
        if (!$limits.Count -or $Fit.firstError.code -ne $limits[0].code -or $Fit.firstError.text -cne
            ($report | Where-Object line -eq $limits[0].reportLine | Select-Object -First 1).text) {throw 'First failure is not a confirmed pin limit.'}
    } elseif ($limits.Count -or $pins.Count) {throw 'Unexpected pin limits in a successful fit.'}
    $a.groups=$groups.ToArray()
    $a.bankWindows=$windows.ToArray()
    $a.limits=$limits.ToArray()
    $a.unplacedPins=$pins.ToArray()
    $a.bankTrials=$trial.ToArray()
    foreach ($pair in @(@('report',$Fit.reportPath),@('summary',$Fit.summaryPath),@('stdout',$stdout))) {
        $a[$pair[0]+'Path']=$pair[1]
        $a[$pair[0]+'Sha256']=(Get-FileHash -LiteralPath $pair[1] -ErrorAction Stop).Hash
    }
    return $a
}

function Add-RtlQuartusIoPlacement($Fit,$Synthesis) {
    if ($Fit.process.timedOut -or $Fit.status -eq 'error' -or ($Fit.process.exitCode -ne 0 -and
        (!$Fit.firstError -or $Fit.firstError.code -notin 169281,169282,176205,176208))) {return}
    try {
        $a=Read-RtlQuartusIoPlacement $Fit $Synthesis
    } catch {
        # Supplemental parsing must not replace native failures or invent a pass.
        $Fit.ioPlacement=[ordered]@{status='unavailable';diagnostic=$_.Exception.Message}
        return
    }
    $Fit.ioPlacement=$a
    if ($a.status -eq 'limited' -and $Fit.status -eq 'failed') {
        $Fit.reason='io_placement_capacity'
        $parts=@(foreach ($l in $a.limits) {
            if ($l.kind -eq 'unplaced') {"$($l.shortfall) unplaced pins, $($a.bankTrials.Count) bank trials"}
            else {"$($l.kind) $($l.standard) requires $($l.requested), available $($l.available), shortfall $($l.shortfall)"}
        })
        $Fit.diagnostic+="`nI/O placement on $($a.device) ($($a.totalPins)/$($a.packagePins) total pins). "+($parts -join '. ')+'.'
    }
}
