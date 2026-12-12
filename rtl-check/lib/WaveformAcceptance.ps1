. (Join-Path $PSScriptRoot 'WaveformEvent.ps1')
. (Join-Path $PSScriptRoot 'WaveformAssertion.ps1')
. (Join-Path $PSScriptRoot 'ModelSimSourceAssertion.ps1')
. (Join-Path $PSScriptRoot 'WaveformSource.ps1')
. (Join-Path $PSScriptRoot 'WaveformCause.ps1')
. (Join-Path $PSScriptRoot 'WaveformClockWindow.ps1')
. (Join-Path $PSScriptRoot 'WaveformHandshakes.ps1')
. (Join-Path $PSScriptRoot 'WaveformAxisStream.ps1')
. (Join-Path $PSScriptRoot 'WaveformPipeline.ps1')
. (Join-Path $PSScriptRoot 'WaveformGray.ps1')
. (Join-Path $PSScriptRoot 'WaveformI2s.ps1')
. (Join-Path $PSScriptRoot 'WaveformI2c.ps1')
. (Join-Path $PSScriptRoot 'WaveformSpi.ps1')
. (Join-Path $PSScriptRoot 'WaveformUart.ps1')
. (Join-Path $PSScriptRoot 'WaveformUartReceiver.ps1')
. (Join-Path $PSScriptRoot 'WaveformXgmii.ps1')
. (Join-Path $PSScriptRoot 'WaveformRamTransactions.ps1')

function Get-RtlGtkWaveOpenCommand([string]$VcdPath, [string]$ViewPath) {
    $command = Get-Command gtkwave -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $viewer = if ($command) { $command.Source } else { 'gtkwave' }
    $words = foreach ($path in @($viewer, $VcdPath, $ViewPath)) {
        "'" + $path.Replace("'", "''") + "'"
    }
    '& ' + ($words -join ' ')
}

function Read-RtlWaveformAcceptanceSettings($Project, $Settings) {
    if ($Settings -isnot [System.Collections.IDictionary]) { throw 'waveformAcceptance must be an object.' }
    $keys = @('regression', 'observer', 'observerTop', 'signals', 'displaySignals', 'signedSignals', 'expectedSource', 'locations', 'verifyVcd', 'vcdDriveEvent', 'handshakes', 'axisStream', 'orderedPipeline', 'grayCrossings', 'i2s', 'i2c', 'spi', 'uart', 'xgmii', 'ramTransactions', 'icarusAssertion', 'modelsimAssertion')
    foreach ($key in $Settings.Keys) {
        if ($key -cnotin $keys) { throw "Unknown waveformAcceptance field: $key" }
    }
    $regression = $Settings['regression']
    if ($Settings.Contains('regression') -and ($regression -isnot [string] -or [string]::IsNullOrWhiteSpace($regression))) {
        throw 'waveformAcceptance.regression must name a public regression.'
    }
    $suite = Get-RtlPublicSuite $Project $regression
    if (-not $suite -or -not $suite.Testbenches.Count) {
        throw 'Waveform acceptance requires a public self-checking testbench.'
    }
    $assertionKeys = @('icarusAssertion','modelsimAssertion' | Where-Object { $Settings.Contains($_) })
    if ($assertionKeys.Count -gt 1) { throw 'Choose one source assertion capture mode.' }
    $compiled = if ($assertionKeys.Count) { Read-RtlSourceAssertionSettings $Settings $suite $assertionKeys[0] }
    $observer = $null
    if (!$compiled) {
        if ($Settings['observerTop'] -isnot [string] -or $Settings['observerTop'] -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z' -or
            $Settings['observerTop'] -ceq $suite.Top) {
            throw 'waveformAcceptance.observerTop must name a separate Verilog module.'
        }
        $observer = Resolve-RtlProjectItem $Project.Root $Settings['observer']
        if ([IO.Path]::GetExtension($observer) -notin @('.v', '.sv') -or $observer -in @(Get-RtlBaselineFiles $Project)) {
            throw 'The waveform observer must be a separate Verilog file used only for export.'
        }
    }
    $signals = (Read-RtlWaveformSettings @{ signals = $Settings['signals'] } $suite.Top -Acceptance).signals
    $displaySignals = $signals
    if ($Settings.Contains('displaySignals')) {
        $displaySignals = $Settings.displaySignals
        if ($displaySignals -isnot [array] -or -not $displaySignals.Count) {
            throw 'waveformAcceptance.displaySignals must be a nonempty list of captured signals.'
        }
        $displayNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($name in $displaySignals) {
            if ($name -isnot [string] -or $name -cnotin $signals -or !$displayNames.Add($name)) {
                throw "Invalid or duplicate waveformAcceptance.displaySignals entry '$name'."
            }
        }
    }
    $signedSignals = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($Settings.Contains('signedSignals')) {
        if ($Settings.signedSignals -isnot [array]) { throw 'waveformAcceptance.signedSignals must be a signal list.' }
        foreach ($name in $Settings.signedSignals) {
            if ($name -isnot [string] -or $name -cnotin $signals -or !$signedSignals.Add($name)) {
                throw "Invalid or duplicate signed waveform signal '$name'."
            }
        }
    }
    if ($Settings['expectedSource'] -cnotin @('testbench', 'reference_model')) {
        throw 'waveformAcceptance.expectedSource must be testbench or reference_model.'
    }
    if ($Settings.Contains('verifyVcd') -and $Settings['verifyVcd'] -isnot [bool]) {
        throw 'waveformAcceptance.verifyVcd must be a Boolean.'
    }
    if ($Settings['locations'] -isnot [System.Collections.IDictionary] -or -not $Settings['locations'].Count) {
        throw 'waveformAcceptance.locations must map check IDs to public testbench files and line anchors.'
    }
    $locations = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $sampleEdges = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $sampleEvents = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $driveEvent = $null
    if ($Settings.Contains('vcdDriveEvent')) {
        if (-not $Settings['verifyVcd']) { throw 'vcdDriveEvent requires verifyVcd.' }
        $drive = $Settings['vcdDriveEvent']
        $driveEvent = Read-RtlWaveformSampleEvent $drive '@drive' $suite.Top $signals -Compiled:([bool]$compiled)
        if ($drive.Contains('sources')) {
            if ($drive.Contains('file') -or $drive.Contains('anchor') -or $drive.sources -isnot [System.Collections.IDictionary] -or -not $drive.sources.Count) {
                throw 'vcdDriveEvent.sources must map source IDs to public assignments and replaces file/anchor.'
            }
            foreach ($name in $drive.sources.Keys) {
                $source = $drive.sources[$name]
                if ($name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_-]*\z' -or $source -isnot [System.Collections.IDictionary] -or $source.Count -ne 2) {
                    throw "Invalid vcdDriveEvent.sources entry '$name'."
                }
                $locations["@source/$name"] = Read-RtlWaveformAnchor $Project.Root $source $suite.Testbenches 'vcdDriveEvent.sources'
            }
            $driveEvent.sources = [string[]]@($drive.sources.Keys)
        } else {
            $locations['@drive'] = Read-RtlWaveformAnchor $Project.Root $drive $suite.Testbenches 'vcdDriveEvent'
        }
    }
    foreach ($id in $Settings['locations'].Keys) {
        $site = $Settings['locations'][$id]
        if ($id -cnotmatch '\A[A-Za-z_][A-Za-z0-9_-]*\z' -or $site -isnot [System.Collections.IDictionary] -or
            ($site.Keys | Where-Object { $_ -cnotin @('file', 'anchor', 'vcdSampleEdge', 'vcdSampleEvent') }) -or $site['anchor'] -isnot [string] -or
            [string]::IsNullOrWhiteSpace($site['anchor']) -or $site['anchor'] -match '[\r\n]') {
            throw "Invalid waveform acceptance check location '$id'."
        }
        $file = Resolve-RtlProjectItem $Project.Root $site['file']
        if ($file -cnotin $suite.Testbenches) { throw "Waveform acceptance check '$id' must point into the selected public testbench." }
        $locations[$id] = @{ file = $file; anchor = $site['anchor'].Trim() }
        if ($site.Contains('vcdSampleEvent')) {
            if (-not $Settings['verifyVcd'] -or (!$compiled -and $site.Contains('vcdSampleEdge'))) {
                throw "Check '$id' vcdSampleEvent requires verifyVcd and a single sampling mode."
            }
            $sampleEvents[$id] = Read-RtlWaveformSampleEvent $site['vcdSampleEvent'] $id $suite.Top $signals -Compiled:([bool]$compiled)
            $terminal = $sampleEvents[$id].terminalSample
            if ($terminal) {
                if ($suite.Simulator.engine -cne 'icarus' -or $Settings.expectedSource -cne 'testbench') {
                    throw "Check '$id' terminalSample requires Icarus and expectedSource=testbench."
                }
                $root = $terminal.driveTickSignal.Split('.')[0]
                if ($root -cnotin @($suite.Top,$Settings.observerTop)) {
                    throw "Check '$id' terminalSample.driveTickSignal must belong to the public testbench or its observer."
                }
            }
            if ($sampleEvents[$id].driveSequenceSignal -and -not $driveEvent) { throw 'driveSequenceSignal requires vcdDriveEvent.' }
            $captureEdge = $sampleEvents[$id].driveCaptureEdge
            if ($captureEdge) {
                if (-not $driveEvent) { throw 'driveCaptureEdge requires vcdDriveEvent.' }
                $locations["@capture/$id"] = Read-RtlWaveformAnchor $Project.Root $captureEdge $suite.Sources 'driveCaptureEdge'
            }
        }
        if ($site.Contains('vcdSampleEdge')) {
            $edge = $site['vcdSampleEdge']
            if (-not $Settings['verifyVcd'] -or $edge -isnot [System.Collections.IDictionary] -or
                $edge.Count -ne 2 -or $edge['signal'] -isnot [string] -or $edge['signal'] -cnotin $signals -or
                $edge['edge'] -isnot [string] -or $edge['edge'] -cnotin @('posedge', 'negedge')) {
                throw "Check '$id' vcdSampleEdge requires verifyVcd, a selected signal and a posedge or negedge."
            }
            $sampleEdges[$id] = [ordered]@{ signal = $edge.signal; edge = $edge.edge }
        }
    }
    if ($compiled -and $sampleEvents.PSBase.Count -ne $Settings.locations.PSBase.Count) {
        throw "$($assertionKeys[0]) requires vcdSampleEvent.signals at every original assertion location."
    }
    $handshakes = if ($Settings.Contains('handshakes')) { Read-RtlHandshakeDomains $Settings.handshakes $sampleEdges $signals }
    if ($Settings.Contains('grayCrossings')) { Assert-RtlGrayCrossings $Settings.grayCrossings $sampleEdges $signals }
    $axisStream = if ($Settings.Contains('axisStream')) { Read-RtlAxisStreamSettings $Settings.axisStream $handshakes }
    $pipeline = if ($Settings.Contains('orderedPipeline')) { Read-RtlOrderedPipelineSettings $Settings.orderedPipeline $handshakes }
    $i2s = if ($Settings.Contains('i2s')) {
        Read-RtlI2sSettings $Settings.i2s $sampleEdges $signals $sampleEvents -Compiled:([bool]$compiled)
    }
    $i2c = if ($Settings.Contains('i2c')) {
        if (!$Settings['verifyVcd']) { throw 'i2c requires verifyVcd.' }
        Read-RtlI2cSettings $Settings.i2c $locations $signals
    }
    $spi = if ($Settings.Contains('spi')) {
        if (!$Settings['verifyVcd']) { throw 'spi requires verifyVcd.' }
        Read-RtlSpiSettings $Settings.spi $locations $signals $sampleEvents $driveEvent -Compiled:([bool]$compiled)
    }
    $uart = if ($Settings.Contains('uart')) {
        if (!$Settings['verifyVcd']) { throw 'uart requires verifyVcd.' }
        Read-RtlUartSettings $Settings.uart $locations $signals
    }
    $xgmii = if ($Settings.Contains('xgmii')) { Read-RtlXgmiiSettings $Settings.xgmii $handshakes }
    $ram = if ($Settings.Contains('ramTransactions')) { Read-RtlRamTransactionSettings $Settings.ramTransactions $handshakes }
    return @{
        handshakes = $handshakes; axisStream = $axisStream; orderedPipeline = $pipeline; i2s = $i2s; i2c = $i2c; spi = $spi
        grayCrossings = $Settings['grayCrossings']
        uart = $uart; xgmii = $xgmii; ramTransactions = $ram
        case = if ($regression) { $regression } else { 'primary' }
        regression = $regression; observer = $observer; observerTop = $Settings['observerTop']; sourceAssertion=$compiled
        expectedSource = $Settings['expectedSource']; signals = $signals; displaySignals = $displaySignals
        signedSignals = [string[]]$Settings['signedSignals']; locations = $locations
        verifyVcd = [bool]$Settings['verifyVcd']; sampleEdges = $sampleEdges; sampleEvents = $sampleEvents; driveEvent = $driveEvent
    }
}

