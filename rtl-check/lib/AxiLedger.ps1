function Read-RtlAxiJson([string]$Path) {
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
}

function Format-RtlAxiAddress([decimal]$Address) {
    $hex = ([bigint]$Address).ToString('X').TrimStart('0')
    if (!$hex) { $hex = '0' }
    return '0x' + $hex
}

function Open-RtlAxiTrace([string]$Report, [string]$Domain, [array]$Roles, [string[]]$IdFields, [string]$PinMap) {
    $reportPath = (Resolve-Path -LiteralPath $Report).Path
    $wave = (Read-RtlAxiJson $reportPath).waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.verifyVcd -ne $true -or !$wave.vcdPath -or !$wave.handshakeLedgerPath) {
        throw 'A verified waveform acceptance report with a handshake ledger is required.'
    }
    $ledger = Read-RtlAxiJson $wave.handshakeLedgerPath
    if (!$wave.rtlSha256 -or !$wave.testInputSha256 -or $ledger.rtlSha256 -cne $wave.rtlSha256 -or
        $ledger.testInputSha256 -cne $wave.testInputSha256 -or $ledger.timescale -cne $wave.timescale -or
        $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $wave.vcdPath).Hash) {
        throw 'The handshake ledger does not match the reported RTL, test inputs and VCD.'
    }
    if ($ledger.Contains('domains')) {
        if (!$Domain -or !$ledger.domains.Contains($Domain)) { throw 'Select a named handshake -Domain from this ledger.' }
        $window = $ledger.domains[$Domain]
    } else {
        if ($Domain) { throw 'This report contains one handshake window with no domain name.' }
        $window = $ledger
    }
    $channels = $window.settings.channels
    $names = @($Roles.name)
    if (@($names | Sort-Object -Unique).Count -ne $Roles.Count -or @($names | Where-Object { !$channels.Contains($_) }).Count) {
        throw 'Select distinct sampled channels for the AXI interface.'
    }
    $fieldNames = @($Roles | ForEach-Object { $_.fields })
    $mapping = if ($PinMap) { Read-RtlAxiJson $PinMap } else { @{} }
    if ($mapping -isnot [System.Collections.IDictionary] -or
        @($mapping.Keys | Where-Object { $_ -cnotin $fieldNames }).Count) {
        throw 'The AXI pin map contains an unknown field.'
    }
    $fields = [ordered]@{}
    $pins = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $selectedChannels = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($role in $Roles) {
        $channel = $channels[$role.name]
        $payload = @(foreach ($field in $role.fields) {
            $selected = if ($mapping.Contains($field)) { $mapping[$field] }
                else { $channel.payload | Where-Object { ($_ -split '\.')[-1] -ieq $field } }
            if ($field -cin $IdFields -and !$mapping.Contains($field) -and $null -eq $selected) { continue }
            if (@($selected).Count -ne 1 -or $selected -isnot [string] -or $selected -cnotin $channel.payload) {
                throw "Map '$field' to one captured payload pin of its channel."
            }
            $fields[$field] = $selected
            $selected
        })
        $selectedChannels.Add($role.name,@{valid=$channel.valid;ready=$channel.ready;payload=$payload})
    }
    if ($fields.Contains($IdFields[0]) -ne $fields.Contains($IdFields[1])) {
        throw "Capture both $($IdFields[0].ToUpperInvariant()) and $($IdFields[1].ToUpperInvariant()), or use an implicit single ID with neither field."
    }
    foreach ($name in $fields.Values) {
        if (!$pins.Add($name)) { throw "Map one distinct payload pin to each AXI field. Repeated '$name'." }
    }
    foreach ($channel in $selectedChannels.Values) {
        $null = $pins.Add($channel.valid)
        $null = $pins.Add($channel.ready)
    }
    $reset = $window.settings['reset']
    if ($reset) { $null = $pins.Add($reset.signal) }
    $header = Read-RtlWaveformAcceptanceVcd $wave.vcdPath (@($pins) + @($window.edge.signal))
    $site = $wave.vcdSampleEdges[$window.settings.location]
    if (!$site -or $window.edge.signal -cne $site.signal -or $window.edge.edge -cne $site.edge -or
        $window.samples.Count -ne $site.sampleCount -or !$window.samples.Count -or
        $window.firstTick -ne $window.samples[0].tick -or $window.lastTick -ne $window.samples[-1].tick) {
        throw 'The handshake window disagrees with the recorded assertion edges.'
    }
    $idWidth = 0
    if ($fields.Contains($IdFields[0])) {
        $idWidth = [int]$header.variables[$fields[$IdFields[0]]].width
        if ($idWidth -lt 1 -or $idWidth -ne $header.variables[$fields[$IdFields[1]]].width) {
            throw 'The captured AXI ID fields must have the same positive width.'
        }
    }
    $previous = [decimal]-1
    $records = @(foreach ($row in $window.samples) {
        if ($row.tick -le $previous) { throw 'Handshake ticks must be strictly increasing.' }
        $previous = $row.tick
        $values = [ordered]@{}
        foreach ($pin in $pins) {
            if ($row.pins[$pin] -cnotmatch '\A[01XZ]+\z') { throw "Missing or invalid handshake value for '$pin'." }
            $values[$pin] = $row.pins[$pin]
        }
        @{tick=$row.tick;kind='AXI handshake';values=$values;edge=$window.edge}
    })
    $trace = @{samples=@($records | ForEach-Object { @{sampleTick=$_.tick;site=$window.settings.location} })}
    $settings = @{location=$window.settings.location;channels=$selectedChannels;reset=$reset}
    $coverage = New-RtlHandshakeWindow $settings $window.edge $trace $header $Domain
    $coverage.kind = 'AXI handshake'
    $checks = Confirm-RtlVcdRecords $wave.vcdPath $header $records -TrackEdges -Window $coverage
    if ($coverage.rows.Count -ne $records.Count) { throw 'The AXI ledger does not cover every captured handshake edge.' }
    for ($i=0; $i -lt $records.Count; $i++) {
        foreach ($name in $names) {
            if ($window.samples[$i].channels[$name] -cne $coverage.rows[$i].channels[$name]) {
                throw "Handshake label for '$name' disagrees with the VCD at tick $($records[$i].tick)."
            }
        }
    }
    return @{reportPath=$reportPath;wave=$wave;ledger=$ledger;window=$window;fields=$fields;channels=$selectedChannels;
        header=$header;reset=$reset;idWidth=$idWidth;checks=$checks}
}

