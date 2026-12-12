function New-RtlDetectionCounts {
    return [ordered]@{public_detected=0; validation_only=0; survived=0
        compile_rejected=0; hardware_rejected=0; formal_rejected=0; inconclusive=0}
}

function Read-RtlTestbenchProfiles($Manifest) {
    if (!$Manifest.Contains('testbenchProfiles')) { return }
    $profiles=$Manifest['testbenchProfiles']
    if ($profiles -isnot [array] -or !$profiles.Count) { throw 'testbenchProfiles must be a nonempty array.' }
    $ids=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $idPattern='\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z'
    foreach ($suiteProfile in $profiles) {
        if ($suiteProfile -isnot [System.Collections.IDictionary] -or $suiteProfile['id'] -isnot [string] -or
            $suiteProfile.id -cnotmatch $idPattern -or !$ids.Add($suiteProfile.id) -or
            ($suiteProfile.Keys | Where-Object {$_ -cnotin @('id','regressions','validation','cdc')})) {
            throw 'Each testbench profile needs a distinct id and may select only regressions, validation and cdc.'
        }
        if ($suiteProfile.Contains('cdc') -and $suiteProfile.cdc -isnot [bool]) {
            throw "Profile '$($suiteProfile.id)' needs a Boolean for cdc."
        }
        foreach ($field in 'regressions','validation') {
            if (!$suiteProfile.Contains($field) -or $suiteProfile[$field] -is [bool]) { continue }
            if ($suiteProfile[$field] -isnot [array]) { throw "Profile '$($suiteProfile.id)' needs a Boolean or an array of ids for $field." }
            $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($name in $suiteProfile[$field]) {
                if ($name -isnot [string] -or $name -cnotmatch $idPattern -or !$names.Add($name)) {
                    throw "Profile '$($suiteProfile.id)' requires distinct, valid $field ids."
                }
            }
        }
        $suiteProfile
    }
}

function Select-RtlProfileSuites($Config, $suiteProfile, [string]$Field) {
    if (!$suiteProfile.Contains($Field)) { return }
    $pick=$suiteProfile[$Field]
    if ($pick -is [bool]) {
        if (!$pick) { $Config.Remove($Field) }
        return
    }
    if (!$pick.Count) { $Config.Remove($Field); return }
    $available=$Config[$Field]
    if ($available -isnot [array]) { throw "Profile '$($suiteProfile.id)' selects named $Field suites, but the configuration has no named $Field array." }
    $selected=@($available | Where-Object {$_.id -in $pick})
    if ($selected.Count -ne $pick.Count) {
        $missing=@($pick | Where-Object {$_ -notin @($selected | ForEach-Object {$_.id})})
        throw "Unknown $Field in profile '$($suiteProfile.id)': $($missing -join ', ')."
    }
    $Config[$Field]=$selected
}

function New-RtlProfilePairs($Pair, $Profiles) {
    $reference=Read-RtlProject $Pair.controlConfig
    $faultRoot=[IO.Path]::GetDirectoryName($Pair.faultConfig)
    $base=[Text.Encoding]::UTF8.GetString($reference.ConfigBytes) | ConvertFrom-Json -AsHashtable
    $controlRtl=Get-RtlInputDigest $reference.Root $reference.Sources
    $faultRtl=Get-RtlInputDigest $faultRoot $reference.Sources
    if (!$controlRtl -or !$faultRtl) { throw "Missing frozen RTL for '$($Pair.id)'." }
    $index=0
    foreach ($suiteProfile in $Profiles) {
        $index++
        $config=[ordered]@{} + $base
        Select-RtlProfileSuites $config $suiteProfile 'regressions'
        Select-RtlProfileSuites $config $suiteProfile 'validation'
        if ($suiteProfile.Contains('cdc')) {
            if ($suiteProfile.cdc -and !$base.Contains('cdc')) { throw "Profile '$($suiteProfile.id)' requests cdc but the configuration has no cdc contract." }
            if (!$suiteProfile.cdc) { $config.Remove('cdc') }
        }
        $omitted=$null
        $wave=$config['waveformAcceptance']
        if ($wave -and $wave['regression'] -and $wave.regression -cnotin @($config['regressions'] | Where-Object {$_} | ForEach-Object {$_.id})) {
            $omitted=$wave.regression
            $config.Remove('waveformAcceptance')
        }
        # Both sides share the original pair's frozen inputs. Only their new
        # config filename and the explicitly selected suites vary by profile.
        $name=".rtlcheck-profile-$index.json"
        while ((Test-Path -LiteralPath (Join-Path $reference.Root $name)) -or (Test-Path -LiteralPath (Join-Path $faultRoot $name))) {
            $name='_'+$name
        }
        $controlConfig=Join-Path $reference.Root $name
        $faultConfig=Join-Path $faultRoot $name
        [IO.File]::WriteAllText($controlConfig,(ConvertTo-Json -InputObject $config -Depth 100))
        [IO.File]::Copy($controlConfig,$faultConfig)
        $effective=Read-RtlProject $controlConfig
        $files=@(Get-RtlBaselineFiles $effective)
        $cell=[ordered]@{} + $Pair
        $cell.id="$($suiteProfile.id).$($Pair.id)"
        $cell.profileId=$suiteProfile.id
        $cell.mutationId=$Pair.id
        $cell.basisControlConfig=$Pair.controlConfig
        $cell.basisFaultConfig=$Pair.faultConfig
        $cell.basisControlInputSha256=$Pair.controlInputSha256
        $cell.basisFaultInputSha256=$Pair.faultInputSha256
        $cell.rtlFiles=$reference.Sources
        $cell.controlRtlSha256=$controlRtl
        $cell.faultRtlSha256=$faultRtl
        $cell.controlConfig=$controlConfig
        $cell.faultConfig=$faultConfig
        $cell.inputFiles=$files
        $cell.controlInputSha256=Get-RtlInputDigest $reference.Root $files
        $cell.faultInputSha256=Get-RtlInputDigest $faultRoot $files
        $cell.profileSuites=[ordered]@{primaryTop=$effective.Top; cdc=[bool]$effective.Cdc
            regressions=@($effective.Regressions | ForEach-Object {[ordered]@{id=$_.Id;top=$_.Top}})
            validation=@($effective.Validation | ForEach-Object {[ordered]@{id=$_['Id'];top=$_.Top}})}
        if ($omitted) { $cell.omittedWaveformRegression=$omitted }
        if ($Pair.Contains('equivalence')) {
            # The audit mutates nested witness and replay records per cell.
            $cell.equivalence=ConvertTo-Json -InputObject $Pair.equivalence -Depth 100 | ConvertFrom-Json -AsHashtable
        }
        $cell
    }
}