function New-RtlWaveformAcceptanceReport($Settings) {
    $report = [ordered]@{
        status = 'not_run'; diagnostic = 'Waveform export runs after project acceptance passes.'
        case = $Settings.case; top = $null; expectedSource = $Settings.expectedSource
        signals = $Settings.signals; displaySignals = $Settings.displaySignals
        rtlSha256 = $null; testInputSha256 = $null; observerSha256 = $null
        rtlFiles = @(); testInputFiles = @(); testParameters = $null
        timescale = $null; timeUnit = 'ns'; randomSeeds = $null; sampleCount = 0
        verifyVcd = $Settings.verifyVcd; vcdValueChecks = 0
        vcdPath = $null; gtkwPath = $null; stimulusPath = $null; openCommand = $null
        samplingLogPath = $null; compile = $null; simulate = $null
    }
    if ($Settings.sampleEdges.Count) {
        $report.vcdSampleEdges = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        foreach ($id in $Settings.sampleEdges.Keys) {
            $edge = $Settings.sampleEdges[$id]
            $report.vcdSampleEdges[$id] = [ordered]@{ signal = $edge.signal; edge = $edge.edge; sampleCount = 0 }
        }
        $report.vcdEdgeChecks = 0
    }
    if ($Settings['handshakes']) {
        $report.handshakeLedgerPath = $null; $report.handshakeCounts = $null
        foreach ($domain in $Settings.handshakes.domains.psbase.Values) {
            if ($domain.channels.psbase.Values | Where-Object { $_['holdWhileStalled'] }) {
                $report.handshakeHolds = $null
                break
            }
        }
    }
    if ($Settings['axisStream']) { $report.axisStreamLedgerPath = $null; $report.axisStreamCounts = $null }
    if ($Settings['orderedPipeline']) { $report.orderedPipelineLedgerPath = $null; $report.orderedPipelineCounts = $null }
    if ($Settings['grayCrossings']) { $report.grayCrossingLedgerPath = $null; $report.grayCrossingSummaries = $null }
    if ($Settings['orderedPipeline'] -and $Settings.orderedPipeline['fifo']) { $report.fifoSummary = $null }
    if ($Settings['orderedPipeline'] -and $Settings.orderedPipeline['phaseVector']) { $report.phaseVectorSummary = $null }
    if ($Settings['orderedPipeline'] -and $Settings.orderedPipeline['division']) { $report.divisionSummary = $null }
    if ($Settings['i2s']) { $report.i2sLedgerPath = $null; $report.i2sCounts = $null }
    if ($Settings['i2c']) { $report.i2cLedgerPath = $null; $report.i2cCounts = $null }
    if ($Settings['spi']) { $report.spiLedgerPath = $null; $report.spiCounts = $null }
    if ($Settings['uart']) { $report.uartLedgerPath = $null; $report.uartCounts = $null }
    if ($Settings['xgmii']) { $report.xgmiiLedgerPath = $null; $report.xgmiiCounts = $null }
    if ($Settings['xgmii'] -and $Settings.xgmii['interpacketGaps']) { $report.xgmiiGapCounts = $null }
    if ($Settings['ramTransactions']) { $report.ramTransactionLedgerPath = $null; $report.ramTransactionCounts = $null }
    if ($Settings['signedSignals']) { $report.signedSignals = $Settings.signedSignals }
    if ($Settings.sampleEvents.Count) {
        $report.vcdEventChecks = 0
        $report.vcdSettledDifferenceSamples = 0
        $report.vcdSampleEvents = $null
        $report.eventSamplesPath = $null
    }
    if ($Settings.driveEvent) {
        $report.vcdDriveChecks = 0
        $report.vcdDriveEvent = $null
        $report.driveEventsPath = $null
    }
    if ($Settings.sampleEvents.Values | Where-Object { $_.driveCaptureEdge }) {
        $report.vcdCaptureChecks = 0
        $report.vcdCaptureValueChecks = 0
        $report.vcdCaptureEdges = $null
        $report.captureEventsPath = $null
    }
    if ($Settings.sampleEvents.Values | Where-Object { $_.driveCaptureEdge -and $_.driveCaptureEdge['async'] }) {
        $report.vcdCaptureCauseChecks = 0
        $report.vcdCaptureCauseCandidates = 0
        $report.vcdAmbiguousCaptures = 0
    }
    if ($Settings.sampleEvents.Count -or $Settings.driveEvent) { $report.eventProbeBuild = $null }
    return $report
}

function Get-RtlWaveformAcceptanceLocations($Settings, [string]$Work) {
    $locations = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($id in $Settings.locations.Keys) {
        $site = $Settings.locations[$id]
        $number = 0
        $matches = @(foreach ($line in [IO.File]::ReadLines((Join-Path $Work $site.file))) {
            $number++
            if ($line.Trim() -ceq $site.anchor) { $number }
        })
        if ($matches.Count -ne 1) { throw "Check '$id' must match one line in $($site.file)." }
        $locations[$id] = "$($site.file):$($matches[0])"
    }
    if ($Settings.driveEvent -and $Settings.driveEvent['sources']) { $locations['@drive'] = $null }
    return $locations
}

function Read-RtlWaveformAcceptanceVcd([string]$Path, [string[]]$Signals, [string[]]$EventDeclarations, [switch]$TrackEventPulses,
                                       [string[]]$OptionalSignals) {
    $requested = if ($OptionalSignals) { $Signals + $OptionalSignals } else { $Signals }
    $variables = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $split = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::Ordinal)
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $scope = [Collections.Generic.List[string]]::new()
    $timescale = $null
    $header = $true
    $lastTick = [ulong]0
    $pulses = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $snapshot = $false
    $reader = [IO.StreamReader]::new($Path)
    try {
        while ($null -ne ($raw = $reader.ReadLine())) {
            $line = $raw.Trim()
            if ($header) {
                switch -CaseSensitive -Regex ($line) {
                    '^\$timescale$' { $timescale = $reader.ReadLine() }
                    '^\$timescale\s+(.+?)\s+\$end$' { $timescale = $Matches[1] }
                    '^\$scope\s+\S+\s+(\S+)\s+\$end$' { $scope.Add($Matches[1]) }
                    '^\$upscope\s+\$end$' {
                        if (-not $scope.Count) { throw 'The VCD scope is incomplete.' }
                        $scope.RemoveAt($scope.Count - 1)
                    }
                    '^\$var\s+(?<kind>wire|reg|logic|integer|parameter|event|tri)\s+(\d+)\s+(\S+)\s+(\S+)(?:\s+(\[-?\d+(?::-?\d+)?\]))?\s+\$end$' {
                        $pathParts = $scope.ToArray() + $Matches[3]
                        $name = $pathParts -join '.'
                        if ($name -cin $requested) {
                            $variable = @{
                                name = $name; leaf = $Matches[3]; id = $Matches[2]; width = [int]$Matches[1]; kind = $Matches.kind
                                viewName = $name + $Matches[4]; nativeKey = $pathParts -join [char]0
                            }
                            if ($TrackEventPulses -and $name -cin $EventDeclarations -and $variable.kind -ceq 'event') {
                                $variable.pulseTicks = [Collections.Generic.List[ulong]]::new()
                                $pulses.Add($variable.id, $variable.pulseTicks)
                            }
                            $bit = [regex]::Match([string]$Matches[4], '^\[(-?\d+)\]$')
                            if ($variable.width -eq 1 -and $bit.Success -and $variable.kind -cne 'event') {
                                if (!$split.ContainsKey($name)) { $split.Add($name, [Collections.Generic.List[object]]::new()) }
                                $variable.bit = [long]$bit.Groups[1].Value
                                $split[$name].Add($variable)
                            } else {
                                $variables.Add($name, $variable)
                            }
                        }
                    }
                    '^\$enddefinitions\s+\$end$' { $header = $false }
                }
                continue
            }
            if ($TrackEventPulses -and $line.StartsWith('$', [StringComparison]::Ordinal)) {
                if ($line -cmatch '^\$(?:dumpon|dumpoff)\b') { throw 'The ModelSim VCD interrupted named-event capture.' }
                if ($line -cmatch '^\$(?:dumpvars|dumpall|comment)\b' -and $line -cnotmatch '\s\$end$') { $snapshot = $true }
                if ($line -ceq '$end') { $snapshot = $false }
            } elseif ($line -cmatch '^#(\d+)$') {
                $tick = [ulong]$Matches[1]
                if ($tick -lt $lastTick) { throw 'The VCD timestamps are out of order.' }
                $lastTick = $tick
            } elseif ($line -match '^(?:b[01xz]+\s+|[01xz])(\S+)$') {
                $id = $Matches[1]
                $null = $seen.Add($id)
                if ($TrackEventPulses -and !$snapshot -and $line[0] -ceq '1' -and $pulses.ContainsKey($id)) { $pulses[$id].Add($lastTick) }
            }
        }
    }
    finally { $reader.Dispose() }
    $scaleParts = [regex]::Match([string]$timescale, '^\s*(1|10|100)\s*(fs|ps|ns|us|ms|s)\s*$')
    if ($header -or $scope.Count -or -not $scaleParts.Success) {
        throw 'The VCD did not provide a complete header and timescale.'
    }
    foreach ($name in $split.Keys) {
        if ($variables.ContainsKey($name)) { throw "Conflicting packed and scalar declarations for '$name'." }
        $parts = $split[$name]
        $variable = $parts[0]
        if ($parts.Count -gt 1) {
            # ModelSim lists scalar declarations in the packed vector's left-to-right order.
            $stride = $parts[1].bit - $parts[0].bit
            for ($index=1; $index -lt $parts.Count; $index++) {
                if ($parts[$index].nativeKey -cne $variable.nativeKey) { throw "The VCD has conflicting scopes for '$name'." }
                if ([Math]::Abs($stride) -ne 1 -or $parts[$index].bit - $parts[$index-1].bit -ne $stride) {
                    throw "The VCD has noncontiguous split-vector declarations for '$name'."
                }
            }
            $variable = @{name=$name; leaf=$variable.leaf; id=$null; width=$parts.Count; kind=$variable.kind;
                bitIds=@($parts.id); viewName=@($parts.viewName); nativeKey=$variable.nativeKey}
        }
        $variables.Add($name, $variable)
    }
    $scale = [decimal]$scaleParts.Groups[1].Value
    $unit = $scaleParts.Groups[2].Value
    $ns = @{ fs = 0.000001d; ps = 0.001d; ns = 1; us = 1000; ms = 1000000; s = 1000000000 }
    foreach ($signal in $requested) {
        if ($signal -cin $EventDeclarations) {
            if (-not $variables.ContainsKey($signal) -or $variables[$signal].kind -cne 'event') {
                throw "The sampling trigger '$signal' must be a named Verilog event in the native VCD."
            }
            continue
        }
        $variable = if ($variables.ContainsKey($signal)) { $variables[$signal] }
        $ids = if ($variable -and $variable['bitIds']) { $variable.bitIds } elseif ($variable) { $variable.id }
        if (!$variable -or ($ids | Where-Object { !$seen.Contains($_) })) {
            if ($signal -cin $Signals) { throw "The VCD did not contain samples for '$signal'." }
            $null = $variables.Remove($signal)
        }
    }
    return @{ timescale = "$scale$unit"; tickNs = $scale * [decimal]$ns[$unit]; lastTick = $lastTick; variables = $variables }
}

function Join-RtlSplitVcdBits([string[]]$Ids, $Values, $Before, $Multiple, [string]$Description) {
    $bits = [Text.StringBuilder]::new($Ids.Count)
    foreach ($id in $Ids) {
        if ($Multiple -and $Multiple.Contains($id)) { throw "$Description has multiple changes at the sampled edge." }
        $bit = if ($Before -and $Before.ContainsKey($id)) { $Before[$id] } else { $Values[$id] }
        if ($bit.Length -ne 1) { return }
        [void]$bits.Append($bit)
    }
    return $bits.ToString()
}

function Get-RtlVcdSignalBits($Variable, $Values, $Before, $Multiple, [string]$Description) {
    if ($Variable['bitIds']) { return Join-RtlSplitVcdBits $Variable.bitIds $Values $Before $Multiple $Description }
    $id = $Variable.id
    if ($Multiple -and $Multiple.Contains($id)) { throw "$Description has multiple changes at the sampled edge." }
    $bits = if ($Before -and $Before.ContainsKey($id)) { $Before[$id] } else { $Values[$id] }
    if ($bits) {
        $fill = if ($bits[0] -cin 'X','Z') { $bits[0] } else { [char]'0' }
        return $bits.PadLeft($Variable.width,$fill)
    }
}

function Find-RtlWaveformAcceptanceVariable($Variables, [string]$Name) {
    if ($Variables.ContainsKey($Name)) { return $Variables[$Name] }
    $candidates = @($Variables.Values | Where-Object { $_.leaf -ceq $Name })
    if ($candidates.Count -eq 1) { return $candidates[0] }
}

function Get-RtlWaveformLoggedNames($Variables, [string]$Signal) {
    $variable = $Variables[$Signal]
    $variable.name
    $resolved = Find-RtlWaveformAcceptanceVariable $Variables $variable.leaf
    if ($resolved -and $resolved.name -ceq $variable.name -and $variable.leaf -cne $variable.name) {
        $variable.leaf
    }
}

function Get-RtlWaveformLoggedValue($Actual, [string[]]$Names) {
    foreach ($name in $Names) {
        if ($Actual.Contains($name)) { return $Actual[$name] }
    }
}

function Read-RtlWaveformAcceptanceValues([string]$Text, $Variables, [switch]$AllowMissing) {
    $values = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    if ($Text -ceq '-' -and $AllowMissing) { return $values }
    $alphabet = if ($AllowMissing) { '[01xz?]+' } else { '[01xz]+' }
    $syntax = '\A(?<name>[A-Za-z_][A-Za-z0-9_$.]*)=(?<bits>{0})\z' -f $alphabet
    foreach ($entry in $Text.Split(',')) {
        if ($entry -notmatch $syntax) {
            if ($AllowMissing) { throw 'Expected values use one character per bit: 0, 1, X, Z or ? for an unspecified bit.' }
            throw 'Observer values must be comma-separated name=bits with 0, 1, X or Z.'
        }
        $name = $Matches.name
        $bits = $Matches.bits.ToUpperInvariant()
        $variable = Find-RtlWaveformAcceptanceVariable $Variables $name
        if ($null -eq $variable -or $variable.width -ne $bits.Length -or $values.Contains($name)) {
            throw "Observer value '$name' must match one selected VCD signal and its bit width."
        }
        $values[$name] = $bits
    }
    return $values
}

