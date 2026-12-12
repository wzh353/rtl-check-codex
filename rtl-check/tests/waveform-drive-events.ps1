#requires -Version 7.2
param([string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$root = [IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-drive-' + [guid]::NewGuid().ToString('N')))).FullName
$project = Join-Path $root 'priority-select'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/priority-select') -Destination $project -Recurse
$config = Join-Path $project 'rtlcheck.json'
$source = Join-Path $project 'priority_select_tb.sv'
$observer = Join-Path $project 'priority_observer.sv'
$originalConfig = [IO.File]::ReadAllText($config)
$originalSource = [IO.File]::ReadAllText($source)
$originalObserver = [IO.File]::ReadAllText($observer)
$requests = 'priority_select_tb.requests'

function Get-Settings { $originalConfig | ConvertFrom-Json -AsHashtable }
function Invoke-DriveCheck($Settings, [int]$ExitCode = 0) {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $Settings -Depth 15))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root 'runs') -Json
    $rc = $LASTEXITCODE
    $run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($rc -ne $ExitCode -or ($rc -eq 0 -and ($run.status -cne 'passed' -or $run.validation.status -cne 'passed'))) {
        throw "Expected exit $ExitCode, got $rc. $($run.error) $($run.initial.diagnostic)"
    }
    return $run
}
function Assert-Rejected($Wave, [string]$Pattern) {
    if ($Wave.status -cne 'invalid_evidence' -or $Wave.diagnostic -notmatch $Pattern -or
        $Wave.vcdPath -or $Wave.gtkwPath -or $Wave.stimulusPath -or $Wave.eventSamplesPath -or $Wave.driveEventsPath -or
        -not [IO.File]::Exists($Wave.diagnosticVcdPath)) { throw "Expected $Pattern, got $($Wave.status) $($Wave.diagnostic)" }
}
function Read-Rows([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }

try {
    $settings = Get-Settings
    $run = Invoke-DriveCheck $settings
    $wave = $run.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.vcdValueChecks -ne 12 -or $wave.vcdDriveChecks -ne 4 -or $wave.vcdEventChecks -ne 4 -or
        $wave.vcdDriveEvent.assignmentLocation -cne 'priority_select_tb.sv:12' -or $wave.vcdDriveEvent.triggerLocation -cne 'priority_select_tb.sv:13' -or
        $wave.vcdSampleEvents.priority.assertionLocation -cne 'priority_select_tb.sv:18' -or -not $wave.vcdSampleEvents.priority.directDrivePath -or $wave.vcdDriveEvent.maxAtOneTick -ne 3 -or
        -not (Select-String -LiteralPath $run.validation.simulate.stdout -Pattern '^CHECKED_PRIORITY_MASK_PAIRS 256$' -Quiet)) {
        throw "Incomplete priority encoder replay. $($wave.diagnostic)"
    }
    $drives = @(Read-Rows $wave.driveEventsPath)
    $samples = @(Read-Rows $wave.eventSamplesPath)
    if (($drives.ForEach({ $_.values[$requests] }) -join ',') -cne '0010,1010,1000,0000' -or
        ($samples.ForEach({ $_.values.'priority_select_tb.index' }) -join ',') -cne '01,01,11,00' -or
        ($drives.ForEach({ $_.tick }) -join ',') -cne '10000,10000,10000,20000' -or ($drives.ForEach({ $_.slot }) -join ',') -cne '1,2,3,1') { throw 'Wrong drive or assertion series.' }
    for ($i = 0; $i -lt 4; $i++) {
        if ($samples[$i].drive.method -cne 'preceding_event' -or $samples[$i].drive.sequence -ne $i+1 -or $drives[$i].sequence -ne $i+1 -or
            $drives[$i].nativeOrder -ge $samples[$i].nativeOrder) { throw 'Mismatched drive/sample ordering.' }
    }
    Write-Host 'PASS Separates three drives at 10 ns including two different requests with the same winner and verifies all 256 input pairs'

    $selected = @($requests) + @($wave.vcdDriveEvent.lanes | ForEach-Object { $_.sequenceSignal; $_.signals[$requests] })
    $vcd = Read-RtlWaveformAcceptanceVcd $wave.vcdPath $selected
    $view = [IO.File]::ReadAllLines($wave.gtkwPath)
    $checks = @(foreach ($d in $drives) {
        $lane = $wave.vcdDriveEvent.lanes[$d.slot-1]
        $held = $d.sampledSignals[$requests]
        if ($view -cnotcontains $vcd.variables[$held].viewName -or $view -cnotcontains $vcd.variables[$lane.sequenceSignal].viewName) { throw 'Missing GTKWave drive lane.' }
        @{tick=$d.tick;kind='Held input';values=@{$held=$d.values[$requests]}}
        @{tick=$d.tick;kind='Drive sequence';changedSignal=$lane.sequenceSignal;values=@{$lane.sequenceSignal=[Convert]::ToString([long]$d.sequence,2).PadLeft(64,'0')}}
    })
    $checks += @{tick=10000;kind='Raw settled';values=@{$requests='1000'}}
    if ((Confirm-RtlVcdRecords $wave.vcdPath $vcd $checks -TrackEdges) -ne 9 -or
        -not ([IO.File]::ReadAllText($wave.stimulusPath).Contains('requests=10 | valid=1, index=1 | valid=1, index=1 | priority_select_tb.sv:18 | priority_select_tb.checked 事件 #2，槽位 2 | #2，槽位 2，priority_select_tb.sv:12'))) { throw 'The VCD, viewer and table disagree.' }
    Write-Host 'PASS Reads persisted native input lanes and ordinals from the VCD while the raw input retains the final mask'

    $legacy = Get-Settings
    $legacy.waveformAcceptance.Remove('vcdDriveEvent')
    Assert-Rejected (Invoke-DriveCheck $legacy).waveformAcceptance 'duplicate observer drive'
    $small = Get-Settings
    $small.waveformAcceptance.vcdDriveEvent.slots = 2
    Assert-Rejected (Invoke-DriveCheck $small).waveformAcceptance 'tick 10000.*vcdDriveEvent.slots to at least 3'
    Write-Host 'PASS Preserves legacy rejection of duplicate timestamps and reports the exact drive slot capacity needed'

    [IO.File]::WriteAllText($observer, $originalObserver.Replace('drive_tick, priority_select_tb.requests', 'drive_tick, (priority_select_tb.requests == 10 ? 4''b0010 : priority_select_tb.requests)'))
    Assert-Rejected (Invoke-DriveCheck $settings).waveformAcceptance "at tick 10000.*sampled 1010.*logged '0010'"
    [IO.File]::WriteAllText($observer, $originalObserver.Replace('$display("RTL_WAVE_DRIVE', 'if (priority_select_tb.requests != 10) $display("RTL_WAVE_DRIVE'))
    Assert-Rejected (Invoke-DriveCheck $settings).waveformAcceptance 'sampled 1010|no observer sample'
    [IO.File]::WriteAllText($observer, $originalObserver)
    Write-Host 'PASS Rejects a substituted or missing observer drive even if both masks produce the same correct output'

    $misbound = Get-Settings
    $misbound.waveformAcceptance.vcdDriveEvent.anchor = 'shadow = mask;'
    [IO.File]::WriteAllText($source,$originalSource.Replace('event drove, checked;', 'reg [3:0] shadow; event drove, checked;').Replace('-> drove;', "shadow = mask;`n        -> drove;"))
    Assert-Rejected (Invoke-DriveCheck $misbound).waveformAcceptance 'blocking assignment to a selected input'
    $conditional = Get-Settings
    $conditional.waveformAcceptance.vcdDriveEvent.anchor = 'if (!$test$plusargs("skip_drive")) requests = mask;'
    [IO.File]::WriteAllText($source,$originalSource.Replace('requests = mask;', $conditional.waveformAcceptance.vcdDriveEvent.anchor))
    Assert-Rejected (Invoke-DriveCheck $conditional).waveformAcceptance 'blocking assignment to a selected input'
    [IO.File]::WriteAllText($source,$originalSource)
    Write-Host 'PASS Rejects a compiled assignment to a shadow register and a control-flow path bypassing the selected drive'

    $edgeCases = $originalSource.Replace('#10;', '#0;').Replace("apply(4'b0010, 3'b101", "apply(4'bxz01, 3'b100").
        Replace("apply(4'b1010, 3'b101", "apply(4'bxz01, 3'b100")
    [IO.File]::WriteAllText($source,$edgeCases)
    $zero = Get-Settings
    $zero.waveformAcceptance.vcdDriveEvent.slots = 4
    $zero.waveformAcceptance.locations.priority.vcdSampleEvent.slots = 4
    $zeroWave = (Invoke-DriveCheck $zero).waveformAcceptance
    if ($zeroWave.status -cne 'ready' -or (@(Read-Rows $zeroWave.driveEventsPath).ForEach({ $_.values[$requests] }) -join ',') -cne 'XZ01,XZ01,1000,0000' -or
        $zeroWave.vcdDriveEvent.maxAtOneTick -ne 4) { throw "Missing identical four-state drives at tick zero. $($zeroWave.diagnostic)" }
    Write-Host 'PASS Preserves X and Z and identifies repeated identical drives at simulation time zero'

    $shared = Get-Settings
    $shared.waveformAcceptance.vcdDriveEvent.anchor = 'requests = mask; // Commit settled input.'
    $shared.waveformAcceptance.locations.priority.vcdSampleEvent.trigger = 'priority_select_tb.drove'
    [IO.File]::WriteAllText($source,$originalSource.Replace('-> drove;', '').Replace('-> checked;', "$($shared.waveformAcceptance.vcdDriveEvent.anchor)`n        -> drove;"))
    [IO.File]::WriteAllText($observer,$originalObserver.Replace('priority_select_tb.checked)', 'priority_select_tb.drove)').Replace('drive_tick, $simtime(),', '$simtime(), $simtime(),'))
    $sharedWave = (Invoke-DriveCheck $shared).waveformAcceptance
    if ($sharedWave.status -cne 'ready' -or @(Read-Rows $sharedWave.eventSamplesPath | Where-Object { $_.drive.method -cne 'shared_event' -or $_.drive.sequence -ne $_.sequence }).Count) { throw "Shared marker pairing failed. $($sharedWave.diagnostic)" }
    Write-Host 'PASS Matches a shared drive and assertion marker by occurrence independently of callback registration order'

    [IO.File]::WriteAllText($source,$originalSource.Replace('#0;', '#1;'))
    [IO.File]::WriteAllText($observer,$originalObserver)
    $settled = Get-Settings
    $settled.waveformAcceptance.locations.priority.Remove('vcdSampleEvent')
    $plain = (Invoke-DriveCheck $settled).waveformAcceptance
    if ($plain.status -cne 'ready' -or $plain.vcdDriveChecks -ne 4 -or $plain.Contains('eventSamplesPath') -or $plain.vcdValueChecks -ne 12) { throw "Drive-only capture failed. $($plain.diagnostic)" }
    [IO.File]::WriteAllText($source,$originalSource)
    Assert-Rejected (Invoke-DriveCheck $settled).waveformAcceptance 'Cannot identify the input drive.*vcdSampleEvent'
    Write-Host 'PASS Supports independently settled later samples and rejects a same-tick row without assertion ordering'

    $tag = 'priority_select_tb.response_sequence'
    $tagged = Get-Settings
    $tagged.waveformAcceptance.signals += $tag
    $tagged.waveformAcceptance.locations.priority.vcdSampleEvent.driveSequenceSignal = $tag
    $prefix = $originalSource.Substring(0, $originalSource.IndexOf('    task automatic apply'))
    $pipelined = $prefix + @'
    reg [64:0] response_sequence;
    task automatic drive(input [3:0] mask);
        requests = mask;
        -> drove;
        #0;
    endtask
    task automatic check_tag(input [64:0] id);
        response_sequence = id;
        expected = 3'b101;
        scene = "Same winner";
        -> checked;
        if ({valid, index} !== expected)
            $fatal(1, "Unexpected grant");
        #0;
    endtask
    initial begin
        #10; drive(2); drive(10); check_tag(1);
        #1; check_tag(2); check_tag(1);
        #1; drive(8);
        $display("RTL_CHECK_PASS"); $finish;
    end
endmodule
'@
    [IO.File]::WriteAllText($source,$pipelined)
    $tagWave = (Invoke-DriveCheck $tagged).waveformAcceptance
    if ($tagWave.status -cne 'ready' -or $tagWave.vcdDriveChecks -ne 3 -or $tagWave.vcdValueChecks -ne 12) { throw "Missing tagged input identity. $($tagWave.diagnostic)" }
    $tagRows = @(Read-Rows $tagWave.eventSamplesPath)
    if (($tagRows.ForEach({ $_.drive.sequence }) -join ',') -cne '1,2,1' -or ($tagRows.ForEach({ $_.tick }) -join ',') -cne '10000,11000,11000' -or
        @($tagRows | Where-Object { $_.drive.method -cne 'sampled_sequence' -or $_.drive.sequenceBits.Length -ne 65 -or $_.drive.sequenceBits -cne $_.values[$tag] -or -not $_.sampledSignals[$tag] }).Count) { throw 'Tagged samples lost identity or native width.' }
    Assert-Rejected (Invoke-DriveCheck $settings).waveformAcceptance 'Multiple input drives.*driveSequenceSignal'
    Write-Host 'PASS Uses the actual 65-bit scoreboard tag for delayed or reordered samples, repeated checks of one input and an unsampled final drive'

    $reordered = $pipelined.Replace('drive(2); drive(10); check_tag(1);', 'drive(2); drive(10); check_tag(2); check_tag(1);')
    [IO.File]::WriteAllText($source,$reordered)
    Assert-Rejected (Invoke-DriveCheck $settings).waveformAcceptance 'Multiple input drives.*tick 10000.*driveSequenceSignal'
    $correct = (Invoke-DriveCheck $tagged).waveformAcceptance
    if ($correct.status -cne 'ready' -or (@(Read-Rows $correct.eventSamplesPath).ForEach({$_.drive.sequence}) -join ',') -cne '2,1,2,1') { throw 'Out-of-order same-tick retirements must follow their captured tags.' }
    [IO.File]::WriteAllText($source,$pipelined.Replace('drive(2); drive(10); check_tag(1);', 'drive(2); check_tag(1); drive(10); check_tag(1);'))
    Assert-Rejected (Invoke-DriveCheck $settings).waveformAcceptance 'Multiple input drives.*driveSequenceSignal'
    Write-Host 'PASS Rejects guessed same-tick retirements even when two results match or separate issue and check tasks appear to alternate'

    foreach ($bad in @('0', "65'bx", "65'bz", '9', '3')) {
        [IO.File]::WriteAllText($source,$pipelined.Replace('drive(10); check_tag(1);', "drive(10); check_tag($bad);"))
        Assert-Rejected (Invoke-DriveCheck $tagged).waveformAcceptance 'Invalid drive sequence|no corresponding input drive|future input drive'
    }
    [IO.File]::WriteAllText($source,$pipelined.Replace('drive(2); drive(10); check_tag(1);', 'drive(2); check_tag(2); drive(10);'))
    Assert-Rejected (Invoke-DriveCheck $tagged).waveformAcceptance 'future input drive #2'
    Write-Host 'PASS Rejects zero, X, Z, out-of-range, wrong-tick and future same-tick transaction tags'

    [IO.File]::WriteAllText($source,$originalSource.Replace("apply(4'b1010", "#1; apply(4'b1010"))
    [IO.File]::WriteAllText($observer,$originalObserver.Replace('drive_tick, $simtime(),', '(priority_select_tb.requests == 10 ? 10000 : drive_tick), $simtime(),'))
    Assert-Rejected (Invoke-DriveCheck $settings).waveformAcceptance "same tick.*tick 11000 declares drive tick 10000"
    [IO.File]::WriteAllText($observer,$originalObserver)
    Write-Host 'PASS Rejects an observer timestamp pointing to a real earlier drive when the original inline assignment and check share this tick'

    [IO.File]::WriteAllText($source,$originalSource)
    foreach ($kind in @('verify','file','unknown','tag','slots')) {
        $bad = Get-Settings
        switch ($kind) {
            'verify' { $bad.waveformAcceptance.verifyVcd = $false }
            'file' { $bad.waveformAcceptance.vcdDriveEvent.file = 'priority_pairs_tb.sv' }
            'unknown' { $bad.waveformAcceptance.vcdDriveEvent.unused = $true }
            'tag' { $bad.waveformAcceptance.locations.priority.vcdSampleEvent.driveSequenceSignal = 'priority_select_tb.other' }
            'slots' { $bad.waveformAcceptance.vcdDriveEvent.slots = 1.5 }
        }
        if ((Invoke-DriveCheck $bad 2).error -notmatch 'vcdDriveEvent|driveSequenceSignal') { throw "Invalid configuration accepted for $kind." }
    }
    Write-Host 'PASS Validates source ownership, selected signals, slot counts and VCD requirements before simulation'

    if ($ModelSimBin) {
        $other = Get-Settings
        $other.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
        $model = Invoke-DriveCheck $other
        $wave = $model.waveformAcceptance
        if ($model.initial.engine -cne 'modelsim' -or $wave.status -cne 'invalid_evidence' -or $wave.diagnostic -cnotmatch 'explicit \$root' -or
            $wave.vcdPath -or $wave.gtkwPath -or $wave.stimulusPath -or $wave.eventSamplesPath -or $wave.driveEventsPath -or
            -not (Select-String -LiteralPath $model.validation.simulate.stdout -Pattern '^# CHECKED_PRIORITY_MASK_PAIRS 256$' -Quiet)) { throw 'Missing ModelSim cross-check.' }
        Write-Host 'PASS Repeats original assertions and all 256 ordered input pairs under ModelSim'
    }
} finally {
    if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($root)) -ceq $temp.TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-drive-[0-9a-f]{32}$') { Remove-Item -LiteralPath $root -Recurse -Force }
}