function Get-RtlSamePublicFailures($Profiles, $Cases, $Rows) {
    # Match the first measured public assertion, never the manifest's expected failure.
    $groups = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($cell in $Cases) {
        if ($cell.detection.outcome -cne 'public_detected') { continue }
        $failure = $cell.observedFailure
        if (!$failure -or !$failure['message'] -or !$failure['assertion']) { continue }
        $a = $failure.assertion
        if (!$a['file'] -or !$a['line'] -or $null -eq $a['simulationTime'] -or
            (!$a['simulationTimescale'] -and !$a['simulationTimeUnit'])) { continue }
        $key = ConvertTo-Json -Compress -InputObject @(
            $cell.sourceConfig, $cell.basisControlInputSha256, $cell.controlInputSha256, $cell.profileId,
            $failure.stage, $failure.regression, $failure['code'], $failure.message,
            $a.file, $a.line, $a['scope'], $a.simulationTime, $a['simulationTimescale'], $a['simulationTimeUnit'],
            $a['severity'], $a['id'], $a['timeText']
        )
        if (!$groups.Contains($key)) { $groups[$key] = [Collections.Generic.List[object]]::new() }
        $groups[$key].Add($cell)
    }
    foreach ($members in $groups.psbase.Values) {
        if ($members.Count -lt 2 -or !($members | Where-Object faultRtlSha256 -CNE $members[0].faultRtlSha256)) { continue }
        $first = $members[0]
        $contrasts = @(foreach ($profile in $Profiles) {
            if ($profile.id -ceq $first.profileId) { continue }
            $detected = [Collections.Generic.List[string]]::new()
            $survived = [Collections.Generic.List[string]]::new()
            foreach ($member in $members) {
                $id = $member.mutationId
                switch -CaseSensitive ($Rows[$id].outcomes[$profile.id]) {
                    'public_detected' { $detected.Add($id) }
                    'survived' { $survived.Add($id) }
                }
            }
            if ($detected.Count -and $survived.Count) {
                [ordered]@{profileId=$profile.id; publicDetected=$detected.ToArray(); survived=$survived.ToArray()}
            }
        })
        [ordered]@{profileId=$first.profileId; regression=$first.observedFailure.regression
            assertion=$first.observedFailure.assertion; message=$first.observedFailure.message
            mutationIds=@($members.mutationId); contrasts=$contrasts}
    }
}

function Get-RtlProfileComparison($Profiles, $Cases) {
    $byProfile=[ordered]@{}
    foreach ($suiteProfile in $Profiles) {
        $byProfile[$suiteProfile.id]=[ordered]@{id=$suiteProfile.id; selection=$suiteProfile; detectionCounts=New-RtlDetectionCounts}
    }
    $rows=[ordered]@{}
    foreach ($cell in $Cases) {
        $outcome=$cell.detection.outcome
        $byProfile[$cell.profileId].detectionCounts[$outcome]++
        if (!$rows.Contains($cell.mutationId)) {
            $rows[$cell.mutationId]=[ordered]@{mutationId=$cell.mutationId; sourceConfig=$cell.sourceConfig
                controlConfig=$cell.basisControlConfig; faultConfig=$cell.basisFaultConfig; rtlFiles=$cell.rtlFiles
                controlBasisSha256=$cell.basisControlInputSha256; faultBasisSha256=$cell.basisFaultInputSha256
                controlRtlSha256=$cell.controlRtlSha256; faultRtlSha256=$cell.faultRtlSha256; outcomes=[ordered]@{}}
        }
        $rows[$cell.mutationId].outcomes[$cell.profileId]=$outcome
    }
    return [ordered]@{mutationCount=$rows.psbase.Count; profileCount=$Profiles.Count; cellCount=$Cases.Count
        profiles=@($byProfile.psbase.Values); rows=@($rows.psbase.Values)
        samePublicFailures=@(Get-RtlSamePublicFailures $Profiles $Cases $rows)}
}