function Read-RtlWaveformAcceptanceLog([string]$Path, $Vcd, $Locations, [string]$Engine, [switch]$AllowTerminalSample) {
    $seeds = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $seedless = $false
    $drives = [Collections.Generic.Dictionary[ulong, object]]::new()
    $driveEvents = $Locations.Contains('@drive')
    $driveSamples = [Collections.Generic.List[object]]::new()
    $samples = [Collections.Generic.List[object]]::new()
    $maskedExpectedValues = 0
    $unspecifiedExpectedBits = 0
    $lastSample = [ulong]0
    foreach ($raw in [IO.File]::ReadLines($Path)) {
        $line = if ($Engine -ceq 'modelsim') { $raw -creplace '^#\s?', '' } else { $raw }
        if (-not $line.StartsWith('RTL_WAVE_', [StringComparison]::Ordinal)) { continue }
        $fields = $line.Split('|')
        switch -CaseSensitive ($fields[0]) {
            'RTL_WAVE_SEED' {
                if ($fields.Count -eq 2 -and $fields[1] -ceq 'none' -and -not $seedless -and -not $seeds.Count) {
                    $seedless = $true
                } elseif (-not $seedless -and $fields.Count -eq 3 -and
                    $fields[1] -cmatch '\A[A-Za-z_][A-Za-z0-9_]*\z' -and $fields[2] -cmatch '\A-?\d+\z' -and
                    -not $seeds.Contains($fields[1])) {
                    $seeds[$fields[1]] = $fields[2]
                } else { throw 'Invalid or duplicate observer seed record.' }
            }
            'RTL_WAVE_DRIVE' {
                $tick = [ulong]0
                if ($fields.Count -ne 3 -or -not [ulong]::TryParse($fields[1], [ref]$tick) -or
                    $tick -gt $Vcd.lastTick -or (-not $driveEvents -and $drives.ContainsKey($tick))) { throw 'Invalid or duplicate observer drive record.' }
                $inputValues = Read-RtlWaveformAcceptanceValues $fields[2] $Vcd.variables
                $record = @{ sampleTick = $tick; actual = $inputValues; site = '@drive'; location = $Locations['@drive'] }
                if (-not $drives.ContainsKey($tick)) { $drives[$tick] = [Collections.Generic.List[object]]::new() }
                $drives[$tick].Add($record)
                $driveSamples.Add($record)
            }
            'RTL_WAVE_SAMPLE' {
                $drive = [ulong]0
                $sample = [ulong]0
                if ($fields.Count -ne 7 -or -not [ulong]::TryParse($fields[1], [ref]$drive) -or
                    -not [ulong]::TryParse($fields[2], [ref]$sample) -or $sample -lt $drive -or
                    $sample -lt $lastSample -or $sample -gt $Vcd.lastTick -or
                    [string]::IsNullOrWhiteSpace($fields[3]) -or $fields[4].StartsWith('@') -or -not $Locations.Contains($fields[4])) {
                    throw 'Invalid observer sample time, scene or check location.'
                }
                $expected = Read-RtlWaveformAcceptanceValues $fields[5] $Vcd.variables -AllowMissing
                $actual = Read-RtlWaveformAcceptanceValues $fields[6] $Vcd.variables
                foreach ($name in $expected.Keys) {
                    # Both strings have the exact native width. Only ? is a wildcard in this alphabet.
                    $pattern = $expected[$name]
                    if (-not $actual.Contains($name) -or $actual[$name] -cnotlike $pattern) {
                        throw "Replay sample $sample disagrees with the recorded expectation for '$name'."
                    }
                    if ($pattern.Contains('?')) {
                        $maskedExpectedValues++
                        $unspecifiedExpectedBits += $pattern.Length - $pattern.Replace('?','').Length
                    }
                }
                $samples.Add(@{
                    scene = $fields[3]; driveTick = $drive; sampleTick = $sample; location = $Locations[$fields[4]]; site = $fields[4]
                    expected = $expected; actual = $actual
                })
                $lastSample = $sample
            }
            default { throw 'Unrecognized waveform observer record.' }
        }
    }
    if ((-not $samples.Count -and -not $AllowTerminalSample) -or (-not $seedless -and -not $seeds.Count)) {
        throw 'The observer must report at least one assertion sample and its random seeds or explicit seedless status.'
    }
    foreach ($sample in $samples) {
        if (-not $drives.ContainsKey($sample.driveTick)) { throw "No drive record at tick $($sample.driveTick)." }
        if (-not $driveEvents) { $sample.inputs = $drives[$sample.driveTick][0].actual }
    }
    return @{ samples = $samples.ToArray(); driveSamples = $driveSamples; drivesByTick = $drives; nativeDrives = $driveEvents
        maskedExpectedValues = $maskedExpectedValues; unspecifiedExpectedBits = $unspecifiedExpectedBits
        seeds = @{ status = if ($seedless) { 'not_used' } else { 'recorded' }; values = $seeds } }
}

function Confirm-RtlWaveformAcceptanceVcd([string]$Path, $Vcd, $Trace, $Edges, $PublicVariables, $Window, $I2sWindow, $SpiWindow, $UartWindow, $I2cWindow, $GrayWindows) {
    $drives = [Collections.Generic.HashSet[ulong]]::new()
    $counts = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($id in $Edges.Keys) {
        $edge = $Edges[$id]
        if ($Vcd.variables[$edge.signal].width -ne 1) { throw "Check '$id' requires a scalar VCD clock '$($edge.signal)'." }
        $counts[$id] = 0
    }
    $records = @(if ($Trace.nativeDrives) {
        foreach ($drive in $Trace.driveSamples) { @{ tick = $drive.sampleTick; kind = 'Drive'; values = $drive.eventVcdValues } }
    })
    $records += @(foreach ($sample in $Trace.samples) {
        if (-not $Trace.nativeDrives -and $drives.Add($sample.driveTick)) {
            @{ tick = $sample.driveTick; kind = 'Drive'; values = $sample.inputs; variables = $PublicVariables }
        }
        $edge = $Edges[$sample.site]
        if ($edge) { $counts[$sample.site]++ }
        if ($sample.Contains('eventVcdValues')) {
            if ($edge) { @{ tick = $sample.sampleTick; kind = 'Assertion clock edge'; edge = $edge; values = @{} } }
            @{ tick = $sample.sampleTick; kind = 'Sample'; values = $sample.eventVcdValues }
            # The assertion and the final pin levels can legitimately differ in one timestamp.
            @{ tick = $sample.sampleTick; kind = 'Settled pins'; values = $sample.actual; variables = $PublicVariables; compareSettled = $sample.eventRecord }
        } else {
            @{ tick = $sample.sampleTick; kind = 'Sample'; values = $sample.actual; edge = $edge; variables = $PublicVariables }
        }
    })
    $trackEdges = $Edges.Count -gt 0 -or $SpiWindow -or $UartWindow -or $I2cWindow
    $values = Confirm-RtlVcdRecords $Path $Vcd @($records) -TrackEdges:$trackEdges -Window $Window -I2sWindow $I2sWindow -SpiWindow $SpiWindow -UartWindow $UartWindow -I2cWindow $I2cWindow -GrayWindows $GrayWindows
    return @{ values = $values; edgeCounts = $counts }
}

function Confirm-RtlVcdRecords([string]$Path, $Vcd, [array]$Records, [switch]$TrackEdges, $Window, $I2sWindow, $SpiWindow, $UartWindow, $I2cWindow, $GrayWindows) {
    $scheduled = @($Records | Sort-Object -Property { $_.tick } -Stable)
    $values = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    $before = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    $multiple = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $tick = [decimal]0
    foreach ($variable in $Vcd.variables.Values) {
        if ($variable['bitIds']) {
            foreach ($id in $variable.bitIds) { $values[$id] = '' }
        } else { $values[$variable.id] = '' }
    }
    $reader = [IO.StreamReader]::new($Path)
    $index = 0
    $checks = 0
    try {
        while ($null -ne ($raw = $reader.ReadLine()) -and $raw.Trim() -cnotmatch '^\$enddefinitions\s+\$end$') {}
        if ($null -eq $raw) { throw 'The VCD header ended before the value records.' }
        while ($index -lt $scheduled.Count -or $SpiWindow -or $UartWindow -or $I2cWindow) {
            $raw = $reader.ReadLine()
            if ($null -eq $raw) {
                $boundary = [decimal]::MaxValue
            } else {
                $line = $raw.Trim()
                if ($line -cmatch '^#(\d+)$') {
                    $boundary = [decimal]$Matches[1]
                    if ($boundary -eq $tick) { continue }
                } else {
                    if (($line -match '^b([01xz]+)\s+(\S+)$' -or $line -match '^([01xz])(\S+)$') -and
                        $values.ContainsKey($Matches[2])) {
                        $id = $Matches[2]
                        $bits = $Matches[1].ToUpperInvariant()
                        if ($TrackEdges -and $bits -cne $values[$id] -and -not $before.TryAdd($id, $values[$id])) {
                            $null = $multiple.Add($id)
                        }
                        $values[$id] = $bits
                    }
                    continue
                }
            }
            # Consume a complete VCD timestamp, including any repeated # markers, before checking both views.
            foreach ($domainWindow in $Window) { Add-RtlHandshakeEdge $domainWindow $tick $values $before $multiple }
            foreach ($gray in $GrayWindows) { Add-RtlGrayTick $gray $tick $values $before $multiple }
            if ($I2sWindow) { Add-RtlI2sEdge $I2sWindow $tick $values $before $multiple }
            if ($I2cWindow) { Add-RtlI2cTick $I2cWindow $tick $values $before $multiple }
            if ($SpiWindow) { Add-RtlSpiTick $SpiWindow $tick $values $before $multiple }
            if ($UartWindow) {
                Add-RtlUartTick $UartWindow $tick $values $before $multiple
                if ($UartWindow.receiver) { Add-RtlUartReceiverTick $UartWindow $tick $values $before $multiple }
            }
            while ($index -lt $scheduled.Count -and $scheduled[$index].tick -lt $boundary) {
                $record = $scheduled[$index]
                if ($record['changedSignal']) {
                    $id = $Vcd.variables[$record.changedSignal].id
                    if ($record.tick -ne $tick -or -not $before.ContainsKey($id)) {
                        throw "Missing native event counter change for '$($record.changedSignal)' at tick $($record.tick)."
                    }
                }
                $edge = $record['edge']
                if ($edge) {
                    $clock = $Vcd.variables[$edge.signal].id
                    $levels = if ($edge.edge -ceq 'posedge') { '01' } else { '10' }
                    if ($record.tick -ne $tick -or -not $before.ContainsKey($clock) -or $multiple.Contains($clock) -or
                        ($before[$clock] + $values[$clock]) -cne $levels) {
                        $finalLevel = $values[$clock]
                        $initialLevel = if ($record.tick -eq $tick -and $before.ContainsKey($clock)) { $before[$clock] } else { $finalLevel }
                        $detail = if ($record.tick -eq $tick -and $multiple.Contains($clock)) { ' with multiple recorded changes' }
                        if (-not $initialLevel) { $initialLevel = 'unrecorded' }
                        if (-not $finalLevel) { $finalLevel = 'unrecorded' }
                        throw "Sample at tick $($record.tick) requires an observed $($edge.edge) on '$($edge.signal)' ($levels). VCD $initialLevel->$finalLevel$detail."
                    }
                }
                $scope = if ($record['variables']) { $record.variables } else { $Vcd.variables }
                $settledEvent = $record['compareSettled']
                foreach ($entry in $record.values.GetEnumerator()) {
                    $variable = Find-RtlWaveformAcceptanceVariable $scope $entry.Key
                    $description = "$($record.kind) record at tick $($record.tick) for '$($entry.Key)'"
                    if ($variable['bitIds']) {
                        $bits = if ($edge) { Join-RtlSplitVcdBits $variable.bitIds $values $before $multiple $description }
                            else { Join-RtlSplitVcdBits $variable.bitIds $values $null $null $description }
                    } else {
                        $bits = $values[$variable.id]
                        if ($edge -and $before.ContainsKey($variable.id)) {
                            if ($multiple.Contains($variable.id)) { throw "$description has multiple changes at the sampled edge." }
                            $bits = $before[$variable.id]
                            $description += " before $($edge.edge) on '$($edge.signal)'"
                        }
                    }
                    if (-not $bits -or $bits.Length -gt $variable.width) {
                        if ($settledEvent) { continue }
                        throw "$description has no usable VCD value."
                    }
                    $fill = if ($bits[0] -cin @('X', 'Z')) { $bits[0] } else { [char]'0' }
                    $actual = $bits.PadLeft($variable.width, $fill)
                    if ($settledEvent) {
                        if ($entry.Value -cne $actual) {
                            if (-not $settledEvent.Contains('settledDifferences')) {
                                $settledEvent.settledDifferences = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
                            }
                            $settledEvent.settledDifferences[$variable.name] = $actual
                        }
                        continue
                    }
                    if ($entry.Value -cne $actual) { throw "$description differs from the VCD. Logged=$($entry.Value) VCD=$actual." }
                    $checks++
                }
                $index++
            }
            if ($null -eq $raw) { break }
            if ($TrackEdges) { $before.Clear(); $multiple.Clear() }
            $tick = $boundary
        }
    }
    finally { $reader.Dispose() }
    return $checks
}

function ConvertFrom-RtlWaveBits([string]$Bits, [bool]$Signed) {
    if ($Bits -cnotmatch '\A[01]+\z') { return $null }
    $bytes = [byte[]]::new([int][Math]::Ceiling($Bits.Length/8))
    $fill = if ($Signed) { $Bits[0] } else { [char]'0' }
    $padded = $Bits.PadLeft($bytes.Length*8, $fill)
    for ($i=0; $i -lt $bytes.Length; $i++) {
        $bytes[$i] = [Convert]::ToByte($padded.Substring($i*8,8),2)
    }
    return ([Numerics.BigInteger]::new($bytes,!$Signed,$true)).ToString([Globalization.CultureInfo]::InvariantCulture)
}

function ConvertFrom-RtlSignedWaveBits([string]$Bits) {
    ConvertFrom-RtlWaveBits $Bits $true
}

