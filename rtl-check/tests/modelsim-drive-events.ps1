#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$ModelSimBin) {
    try { $ModelSimBin = Split-Path -Parent (Find-RtlExecutable 'vsim') }
    catch { Write-Host 'SKIP ModelSim drive-event tests require ModelSim'; return }
}
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-ms-drives-' + [guid]::NewGuid().ToString('N').Substring(0,10)))).FullName
$example = Join-Path $kit 'examples/evaluation/priority-select'
$inputs = @('priority_select.sv','priority_select_tb.sv','priority_pairs_tb.sv','priority_observer.sv')
$exampleDigest = Get-RtlInputDigest $example $inputs
$project = Join-Path $root 'priority-select'
Copy-Item -LiteralPath $example -Destination $project -Recurse
$cli = Join-Path $kit 'rtl-check.ps1'
$config = Join-Path $project 'rtlcheck.json'
$tb = Join-Path $project 'priority_select_tb.sv'
$observer = Join-Path $project 'priority_observer.sv'
$originalTb = [IO.File]::ReadAllText($tb)
$profile = [IO.File]::ReadAllText($config)
$rooted = '$root.priority_select_tb.requests = mask;'
$signal = 'priority_select_tb.requests'
$readout = [IO.File]::ReadAllText($observer).Replace('module priority_observer;', "module priority_observer;`n    timeunit 1fs; timeprecision 1fs;").Replace('$simtime()', '$time')
[IO.File]::WriteAllText($observer, $readout)
$withRoot = $originalTb.Replace('requests = mask;', $rooted)
$withRepeat = $withRoot.Replace('        apply(4''b1000, 3''b111, "Withdraw bit one");', @'
        apply(4'b1000, 3'b111, "Withdraw bit one");
        apply(4'b1000, 3'b111, "Repeat the same mask");
        apply(4'b0z1x, 3'b101, "Drive four-state inputs");
'@)

function Check([string]$Name, [string]$Source, [string]$Anchor = $rooted, [string]$Select = $signal, [switch]$Tagged) {
    [IO.File]::WriteAllText($tb, $Source)
    $settings = $profile | ConvertFrom-Json -AsHashtable
    $settings.simulator = @{ engine='modelsim'; binDirectory=$ModelSimBin }
    $settings.waveformAcceptance.vcdDriveEvent.anchor = $Anchor
    $settings.waveformAcceptance.vcdDriveEvent.signals = @($Select)
    $settings.waveformAcceptance.vcdDriveEvent.slots = 8
    $settings.waveformAcceptance.locations.priority.vcdSampleEvent.slots = 8
    if ($Tagged) {
        $tag = 'priority_select_tb.drive_order'
        $settings.waveformAcceptance.signals += $tag
        $settings.waveformAcceptance.locations.priority.vcdSampleEvent.signals += $tag
        $settings.waveformAcceptance.locations.priority.vcdSampleEvent.driveSequenceSignal = $tag
        $sourceObserver = $readout.Replace('|valid=%b,index=%b",', '|valid=%b,index=%b,drive_order=%b",').Replace(
            'priority_select_tb.valid, priority_select_tb.index);', "priority_select_tb.valid, priority_select_tb.index, $tag);")
    } else { $sourceObserver = $readout }
    [IO.File]::WriteAllText($observer, $sourceObserver)
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 16))
    $digest = Get-RtlInputDigest $project $inputs
    $out = & pwsh -NoProfile -File $cli check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 60 -Json
    $code = $LASTEXITCODE
    $run = ($out -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $run.status -cne 'passed' -or $run.validation.status -cne 'passed' -or $run.error -or
        (Get-RtlInputDigest $project $inputs) -cne $digest -or (Get-RtlInputDigest $example $inputs) -cne $exampleDigest) {
        throw "$Name must pass the original assertions and independent validation with all test files unchanged. $($run.error) $($run.runDirectory)"
    }
    return $run
}

function Assert-Rejected($Run, [string]$Reason) {
    $wave = $Run.waveformAcceptance
    if ($wave.status -cne 'invalid_evidence' -or $wave.diagnostic -cnotmatch $Reason -or
        $wave.vcdPath -or $wave.gtkwPath -or $wave.stimulusPath -or $wave.driveEventsPath -or $wave.eventSamplesPath -or $wave.openCommand) {
        throw "Expected evidence rejection for '$Reason', got '$($wave.status)' and '$($wave.diagnostic)'. $($Run.runDirectory)"
    }
}

