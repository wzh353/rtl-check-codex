function Read-RtlI2cSettings($Settings, $Locations, [string[]]$Signals) {
    if ($Settings -isnot [System.Collections.IDictionary] -or
        @($Settings.Keys | Where-Object { $_ -cnotin 'scl','sda','sampleClock','release','reset','peerHold','publication' }).Count) {
        throw 'i2c requires SCL, SDA, a sample clock, a release selector, a reset and a publication.'
    }
    $release = $Settings['release']
    $pub = $Settings['publication']
    if ($release -isnot [System.Collections.IDictionary] -or $release.Count -ne 2 -or
        $release['value'] -isnot [string] -or $release.value -cnotmatch '\A(?:[01]+|Z)\z') {
        throw 'i2c.release requires a selected signal and an exact binary value or scalar Z.'
    }
    if ($pub -isnot [System.Collections.IDictionary] -or $pub.Count -ne 3 -or $pub['location'] -isnot [string] -or
        $pub.location.StartsWith('@') -or !$Locations.Contains($pub.location)) {
        throw 'i2c.publication requires an assertion location and selected valid and data signals.'
    }
    Assert-RtlHandshakeLevel $Settings['reset'] $Signals 'i2c.reset'
    $pins = @($Settings['scl'],$Settings['sda'],$Settings['sampleClock'],$release['signal'],
        $Settings.reset.signal,$pub['valid'],$pub['data'])
    if ($Settings.Contains('peerHold')) {
        Assert-RtlHandshakeLevel $Settings['peerHold'] $Signals 'i2c.peerHold'
        $pins += $Settings.peerHold.signal
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($pin in $pins) {
        if ($pin -isnot [string] -or $pin -cnotin $Signals -or !$seen.Add($pin)) {
            throw 'i2c requires distinct selected signals for its clock, data, release, reset and publication.'
        }
    }
    return $Settings
}

function New-RtlI2cWindow($Settings, $Vcd) {
    $pins = [ordered]@{scl=$Settings.scl; sda=$Settings.sda; clock=$Settings.sampleClock;
        reset=$Settings.reset.signal; valid=$Settings.publication.valid; data=$Settings.publication.data}
    if ($Settings['peerHold']) { $pins.peer = $Settings.peerHold.signal }
    $ids = [ordered]@{}
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($entry in $pins.GetEnumerator()) {
        $variable = $Vcd.variables[$entry.Value]
        if ($variable.width -ne 1 -or !$seen.Add($variable.id)) { throw 'I2C pins must be distinct scalar VCD signals.' }
        $ids[$entry.Key] = $variable.id
    }
    $release = $Vcd.variables[$Settings.release.signal]
    $releaseIds = if ($release['bitIds']) { $release.bitIds } else { $release.id }
    if ($release.width -ne $Settings.release.value.Length -or ($releaseIds | Where-Object { $seen.Contains($_) })) {
        throw 'I2C release selector must match the width of a distinct VCD signal.'
    }
    return @{settings=$Settings; ids=$ids; release=$release; releaseIds=@($releaseIds); lastTick=$Vcd.lastTick;
        dataNames=@(Get-RtlWaveformLoggedNames $Vcd.variables $Settings.publication.data)
        active=$null; pulse=$null; bits=[Collections.Generic.List[object]]::new(); captures=[Collections.Generic.List[object]]::new()}
}

function Add-RtlI2cTick($Window, [decimal]$Tick, $Values, $Before, $Multiple) {
    if (!$Before.Count) { return }
    $ids = $Window.ids
    $settings = $Window.settings
    $valid = $Values[$ids.valid]
    if ($Window.pulse -and $valid -cne '1') {
        $Window.pulse.validUntilTick = $Tick
        $Window.pulse = $null
    }
    $validRise = $Before.ContainsKey($ids.valid) -and $valid -ceq '1'
    $releaseBefore = Get-RtlVcdSignalBits $Window.release $Values $Before $null 'I2C release'
    $releaseAfter = Get-RtlVcdSignalBits $Window.release $Values $null $null 'I2C release'
    $released = $releaseAfter -ceq $settings.release.value
    $resetActive = [string]$settings.reset.active
    $reset = $Values[$ids.reset]
    $scl = $Values[$ids.scl]
    $active = $Window.active
    $captured = $false
    if ($active -and $Before.ContainsKey($ids.clock)) {
        $edge = $Before[$ids.clock] + $Values[$ids.clock]
        if ($Multiple.Contains($ids.clock) -or $edge -cnotin '01','10') {
            throw "Ambiguous I2C sample clock at tick $Tick."
        }
        if ($edge -ceq '01' -and $reset -ceq [string](1 - $settings.reset.active)) {
            if ($Before.ContainsKey($ids.reset) -or $Multiple.Contains($ids.scl) -or
                ($Before.ContainsKey($ids.scl) -and $released)) {
                throw "I2C sampling at tick $Tick has an ambiguous reset or SCL transition."
            }
            $sclBefore = if ($Before.ContainsKey($ids.scl)) { $Before[$ids.scl] } else { $scl }
            if ($sclBefore -ceq '0') { $active.lowClockTicks.Add($Tick) }
            if ($sclBefore -ceq '1') {
                if (!$validRise -or $Before[$ids.valid] -cne '0' -or $Multiple.Contains($ids.valid) -or
                    $Multiple.Contains($ids.data) -or $null -eq $active.highTick) {
                    throw "The first I2C sample clock with SCL high at tick $Tick has no confirmed bit publication."
                }
                $active.captureTick = $Tick
                $active.sampledSda = $Values[$ids.data]
                $active.wireSda = if ($Before.ContainsKey($ids.sda)) { '?' } else { $Values[$ids.sda] }
                if ($active.wireSda -ceq '?') {
                    $active.sdaTransition = [ordered]@{before=$Before[$ids.sda]; after=$Values[$ids.sda]}
                }
                $active.status = 'captured'
                $active.endTick = $Tick
                $Window.captures.Add($active)
                $Window.pulse = $active
                $Window.active = $null
                $captured = $true
            }
        }
    }
    if ($validRise -and !$captured) {
        throw "I2C bit published at tick $Tick without a confirmed released SCL high at the sample clock."
    }
    if ($Window.active -and !$released) {
        $Window.active.status = if ($reset -ceq $resetActive) { 'reset' } else { 'release_ended' }
        $Window.active.endTick = $Tick
        $Window.active = $null
    }
    if ($released -and $releaseBefore -cne $releaseAfter -and $releaseBefore -cmatch '\A[01]+\z' -and
        $reset -ceq [string](1 - $settings.reset.active)) {
        if ($Window.releaseIds | Where-Object { $Multiple.Contains($_) }) {
            throw "Multiple I2C release selector changes at tick $Tick."
        }
        $Window.active = [ordered]@{releaseTick=$Tick; highTick=$null; waitTicks=$null; captureTick=$null;
            endTick=$null; validUntilTick=$null; status='waiting'; lowClockTicks=[Collections.Generic.List[decimal]]::new()}
        if ($ids['peer']) { $Window.active.peerAtRelease = $Values[$ids.peer] }
        $Window.bits.Add($Window.active)
    }
    if ($Window.active -and $null -eq $Window.active.highTick) {
        if ($Multiple.Contains($ids.scl) -or $scl -cnotin '0','1') {
            $Window.active.unknownScl = $true
        } elseif ($scl -ceq '1') {
            $Window.active.highTick = $Tick
            if (!$Window.active['unknownScl']) { $Window.active.waitTicks = $Tick - $Window.active.releaseTick }
            if ($ids['peer']) { $Window.active.peerAtHigh = $Values[$ids.peer] }
        }
    }
}

function Complete-RtlI2cWindow($Window, $Trace) {
    if ($Window.active) {
        $Window.active.status = 'end_of_capture'
        $Window.active.endTick = $Window.lastTick
    }
    $location = $Window.settings.publication.location
    $checks = @($Trace.samples | Where-Object { $_.site -ceq $location })
    if ($checks.Count -ne $Window.captures.Count) {
        throw "I2C recorded $($Window.captures.Count) physical bit captures and $($checks.Count) original publication checks."
    }
    for ($index = 0; $index -lt $checks.Count; $index++) {
        $check = $checks[$index]
        $bit = $Window.captures[$index]
        $actual = Get-RtlWaveformLoggedValue $check.actual $Window.dataNames
        if ($check.sampleTick -lt $bit.captureTick -or $check.sampleTick -gt $Window.lastTick -or
            ($null -ne $bit.validUntilTick -and $check.sampleTick -ge $bit.validUntilTick) -or
            $actual -cnotin '0','1','X','Z' -or $actual -cne $bit.sampledSda -or
            ($bit.wireSda -cne '?' -and $actual -cne $bit.wireSda)) {
            throw "I2C publication at tick $($check.sampleTick) differs from the captured SDA or its valid pulse."
        }
        $bit.assertion = [ordered]@{tick=$check.sampleTick; location=$check.location; driveTick=$check.driveTick;
            scene=$check.scene; expectedSda=(Get-RtlWaveformLoggedValue $check.expected $Window.dataNames); actualSda=$actual}
    }
    $Window.counts = [ordered]@{releases=$Window.bits.Count; captured=$Window.captures.Count;
        stretched=@($Window.bits | Where-Object { $_.waitTicks -gt 0 }).Count;
        incomplete=$Window.bits.Count - $Window.captures.Count;
        unknownData=@($Window.captures | Where-Object { $_.wireSda -cin 'X','Z' }).Count;
        ambiguousData=@($Window.captures | Where-Object { $_.wireSda -ceq '?' }).Count}
}