function Format-RtlWaveformAcceptanceValues($Values, [string[]]$Names, $SignedNames) {
    $items = foreach ($name in $Names) {
        $value = $Values[$name]
        if ($null -eq $value -or $value -cmatch '\A\?+\z') { $value = '未指定' }
        elseif ($value -cmatch '\A[01]+\z') {
            if ($SignedNames -and $SignedNames.Contains($name)) { $value = ConvertFrom-RtlSignedWaveBits $value }
            elseif ($value.Length -le 64) { $value = [Convert]::ToUInt64($value, 2) }
        }
        "$name=$value"
    }
    return $items -join ', '
}

function Write-RtlWaveformAcceptanceTable([string]$Path, $Report, $Settings, $Trace, [decimal]$TickNs, [switch]$HasStartupEvents) {
    $expectedFrom = if ($Settings.expectedSource -eq 'reference_model') { "观察模块 $($Settings.observer) 中的参考模型" } else { '所列测试台位置的断言' }
    $seeds = if ($Trace.seeds.status -eq 'not_used') { '未使用' } else {
        @($Trace.seeds.values.Keys | ForEach-Object { "$_=$($Trace.seeds.values[$_])" }) -join ', '
    }
    $edgeColumn = if ($Settings.sampleEdges.Count -or $Settings.sampleEvents.Count) { ' VCD 核对位置 |' }
    $edgeDivider = if ($edgeColumn) { ' --- |' }
    $driveColumn = if ($Settings.driveEvent) { ' 输入驱动记录 |' }
    $driveDivider = if ($driveColumn) { ' --- |' }
    $captureColumn = if ($Report['captureEventsPath'] -or $Report.Contains('vcdCaptureChecks')) { ' DUT 读取输入 |' }
    $captureDivider = if ($captureColumn) { ' --- |' }
    $invariant = [Globalization.CultureInfo]::InvariantCulture
    $signedNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in $Settings['signedSignals']) {
        $null = $signedNames.Add($name)
        # The log reader admits an unqualified name only when exactly one selected pin has that leaf.
        $null = $signedNames.Add($name.Split('.')[-1])
    }
    $lines = @(
        '# 波形验收对照表', ''
        "公开用例 $($Report.case) 已通过原断言。VCD 时基为 $($Report.timescale)，表格时间以 ns 计。"
        "RTL 摘要为 $($Report.rtlSha256)。测试输入与原参数摘要为 $($Report.testInputSha256)。随机种子为 $seeds。"
        "输入取自驱动记录，实测输出取自采样记录。预期输出来自$expectedFrom。没有提供的预期值标为未指定。"
        if ($Settings['sourceAssertion']) {
            $source = if ($Report.engine -ceq 'modelsim') { 'ModelSim 原断言断点处的活动栈帧' } else { 'Icarus 编译后的断言右操作数' }
            "输入快照取自原赋值完成时，预期值取自$source。随机种子由配置声明。"
        }
        if ($Trace['terminalSample']) {
            $terminal = $Trace.terminalSample
            "末次断言 $($terminal.site) 的第 $($terminal.sequence) 次触发由 Icarus 原生回调记录。预期值来自 $($terminal.expectedSignal)，驱动时刻取自同次采样的 $($terminal.driveTickSignal)。"
        }
        if ($signedNames.Count) { "表格按位宽将 $($Settings.signedSignals -join '、') 的全确定位解释为二进制补码。含 X、Z 或部分未指定的向量保留逐位值。" }
        if ($Trace.maskedExpectedValues) {
            "预期向量中的 ? 表示该位未指定，X 和 Z 按原值核对。本次有 $($Trace.maskedExpectedValues) 个预期值含 ?，共 $($Trace.unspecifiedExpectedBits) 位。"
        }
        if ($Trace['handshakeWindows']) {
            '握手按首末采样之间每个指定时钟沿的沿前引脚统计。reset 表示该沿复位有效，indeterminate 表示四态引脚不足以确定是否交付。'
            foreach ($domain in $Trace.handshakeWindows.psbase.GetEnumerator()) {
                $window = $domain.Value
                if ($Settings.handshakes.named) {
                    "时钟域 $($domain.Key) 按 $($window.edge.signal) 的 $($window.edge.edge) 采样，共 $($window.rows.Count) 沿。"
                }
                foreach ($name in $window.counts.psbase.Keys) {
                    $n = $window.counts[$name]
                    "$name 确认交付 $($n.transfers) 次，未确定 $($n.indeterminate) 次。"
                    if ($window['holds'] -and $window.holds.Contains($name)) {
                        $hold = $window.holds[$name]
                        $masks = $window.settings.channels[$name]['payloadMasks']
                        if ($masks) {
                            foreach ($entry in $masks.GetEnumerator()) {
                                "$name 按 $($entry.Value.mask) 核对 $($entry.Key) 的有效字段，每字段 $($entry.Value.bitsPerLane) 位。字段从最低有效位按 0 起算。"
                            }
                        }
                        "$name 上一沿受背压后，本沿保持 $($hold.held) 次，违反 $($hold.violations) 次，未定 $($hold.indeterminate) 次，复位中止 $($hold.resetAborts) 次。窗口末沿待核对状态为 $($hold.pending)。"
                        $runs = $hold.runs
                        if ($runs.total) {
                            $peak = $runs.longest
                            $startNs = ($peak.fromTick*$TickNs).ToString('0.######',$invariant)
                            $lastNs = ($peak.lastTick*$TickNs).ToString('0.######',$invariant)
                            $endLabel = @{transfer='交付'; reset='复位中止'; cancelled='协议撤销'; withdrawn='撤回有效信号'; uncertain='条件未定'; windowEnd='窗口结束'}
                            "$name 累计受阻 $($hold.stalledEdges) 拍，共 $($runs.total) 段。最长连续受阻 $($peak.edges) 拍（$startNs ns 至 $lastNs ns），结束原因是$($endLabel[$peak.ending])。"
                            if ($runs.longestHeldToTransfer) {
                                $verified = $runs.longestHeldToTransfer
                                $endNs = ($verified.endTick*$TickNs).ToString('0.######',$invariant)
                                "$name 按配置的保持规则核对至交付共 $($runs.heldToTransfer) 段，最长 $($verified.edges) 拍，在 $endNs ns 交付。"
                            } else { "$name 尚无核对通过并完成交付的受阻段。" }
                        }
                        $cancel = $window.settings.channels[$name]['holdCancellation']
                        if ($cancel) {
                            "$name 按上一受阻沿的 $($cancel.stalled.signal)=$($cancel.stalled.active) 及本沿的 $($cancel.withdrawal.signal)=$($cancel.withdrawal.active) 确认撤销 $($hold.cancellations) 次。"
                        }
                        $permissions = $window.settings.channels[$name]['payloadChangeWhen']
                        if ($permissions) {
                            foreach ($entry in $permissions.GetEnumerator()) {
                                "$name 在上一受阻沿 $($entry.Value.signal)=$($entry.Value.active) 时允许 $($entry.Key) 改变。"
                            }
                            "$name 在 $($hold.allowedPayloadChangeEdges) 个采样沿观察到允许的载荷变化。"
                        }
                        if ($hold.firstViolation) {
                            $v = $hold.firstViolation
                            $from = ($v.fromTick*$TickNs).ToString('0.######',$invariant)
                            $to = ($v.tick*$TickNs).ToString('0.######',$invariant)
                            $diff = @(foreach ($change in $v.changes.GetEnumerator()) {
                                $lanes = if ($change.Value.Contains('lanes')) { "（字段 $($change.Value.lanes -join '、')）" }
                                "$($change.Key)$lanes $($change.Value.before) → $($change.Value.after)"
                            }) -join '，'
                            "$name 首次违反发生于 $from ns 至 $to ns 的两个采样沿，$diff。"
                        }
                    }
                }
            }
            '[逐拍握手及原始引脚](handshakes.json)'
        }
        if ($Trace['i2sWindow']) {
            $serial = $Trace.i2sWindow
            "I²S 输入按 $($serial.counts.edges) 个 BCLK 采样沿的沿前引脚解码。收到 $($serial.counts.left) 个完整左声道字和 $($serial.counts.right) 个完整右声道字，时隙长度异常 $($serial.counts.lengthMismatches) 次，中断 $($serial.counts.interruptedSlots) 次。"
            if ($serial.counts.Contains('publicationChecks')) {
                "已按原输入驱动关联核对 $($serial.counts.publicationChecks) 次 DUT 发布。时隙记录包含对应的原输出检查。"
            }
            'WS 跳变沿的 SD 仍属于前一时隙。下表最多列出前 8 个完整字，按传输顺序保留 X/Z。DUT 输出在后面的原断言行核对。'
            ''
            '| 声道 | WS 开始 | MSB 采样 | 有效末位 | WS 结束 | SD 有效位 | SD 填充位 |'
            '| --- | --- | --- | --- | --- | --- | --- |'
            foreach ($word in $serial.words | Select-Object -First 8) {
                $times = @(foreach ($tick in $word.openingTick,$word.msbTick,$word.lastPayloadTick,$word.closingTick) {
                    ($tick * $TickNs).ToString('0.######', $invariant)
                })
                $padding = if ($word.paddingBits.Length) { $word.paddingBits } else { '无' }
                $channel = if ($word.wordSelect -ceq '0') { '左' } else { '右' }
                "| $channel | $($times[0]) ns | $($times[1]) ns | $($times[2]) ns | $($times[3]) ns | $($word.payloadBits) | $padding |"
            }
            ''
            '[完整 I²S 时隙、逐位采样时刻与中断记录](i2s-slots.json)'
        }
        if ($Trace['xgmiiWindow']) {
            $frames = $Trace.xgmiiWindow
            "XGMII 从确认握手的沿前引脚解码 $($frames.counts.frames) 个帧记录。FCS 匹配 $($frames.counts.matched) 个，不匹配 $($frames.counts.mismatch) 个，四态未定 $($frames.counts.indeterminate) 个。"
            ''
            '| 起始采样及 lane | 结束采样及 lane | 线上 FCS | 重算 FCS | FCS 状态 |'
            '| --- | --- | --- | --- | --- |'
            foreach ($frame in $frames.frames | Select-Object -First 8) {
                $start = ($frame.start.tick * $TickNs).ToString('0.######',$invariant)
                $end = ($frame.end.tick * $TickNs).ToString('0.######',$invariant)
                $endLane = if ($null -eq $frame.end.lane) { $frame.end.kind } else { "lane $($frame.end.lane)" }
                $received = if ($frame.fcs.received) { $frame.fcs.received } else { '未确定' }
                $computed = if ($frame.fcs.computed) { $frame.fcs.computed } else { '未确定' }
                "| $start ns lane $($frame.start.lane) | $end ns $endLane | $received | $computed | $($frame.fcs.status) |"
            }
            if ($frames['interpacketGaps']) {
                $gaps = $frames.interpacketGaps
                ''
                "XGMII 帧间隙计入 /T/ 并排除下一帧 /S/。确认全为 Idle 的间隙 $($gaps.counts.measured) 段，包含非 Idle 字节 $($gaps.counts.nonIdle) 段，无法确定长度 $($gaps.counts.unavailable) 段。下表最多列出前 12 段。"
                ''
                '| /T/ 采样及 lane | /S/ 采样及 lane | 字节时间 | Idle 字节 | 状态 | 首个异常位置 |'
                '| --- | --- | --- | --- | --- | --- |'
                foreach ($gap in $gaps.intervals | Select-Object -First 12) {
                    $terminate = ($gap.terminate.tick * $TickNs).ToString('0.######',$invariant)
                    $start = ($gap.start.tick * $TickNs).ToString('0.######',$invariant)
                    $octets = if ($null -eq $gap.octetTimes) { '未确定' } else { $gap.octetTimes }
                    $idle = if ($null -eq $gap.idleOctets) { '未确定' } else { $gap.idleOctets }
                    $note = if ($gap.blockedBy -or $gap.firstNonIdle) {
                        $site = if ($gap.blockedBy) { $gap.blockedBy } else { $gap.firstNonIdle }
                        $time = ($site.tick * $TickNs).ToString('0.######',$invariant)
                        $lane = if ($null -ne $site.lane) { " lane $($site.lane)" }
                        $reason = if ($site['reason']) { " $($site.reason)" }
                        "$time ns$lane$reason"
                    } else { '无' }
                    "| $terminate ns lane $($gap.terminate.lane) | $start ns lane $($gap.start.lane) | $octets | $idle | $($gap.status) | $note |"
                }
            }
            ''
            '[完整 XGMII 帧、FCS 字节位置与原始判决](xgmii-frames.json)'
        }
        if ($Trace['spiWindow']) {
            $spi = $Trace.spiWindow
            ''
            "SPI 模式 $($spi.settings.mode) 在 $($spi.sampleEdge) 采样，每字 $($spi.settings.wordBits) 位，位序 $($spi.settings.bitOrder)。观察到 $($spi.counts.frames) 次选中和 $($spi.counts.words) 个完整字。采样时刻内有变化的数据位以 ? 标记。"
            '| 片选开始 | 结束 | 完整字数 | 剩余位数 | 结束原因 |'
            '| --- | --- | --- | --- | --- |'
            foreach ($frame in $spi.frames | Select-Object -First 12) {
                $start = ($frame.selectTick * $TickNs).ToString('0.######',$invariant)
                $end = ($frame.endTick * $TickNs).ToString('0.######',$invariant)
                "| $start ns | $end ns | $($frame.wordCount) | $($frame.trailingBits.Length) | $($frame.endReason) |"
            }
            ''
            '| 字 | 首位采样 | 末位采样 | MOSI | MISO | 实测接收字和时刻 | 状态 |'
            '| --- | --- | --- | --- | --- | --- | --- |'
            foreach ($word in $spi.words | Select-Object -First 12) {
                $start = ($word.firstTick * $TickNs).ToString('0.######',$invariant)
                $end = ($word.completeTick * $TickNs).ToString('0.######',$invariant)
                $miso = if ($word['misoBits']) { $word.misoBits } else { '未指定' }
                $observed = if ($word['publication']) {
                    $pubTime = ($word.publication.tick * $TickNs).ToString('0.######',$invariant)
                    $drive = if ($word.publication['drive']) { " · 原驱动 #$($word.publication.drive.sequence)" }
                    "$($word.publication.dataBits) · $pubTime ns$drive"
                } else { '未配对' }
                $status = if ($word['publication']) { $word.publication.status } else { $word.state }
                "| $($word.index) | $start ns | $end ns | $($word.mosiBits) | $miso | $observed | $status |"
            }
            ''
            '[完整 SPI 片选、逐位采样和接收断言](spi-frames.json)'
        }
        if ($Trace['i2cWindow']) {
            $i2c = $Trace.i2cWindow
            ''
            "I²C 释放意图取自 $($i2c.settings.release.signal)=$($i2c.settings.release.value)，SCL 和 SDA 取自解析后的引脚。本次观察到 $($i2c.counts.releases) 次释放、$($i2c.counts.captured) 次采样和 $($i2c.counts.stretched) 次等待 SCL 升高。"
            if ($i2c.settings['peerHold']) {
                "对端拉低标记为 $($i2c.settings.peerHold.signal)=$($i2c.settings.peerHold.active)。逐比特记录包含本端释放和首次 SCL 高时的标记电平。"
            }
            '| 释放 SCL | 首次 SCL 高 | 等待时长 | 等待期间的低电平采样沿数 | DUT 采样 | 沿前 SDA | 原断言检查 | 预期 SDA | 实测 SDA |'
            '| --- | --- | --- | --- | --- | --- | --- | --- | --- |'
            foreach ($bit in $i2c.bits | Select-Object -First 12) {
                $times = @(foreach ($tick in $bit.releaseTick,$bit.highTick,$bit.waitTicks,$bit.captureTick,$bit.assertion.tick) {
                    if ($null -eq $tick) { '未指定' }
                    else { ($tick * $TickNs).ToString('0.######',$invariant) + ' ns' }
                })
                $sda = $bit['wireSda'] ?? '未指定'
                $expected = if ($bit.assertion.expectedSda -cin '0','1','X','Z') { $bit.assertion.expectedSda } else { '未指定' }
                $actual = $bit.assertion.actualSda ?? '未指定'
                "| $($times[0]) | $($times[1]) | $($times[2]) | $($bit.lowClockTicks.Count) | $($times[3]) | $sda | $($times[4]) | $expected | $actual |"
            }
            ''
            '[完整 I²C 等待、采样沿和原断言记录](i2c-bits.json)'
        }
        if ($Trace['orderedPipeline']) { Format-RtlOrderedPipeline $Trace.orderedPipeline $TickNs }
        if ($Trace['grayCrossings']) { Format-RtlGrayCrossings $Trace.grayCrossings $TickNs }
        if ($Trace['axisStream']) {
            $axis = $Trace.axisStream
            ''
            "AXI-Stream 按沿前握手核对了 $($axis.counts.matchedBytes) 个有效字节和 $($axis.counts.matchedEnds) 个帧尾。输出空尾拍 $($axis.counts.outputEmptyEnds) 次，复位清理 $($axis.counts.discardedOnReset) 个待发事件。"
            "发现 $($axis.counts.mismatched) 个不匹配和 $($axis.counts.unexpected) 个额外输出，结束时仍有 $($axis.counts.pendingAtEnd) 个待发事件。"
            if ($axis.indeterminate.Count) {
                $gap = $axis.indeterminate[0]
                $gapTime = ($gap.tick * $TickNs).ToString('0.######',$invariant)
                "首次无法配对在 $gapTime ns，原因为 $($gap.reason)。未配对的输入握手 $($axis.counts.unpairedInputTransfers) 次，输出握手 $($axis.counts.unpairedOutputTransfers) 次。"
            }
            if ($axis.pending.Count) {
                "最早待发事件为 $(Format-RtlAxisToken $axis.pending[0] $TickNs)。"
            }
            ''
            '| 输入握手与预期事件 | 输出握手与实测事件 | 结果 |'
            '| --- | --- | --- |'
            $matches = @($axis.comparisons | Select-Object -First 12)
            if ($axis.firstDifference -and $matches -notcontains $axis.firstDifference) { $matches += $axis.firstDifference }
            foreach ($match in $matches) {
                $source = Format-RtlAxisToken $match.expected $TickNs
                $sink = Format-RtlAxisToken $match.actual $TickNs
                "| $source | $sink | $($match.status) |"
            }
            ''
            '[完整 AXI-Stream 字节、帧尾与复位记录](axis-stream.json)'
        }
        if ($Trace['uartWindow']) {
            $uart = $Trace.uartWindow
            ''
            "UART 8N1 按已知位周期 $($uart.settings.bitPeriodNs) ns，从实际下降沿计算各位中心。观察到 $($uart.counts.falseStarts) 次短起始脉冲、$($uart.counts.framingErrors) 个低停止位、$($uart.counts.valid) 个确定字节。接收值取自原断言检查时刻。"
            '| 起始下降沿 | 线端判决时刻 | 线端数据（LSB 先到） | 线端判决 | 实测字节和采样时刻 | 配对结果 |'
            '| --- | --- | --- | --- | --- | --- |'
            foreach ($frame in $uart.frames | Select-Object -First 12) {
                $start = ($frame.startTick * $TickNs).ToString('0.######',$invariant)
                $end = ($frame.decisionTick * $TickNs).ToString('0.######',$invariant)
                $bits = if ($frame.wireBits) { $frame.wireBits } else { '未指定' }
                $observed = if ($frame.publication) {
                    $at = ($frame.publication.tick * $TickNs).ToString('0.######',$invariant)
                    "$($frame.publication.dataBits) · $at ns"
                } else { '无配对记录' }
                $result = if ($frame.publication) { $frame.publication.status } else { '—' }
                "| $start ns | $end ns | $bits | $($frame.status) | $observed | $result |"
            }
            if ($uart.receiver) {
                ''
                "从接收器时钟上升沿读取采样状态和使能。共观察到 $($uart.counts.receiverFrames) 次检测和 $($uart.counts.receiverTimingViolations) 处采样周期偏差。"
                '| 线端起始 | 接收器检测 | 起始位复查 | 检测至复查（时钟周期） | 接收器停止位采样 | 原断言检查 |'
                '| --- | --- | --- | --- | --- | --- |'
                foreach ($receiverFrame in $uart.receiver.frames | Select-Object -First 12) {
                    $first = $receiverFrame.samples | Where-Object phase -CEQ 'start' | Select-Object -First 1
                    $stop = $receiverFrame.samples | Where-Object phase -CEQ 'stop' | Select-Object -First 1
                    $nominal = if ($receiverFrame.nominalFrame) { $uart.frames[$receiverFrame.nominalFrame-1] }
                    $ticks = @($receiverFrame.wireStartTick,$receiverFrame.detectTick,
                        $(if ($first) { $first.tick }),$(if ($stop) { $stop.tick }),
                        $(if ($nominal -and $nominal.publication) { $nominal.publication.tick }))
                    $rendered = @(foreach ($tick in $ticks) {
                        if ($null -eq $tick) { '未指定' }
                        else { ($tick * $TickNs).ToString('0.######',$invariant) + ' ns' }
                    })
                    $cycles = if ($first) { "$($first.cycles) / $($first.expectedCycles)" } else { '未指定' }
                    "| $($rendered[0]) | $($rendered[1]) | $($rendered[2]) | $cycles | $($rendered[3]) | $($rendered[4]) |"
                }
            }
            ''
            '[完整 UART 逐位采样、复位和接收对照](uart-frames.json)'
        }
        if ($Trace['ramTransactions']) {
            $ram = $Trace.ramTransactions
            ''
            "根据已接受的写入和 $($Settings.ramTransactions.readDuringWrite) 策略推导预期数据。已配对 $($ram.counts.paired) 个 RAM 响应，匹配 $($ram.counts.matched) 个，失配 $($ram.counts.mismatched) 个，预期未指定 $($ram.counts.unavailable) 个。下表列出前 12 个读请求。"
            if ($ram['layout']) {
                $layout = $ram.layout
                "写数据含 $($layout.writeLanes) 个 lane，读数据含 $($layout.readLanes) 个 lane，每个 lane 有 $($layout.bitsPerLane) 位。字地址按较宽端口的字计数，窄端口的低位选择字内位置。"
            }
            if ($Settings.ramTransactions.write['mask']) {
                "写掩码从最低有效位开始对应 lane 0，每个 lane 有 $($Settings.ramTransactions.write.bitsPerLane) 位。全零写掩码 $($ram.counts.maskedOffWrites) 次。"
            }
            $trackCapture = $Settings.ramTransactions.readDuringWrite -ceq 'no_change'
            if ($trackCapture) {
                "读输出保持 $($ram.counts.heldCaptures) 次，捕获动作未确定 $($ram.counts.uncertainCaptures) 次。保持的值取自此前的读捕获或声明的复位值。"
            }
            $ramOutputHeader = if ($trackCapture) { ' 读输出来源 |' } else { '' }
            $ramOutputDivider = if ($trackCapture) { ' --- |' } else { '' }
            '| 请求采样 | 地址 | 标签 | 写入来源 | 预期数据 | 响应采样 | 实测数据 | 状态 |' + $ramOutputHeader
            '| --- | --- | --- | --- | --- | --- | --- | --- |' + $ramOutputDivider
            foreach ($transaction in $ram.transactions | Select-Object -First 12) {
                $time = ($transaction.requestTick * $TickNs).ToString('0.######',$invariant)
                $origin = if ($transaction.expected.origin -and !$ram['layout']) {
                    ($transaction.expected.origin.tick * $TickNs).ToString('0.######',$invariant) + ' ns'
                } elseif ($transaction.expected['lanes']) {
                    @(foreach ($lane in $transaction.expected.lanes) {
                        $laneTime = if ($null -ne $lane.writeTick) {
                            ($lane.writeTick * $TickNs).ToString('0.######',$invariant) + ' ns'
                        } else { '未确定' }
                        if ($ram['layout'] -and $null -ne $lane['writeLane']) {
                            "读 lane $($lane.lane) · $laneTime 写 lane $($lane.writeLane)"
                        } else { "lane $($lane.lane) · $laneTime" }
                    }) -join '，'
                } else { '未确定' }
                $tag = if ($transaction.tagBits) { $transaction.tagBits } else { '未指定' }
                $expected = if ($null -ne $transaction.expected.dataBits) { $transaction.expected.dataBits }
                    elseif ($transaction.expected['lanes']) {
                        @(foreach ($lane in $transaction.expected.lanes) {
                            $value = if ($null -ne $lane.dataBits) { $lane.dataBits } else { '未指定 (' + $lane.reason + ')' }
                            "lane $($lane.lane)=$value"
                        }) -join '，'
                    }
                    else { '未指定 ('+$transaction.expected.reason+')' }
                $responseTime = if ($transaction.response) { ($transaction.response.tick * $TickNs).ToString('0.######',$invariant) + ' ns' }
                    else { '未交付' }
                $actual = if ($transaction.response) { $transaction.response.dataBits } else { '未观测' }
                $state = if ($transaction.response) {
                    if ($transaction.response.tagStatus -ceq 'mismatch') { $transaction.response.dataStatus + '，标签失配' }
                    else { $transaction.response.dataStatus }
                } else { $transaction.state + ' (' + $transaction.end.reason + ')' }
                $address = $transaction.addressBits
                if ($transaction['selectorBits']) { $address += " (字 $($transaction.wordAddressBits)，低位 $($transaction.selectorBits))" }
                $ramOutputColumn = if ($trackCapture) {
                    $readCapture = $transaction.capture
                    $description = switch -CaseSensitive ($readCapture.action) {
                        'captured' { '本次读捕获' }
                        'uncertain' { '捕获动作未确定' }
                        'held' {
                            if (!$readCapture.source) { '保持，来源未指定' } else {
                                $sourceTime = ($readCapture.source.tick * $TickNs).ToString('0.######',$invariant)
                                switch -CaseSensitive ($readCapture.source.kind) {
                                    'read' { "保持 $sourceTime ns 的读捕获，地址 $($readCapture.source.addressBits)" }
                                    'reset' { "保持 $sourceTime ns 的复位输出" }
                                    default { "保持 $sourceTime ns 后的读输出，捕获来源未确定" }
                                }
                            }
                        }
                    }
                    " $description |"
                } else { '' }
                "| $time ns | $address | $tag | $origin | $expected | $responseTime | $actual | $state |$ramOutputColumn"
            }
            ''
            '[完整 RAM 请求、写入来源与四态响应](ram-transactions.json)'
        }
        if ($driveColumn) {
            "原测试台每次驱动输入后，探针保存当次输入和序号。同一次回放共核对 $($Report.vcdDriveChecks) 次驱动。"
            '[输入驱动记录及 VCD 信号](drive-events.json)'
        }
        if ($captureColumn) {
            "原 RTL 过程共激活 $($Report.vcdCaptureChecks) 次，在过程开始时核对 $($Report.vcdCaptureValueChecks) 项引脚值。事务归属以断言处的计分板序号为据。"
            if ($Report.Contains('vcdCaptureCauseChecks')) {
                "在原进程开始等待和恢复执行之间记录了 $($Report.vcdCaptureCauseCandidates) 条符合敏感表的转换。共 $($Report.vcdAmbiguousCaptures) 次激活有多个候选。引脚值取自 Icarus 实际执行该过程的时刻。"
            }
            '[原 RTL 过程的采样记录](input-captures.json)'
        }
        if ($Settings.sampleEvents.Count) {
            $sampleMethod = if ($Settings['sourceAssertion'] -and $Report.engine -ceq 'modelsim') { 'ModelSim 在原比较前读取 DUT 和预期操作数' }
                elseif ($Settings['sourceAssertion']) { 'Icarus 在原比较指令执行前读取 DUT 和预期操作数' }
                elseif ($Report.engine -ceq 'modelsim') { 'ModelSim 在原断言执行前读取 DUT' }
                else { 'Icarus 在原测试台事件触发时读取 DUT' }
            "按各行的采样位置核对了 $($Report.vcdValueChecks) 项值。$sampleMethod，共核对 $($Report.vcdEventChecks) 次事件。VCD 同时保存 DUT 原值与各槽位的采样值。"
            '[同一次回放的断言事件记录](event-samples.json)'
            if ($HasStartupEvents) { '[0 ns 的 ModelSim 原生事件列表](startup-events.lst)' }
        } elseif ($edgeColumn) {
            "输出按各行标注的位置核对，共 $($Report.vcdValueChecks) 项值、$($Report.vcdEdgeChecks) 次时钟沿。沿前值取该 VCD 时刻开始前的稳定值，断言实测值取同次采样日志。"
        } elseif ($Report.verifyVcd) { "表中实测输出已与同次 VCD 的时间步结算值核对。输入和输出共核对 $($Report.vcdValueChecks) 项值。" }
        '[同一次回放的采样日志](../replay/simulate.stdout.log)', ''
        "| 场景 | 输入驱动时刻 | 输出采样时刻 | DUT 输入 | 预期输出 | 实测输出 | 测试台位置 |$edgeColumn$driveColumn$captureColumn"
        "| --- | --- | --- | --- | --- | --- | --- |$edgeDivider$driveDivider$captureDivider"
    )
    $rows = foreach ($sample in $Trace.samples) {
        $drive = ([decimal]$sample.driveTick * $TickNs).ToString('0.######', $invariant)
        $time = ([decimal]$sample.sampleTick * $TickNs).ToString('0.######', $invariant)
        $inputs = Format-RtlWaveformAcceptanceValues $sample.inputs @($sample.inputs.Keys) $signedNames
        $expected = Format-RtlWaveformAcceptanceValues $sample.expected @($sample.actual.Keys) $signedNames
        $actual = Format-RtlWaveformAcceptanceValues $sample.actual @($sample.actual.Keys) $signedNames
        $location = $sample.location.Replace('|', '\|')
        $row = "| $($sample.scene) | $drive ns | $time ns | $inputs | $expected | $actual | $location |"
        if ($edgeColumn) {
            $edge = $Settings.sampleEdges[$sample.site]
            $view = if ($sample.Contains('compiledDriveSequence')) { "原断言 #$($sample.eventOrdinal)，槽位 $($sample.eventSlot)" }
                elseif ($sample.Contains('eventSlot')) { "$($Settings.sampleEvents[$sample.site].trigger) 事件 #$($sample.eventOrdinal)，槽位 $($sample.eventSlot)" }
                elseif ($edge) { "$($edge.signal) $($edge.edge) 沿前" } else { '时间步结算后' }
            if ($sample['eventRecord'] -and $sample.eventRecord['pulseSource'] -ceq 'modelsim_list') { $view += '，原生事件列表' }
            $row += " $view |"
        }
        if ($driveColumn) {
            $binding = $sample.driveBinding
            $row += " #$($binding.sequence)，槽位 $($binding.slot)，$($binding.location.Replace('|','\|')) |"
        }
        if ($captureColumn) {
            $at = $sample.driveBinding['capture']
            if ($at) {
                $edgeTime = ([decimal]$at.tick * $TickNs).ToString('0.######',$invariant)
                if ($at['cause']) {
                    $description = ($at.cause.candidates | ForEach-Object { "$($_.signal) $($_.edge) ($($_.from)→$($_.to))" }) -join '、'
                    if ($at.cause.status -ceq 'multiple') { $description = "多个候选，唯一唤醒来源未确定：$description" }
                } else { $description = "$($at.signal) $($at.edge)" }
                $row += " $edgeTime ns，$description，$($at.location.Replace('|','\|')) |"
            } else { $row += ' — |' }
        }
        $row
    }
    $text = $lines + $rows
    if ($Report['vcdSettledDifferenceSamples']) {
        $text += @('', '## 同一时刻内变化的输出', '',
            '下表列出断言采样后，在同一仿真时刻结束时引脚值有差异的信号。GTKWave 中可用 event-samples.json 的 sampledSignals 找到原断言采样轨迹。', '',
            '| 断言时刻 | 断言事件 | 原断言实测 | 同时刻结束时的 VCD 引脚值 |', '| --- | --- | --- | --- |')
        $text += @(foreach ($sample in $Trace.samples) {
            $event = $sample['eventRecord']
            if (!$event -or !$event['settledDifferences']) { continue }
            $names = @($event.settledDifferences.Keys)
            $sampled = Format-RtlWaveformAcceptanceValues $event.values $names $signedNames
            $settled = Format-RtlWaveformAcceptanceValues $event.settledDifferences $names $signedNames
            $time = ([decimal]$event.tick * $TickNs).ToString('0.######',$invariant)
            "| $time ns | $($event.trigger) #$($event.sequence) | $sampled | $settled |"
        })
    }
    [IO.File]::WriteAllLines($Path, [string[]]$text)
}

