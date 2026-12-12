#requires -Version 7.2
param([string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$ModelSimBin) {
    try { $ModelSimBin = Split-Path -Parent (Find-RtlExecutable 'vsim') }
    catch { Write-Host 'SKIP ModelSim startup assertion events require ModelSim'; return }
}
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath().TrimEnd('\','/') }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-ms-startup-events-' + [guid]::NewGuid().ToString('N').Substring(0,10)))).FullName
$project = Join-Path $root 'sticky-status'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/sticky-status') -Destination $project -Recurse
$config = Join-Path $project 'rtlcheck.json'
$tb = Join-Path $project 'sticky_status_tb.sv'
$observer = Join-Path $project 'sticky_observer.sv'
$profile = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
$profile.simulator = @{engine='modelsim';binDirectory=$ModelSimBin}
$profile.waveformAcceptance.locations.bus.vcdSampleEvent.slots = 3
[IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $profile -Depth 16))
$record = @'
        if (label_text == "Initial first" || label_text == "Initial second" || label_text == "Initial reset state")
            $display("RTL_WAVE_SAMPLE|0|0|%s|bus|status=%b|status=%b", scene, expected, status);
        if (label_text != "Initial first") #0;
'@
$startup = @'
        #0;
        drive(0, 0, 0);
        check_now(2'bx0, "Initial first");
        check_now(2'bx0, "Initial second");
        clk = 1;
        nba_marker <= ~nba_marker;
        @(nba_marker);
        #0;
        check_now(2'b00, "Initial reset state");
        clk = 0;
        #5 clk = 1;
'@
$testbench = [IO.File]::ReadAllText($tb).
    Replace('        #0; // Let event monitors read the exact value used by this assertion.', $record).
    Replace('        #5 clk = 1;', $startup)
[IO.File]::WriteAllText($observer, [IO.File]::ReadAllText($observer).Replace('$display("RTL_WAVE_SAMPLE', 'if (observed_tick() != 0) $display("RTL_WAVE_SAMPLE'))
$inputs = @('rtlcheck.json','sticky_status.sv','sticky_status_tb.sv','sticky_history_tb.sv','sticky_observer.sv')
$signal = 'sticky_status_tb.status'

function Invoke-StartupCheck([string]$Name, [string]$Testbench) {
    [IO.File]::WriteAllText($tb,$Testbench)
    $before = Get-RtlInputDigest $project $inputs
    $lines = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 60 -Json
    $code = $LASTEXITCODE
    $report = ($lines -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $report.status -cne 'passed' -or $report.validation.status -cne 'passed' -or
        $before -cne (Get-RtlInputDigest $project $inputs) -or
        !(Select-String -LiteralPath $report.validation.simulate.stdout -Pattern '^# CHECKED_STICKY_HISTORIES 4096$' -Quiet)) {
        throw "Original checks or the immutable snapshot failed in $Name. $($report.error) $($report.runDirectory)"
    }
    $report.waveformAcceptance
}

function Assert-StartupRejected($Wave, [string]$Pattern) {
    if ($Wave.status -cne 'invalid_evidence' -or $Wave.diagnostic -cnotmatch $Pattern -or
        $Wave.vcdPath -or $Wave.gtkwPath -or $Wave.stimulusPath -or $Wave.eventSamplesPath -or $Wave.startupEventListPath) {
        throw "Expected invalid startup evidence matching '$Pattern', got '$($Wave.status)' and '$($Wave.diagnostic)'."
    }
}

try {
    $wave = Invoke-StartupCheck 'startup-three' $testbench
    if ($wave.status -cne 'ready' -or $wave.engine -cne 'modelsim' -or $wave.timescale -cne '1fs' -or
        $wave.vcdEventChecks -ne 10 -or $wave.vcdSettledDifferenceSamples -ne 4 -or $wave.vcdValueChecks -ne 28 -or
        !$wave.startupEventListPath -or ![IO.File]::Exists($wave.startupEventListPath)) {
        throw "ModelSim should verify all three checks at tick zero and seven later checks. $($wave.status) $($wave.diagnostic) $($wave.samplingLogPath)"
    }
    $rows = [IO.File]::ReadAllText($wave.eventSamplesPath) | ConvertFrom-Json -AsHashtable
    $zero = @($rows | Where-Object tick -eq 0)
    if (($zero.sequence -join ',') -cne '1,2,3' -or ($zero.slot -join ',') -cne '1,2,3' -or
        (($zero | ForEach-Object {$_.values[$signal]}) -join ',') -cne 'X0,X0,00' -or
        @($zero | Where-Object pulseSource -CEQ 'modelsim_list').Count -ne 3 -or
        @($rows | Where-Object pulseSource -CEQ 'modelsim_vcd').Count -ne 7 -or
        $zero[0].settledDifferences[$signal] -cne '00' -or $zero[1].settledDifferences[$signal] -cne '00') {
        throw 'Assertion order, startup sample values, or native provenance differs.'
    }
    $nativeList = [IO.File]::ReadAllText($wave.startupEventListPath)
    if ([regex]::Matches($nativeList,'(?m)^/sticky_status_tb/checked_status[ \t]+\r?$').Count -ne 3 -or
        $nativeList -cnotmatch '(?m)^/sticky_status_tb/checked_status[ \t]+\r?\n/sticky_status_tb/checked_status[ \t]+\r?$' -or
        $nativeList -cmatch '(?m)^@[1-9]') { throw 'The initial event listing must retain two consecutive pulses in the same delta and one later delta.' }
    Write-Host 'PASS ModelSim verifies two same-delta startup pulses, an NBA startup pulse, and seven later event samples'

    $extra = $testbench.Replace('check_now(2''b00, "Initial reset state");', "check_now(2'b00, `"Initial reset state`");`n        -> checked_status;")
    Assert-StartupRejected (Invoke-StartupCheck 'unbound-startup-pulse' $extra) 'startup event.*at tick 0.*unbound'
    Write-Host 'PASS ModelSim rejects an extra native startup pulse after the last startup assertion'

    $shadow = $testbench.Replace('        expected = value;', "        event checked_status;`n        expected = value;").
        Replace('        -> checked_status;', "        -> sticky_status_tb.checked_status;`n        -> checked_status;")
    Assert-StartupRejected (Invoke-StartupCheck 'same-delta-shadow' $shadow) 'startup event.*at tick 0.*(?:before|between)'
    Write-Host 'PASS ModelSim rejects a same-delta startup pulse from outside the bound trigger statement'

    $start = $testbench.IndexOf('        #5 clk = 1;', [StringComparison]::Ordinal)
    $finish = $testbench.IndexOf('        $display("RTL_CHECK_PASS");', [StringComparison]::Ordinal)
    $onlyZero = ($testbench.Substring(0,$start) + $testbench.Substring($finish)).
        Replace('drive(0, 0, 0);','drive(0, 1''bz, 0);').Replace('2''bx0, "Initial','2''bxz, "Initial').
        Replace('2''b00, "Initial reset state"','2''b0z, "Initial reset state"')
    $stopped = Invoke-StartupCheck 'finishes-at-zero' $onlyZero
    if ($stopped.status -cne 'ready' -or $stopped.vcdEventChecks -ne 3 -or $stopped.vcdValueChecks -ne 6 -or
        $stopped.vcdSource -cne 'modelsim_wlf' -or $stopped.wlfConversion.exitCode -ne 0 -or
        ![IO.File]::Exists($stopped.startupEventListPath) -or ![IO.File]::Exists($stopped.gtkwPath)) {
        throw "ModelSim should export a startup-only simulation. $($stopped.status) $($stopped.diagnostic)"
    }
    $lastRows = [IO.File]::ReadAllText($stopped.eventSamplesPath) | ConvertFrom-Json -AsHashtable
    if ($lastRows.Count -ne 3 -or ($lastRows.tick -join ',') -cne '0,0,0' -or
        (($lastRows | ForEach-Object {$_.values[$signal]}) -join ',') -cne 'XZ,XZ,0Z') {
        throw 'The WLF conversion changed the time-zero samples.'
    }
    Write-Host 'PASS ModelSim converts the startup WLF and preserves leading zeroes and X/Z in the same packed value'
} finally {
    if ($EvidenceDir) { Write-Host "EVIDENCE $root" }
    elseif ([IO.Path]::GetDirectoryName($root) -ceq [IO.Path]::GetFullPath($parent).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-ms-startup-events-[0-9a-f]{10}$') { Remove-Item -LiteralPath $root -Recurse -Force }
}