try {
    $run = Check 'repeated' $withRepeat
    $wave = $run.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.vcdDriveChecks -ne 6 -or $wave.vcdEventChecks -ne 6 -or
        $wave.vcdDriveEvent.assignmentLocation -cne 'priority_select_tb.sv:12' -or
        $wave.vcdDriveEvent.triggerLocation -cne 'priority_select_tb.sv:13' -or
        $wave.vcdDriveEvent.completionLocation -cne 'priority_select_tb.sv:14' -or $wave.timescale -cne '1fs' -or
        $wave.vcdDriveEvent.assignedSignal -cne $signal -or $wave.testParameters.compile -ccontains '-linedebug' -or
        $wave.compile.arguments -cnotcontains '-linedebug') {
        throw "ModelSim must bind and export six original drives. $($wave.status) $($wave.diagnostic) $($run.runDirectory)"
    }
    $drives = [IO.File]::ReadAllText($wave.driveEventsPath) | ConvertFrom-Json -AsHashtable
    $samples = [IO.File]::ReadAllText($wave.eventSamplesPath) | ConvertFrom-Json -AsHashtable
    if (($drives.tick -join ',') -cne '10000000,10000000,10000000,10000000,10000000,20000000' -or
        ($drives.slot -join ',') -cne '1,2,3,4,5,1' -or ($drives.sequence -join ',') -cne '1,2,3,4,5,6' -or
        (($drives | ForEach-Object {$_.values[$signal]}) -join ',') -cne '0010,1010,1000,1000,0Z1X,0000' -or
        ($samples.drive.sequence -join ',') -cne '1,2,3,4,5,6' -or
        $samples[4].values['priority_select_tb.index'] -cne '01' -or $drives[3].valueBeforeWrite -cne '1000' -or
        $drives[4].valueBeforeWrite -cne '1000' -or $drives[5].valueBeforeWrite -cne '0Z1X' -or
        $drives[3].pulseSource -cne 'modelsim_vcd') {
        throw 'ModelSim lost the order, unchanged write, or exact four-state input.'
    }
    $view = [IO.File]::ReadAllText($wave.gtkwPath)
    $table = [IO.File]::ReadAllText($wave.stimulusPath)
    if (!$view.Contains($drives[3].sampledSignals[$signal]) -or !$view.Contains($drives[4].sampledSignals[$signal]) -or
        $table -cnotmatch 'Repeat the same mask.+10.+10.+requests=8' -or
        $table -cnotmatch 'Drive four-state inputs.+10.+10.+requests=0Z1X') { throw 'GTKWave and stimulus.md must retain both drive slots.' }
    Write-Host 'PASS ModelSim captures repeated same-tick stores and four-state values from the original testbench'

    # Let the observer arm before the first named event, while staying at tick zero.
    $startup = (Check 'startup-only' ($withRepeat.Replace('        #10;', '        #0;'))).waveformAcceptance
    if ($startup.status -cne 'ready' -or $startup.vcdSource -cne 'modelsim_wlf' -or !$startup.startupEventListPath) {
        throw "Expected native ModelSim evidence for all drives and checks at tick zero. $($startup.status) $($startup.diagnostic)"
    }
    $initialDrives = [IO.File]::ReadAllText($startup.driveEventsPath) | ConvertFrom-Json -AsHashtable
    $initialSamples = [IO.File]::ReadAllText($startup.eventSamplesPath) | ConvertFrom-Json -AsHashtable
    if (($initialDrives.tick -join ',') -cne '0,0,0,0,0,0' -or ($initialDrives.slot -join ',') -cne '1,2,3,4,5,6' -or
        ($initialSamples.drive.sequence -join ',') -cne '1,2,3,4,5,6' -or
        @($initialDrives | Where-Object pulseSource -cne 'modelsim_list').Count -or
        $initialDrives[3].valueBeforeWrite -cne '1000' -or $initialDrives[4].values[$signal] -cne '0Z1X') {
        throw 'The tick-zero drive evidence lost a pulse, hold, or four-state value.'
    }
    Write-Host 'PASS ModelSim exports six tick-zero writes and paired assertions using the native event list and WLF'

    $steady = $withRoot -creplace "apply\(4'b[01]{4}, 3'b[01]{3}", "apply(4'b0000, 3'b000"
    $steady = $steady.Replace('        expected = result;', '').Replace('        scene = label_text;', '').Replace(
        ('        ' + $rooted), (('        expected = result;', '        scene = label_text;', "        $rooted") -join [Environment]::NewLine))
    $steady = $steady -creplace '(?m)^        #0;\r?\n(?=(?:\r?\n)*        -> checked;)', ''
    $stable = (Check 'all-writes-steady' $steady).waveformAcceptance
    if ($stable.status -cne 'ready' -or $stable.vcdDriveEvent.completionLocation -cne $stable.vcdSampleEvents.priority.triggerLocation) {
        throw "Expected the original check and drive to share the breakpoint line. $($stable.status) $($stable.diagnostic)"
    }
    $same = [IO.File]::ReadAllText($stable.driveEventsPath) | ConvertFrom-Json -AsHashtable
    if ($same.Count -ne 4 -or @($same | Where-Object {$_.valueBeforeWrite -cne '0000' -or $_.values[$signal] -cne '0000'}).Count) {
        throw 'Four writes that hold the current value must still be exported.'
    }
    Write-Host 'PASS ModelSim binds four unchanged writes when drive completion shares the next check breakpoint'

    $shadow = $withRoot.Replace("        $rooted", ('        reg [3:0] requests;' + "`n        $rooted`n        requests = mask;"))
    Assert-Rejected (Check 'shadow' $shadow 'requests = mask;') 'explicit .root'
    Write-Host 'PASS ModelSim rejects a shadowing local even when original assertions and module pin values agree'

    Assert-Rejected (Check 'wrong-selected-input' $withRoot $rooted 'priority_select_tb.valid') 'selected input'
    Write-Host 'PASS ModelSim rejects a rooted assignment to a signal outside the drive selection'

    $late = $withRoot.Replace("        $rooted", "        $rooted`n        #0;")
    Assert-Rejected (Check 'nonadjacent' $late) 'directly after'
    Write-Host 'PASS ModelSim rejects a delay between the selected blocking write and the event'

    $indirect = $withRepeat.Replace('        expected = result;', "        if (1) expected = result;")
    Assert-Rejected (Check 'ambiguous-same-tick' $indirect) 'without a provable alternating drive/assertion path'
    Write-Host 'PASS ModelSim requires a scoreboard sequence when a same-tick check follows unproven control flow'

    $taggedTb = $indirect.Replace('    reg [2:0] expected;', ('    reg [2:0] expected;' + [Environment]::NewLine + '    int unsigned drive_order = 0;'))
    $taggedTb = $taggedTb.Replace("        $rooted", ('        drive_order = drive_order + 1;' + [Environment]::NewLine + "        $rooted"))
    $tagged = (Check 'same-tick-with-scoreboard' $taggedTb -Tagged).waveformAcceptance
    if ($tagged.status -cne 'ready') { throw "The original scoreboard tag should identify the drive. $($tagged.diagnostic)" }
    $links = ([IO.File]::ReadAllText($tagged.eventSamplesPath) | ConvertFrom-Json -AsHashtable).drive
    if (($links.sequence -join ',') -cne '1,2,3,4,5,6' -or @($links | Where-Object method -cne 'sampled_sequence').Count) {
        throw 'The replay did not associate every check with its sampled scoreboard sequence.'
    }
    Write-Host 'PASS ModelSim verifies the original scoreboard sequence for six drives through conditional control flow'

    $extra = $withRoot.Replace('    initial begin', "    initial begin #15; -> drove; end`n    initial begin")
    Assert-Rejected (Check 'unbound-drive' $extra) 'has no bound original drive'
    Write-Host 'PASS ModelSim rejects a native drive pulse outside the compiled breakpoint interval'
} finally {
    if ($EvidenceDir) { Write-Host "ModelSim drive event evidence: $root" }
}
