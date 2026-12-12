function ConvertTo-RtlModelSimTclString([string]$Value) {
    '"' + $Value.Replace('\','\\').Replace('"','\"').Replace('$','\$').Replace('[','\[').Replace("`r",'\r').Replace("`n",'\n') + '"'
}

function Get-RtlModelSimEventStatement([string]$Path) {
    $leaf = $Path.Substring($Path.LastIndexOf('.') + 1)
    $operand = '(?:{0}|(?:\$root\.)?{1})' -f [regex]::Escape($leaf), [regex]::Escape($Path)
    return "\A\s*->\s*$operand\s*;\s*(?://.*)?\z"
}

function Read-RtlModelSimDriveSource($Site, $Settings, $Locations, [string]$Work, [string]$Key, [int]$Code) {
    $file = $Settings.locations[$Key].file
    $location = $Locations[$Key]
    $line = [int]($location.Substring($file.Length + 1))
    $text = [IO.File]::ReadAllLines((Join-Path $Work $file))
    $name = '[A-Za-z_][A-Za-z0-9_$]*'
    $value = '(?:{0}|\d[\d_]*|(?:\d[\d_]*)?''(?:[sS]?[bBoOdDhH][0-9A-Fa-fXxZz?_]+|[01XxZz])|"(?:[^"\\]|\\.)*")' -f $name
    # The explicit root path identifies the written pin even for an unchanged write.
    $assignment = '\A\s*\$root\.(?<signal>{0}(?:\.{0})+)\s*=\s*{1}\s*;\s*(?://.*)?\z' -f $name,$value
    if ($text[$line-1] -cnotmatch $assignment) {
        throw ('ModelSim drive event at {0} requires a whole-signal blocking assignment with an explicit $root path and a simple value.' -f $location)
    }
    $signal = $Matches.signal
    if ($signal -cnotin $Site.signals) { throw "ModelSim drive assignment at $location must write a selected input. It writes '$signal'." }
    $trigger = $line + 1
    $empty = '\A\s*(?://.*)?\z'
    while ($trigger -le $text.Length -and $text[$trigger-1] -cmatch $empty) { $trigger++ }
    if ($trigger -gt $text.Length -or $text[$trigger-1] -cnotmatch (Get-RtlModelSimEventStatement $Site.trigger)) {
        throw "ModelSim event '$($Site.trigger)' must follow directly after the selected input write at $location."
    }
    $after = $trigger + 1
    while ($after -le $text.Length -and $text[$after-1] -cmatch $empty) { $after++ }
    if ($after -gt $text.Length) { throw "ModelSim drive event '$($Site.trigger)' requires a following executable testbench line." }
    return [ordered]@{id=$Key.Substring($Key.IndexOf('/') + 1); code=$Code; file=$file; assignedSignal=$signal
        assignmentLocation=$location; triggerLocation=('{0}:{1}' -f $file,$trigger); completionLocation=('{0}:{1}' -f $file,$after)
        writeLine=$line; triggerLine=$trigger; completionLine=$after}
}

function Get-RtlModelSimProcessEndLine([string[]]$Text, [int]$Line, [string]$Location) {
    if ($Line -ge $Text.Length) { throw "The original ModelSim process at $Location has no body." }
    $body = $Text[$Line..($Text.Length-1)] -join "`n"
    $tokens = '(?s)//[^\n]*|/\*.*?\*/|"(?:[^"\\]|\\.)*"|\\\S+|(?<keyword>(?<![\w$])(?:begin|end|always(?:_\w+)?|initial|final|endmodule)(?![\w$])|\x60)'
    $depth = 1
    foreach ($token in [regex]::Matches($body,$tokens)) {
        switch -CaseSensitive ($token.Groups['keyword'].Value) {
            'begin' { $depth++ }
            'end' {
                $depth--
                if (!$depth) { return $Line + $body.Substring(0,$token.Index).Split("`n").Length }
            }
            '' {}
            default { throw "Cannot establish the original ModelSim process bounds at $Location across '$($token.Value)'." }
        }
    }
    throw "The original ModelSim process at $Location has no matching end."
}

function New-RtlModelSimCaptureCommands($Site, $Assertion, [string]$Id, $Settings, $Locations, [string]$Work) {
    $file = $Settings.locations[$Id].file
    $location = $Locations[$Id]
    $line = [int]($location.Substring($file.Length + 1))
    $text = [IO.File]::ReadAllLines((Join-Path $Work $file))
    $address = '/' + $Site.clock.signal.Replace('.','/')
    $slash = $address.LastIndexOf('/')
    $instance = $address.Substring(0,$slash)
    $pin = $address.Substring($slash + 1)
    $edge = $Site.clock.edge
    $opening = '\A\s*always(?:_ff)?\s*@\s*\(\s*'
    $closing = '\s*\)\s*begin\s*(?://.*)?\z'
    $async = $Site.clock['async']
    if ($async) {
        $clockTerm = "$edge\s+$([regex]::Escape($pin))"
        $asyncTerm = "$($async.edge)\s+(?<pin>[A-Za-z_][A-Za-z0-9_$]*)"
        $both = '\s*(?:\bor\b|,)\s*'
        if ($text[$line-1] -cnotmatch "$opening(?:$clockTerm$both$asyncTerm|$asyncTerm$both$clockTerm)$closing" -or $Matches.pin -ceq $pin) {
            throw "ModelSim driveCaptureEdge at $location must identify both complete scalar sensitivity terms with their configured edges."
        }
        $asyncPin = "$instance/$($Matches.pin)"
        $Site.sensitivityPins = @($Site.clock.signal,$asyncPin.TrimStart('/').Replace('/','.'))
        $Site.processEndLine = Get-RtlModelSimProcessEndLine $text $line $location
    } elseif ($text[$line-1] -cnotmatch "$opening$edge\s+$([regex]::Escape($pin))$closing") {
        throw "ModelSim driveCaptureEdge at $location must identify an always block with the selected single $edge input clock."
    }
    $entry = $line + 1
    while ($entry -le $text.Length -and $text[$entry-1] -cmatch '\A\s*(?://.*)?\z') { $entry++ }
    if ($entry -gt $text.Length) { throw "ModelSim process at $location lacks an executable entry." }
    $Site.processLocation = $location
    $Site.processEntryLocation = '{0}:{1}' -f $file,$entry
    $Site.nativeInstance = $instance
    $Site.binding = if ($async) { 'modelsim_process_wait' } else { 'modelsim_process_breakpoint' }
    $Site.checkedOutputs = @($Assertion.signals | Where-Object { $_ -cne $Assertion['driveSequenceSignal'] })
    if (!$Site.checkedOutputs.Count) { throw "ModelSim driveCaptureEdge at $location needs a checked DUT output." }
    $reads = @($Site.signals | ForEach-Object { '/' + $_.Replace('.','/') }) -join ' '
    $writes = @($Site.checkedOutputs | ForEach-Object { '/' + $_.Replace('.','/') }) -join ' '
    'set rtl_event_captures({0}) {{{1} {2} {{{3}}} {{{4}}}}}' -f $Id,$instance,$address,$reads,$writes
    $nativeFile = ConvertTo-RtlModelSimTclString "./$file"
    'rtl_event_register_capture {0} {1} {2} {3}' -f $Id,$nativeFile,
        (ConvertTo-RtlModelSimTclString $instance),$entry
    if ($async) {
        $ports = "$address $asyncPin"
        $terms = "$edge $($async.edge)"
        $registers = @($Site.causeCounters + $Site.causeHistory | ForEach-Object { '/' + $_.Replace('.','/') }) -join ' '
        'rtl_wait_register {0} {1} {2} {3} {{{4}}} {{{5}}} {{{6}}} {7}' -f $Id,$nativeFile,$instance,$line,$ports,$terms,$registers,
            ('/' + $async.signal.Replace('.','/'))
    }
}

function New-RtlModelSimEventSiteCommand([string]$Id, $Site) {
    $signals = @($Site.lanes[0].signals.Keys | ForEach-Object { '/' + $_.Replace('.','/') }) -join ' '
    $lanes = @(foreach ($lane in $Site.lanes) {
        $paths = @($lane.sequenceSignal) + @($lane.signals.Values)
        '{' + (@($paths | ForEach-Object { '/' + $_.Replace('.','/') }) -join ' ') + '}'
    }) -join ' '
    $counter = '/' + $Site.counterSignal.Replace('.','/')
    'set rtl_event_sites({0}) {{{1} {{{2}}} {{{3}}}}}' -f $Id,$counter,$signals,$lanes
}

function New-RtlModelSimAssertionPlan($Plan, $Settings, $Locations, [string]$Work) {
    $commands = [Collections.Generic.List[string]]::new()
    $commands.Add('set rtl_event_marker ' + (ConvertTo-RtlModelSimTclString $Plan.marker))
    $commands.Add('set rtl_event_paths {}')
    $commands.AddRange([IO.File]::ReadAllLines((Join-Path $PSScriptRoot 'modelsim-assertion-events.tcl')))
    if ($Plan.sites.Values | Where-Object { $_['causeCounters'] }) {
        $commands.AddRange([IO.File]::ReadAllLines((Join-Path $PSScriptRoot 'modelsim-capture-causes.tcl')))
    }
    $triggers = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $drive = $Plan.sites['@drive']
    $driveSources = @(if ($drive -and $drive['sources']) {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $code = 0
        foreach ($source in $drive.sources) {
            $point = Read-RtlModelSimDriveSource $drive $Settings $Locations $Work "@source/$source" (++$code)
            if (!$seen.Add($point.assignmentLocation)) { throw 'Each vcdDriveEvent source must identify a distinct original assignment.' }
            $point
        }
    } elseif ($drive) {
        Read-RtlModelSimDriveSource $drive $Settings $Locations $Work '@drive' 0
    })
    if ($drive -and $drive['sources']) {
        $drive.sourceMap = @(foreach ($point in $driveSources) {
            [ordered]@{id=$point.id; code=$point.code; assignmentLocation=$point.assignmentLocation
                triggerLocation=$point.triggerLocation; completionLocation=$point.completionLocation; assignedSignals=@($point.assignedSignal)}
        })
        $commands.Add('set rtl_event_origin /' + $drive.originSignal.Replace('.','/'))
    } elseif ($drive) {
        foreach ($key in 'assignedSignal','assignmentLocation','triggerLocation','completionLocation') { $drive[$key] = $driveSources[0][$key] }
    }

    $empty = '\A\s*(?://.*)?\z'
    $name = '[A-Za-z_][A-Za-z0-9_$]*'
    $value = '(?:{0}|\d[\d_]*|(?:\d[\d_]*)?''(?:[sS]?[bBoOdDhH][0-9A-Fa-fXxZz?_]+|[01XxZz])|"(?:[^"\\]|\\.)*")' -f $name
    $straight = '\A\s*(?:#\s*0|{0}\s*=\s*{1})\s*;\s*(?://.*)?\z' -f $name,$value
    foreach ($id in $Plan.sites.Keys) {
        $site = $Plan.sites[$id]
        $eventPath = '/' + $site.trigger.Replace('.','/')
        $instance = $eventPath.Substring(0, $eventPath.LastIndexOf('/'))
        if (!$site['captureFor']) {
            if (!$triggers.Add($site.trigger)) { throw "ModelSim requires a distinct named event for each capture site. '$($site.trigger)' is already bound." }
            $site.binding = 'modelsim_breakpoint'
            $commands.Add(('dict set rtl_event_paths {0} {1}' -f $id,(ConvertTo-RtlModelSimTclString $eventPath)))
        }
        $commands.Add((New-RtlModelSimEventSiteCommand $id $site))
        if ($site['captureFor']) {
            foreach ($cmd in (New-RtlModelSimCaptureCommands $site $Plan.sites[$site.captureFor] $id $Settings $Locations $Work)) { $commands.Add($cmd) }
            continue
        }
        if ($id -ceq '@drive') {
            foreach ($point in $driveSources) {
                $commands.Add(('rtl_event_register {0} {1} {2} {3} {4} {5} {6} {7}' -f $id,
                    (ConvertTo-RtlModelSimTclString "./$($point.file)"),(ConvertTo-RtlModelSimTclString $instance),$point.triggerLine,
                    $point.completionLine,$point.writeLine,$point.code,(ConvertTo-RtlModelSimTclString ('/' + $point.assignedSignal.Replace('.','/')))))
            }
            continue
        }
        $location = $Locations[$id]
        $file = $Settings.locations[$id].file
        $line = [int]($location.Substring($file.Length + 1))
        $text = [IO.File]::ReadAllLines((Join-Path $Work $file))
        $trigger = $line - 1
        while ($trigger -gt 0 -and $text[$trigger-1] -cmatch $empty) { $trigger-- }
        if ($trigger -lt 1 -or $text[$trigger-1] -cnotmatch (Get-RtlModelSimEventStatement $site.trigger) -or
            $text[$line-1].TrimStart() -cnotmatch '\A(?:if|assert)\s*\(') {
            throw "ModelSim event '$($site.trigger)' requires a standalone synchronous trigger directly before the if or immediate assertion at $location."
        }
        $site.triggerLocation = '{0}:{1}' -f $file,$trigger
        $site.assertionLocation = $location
        $preceding = $driveSources | Where-Object { $_.file -ceq $file -and $_.triggerLine -lt $trigger } |
            Sort-Object triggerLine -Descending | Select-Object -First 1
        if ($preceding) {
            $site.directDrivePath = $true
            for ($n = $preceding.triggerLine + 1; $n -lt $trigger; $n++) {
                if ($text[$n-1] -cnotmatch $empty -and $text[$n-1] -cnotmatch $straight) { $site.directDrivePath = $false; break }
            }
            if ($site.directDrivePath -and $preceding.code) { $site.directDriveSourceCode = $preceding.code }
        }
        $commands.Add(('rtl_event_register {0} {1} {2} {3} {4} 0 0 {{}}' -f $id,
            (ConvertTo-RtlModelSimTclString "./$file"),(ConvertTo-RtlModelSimTclString $instance),$trigger,$line))
    }
    $commands.Add('rtl_event_install')
    return $commands.ToArray()
}

function Read-RtlModelSimStartupEvents($Plan, [string]$Path) {
    $ids = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $counts = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $pins = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $seenPins = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($id in $Plan.sites.Keys) {
        if ($Plan.sites[$id]['captureFor']) {
            foreach ($pin in $Plan.sites[$id]['sensitivityPins']) { $null = $pins.Add('/' + $pin.Replace('.','/')) }
            continue
        }
        $ids['/' + $Plan.sites[$id].trigger.Replace('.','/')] = $id
        $counts[$id] = 0
    }
    if (![IO.File]::Exists($Path)) { throw 'The ModelSim startup event list is missing.' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $atZero = $false
    foreach ($line in [IO.File]::ReadLines($Path)) {
        if ($line -cmatch '\A@0\s+\+\d+\s*\z') { $atZero = $true; continue }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($atZero -and $line -cmatch "\A(/\S+)\s+(?:1'h)?[01xXzZ]\s*\z" -and $pins.Contains($Matches[1])) {
            $null = $seenPins.Add($Matches[1])
            continue
        }
        if (!$atZero -or $line -cnotmatch '\A(/\S+)[ \t]+(!?)[ \t]*\z' -or !$ids.ContainsKey($Matches[1])) {
            throw 'The ModelSim startup list contains an unexpected event or pin.'
        }
        $id = $ids[$Matches[1]]
        $null = $seen.Add($id)
        if (!$Matches[2]) { $counts[$id]++ }
    }
    if ($seen.Count -ne $ids.Count -or $seenPins.Count -ne $pins.Count) { throw 'The ModelSim startup list omitted a configured event or pin.' }
    return $counts
}

function Expand-RtlModelSimStartupVcdValues($Plan, $Vcd, [string]$LogPath, [string]$VcdPath) {
    if ($Vcd.timescale -cne '1fs' -or $Vcd.lastTick -ne 0) { throw 'The ModelSim startup WLF must contain only tick-zero samples.' }
    $prefix = $Plan.marker + '_WLF|'
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $values = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    foreach ($line in [IO.File]::ReadLines($LogPath)) {
        if (!$line.StartsWith($prefix,[StringComparison]::Ordinal)) { continue }
        $fields = $line.Split('|')
        if ($fields.Count -ne 3 -or $fields[1] -cnotmatch '\A/\S+\z' -or $fields[2] -notmatch '\A[01xz]+\z') {
            throw 'The ModelSim startup value record is malformed.'
        }
        $signal = $fields[1].Substring(1).Replace('/','.')
        $bits = $fields[2].ToUpperInvariant()
        if (!$Vcd.variables.ContainsKey($signal) -or !$seen.Add($signal) -or $Vcd.variables[$signal].width -ne $bits.Length) {
            throw "ModelSim startup value for '$signal' does not match a selected VCD signal and width."
        }
        $variable = $Vcd.variables[$signal]
        [string[]]$ids = if ($variable['bitIds']) { $variable.bitIds } else { $variable.id }
        for ($i = 0; $i -lt $ids.Count; $i++) {
            $part = if ($variable['bitIds']) { [string]$bits[$i] } else { $bits }
            if (!$values.TryAdd($ids[$i],$part) -and $values[$ids[$i]] -cne $part) {
                throw "ModelSim startup aliases disagree for VCD identifier '$($ids[$i])'."
            }
        }
    }
    if ($seen.Count -ne $Vcd.variables.Count) { throw 'The ModelSim startup snapshot omitted a selected signal.' }

    $header = [Collections.Generic.List[string]]::new()
    $records = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $readingHeader = $true
    foreach ($line in [IO.File]::ReadLines($VcdPath)) {
        if ($readingHeader) {
            $header.Add($line)
            if ($line.Trim() -cmatch '\A\$enddefinitions\s+\$end\z') { $readingHeader = $false }
        } elseif ($line -match '\A(?:b([01xz]+)\s+(\S+)|([01xz])(\S+))\s*\z') {
            $id = if ($Matches[2]) { $Matches[2] } else { $Matches[4] }
            $bits = if ($Matches[1]) { $Matches[1] } else { $Matches[3] }
            $records[$id] = @{bits=$bits.ToUpperInvariant(); line=$line}
        }
    }
    foreach ($id in $values.Keys) {
        $expected = $values[$id]
        if (!$records.Contains($id)) { throw "The startup WLF omitted VCD identifier '$id'." }
        $short = $records[$id].bits
        if (!$short -or $short.Length -gt $expected.Length) { throw "The startup WLF provided no usable VCD value for '$id'." }
        $fill = if ($short[0] -cin @('X','Z')) { $short[0] } else { [char]'0' }
        # Some ModelSim converters strip known leading zeroes even when the
        # remaining X/Z would replace them upon VCD expansion.
        if ($expected -cne $short.PadLeft($expected.Length,$fill) -and $expected -cne $short.PadLeft($expected.Length,'0')) {
            throw "The startup WLF value '$short' for '$id' disagrees with ModelSim's exact sample '$expected'."
        }
        $bits = $expected.ToLowerInvariant()
        $records[$id].line = if ($bits.Length -eq 1) { "$bits$id" } else { "b$bits $id" }
    }
    $header.Add('#0')
    $header.Add('$dumpvars')
    foreach ($record in $records.Values) { $header.Add($record.line) }
    $header.Add('$end')
    [IO.File]::WriteAllLines($VcdPath,$header.ToArray())
}

function Confirm-RtlModelSimProcessPins($Plan, [string]$LogPath) {
    $captures = @($Plan.sites.Values | Where-Object { $_['captureFor'] })
    if (!$captures.Count) { return }
    foreach ($site in $captures) {
        $site.inputPins = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $site.outputPins = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $site.outputDrivers = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        if ($site['sensitivityPins']) { $site.outputDriverStatements = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal) }
    }
    $portPrefix = $Plan.marker + '_PORT|'
    $outputPrefix = $Plan.marker + '_OUTPUT|'
    $query = $null
    foreach ($line in [IO.File]::ReadLines($LogPath)) {
        if ($line.StartsWith($portPrefix,[StringComparison]::Ordinal)) {
            $fields = $line.Split('|')
            if ($fields.Count -ne 5 -or !$Plan.sites.Contains($fields[1]) -or $fields[2] -cnotin @('input','output')) {
                throw 'Invalid ModelSim DUT port binding record.'
            }
            $site = $Plan.sites[$fields[1]]
            if (!$site['captureFor']) { throw 'A ModelSim port binding has no configured capture.' }
            $signal = $fields[3].TrimStart('/').Replace('/','.')
            $pin = $fields[4]
            $names = if ($fields[2] -ceq 'input') { $site.signals } else { $site.checkedOutputs }
            $pins = if ($fields[2] -ceq 'input') { $site.inputPins } else { $site.outputPins }
            $instance = [regex]::Escape($site.nativeInstance)
            if ($signal -cnotin $names -or $pins.Contains($signal) -or $pin -cnotmatch "\A$instance/[A-Za-z_][A-Za-z0-9_$]*\z") {
                throw "Invalid ModelSim port binding for '$signal' to '$pin'."
            }
            $pins.Add($signal, $pin.TrimStart('/').Replace('/','.'))
            continue
        }
        if ($line.StartsWith($outputPrefix,[StringComparison]::Ordinal)) {
            $fields = $line.Split('|')
            if ($fields.Count -ne 4 -or !$Plan.sites.Contains($fields[1]) -or $fields[3] -cnotin @('begin','end')) {
                throw 'Invalid ModelSim output provenance record.'
            }
            $site = $Plan.sites[$fields[1]]
            $signal = $fields[2].TrimStart('/').Replace('/','.')
            if (!$site['captureFor'] -or !$site.outputPins.Contains($signal) -or $site.outputDrivers.Contains($signal)) {
                throw "ModelSim has no unique output binding for '$signal'."
            }
            if ($fields[3] -ceq 'begin') {
                if ($query) { throw 'Overlapping ModelSim output provenance queries.' }
                $query = @{ id=$fields[1]; signal=$signal; drivers=[Collections.Generic.List[object]]::new() }
            } else {
                if (!$query -or $query.id -cne $fields[1] -or $query.signal -cne $signal -or !$query.drivers.Count) {
                    throw "No compiled ModelSim output driver for '$signal'."
                }
                $location = [regex]::Match($site.processLocation,'\A(.+):(\d+)\z')
                $source = [regex]::Escape($location.Groups[1].Value)
                $start = [int]$location.Groups[2].Value
                $end = if ($site['sensitivityPins']) { $site.processEndLine } else { $start }
                $outside = @(foreach ($driver in $query.drivers) {
                    if ($driver.kind -cnotin @('FF','PROCESS') -or $driver.instance -cne $site.nativeInstance -or
                        $driver.location -cnotmatch "\A${source}:(\d+)\z" -or [int]$Matches[1] -lt $start -or
                        [int]$Matches[1] -gt $end) { $driver.location }
                })
                if ($outside.Count) {
                    throw "ModelSim process at $($site.processLocation) does not drive checked output '$signal' through its compiled DUT port."
                }
                $site.outputDrivers.Add($signal, $site.processLocation)
                if ($site['sensitivityPins']) {
                    $site.outputDriverStatements.Add($signal, @($query.drivers.ToArray().location | Sort-Object -Unique -CaseSensitive))
                }
                $query = $null
            }
            continue
        }
        # A mixed-sensitivity FF may have a separate compiled driver for each assignment branch.
        if ($query -and (!$query.drivers.Count -or $Plan.sites[$query.id]['sensitivityPins']) -and
            $line -cmatch '\A#\s*(?<kind>[^|\s][^|]*?)\s*\|\s*(?<instance>/[^|\s]+)\s*\|[^|]*\|\s*(?<location>[^|]+?)\s*\z') {
            $query.drivers.Add(@{kind=$Matches.kind; instance=$Matches.instance; location=($Matches.location.Replace('\','/') -creplace '\A\./','')})
        }
    }
    foreach ($site in $captures) {
        if ($query -or $site.inputPins.Count -ne $site.signals.Count -or $site.outputDrivers.Count -ne $site.checkedOutputs.Count) {
            throw "Incomplete ModelSim DUT connections or output provenance at $($site.processLocation)."
        }
    }
}

function Confirm-RtlModelSimAssertionEvents($Plan, $Vcd, [string]$LogPath, [string]$VcdPath, [string]$StartupList, [switch]$StartupWlf) {
    if ($Vcd.timescale -cne '1fs') { throw 'ModelSim assertion breakpoints and the native VCD must both use femtosecond ticks.' }
    if ($StartupWlf -and $Vcd.lastTick -ne 0) { throw 'The ModelSim startup WLF must contain only tick-zero samples.' }
    $cursor = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $startup = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $confirmed = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $processTicks = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $waits = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($id in $Plan.sites.Keys) {
        $confirmed[$id] = 0
        if ($Plan.sites[$id]['causeCounters']) { $waits[$id] = @{phase='waiting'; wakePC=''; rearmPC=''; tick=[ulong]0} }
        if ($Plan.sites[$id]['captureFor']) { continue }
        $position = 0
        if (!$StartupWlf) {
            $pulses = $Vcd.variables[$Plan.sites[$id].trigger].pulseTicks
            while ($position -lt $pulses.Count -and $pulses[$position] -eq 0) { $position++ }
        }
        $cursor[$id] = $position
        $startup[$id] = 0
    }
    $breakLine = $null
    $pending = $null
    $bindings = [Collections.Generic.List[object]]::new()
    $drives = $Plan.sites.Contains('@drive')
    $after = [long]0
    $prefix = $Plan.marker + '_BIND|'
    $errorPrefix = $Plan.marker + '_ERROR|'
    $stream = [IO.BinaryReader]::new([IO.File]::OpenRead($VcdPath))
    try {
        foreach ($line in [IO.File]::ReadLines($LogPath)) {
            if ($line.StartsWith($errorPrefix, [StringComparison]::Ordinal)) { throw $line.Substring($errorPrefix.Length) }
            if ($line -cmatch '\A# Break in .+ at (.+) line ([0-9]+)\s*\z') {
                $file = $Matches[1].Replace('\','/') -creplace '\A\./',''
                $breakLine = "${file}:$($Matches[2])"
                continue
            }
            if ($line.StartsWith('# Stopped at ', [StringComparison]::Ordinal)) { $breakLine = $null; continue }
            if (!$line.StartsWith($prefix, [StringComparison]::Ordinal)) { continue }
            $fields = $line.Split('|')
            $origin = 0
            if ($fields.Count -ne 9 -or !$Plan.sites.Contains($fields[1]) -or $fields[2] -cnotin @('write','trigger','drive','assertion','process','wake','rearm') -or
                $fields[3] -cnotmatch '\A\d+\z' -or $fields[4] -cnotmatch '\A\d+\z' -or $fields[8] -cnotmatch '\A\d+\z' -or
                ![int]::TryParse($fields[8],[ref]$origin)) { throw 'Invalid ModelSim event breakpoint record.' }
            $id = $fields[1]
            $site = $Plan.sites[$id]
            $point = $site
            if ($site['sources']) {
                if ($origin -lt 1 -or $origin -gt $site.sourceMap.Count) { throw "Invalid ModelSim drive source $origin." }
                $point = $site.sourceMap[$origin-1]
            } elseif ($origin) { throw "Unexpected ModelSim drive source $origin for '$id'." }
            $tick = [ulong]$fields[3]
            $offset = [long]$fields[4]
            $phase = $fields[2]
            $role = if ($id -ceq '@drive') { 'bound original drive' } else { 'bound assertion' }
            $context = $fields[6]
            $before = $fields[7].ToUpperInvariant()
            $closing = $phase -cin @('drive','assertion')
            $expected = switch -CaseSensitive ($phase) {
                'write' { $point['assignmentLocation'] }
                'drive' { $point['completionLocation'] }
                'process' { $point['processEntryLocation'] }
                { $_ -cin @('wake','rearm') } { $point['processLocation'] }
                default { $point[$phase + 'Location'] }
            }
            if ($breakLine -cne $expected -or $offset -lt $after -or $offset -gt $stream.BaseStream.Length -or $tick -gt $Vcd.lastTick) {
                throw "ModelSim breakpoint '$id' expected $expected, observed '$breakLine' at tick $tick."
            }
            if ($drives -and $context -cnotmatch '\A[A-Za-z0-9+/]+=*\z') { throw 'ModelSim breakpoint omitted its execution context.' }
            $wait = $waits[$id]
            if ($phase -cin @('wake','rearm')) {
                if (!$wait) { throw "No mixed-sensitivity ModelSim wait is configured for '$id'." }
                $pc = $fields[5]
                $required = if ($phase -ceq 'wake') { 'waiting' } else { 'body' }
                $other = if ($phase -ceq 'wake') { $wait['rearmPC'] } else { $wait['wakePC'] }
                $pcKey = $phase + 'PC'
                if ($pending -or $before -or $wait.phase -cne $required -or $tick -lt $wait.tick -or
                    $pc -cnotmatch '\A0x[0-9a-fA-F]+\z' -or $pc -ceq $other -or ($wait[$pcKey] -and $wait[$pcKey] -cne $pc)) {
                    throw "Invalid compiled ModelSim $phase breakpoint for '$id' at tick $tick."
                }
                $wait[$pcKey] = $pc
                $wait.tick = $tick
                $wait.phase = if ($phase -ceq 'wake') { 'wake' } else { 'waiting' }
                $after = $offset
                continue
            }
            if ($phase -ceq 'process') {
                $repeated = if ($wait) { $wait.phase -cne 'wake' -or $wait.tick -ne $tick }
                    else { $processTicks.Contains($id) -and $processTicks[$id] -eq $tick }
                if (!$site['captureFor'] -or $pending -or $fields[5] -or $before -or $repeated) {
                    throw "Invalid ModelSim DUT process breakpoint for '$id' at tick $tick."
                }
                if ($wait) { $wait.phase = 'body' }
                $processTicks[$id] = $tick
                $confirmed[$id]++
                $bindings.Add(@{site=$id; tick=$tick; sequence=$confirmed[$id]; context=$context; sourceCode=0})
                $after = $offset
                continue
            }
            if ($phase -ceq 'write') {
                $pin = if ($origin) { $point.assignedSignals[0] } else { $point['assignedSignal'] }
                if ($id -cne '@drive' -or $pending -or $before -cnotmatch '\A[01XZ]+\z' -or $before.Length -ne $Vcd.variables[$pin].width) {
                    throw "Invalid ModelSim drive assignment breakpoint at tick $tick."
                }
                $pending = @{id=$id; tick=$tick; context=$context; phase=$phase; before=$before; origin=$origin}
            } elseif ($before) { throw 'ModelSim reported a pre-write value outside the drive assignment breakpoint.' }
            if ($tick -eq 0) {
                $count = 0
                $wanted = $startup[$id] + [int]$closing
                if (![int]::TryParse($fields[5], [ref]$count) -or $count -ne $wanted) {
                    $where = if ($phase -ceq 'trigger') { 'before the bound trigger' } else { 'between its original breakpoints' }
                    throw "ModelSim startup event '$id' at tick 0 has an unexpected pulse count $where. Expected $wanted, observed '$($fields[5])'."
                }
            } elseif ($fields[5]) { throw 'The ModelSim breakpoint contains startup evidence after tick 0.' }
            if ($phase -ceq 'write') { $after = $offset; continue }
            if ($phase -ceq 'trigger') {
                if ($id -ceq '@drive') {
                    if (!$pending -or $pending.phase -cne 'write' -or $pending.tick -ne $tick -or $pending.context -cne $context -or $pending.origin -ne $origin) {
                        throw "ModelSim drive event at tick $tick has no adjacent write in the same process."
                    }
                    $pending.phase = $phase
                    $pending.offset = $offset
                } else {
                    if ($pending) { throw "Overlapping ModelSim assertion breakpoints at tick $tick." }
                    $pending = @{id=$id; tick=$tick; context=$context; phase=$phase; offset=$offset; origin=0}
                }
                $after = $offset
                continue
            }
            if (!$pending -or $pending.id -cne $id -or $pending.tick -ne $tick -or $pending.phase -cne 'trigger' -or
                $pending.context -cne $context -or $pending.origin -ne $origin -or ($phase -ceq 'drive') -ne ($id -ceq '@drive')) {
                throw "ModelSim event '$id' at tick $tick has no paired original trigger and completion breakpoints."
            }
            $confirmed[$id]++
            if ($drives) {
                $bindings.Add(@{site=$id; tick=$tick; sequence=$confirmed[$id]; context=$context; sourceCode=$origin; valueBeforeWrite=$pending['before']})
            }
            if ($tick -eq 0) {
                $startup[$id]++
                $pending = $null
                $after = $offset
                continue
            }
            $event = $Vcd.variables[$site.trigger]
            $position = [int]$cursor[$id]
            if ($position -lt $event.pulseTicks.Count -and $event.pulseTicks[$position] -lt $tick) {
                throw "ModelSim event pulse for '$id' at tick $($event.pulseTicks[$position]) has no $role."
            }
            if ($offset -le $pending.offset -or $position -ge $event.pulseTicks.Count -or $event.pulseTicks[$position] -ne $tick) {
                throw "ModelSim event pulse for '$id' at tick $tick did not occur between its original trigger and completion breakpoints."
            }
            # Both byte offsets come from native vcd flush at the breakpoints. An
            # unrelated event elsewhere in the same timestamp cannot fill this window.
            $stream.BaseStream.Position = $pending.offset
            $region = [Text.Encoding]::ASCII.GetString($stream.ReadBytes([int]($offset - $pending.offset)))
            $pulse = '(?m)^1' + [regex]::Escape($event.id) + '\r?$'
            if ($region -cmatch '(?m)^\$' -or [regex]::Matches($region, $pulse).Count -ne 1) {
                throw "ModelSim event pulse for '$id' at tick $tick did not occur exactly once between the original trigger and completion breakpoints."
            }
            $cursor[$id] = $position + 1
            $pending = $null
            $after = $offset
        }
        if ($pending) { throw "Unfinished ModelSim event breakpoint for '$($pending.id)' at tick $($pending.tick)." }
        foreach ($id in $waits.Keys) {
            if ($waits[$id].phase -ceq 'wake') { throw "Unfinished ModelSim process entry for '$id' at tick $($waits[$id].tick)." }
        }
        $initialPulses = Read-RtlModelSimStartupEvents $Plan $StartupList
        foreach ($id in $Plan.sites.Keys) {
            if ($Plan.sites[$id]['captureFor']) { continue }
            if ($initialPulses[$id] -ne $startup[$id]) { throw "ModelSim startup event '$id' at tick 0 has unbound pulses. Expected $($startup[$id]), found $($initialPulses[$id])." }
            if (!$StartupWlf) {
                $pulses = $Vcd.variables[$Plan.sites[$id].trigger].pulseTicks
                $position = [int]$cursor[$id]
                if ($position -lt $pulses.Count) {
                    $role = if ($id -ceq '@drive') { 'bound original drive' } else { 'bound assertion' }
                    throw "ModelSim event pulse for '$id' at tick $($pulses[$position]) has no $role."
                }
            }
        }
    } finally { $stream.Dispose() }
    Confirm-RtlModelSimProcessPins $Plan $LogPath
    return @{counts=$confirmed; records=$bindings.ToArray()}
}