function Get-RtlAxiResetState($Sample, $Reset) {
    if (!$Reset) { return 'inactive' }
    $level = $Sample.pins[$Reset.signal]
    if ($level -ceq [string]$Reset.active) { return 'active' }
    if ($level -cin '0','1') { return 'inactive' }
    return 'unknown'
}

function Get-RtlAxiQueueCount($Queues) {
    $count = 0
    foreach ($queue in $Queues.Values) { $count += $queue.Count }
    return $count
}

function Get-RtlAxiIncrGeometry([string]$Address, [string]$Length, [string]$Size, [int]$AddressWidth, [int]$BusBytes) {
    $beats = [Convert]::ToInt32($Length,2)+1
    $bytesPerBeat = 1 -shl [Convert]::ToInt32($Size,2)
    $addressValue = [decimal][Convert]::ToUInt64($Address,2)
    $aligned = $addressValue - ($addressValue % $bytesPerBeat)
    $end = $aligned + $beats*$bytesPerBeat - 1
    $maximum = [decimal]([bigint]::One -shl $AddressWidth)-1
    $valid = $bytesPerBeat -le $BusBytes -and $end -le $maximum -and
        [decimal]::Floor($addressValue/4096) -eq [decimal]::Floor($end/4096)
    return @{addressValue=$addressValue;alignedAddress=$aligned;endAddress=$end;bytesPerBeat=$bytesPerBeat;beats=$beats;valid=$valid}
}

function New-RtlAxiLedger($Trace,[string]$Status,[string]$Domain,[bool]$StartsIdle) {
    $wave = $Trace.wave
    $ledger = $Trace.ledger
    $window = $Trace.window
    return [ordered]@{schemaVersion=1;status=$Status;reportPath=$Trace.reportPath;sourceLedger=$wave.handshakeLedgerPath;
        vcdPath=$wave.vcdPath;vcdSha256=$ledger.vcdSha256;rtlSha256=$ledger.rtlSha256;testInputSha256=$ledger.testInputSha256;
        timescale=$ledger.timescale;domain=$Domain;edge=$window.edge;firstTick=$window.firstTick;lastTick=$window.lastTick;
        samples=$window.samples.Count;vcdValueChecks=$Trace.checks;assumedIdle=$StartsIdle}
}