function Export-RtlWaveformAcceptance($Project, $Summary, [string]$Baseline, [System.Collections.IDictionary]$Overrides,
                                      [string]$Compiler, [string]$Simulator, [int]$TimeoutSeconds) {
    $settings = $Project.WaveformAcceptance
    $result = New-RtlWaveformAcceptanceReport $settings
    $Summary.waveformAcceptance = $result
    $suite = Get-RtlPublicSuite $Project $settings.regression
    $result.top = $suite.Top
    $engine = $suite.Simulator.engine
    $result.engine = $engine
    $modelSimSource = $settings.sourceAssertion -and $engine -ceq 'modelsim'
    $captureSites = @($settings.sampleEvents.Values | Where-Object { $_['driveCaptureEdge'] })
    $phase = 'export_error'
    $vcd = $null
    try {
        Assert-RtlCheckActive
        Write-RtlProgress "Exporting verified waveform for '$($settings.case)'..." 'waveform-acceptance'
        $directory = Join-Path $Summary.runDirectory 'waveform-acceptance'
        $replayDirectory = Join-Path $directory 'replay'
        $work = Join-Path $replayDirectory 'work'
        $replayInputs = @($suite.InputFiles) + @(if ($settings.observer) { $settings.observer })
        Copy-RtlInputs $suite $Baseline $work -Files $replayInputs
        if ($Overrides) { Write-RtlFiles $work $Overrides }
        $result.rtlFiles = @($suite.Sources)
        $result.testInputFiles = @($suite.Testbenches + $suite.SimulationSources + $suite.SupportFiles | Sort-Object -Unique)
        $result.rtlSha256 = Get-RtlInputDigest $work $result.rtlFiles
        if ($settings.observer) { $result.observerSha256 = (Get-FileHash -LiteralPath (Join-Path $work $settings.observer)).Hash }
        $result.testParameters = if ($engine -ceq 'modelsim') {
            [ordered]@{
                compile = @(Get-RtlModelSimCompileArguments $suite '<modelsim.ini>')
                simulate = @(Get-RtlModelSimRunArguments $suite '<modelsim.ini>' '<test-script>')
                passMarker = $suite.PassMarker; engine = $engine
            }
        } else {
            [ordered]@{
                compile = @(Get-RtlCompileArguments $suite '<program>')
                simulate = @(Get-RtlVvpArguments $suite '<program>')
                passMarker = $suite.PassMarker; engine = $engine
            }
        }
        $testInputs = [ordered]@{
            fileDigest = Get-RtlInputDigest $work $result.testInputFiles
            parameters = $result.testParameters
        } | ConvertTo-Json -Depth 6 -Compress
        $result.testInputSha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($testInputs)))
        $frozen = @($replayInputs | Sort-Object -Unique)
        $fingerprint = Get-RtlInputDigest $work $frozen
        if (-not $fingerprint) { throw 'Could not bind the waveform replay to its input snapshot.' }
        $phase = 'invalid_evidence'
        if ($settings.sourceAssertion) {
            foreach ($seed in $settings.sourceAssertion.values.GetEnumerator()) {
                if ("+$($seed.Key)=$($seed.Value)" -cnotin $result.testParameters.simulate) {
                    throw "Declared random seed '$($seed.Key)' is absent from the original simulation arguments."
                }
            }
        }
        $locations = Get-RtlWaveformAcceptanceLocations $settings $work

        $probe = 'rtlcheck_accept_' + [guid]::NewGuid().ToString('N')
        $limit = 32MB
        $events = if ($settings.sampleEvents.Count -or $settings.driveEvent) {
            $sites = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            if ($settings.driveEvent) {
                $drive = $settings.driveEvent
                if ($settings.sourceAssertion) {
                    $drive.compiledRole = 'drive'
                    if (!$modelSimSource) { $drive.trigger = "$probe.original_drive" }
                }
                $sites.Add('@drive', $drive)
            }
            foreach ($id in $settings.sampleEvents.Keys) {
                $site = $settings.sampleEvents[$id]
                if ($settings.sourceAssertion) {
                    $site.compiledRole = 'assertion'
                    if (!$modelSimSource) {
                        $site.trigger = if ($settings.sampleEvents.PSBase.Count -eq 1) { "$probe.original_assertion" }
                            else { "$probe.original_assertion_$($sites.PSBase.Count)" }
                    }
                }
                $sites.Add($id, $site)
                if ($site.driveCaptureEdge) {
                    $clock = $site.driveCaptureEdge
                    $paths = @($settings.driveEvent.signals)
                    if ($clock.signal -cnotin $paths) { $paths += $clock.signal }
                    if ($clock['async'] -and $clock.async.signal -cnotin $paths) { $paths += $clock.async.signal }
                    $slots = if ($clock['slots']) { [int]$clock.slots } else { 1 }
                    if ([long]$slots * ($paths.Count + 4) * 20 -gt $limit) { throw 'driveCaptureEdge.slots exceeds the 32 MiB capture limit.' }
                    $trigger = if ($engine -ceq 'modelsim') { $clock.signal } else { "$probe.clock_capture_$($sites.Count)" }
                    $sites.Add("@capture/$id", @{captureFor=$id; clock=$clock; trigger=$trigger
                        signals=$paths; capture=$paths; slots=$slots})
                }
            }
            New-RtlWaveformEventProbe $sites $probe -ModelSim:($engine -ceq 'modelsim')
        }
        if ($settings.sourceAssertion) { $events.seedValues = $settings.sourceAssertion.values }
        $source = if ($engine -ceq 'icarus' -and $events -and ($events.compiledAssertions -or ($events.sites.Values | Where-Object { $_['sources'] -or $_['captureFor'] }))) {
            @{plan=$events; locations=$locations}
        }
        $dumpSignals = @($settings.signals)
        $eventBody = ''
        $assertionCommands = $null
        if ($events) {
            $dumpSignals = @($dumpSignals + $events.dump.ToArray() | Sort-Object -Unique -CaseSensitive)
            $eventBody = $events.lines -join [Environment]::NewLine
        }
        if ($engine -ceq 'icarus') {
            $probeText = @"
module $probe;
    $eventBody
    initial begin
        `$dumpfile("../waveform.vcd");
        `$dumplimit($limit);
        `$dumpvars(1, $($dumpSignals -join ', '));
    end
endmodule
"@
            [IO.File]::WriteAllText((Join-Path $replayDirectory 'probe.sv'), $probeText)
        }
        if ($events -and $engine -ceq 'modelsim') {
            $assertionCommands = @(if ($modelSimSource) {
                New-RtlModelSimSourceAssertionPlan $events $settings $locations $suite $work
            } else { New-RtlModelSimAssertionPlan $events $settings $locations $work })
            $nativePins = @($events.sites.Values | ForEach-Object { if ($_['sensitivityPins']) { $_.sensitivityPins } } | Sort-Object -Unique -CaseSensitive)
            $dumpSignals = @($dumpSignals + $nativePins | Sort-Object -Unique -CaseSensitive)
            foreach ($pin in $nativePins) {
                if ($pin -cnotin $settings.signals) { $events.view.Add($pin) }
            }
            [IO.File]::WriteAllLines((Join-Path $work "$probe.sv"), [string[]](@("module $probe;") + $events.lines.ToArray() + @('endmodule')))
        } elseif ($events) {
            $phase = 'probe_unavailable'
            $result.eventProbeBuild = Build-RtlWaveformEventModule $Compiler $replayDirectory $TimeoutSeconds
            $nativeModule = Join-Path $replayDirectory 'event-probe/rtl_event.vpi'
            if ($result.eventProbeBuild.timedOut -or $result.eventProbeBuild.exitCode -ne 0 -or
                -not [IO.File]::Exists($nativeModule)) {
                throw "Icarus could not build the assertion event probe with iverilog-vpi and its C compiler. See $($result.eventProbeBuild.stderr)"
            }
            $result.eventProbeBuild.modulePath = $nativeModule
            $result.eventProbeBuild.moduleSha256 = (Get-FileHash -LiteralPath $nativeModule).Hash
            $result.eventProbeBuild.sourceSha256 = (Get-FileHash -LiteralPath (Join-Path $replayDirectory 'event-probe/rtl_event.c')).Hash
        }
        $phase = 'replay_failed'
        $replay = if ($engine -ceq 'modelsim') {
            $captureSuite = $suite.Clone()
            $captureSuite.Waveform = @{signals=$dumpSignals}
            $tops = @(if ($settings.observerTop) { $settings.observerTop })
            $sources = @(if ($settings.observer) { "./$($settings.observer)" })
            $finish = if ($modelSimSource) { 'rtl_source_finish' } else { 'rtl_event_finish_startup' }
            if ($assertionCommands) { $tops += $probe; $sources += "./$probe.sv" }
            Invoke-RtlModelSimCheck $captureSuite $work $replayDirectory $TimeoutSeconds 'waveform.vcd' $tops $sources `
                -CaptureEnd -AssertionCommands $assertionCommands -DebugDataflow:([bool]$captureSites.Count) -AssertionFinish $finish `
                -PreferBatchReplay:$modelSimSource
        } else {
            $tops = @(if ($settings.observerTop) { $settings.observerTop }) + @($probe)
            $sources = @(if ($settings.observer) { "./$($settings.observer)" }) + @('../probe.sv')
            Invoke-RtlIcarusCheck $suite $work $replayDirectory $Compiler $Simulator $TimeoutSeconds $tops $sources -AssertionEvents:([bool]$events) -WaveformSource $source
        }
        $result.compile = $replay.compile
        $result.simulate = $replay.simulate
        if ($replay['modelsimReplayMode']) { $result.modelsimReplayMode = $replay.modelsimReplayMode }
        $result.samplingLogPath = if ($replay.simulate) { $replay.simulate.stdout }
        if ($replay.status -ne 'passed') {
            $result.status = if ($replay.stage -eq 'compile') { 'compile_failed' } else { 'replay_failed' }
            $result.diagnostic = $replay.diagnostic
            return
        }
        $phase = 'invalid_evidence'
        if ((Get-RtlInputDigest $work $frozen) -cne $fingerprint) { throw 'A replay input changed during simulation.' }
        $sourceCounts = if ($modelSimSource) { Read-RtlModelSimSourceCompletion $events $result.samplingLogPath }
        if ($replay['wlfConversion']) { $result.wlfConversion = $replay.wlfConversion }
        if ($replay['wlfConversionError']) {
            $phase = 'export_error'
            throw $replay.wlfConversionError
        }
        $vcd = Join-Path $replayDirectory 'waveform.vcd'
        if ($engine -ceq 'modelsim') {
            $name = if ($replay['startupVcd']) { $replay.startupVcd } else { 'waveform.vcd' }
            $nativeVcd = Join-Path $work $name
            if ([IO.File]::Exists($nativeVcd)) {
                if ($replay['startupVcd']) { [IO.File]::Copy($nativeVcd, $vcd) }
                else { [IO.File]::Move($nativeVcd, $vcd) }
            }
        }
        if (-not [IO.File]::Exists($vcd)) { throw 'The passing replay did not produce its VCD.' }
        if ($source) {
            if ($source['error']) { throw $source.error }
            $program = $source.program
            if ((Get-FileHash -LiteralPath $program.originalPath).Hash -cne $program.originalSha256 -or
                (Get-FileHash -LiteralPath $program.replayPath).Hash -cne $program.replaySha256) { throw 'An Icarus replay program changed during simulation.' }
            $result.sourceProgram = $program
        }
        if ([IO.FileInfo]::new($vcd).Length -ge $limit -or
            (Select-String -LiteralPath @($replay.simulate.stdout, $replay.simulate.stderr) -Pattern '^WARNING: Dump file limit' -Quiet)) {
            $result.status = 'capture_limit'
            $result.diagnostic = 'The replay reached the 32 MiB waveform limit.'
            return
        }
        $eventTriggers = if ($events -and !$modelSimSource) {
            $events.sites.Values | Where-Object { $engine -cne 'modelsim' -or !$_['captureFor'] } | ForEach-Object { $_.trigger }
        }
        $startupWlf = [bool]$replay['startupVcd']
        if ($startupWlf) { $dumpSignals = @($dumpSignals | Where-Object { $_ -cnotin $eventTriggers }) }
        $capture = Read-RtlWaveformAcceptanceVcd $vcd $dumpSignals $eventTriggers -TrackEventPulses:([bool]$assertionCommands -and !$startupWlf)
        if ($startupWlf) { Expand-RtlModelSimStartupVcdValues $events $capture $result.samplingLogPath $vcd }
        $publicVcd = $capture
        if ($events) {
            $publicVars = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
            foreach ($name in $settings.signals) { $publicVars.Add($name, $capture.variables[$name]) }
            $publicVcd = @{ variables = $publicVars; lastTick = $capture.lastTick }
        }
        $hasTerminalSample = $events -and $events.hasTerminalSample
        $trace = if ($settings.sourceAssertion) {
            @{samples=@(); driveSamples=[Collections.Generic.List[object]]::new(); drivesByTick=[Collections.Generic.Dictionary[ulong,object]]::new();
                nativeDrives=$true; maskedExpectedValues=0; unspecifiedExpectedBits=0; seeds=$settings.sourceAssertion}
        } else { Read-RtlWaveformAcceptanceLog $result.samplingLogPath $publicVcd $locations $engine -AllowTerminalSample:$hasTerminalSample }
        $startupList = if ($assertionCommands) { Join-Path $work 'waveform.vcd.startup.lst' }
        $hasStartupEvents = $false
        if ($events) {
            $bindings = if ($assertionCommands -and !$modelSimSource) {
                Confirm-RtlModelSimAssertionEvents $events $capture $result.samplingLogPath $vcd $startupList -StartupWlf:$startupWlf
            }
            if ($hasTerminalSample -and -not $source) { Confirm-RtlWaveformEventBindings $events $locations (Join-Path $replayDirectory 'simulation.vvp') }
            $nativeRecords = @(Read-RtlWaveformEventEvidence $events $trace $capture $publicVcd.variables $result.samplingLogPath $vcd)
            if ($modelSimSource) {
                foreach ($id in $events.sites.Keys) {
                    if ($sourceCounts[$id] -ne $events.sites[$id].sampleCount) {
                        throw "ModelSim source breakpoint totals differ from the verified VCD samples for '$id'."
                    }
                }
            } elseif ($assertionCommands) {
                foreach ($id in $events.sites.Keys) {
                    if ([int]$bindings.counts[$id] -ne $events.sites[$id].sampleCount) { throw "ModelSim event breakpoint and sample counts differ for '$id'." }
                }
            }
            elseif (-not $source -and -not $hasTerminalSample) { Confirm-RtlWaveformEventBindings $events $locations (Join-Path $replayDirectory 'simulation.vvp') }
            for ($i = 0; $i -lt $nativeRecords.Count; $i++) {
                $sample = $nativeRecords[$i]
                $site = $events.sites[$sample.site]
                if (-not $site['sources'] -and -not $site['captureFor']) { $sample.triggerLocation = $site.triggerLocation }
                if ($bindings) {
                    if ($settings.driveEvent) {
                        $bound = $bindings.records[$i]
                        if ($bound.site -cne $sample.site -or $bound.tick -ne $sample.tick -or $bound.sequence -ne $sample.sequence -or
                            $bound.sourceCode -ne [int]$sample['sourceCode']) {
                            throw 'The ModelSim native sample order differs from the original breakpoint order.'
                        }
                        if ($sample.site -ceq '@drive') { $sample.valueBeforeWrite = $bound.valueBeforeWrite }
                    }
                    $sample.pulseSource = if ($site['captureFor']) { 'modelsim_process_breakpoint' }
                        elseif ($sample.tick -eq 0) { 'modelsim_list' } else { 'modelsim_vcd' }
                    if ($sample.pulseSource -ceq 'modelsim_list' -or ($sample['cause'] -and $sample.cause['source'] -ceq 'modelsim_list')) {
                        $hasStartupEvents = $true
                    }
                }
            }
            if ($settings.driveEvent) {
                $nativeBindings = if ($bindings) { $bindings.records }
                Connect-RtlWaveformDriveEvents $events $trace $nativeBindings
            }
            $eventSamples = @($nativeRecords | Where-Object { -not $_.site.StartsWith('@') })
        }
        if (-not $trace.samples.Count) { throw 'The replay has no accepted assertion sample.' }
        if ($settings.verifyVcd) {
            $windows = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            if ($settings.handshakes) {
                foreach ($entry in $settings.handshakes.domains.psbase.GetEnumerator()) {
                    $domain = $entry.Value
                    $label = if ($settings.handshakes.named) { $entry.Key }
                    $windows.Add($entry.Key,(New-RtlHandshakeWindow $domain $settings.sampleEdges[$domain.location] $trace $capture $label))
                }
            }
            $serial = if ($settings['i2s']) {
                New-RtlI2sWindow $settings.i2s $settings.sampleEdges[$settings.i2s.location] $trace $capture
            }
            $spi = if ($settings['spi']) { New-RtlSpiWindow $settings.spi $capture }
            $uart = if ($settings['uart']) { New-RtlUartWindow $settings.uart $capture }
            $i2c = if ($settings['i2c']) { New-RtlI2cWindow $settings.i2c $capture }
            $gray = @(foreach ($rule in $settings['grayCrossings']) {
                New-RtlGrayWindow $rule $settings.sampleEdges $trace $capture
            })
            $checked = Confirm-RtlWaveformAcceptanceVcd $vcd $capture $trace $settings.sampleEdges $publicVcd.variables @($windows.psbase.Values) $serial $spi $uart $i2c -GrayWindows $gray
            if ($gray.Count) { $trace.grayCrossings = @(foreach ($path in $gray) { Complete-RtlGrayWindow $path }) }
            if ($i2c) {
                Complete-RtlI2cWindow $i2c $trace
                $trace.i2cWindow = $i2c
            }
            if ($spi) {
                Complete-RtlSpiWindow $spi $trace
                $trace.spiWindow = $spi
            }
            if ($uart) {
                Complete-RtlUartWindow $uart $trace
                $trace.uartWindow = $uart
            }
            foreach ($entry in $windows.psbase.GetEnumerator()) {
                $window = $entry.Value
                if ($window.rows.Count -ne $window.samples.Count) { throw "Incomplete handshake edge evidence in '$($entry.Key)'." }
                if ($window['holds']) {
                    foreach ($pair in $window.holds.psbase.GetEnumerator()) {
                        $pair.Value.runs = Measure-RtlStallRuns $window.rows $pair.Key $pair.Value
                    }
                }
            }
            if ($windows.psbase.Count) { $trace.handshakeWindows = $windows }
            if ($settings['axisStream']) {
                $trace.axisStream = Read-RtlAxisStreamWindow $settings.axisStream $windows[$settings.axisStream.domain]
            }
            if ($settings['orderedPipeline']) {
                $trace.orderedPipeline = Read-RtlOrderedPipelineWindow $settings.orderedPipeline $windows[$settings.orderedPipeline.domain]
            }
            if ($settings['xgmii']) {
                $trace.xgmiiWindow = Read-RtlXgmiiWindow $settings.xgmii $windows[$settings.xgmii.domain]
            }
            if ($settings['ramTransactions']) {
                $trace.ramTransactions = Read-RtlRamTransactionWindow $settings.ramTransactions $windows[$settings.ramTransactions.domain]
            }
            if ($serial) {
                if ($serial.counts.edges -ne $serial.samples.Count) { throw 'Incomplete I2S edge evidence.' }
                Complete-RtlI2sWindow $serial $trace
                $trace.i2sWindow = $serial
            }
            $result.vcdValueChecks = $checked.values
            foreach ($id in $checked.edgeCounts.Keys) {
                $result.vcdSampleEdges[$id].sampleCount = $checked.edgeCounts[$id]
                $result.vcdEdgeChecks += $checked.edgeCounts[$id]
            }
            if ($settings.sampleEvents.Count) {
                $result.vcdEventChecks = $eventSamples.Count
                if ($modelSimSource) {
                    $result.sourceAssertion = $events.sourceAssertion
                    $result.vcdModelSimAssertionChecks = $eventSamples.Count
                } elseif ($settings.sourceAssertion) { $result.vcdCompiledAssertionChecks = $eventSamples.Count }
                $result.vcdSettledDifferenceSamples = @($eventSamples | Where-Object { $_.Contains('settledDifferences') }).Count
                $result.vcdSampleEvents = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
                foreach ($id in $settings.sampleEvents.Keys) { $result.vcdSampleEvents[$id] = $events.sites[$id] }
            }
            if ($settings.driveEvent) {
                $result.vcdDriveChecks = $trace.driveSamples.Count
                $result.vcdDriveEvent = $events.sites['@drive']
            }
            if ($result.Contains('vcdCaptureChecks')) {
                $result.vcdCaptureEdges = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
                foreach ($site in $events.sites.Values) {
                    if ($site['captureFor']) {
                        $result.vcdCaptureEdges[$site.captureFor] = $site
                        $result.vcdCaptureChecks += $site.sampleCount
                        $result.vcdCaptureValueChecks += $site.sampleCount * $site.signals.Count
                        if ($site['causeCounters']) {
                            $result.vcdCaptureCauseChecks += $site.sampleCount
                            $result.vcdCaptureCauseCandidates += $site.candidateCount
                            $result.vcdAmbiguousCaptures += $site.ambiguousCount
                        }
                    }
                }
            }
        }
        $result.timescale = $capture.timescale
        $result.randomSeeds = $trace.seeds
        $result.sampleCount = $trace.samples.Count
        if ($trace['terminalSample']) { $result.terminalSample = $trace.terminalSample }
        Assert-RtlCheckActive

        $phase = 'export_error'
        $pending = Join-Path $directory 'pending'
        $artifacts = Join-Path $directory 'artifacts'
        $null = [IO.Directory]::CreateDirectory($pending)
        $gtkw = @(
            '[*] GTKWave save file'
            ('[dumpfile] "' + (Join-Path $artifacts 'waveform.vcd').Replace('\', '/') + '"')
            '@28'
        )
        $gtkw += @(foreach ($signal in $settings.displaySignals) { $capture.variables[$signal].viewName })
        if ($events) {
            $gtkw += @(foreach ($name in $events.view) { $capture.variables[$name].viewName })
        }
        if ($settings.sampleEvents.Count) {
            [IO.File]::WriteAllText((Join-Path $pending 'event-samples.json'), (ConvertTo-Json -InputObject $eventSamples -Depth 10))
        }
        if ($hasStartupEvents) { [IO.File]::Copy($startupList, (Join-Path $pending 'startup-events.lst')) }
        if ($settings.driveEvent) {
            $drives = @($trace.driveSamples | ForEach-Object { $_.eventRecord })
            [IO.File]::WriteAllText((Join-Path $pending 'drive-events.json'), (ConvertTo-Json -InputObject $drives -Depth 10))
        }
        if ($result.Contains('vcdCaptureChecks')) {
            $captures = @($nativeRecords | Where-Object { $_.site.StartsWith('@capture/') })
            [IO.File]::WriteAllText((Join-Path $pending 'input-captures.json'), (ConvertTo-Json -InputObject $captures -Depth 10))
        }
        $vcdSha = if ($settings.handshakes -or $settings['grayCrossings'] -or $settings['i2s'] -or $settings['spi'] -or $settings['uart'] -or $settings['i2c']) {
            (Get-FileHash -LiteralPath $vcd).Hash
        }
        if ($settings.handshakes) {
            $ledger = [ordered]@{case=$result.case; rtlSha256=$result.rtlSha256; testInputSha256=$result.testInputSha256
                vcdSha256=$vcdSha; timescale=$capture.timescale; randomSeeds=$trace.seeds}
            $counts = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            $holds = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            $domainEvidence = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
            foreach ($entry in $windows.psbase.GetEnumerator()) {
                $window = $entry.Value
                $evidence = Get-RtlHandshakeWindowEvidence $window
                $domainEvidence.Add($entry.Key,$evidence)
                foreach ($item in $window.counts.psbase.GetEnumerator()) { $counts.Add($item.Key,$item.Value) }
                if ($window['holds']) {
                    foreach ($item in $window.holds.psbase.GetEnumerator()) { $holds.Add($item.Key,$item.Value) }
                }
            }
            if ($settings.handshakes.named) { $ledger.domains = $domainEvidence }
            else {
                foreach ($item in $domainEvidence['default'].GetEnumerator()) { $ledger.Add($item.Key,$item.Value) }
            }
            [IO.File]::WriteAllText((Join-Path $pending 'handshakes.json'), (ConvertTo-Json -InputObject $ledger -Depth 10))
        }
        if ($settings['i2s']) {
            $ledger = [ordered]@{case=$result.case; rtlSha256=$result.rtlSha256; testInputSha256=$result.testInputSha256
                vcdSha256=$vcdSha; timescale=$capture.timescale; randomSeeds=$trace.seeds; testParameters=$result.testParameters
                edge=$serial.edge; sampling='pre_edge'; sourceLocation=$locations[$settings.i2s.location]
                firstTick=$serial.first; lastTick=$serial.last; settings=$settings.i2s; counts=$serial.counts
                words=$serial.words; issues=$serial.issues}
            [IO.File]::WriteAllText((Join-Path $pending 'i2s-slots.json'), (ConvertTo-Json -InputObject $ledger -Depth 10))
        }
        if ($settings['spi']) {
            $ledger = [ordered]@{schemaVersion=1; case=$result.case; rtlSha256=$result.rtlSha256; testInputSha256=$result.testInputSha256
                vcdSha256=$vcdSha; timescale=$capture.timescale; randomSeeds=$trace.seeds; testParameters=$result.testParameters
                settings=$settings.spi; sampleEdge=$spi.sampleEdge; sampling='stable_before_edge'; lastTick=$spi.lastTick
                counts=$spi.counts; frames=$spi.frames.ToArray(); words=$spi.words.ToArray()
                interruptions=$spi.interruptions.ToArray(); unpairedPublications=$spi.unpairedPublications.ToArray()}
            [IO.File]::WriteAllText((Join-Path $pending 'spi-frames.json'), (ConvertTo-Json -InputObject $ledger -Depth 10))
        }
        if ($settings['uart']) {
            $ledger = [ordered]@{schemaVersion=1; case=$result.case; rtlSha256=$result.rtlSha256; testInputSha256=$result.testInputSha256
                vcdSha256=$vcdSha; timescale=$capture.timescale; randomSeeds=$trace.seeds; testParameters=$result.testParameters
                format='8N1'; bitOrder='lsb_first'; sampling='bit_center'; settings=$settings.uart; bitPeriodTicks=$uart.periodTicks
                lastTick=$uart.lastTick; resetStarts=$uart.resetStarts.ToArray(); counts=$uart.counts
                frames=$uart.frames.ToArray(); unpairedPublications=$uart.unpairedPublications.ToArray()}
            if ($uart.receiver) { $ledger.receiverFrames = $uart.receiver.frames.ToArray() }
            [IO.File]::WriteAllText((Join-Path $pending 'uart-frames.json'), (ConvertTo-Json -InputObject $ledger -Depth 10))
        }
        if ($settings['xgmii']) {
            $window = $windows[$settings.xgmii.domain]
            $ethernet = $trace.xgmiiWindow
            $ledger = [ordered]@{schemaVersion=1; case=$result.case; rtlSha256=$result.rtlSha256; testInputSha256=$result.testInputSha256
                vcdSha256=$vcdSha; timescale=$capture.timescale; randomSeeds=$trace.seeds; testParameters=$result.testParameters
                edge=$window.edge; sampling='pre_edge'; sourceLedger='handshakes.json'; settings=$settings.xgmii
                firstTick=$window.first; lastTick=$window.last; counts=$ethernet.counts; frames=$ethernet.frames
                uncertainEdges=$ethernet.uncertainEdges; uncertainLanes=$ethernet.uncertainLanes; unpairedVerdicts=$ethernet.unpairedVerdicts}
            if ($ethernet['interpacketGaps']) { $ledger.interpacketGaps = $ethernet.interpacketGaps }
            [IO.File]::WriteAllText((Join-Path $pending 'xgmii-frames.json'), (ConvertTo-Json -InputObject $ledger -Depth 10))
        }
        if ($settings['axisStream']) {
            $axis = $trace.axisStream
            $window = $windows[$settings.axisStream.domain]
            $ledger = [ordered]@{schemaVersion=1; case=$result.case; rtlSha256=$result.rtlSha256; testInputSha256=$result.testInputSha256
                vcdSha256=$vcdSha; timescale=$capture.timescale; randomSeeds=$trace.seeds; testParameters=$result.testParameters
                edge=$window.edge; sampling='pre_edge'; sourceLedger='handshakes.json'; settings=$settings.axisStream
                firstTick=$window.first; lastTick=$window.last; counts=$axis.counts; comparisons=$axis.comparisons
                firstDifference=$axis.firstDifference; resets=$axis.resets; indeterminate=$axis.indeterminate; pending=$axis.pending}
            [IO.File]::WriteAllText((Join-Path $pending 'axis-stream.json'), (ConvertTo-Json -InputObject $ledger -Depth 12))
        }
        if ($settings['grayCrossings']) {
            $ledger = [ordered]@{schemaVersion=1; case=$result.case; rtlSha256=$result.rtlSha256; testInputSha256=$result.testInputSha256
                vcdSha256=$vcdSha; timescale=$capture.timescale; randomSeeds=$trace.seeds; testParameters=$result.testParameters
                sampling='pre_edge_and_settled'; crossings=$trace.grayCrossings}
            [IO.File]::WriteAllText((Join-Path $pending 'gray-crossings.json'), (ConvertTo-Json -InputObject $ledger -Depth 12))
        }
        if ($settings['orderedPipeline']) {
            $pipeline = $trace.orderedPipeline
            $window = $windows[$settings.orderedPipeline.domain]
            $ledger = [ordered]@{schemaVersion=1; case=$result.case; rtlSha256=$result.rtlSha256; testInputSha256=$result.testInputSha256
                vcdSha256=$vcdSha; timescale=$capture.timescale; randomSeeds=$trace.seeds; testParameters=$result.testParameters
                edge=$window.edge; sampling='pre_edge'; sourceLedger='handshakes.json'; settings=$settings.orderedPipeline
                firstTick=$window.first; lastTick=$window.last; counts=$pipeline.counts; samples=$pipeline.samples; gaps=$pipeline.gaps}
            if ($pipeline['fifo']) { $ledger.fifo = $pipeline.fifo }
            if ($pipeline['phaseVector']) { $ledger.phaseVector = $pipeline.phaseVector }
            if ($pipeline['division']) { $ledger.division = $pipeline.division }
            [IO.File]::WriteAllText((Join-Path $pending 'ordered-pipeline.json'), (ConvertTo-Json -InputObject $ledger -Depth 12))
        }
        if ($settings['ramTransactions']) {
            $window = $windows[$settings.ramTransactions.domain]
            $ram = $trace.ramTransactions
            $ledger = [ordered]@{schemaVersion=1; case=$result.case; rtlSha256=$result.rtlSha256; testInputSha256=$result.testInputSha256
                vcdSha256=$vcdSha; timescale=$capture.timescale; randomSeeds=$trace.seeds; testParameters=$result.testParameters
                edge=$window.edge; sampling='pre_edge'; sourceLedger='handshakes.json'; settings=$settings.ramTransactions
                firstTick=$window.first; lastTick=$window.last; counts=$ram.counts; writes=$ram.writes
                transactions=$ram.transactions; interruptions=$ram.interruptions; unpairedResponses=$ram.unpairedResponses}
            if ($ram['layout']) { $ledger.layout = $ram.layout }
            [IO.File]::WriteAllText((Join-Path $pending 'ram-transactions.json'), (ConvertTo-Json -InputObject $ledger -Depth 12))
        }
        if ($settings['i2c']) {
            $ledger = [ordered]@{schemaVersion=1; case=$result.case; rtlSha256=$result.rtlSha256; testInputSha256=$result.testInputSha256
                vcdSha256=$vcdSha; timescale=$capture.timescale; randomSeeds=$trace.seeds; testParameters=$result.testParameters
                sampling='pre_edge'; settings=$settings.i2c; lastTick=$i2c.lastTick; counts=$i2c.counts; bits=$i2c.bits.ToArray()}
            [IO.File]::WriteAllText((Join-Path $pending 'i2c-bits.json'), (ConvertTo-Json -InputObject $ledger -Depth 12))
        }
        [IO.File]::WriteAllLines((Join-Path $pending 'waveform.gtkw'), [string[]]$gtkw)
        Write-RtlWaveformAcceptanceTable (Join-Path $pending 'stimulus.md') $result $settings $trace $capture.tickNs -HasStartupEvents:$hasStartupEvents
        [IO.File]::Move($vcd, (Join-Path $pending 'waveform.vcd'))
        [IO.Directory]::Move($pending, $artifacts)
        if ($trace.maskedExpectedValues) {
            $result.maskedExpectedValues = $trace.maskedExpectedValues
            $result.unspecifiedExpectedBits = $trace.unspecifiedExpectedBits
        }
        $result.vcdPath = Join-Path $artifacts 'waveform.vcd'
        if ($startupWlf) { $result.vcdSource = 'modelsim_wlf' }
        $result.gtkwPath = Join-Path $artifacts 'waveform.gtkw'
        $result.stimulusPath = Join-Path $artifacts 'stimulus.md'
        if ($settings.handshakes) {
            $result.handshakeLedgerPath = Join-Path $artifacts 'handshakes.json'
            $result.handshakeCounts = $counts
            if ($holds.psbase.Count) { $result.handshakeHolds = $holds }
        }
        if ($settings['axisStream']) {
            $result.axisStreamLedgerPath = Join-Path $artifacts 'axis-stream.json'
            $result.axisStreamCounts = $trace.axisStream.counts
        }
        if ($settings['grayCrossings']) {
            $result.grayCrossingLedgerPath = Join-Path $artifacts 'gray-crossings.json'
            $result.grayCrossingSummaries = @($trace.grayCrossings | ForEach-Object summary)
        }
        if ($settings['orderedPipeline']) {
            $result.orderedPipelineLedgerPath = Join-Path $artifacts 'ordered-pipeline.json'
            $result.orderedPipelineCounts = $trace.orderedPipeline.counts
            if ($trace.orderedPipeline['fifo']) { $result.fifoSummary = $trace.orderedPipeline.fifo.summary }
            if ($trace.orderedPipeline['phaseVector']) { $result.phaseVectorSummary = $trace.orderedPipeline.phaseVector.summary }
            if ($trace.orderedPipeline['division']) { $result.divisionSummary = $trace.orderedPipeline.division.summary }
        }
        if ($settings['i2s']) {
            $result.i2sLedgerPath = Join-Path $artifacts 'i2s-slots.json'
            $result.i2sCounts = $serial.counts
        }
        if ($settings['i2c']) {
            $result.i2cLedgerPath = Join-Path $artifacts 'i2c-bits.json'
            $result.i2cCounts = $i2c.counts
        }
        if ($settings['spi']) {
            $result.spiLedgerPath = Join-Path $artifacts 'spi-frames.json'
            $result.spiCounts = $spi.counts
        }
        if ($settings['uart']) {
            $result.uartLedgerPath = Join-Path $artifacts 'uart-frames.json'
            $result.uartCounts = $uart.counts
        }
        if ($settings['xgmii']) {
            $result.xgmiiLedgerPath = Join-Path $artifacts 'xgmii-frames.json'
            $result.xgmiiCounts = $trace.xgmiiWindow.counts
            if ($settings.xgmii['interpacketGaps']) {
                $result.xgmiiGapCounts = $trace.xgmiiWindow.interpacketGaps.counts
            }
        }
        if ($settings['ramTransactions']) {
            $result.ramTransactionLedgerPath = Join-Path $artifacts 'ram-transactions.json'
            $result.ramTransactionCounts = $trace.ramTransactions.counts
        }
        if ($settings.sampleEvents.Count) { $result.eventSamplesPath = Join-Path $artifacts 'event-samples.json' }
        if ($hasStartupEvents) { $result.startupEventListPath = Join-Path $artifacts 'startup-events.lst' }
        if ($settings.driveEvent) { $result.driveEventsPath = Join-Path $artifacts 'drive-events.json' }
        if ($result.Contains('vcdCaptureChecks')) { $result.captureEventsPath = Join-Path $artifacts 'input-captures.json' }
        $result.openCommand = Get-RtlGtkWaveOpenCommand $result.vcdPath $result.gtkwPath
        $result.status = 'ready'
        $result.diagnostic = $null
    }
    catch [OperationCanceledException] {
        $result.status = 'cancelled'
        $result.diagnostic = 'Waveform export was cancelled after project acceptance.'
    }
    catch {
        $result.status = $phase
        $result.diagnostic = $_.Exception.Message
        if ($phase -ceq 'invalid_evidence' -and $vcd -and [IO.File]::Exists($vcd)) {
            $result.diagnosticVcdPath = $vcd
        }
    }
}
