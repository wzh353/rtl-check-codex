#requires -Version 7.2
param([string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$name = 'rtl-terminal-sample-' + [guid]::NewGuid().ToString('N')
$root = [IO.Directory]::CreateDirectory((Join-Path $temp $name)).FullName
$output = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { Join-Path $root 'runs' }

function Invoke-TerminalCheck([string]$Project, $Settings, [int]$Code = 0) {
    $config = Join-Path $Project 'rtlcheck.json'
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $Settings -Depth 20))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir $output -Json
    $exitCode = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($exitCode -ne $Code) { throw "Expected exit $Code, got $exitCode. $($result.error) $($result.initial.diagnostic)" }
    return $result
}

function Assert-InvalidTerminalEvidence($Result, [string]$Diagnostic) {
    $wave = $Result.waveformAcceptance
    if ($Result.status -cne 'passed' -or $wave.status -cne 'invalid_evidence' -or $wave.diagnostic -notmatch $Diagnostic -or
        $wave.vcdPath -or $wave.gtkwPath -or $wave.stimulusPath -or !$wave['diagnosticVcdPath']) {
        throw "Expected withheld waveforms for $Diagnostic. Got $($wave.status) $($wave.diagnostic)."
    }
}

try {
    $comma = Join-Path $root 'comma-align'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/comma-align') -Destination $comma -Recurse
    $commaTb = Join-Path $comma 'comma_align_tb.sv'
    $commaObserver = Join-Path $comma 'comma_observer.sv'
    $defaultTb = [IO.File]::ReadAllText($commaTb)
    $closingDelay = '(?m)^        #1;\r?\n(?=        \$display\("COMMA_PUBLIC_PASS)'
    if ([regex]::Matches($defaultTb,$closingDelay).Count -ne 1) { throw 'Unexpected comma exercise termination.' }
    $terminalTb = $defaultTb -creplace $closingDelay, ''
    [IO.File]::WriteAllText($commaTb,$terminalTb)
    $commaSettings = Get-Content -LiteralPath (Join-Path $comma 'rtlcheck.json') -Raw | ConvertFrom-Json -AsHashtable
    $protected = @(Get-ChildItem -LiteralPath $comma -File | Where-Object Name -CNE 'rtlcheck.json' | Get-FileHash)
    $control = Invoke-TerminalCheck $comma $commaSettings
    Assert-InvalidTerminalEvidence $control "event 'boundary' #11 at tick 116000 has no observer sample"
    Write-Host 'PASS Reproduces a lost last observer row after all original assertions and independent checks pass'

    $terminalSpec = @{expectedSignal='comma_align_tb.expected';driveTickSignal='comma_observer.drive_tick'}
    $commaSettings.waveformAcceptance.locations.boundary.vcdSampleEvent.terminalSample = $terminalSpec
    $passing = Invoke-TerminalCheck $comma $commaSettings
    $wave = $passing.waveformAcceptance
    if ($wave.status -cne 'ready' -or $wave.sampleCount -ne 11 -or $wave.vcdValueChecks -ne 99 -or $wave.vcdEventChecks -ne 11 -or
        $wave.vcdDriveChecks -ne 11 -or $wave.terminalSample.sequence -ne 11 -or $wave.terminalSample.tick -cne '116000' -or
        $wave.terminalSample.driveTick -cne '110000' -or $passing.validation.status -cne 'passed') { throw "The true last assertion was not retained. $($wave.diagnostic)" }
    foreach ($file in $protected) {
        if ((Get-FileHash -LiteralPath $file.Path).Hash -cne $file.Hash) { throw "A protected input changed at $($file.Path)." }
    }
    $rows = Get-Content -LiteralPath $wave.eventSamplesPath -Raw | ConvertFrom-Json -AsHashtable
    $tail = $rows[-1]
    $table = [IO.File]::ReadAllText($wave.stimulusPath)
    if ($rows.Count -ne 11 -or $tail.sampleSource -cne 'native_terminal_assertion' -or $tail.tick -ne 116000 -or
        $tail.expectedValues.'comma_align_tb.locked' -cne '0' -or $tail.values.'comma_align_tb.locked' -cne '0' -or
        $tail.drive.sequence -ne 11 -or !$table.Contains('| boundary 末次断言 | 110 ns | 116 ns |') -or
        @(Select-String -LiteralPath $wave.samplingLogPath -Pattern '^RTL_WAVE_SAMPLE\|').Count -ne 10 -or
        !(Select-String -LiteralPath $wave.samplingLogPath -Pattern '^RTL_EVENT_END\|[^|]+\|boundary\|116000\|11$' -Quiet)) {
        throw 'The published row cannot be attributed to the original terminal sample and drive.'
    }
    Write-Host 'PASS Recovers the compiled comparison, original drive and VCD-persisted event at the exact finish tick'

    [IO.File]::WriteAllText($commaTb,$defaultTb)
    $complete = (Invoke-TerminalCheck $comma $commaSettings).waveformAcceptance
    if ($complete.status -cne 'ready' -or $complete.sampleCount -ne 11 -or $complete.Contains('terminalSample')) {
        throw "A complete observer stream should supply its original last row. $($complete.diagnostic)"
    }
    [IO.File]::WriteAllText($commaTb,$terminalTb)
    Write-Host 'PASS Preserves a complete observer stream when the optional terminal binding is configured'

    $originalObserver = [IO.File]::ReadAllText($commaObserver)
    [IO.File]::WriteAllText($commaObserver,$originalObserver.Replace('$display("RTL_WAVE_SAMPLE','if (comma_align_tb.scene != "Idle between training commas") $display("RTL_WAVE_SAMPLE'))
    Assert-InvalidTerminalEvidence (Invoke-TerminalCheck $comma $commaSettings) 'differs from observer tick'
    [IO.File]::WriteAllText($commaObserver,$originalObserver)
    Write-Host 'PASS Withholds artifacts when an earlier observer sample is missing'

    $scalar = [IO.Directory]::CreateDirectory((Join-Path $root 'four-state')).FullName
    [IO.File]::WriteAllText((Join-Path $scalar 'echo_bits.sv'),@'
module echo_bits(input wire [1:0] driven, output wire [1:0] observed);
    assign observed = driven;
endmodule
'@)
    $scalarTb = Join-Path $scalar 'terminal_tb.sv'
    $testbench = @'
`timescale 1ns/1ps
module terminal_tb;
    reg [1:0] driven = 0;
    reg [1:0] expected = 2'bxz, spare = 2'bxz;
    wire [1:0] observed;
    event drove, checked;
    echo_bits dut (.*);
    initial begin
        #10;
        driven = 2'bxz;
        -> drove;
        #1;
        repeat (1) begin
            -> checked;
            if (observed !== expected)
                $fatal(1, "expected=%b observed=%b", expected, observed);
        end
        $display("TERMINAL_PASS");
        $finish;
    end
endmodule
'@
    [IO.File]::WriteAllText($scalarTb,$testbench)
    $scalarObserver = Join-Path $scalar 'observer.sv'
    $observerText = @'
module terminal_observer;
    time drive_tick;
    time wrong_tick = 64'd7;
    initial $display("RTL_WAVE_SEED|none");
    always @(terminal_tb.drove) begin
        drive_tick = $simtime();
        $display("RTL_WAVE_DRIVE|%0d|driven=%b", drive_tick, terminal_tb.driven);
    end
endmodule
'@
    [IO.File]::WriteAllText($scalarObserver,$observerText)
    $scalarSettings = [ordered]@{top='terminal_tb';sources=@('echo_bits.sv');testbenches=@('terminal_tb.sv');passMarker='TERMINAL_PASS';
        waveformAcceptance=@{observer='observer.sv';observerTop='terminal_observer';signals=@('terminal_tb.driven','terminal_tb.observed');
            expectedSource='testbench';verifyVcd=$true;locations=@{sample=@{file='terminal_tb.sv';anchor='if (observed !== expected)';
                vcdSampleEvent=@{trigger='terminal_tb.checked';signals=@('terminal_tb.observed');slots=2;
                    terminalSample=@{expectedSignal='terminal_tb.expected';driveTickSignal='terminal_observer.drive_tick'}}}}}}
    $scalarRun = Invoke-TerminalCheck $scalar $scalarSettings
    $scalarWave = $scalarRun.waveformAcceptance
    if ($scalarWave.status -cne 'ready' -or $scalarWave.sampleCount -ne 1 -or $scalarWave.terminalSample.tick -cne '11000') {
        throw "A replay containing only its last assertion could not export. $($scalarWave.diagnostic)"
    }
    $scalarRow = @(Get-Content -LiteralPath $scalarWave.eventSamplesPath -Raw | ConvertFrom-Json -AsHashtable)[0]
    if ($scalarRow.expectedValues.'terminal_tb.observed' -cne 'XZ' -or $scalarRow.values.'terminal_tb.observed' -cne 'XZ' -or
        @(Select-String -LiteralPath $scalarWave.samplingLogPath -Pattern '^RTL_WAVE_SAMPLE\|').Count -ne 0) {
        throw 'Sole terminal sample lost X/Z or used an observer record.'
    }
    Write-Host 'PASS Preserves X and Z and exports even when the sole assertion has no observer row'

    $binding = $scalarSettings.waveformAcceptance.locations.sample.vcdSampleEvent.terminalSample
    $binding.expectedSignal = 'terminal_tb.spare'
    Assert-InvalidTerminalEvidence (Invoke-TerminalCheck $scalar $scalarSettings) 'must be the right operand'
    $binding.expectedSignal = 'terminal_tb.expected'
    Write-Host 'PASS Rejects a same-value testbench signal that the original compiled assertion did not read'

    $scalarSettings.waveformAcceptance.locations.sample.anchor = 'if (observed != expected)'
    [IO.File]::WriteAllText($scalarTb,$testbench.Replace('observed !== expected','observed != expected'))
    Assert-InvalidTerminalEvidence (Invoke-TerminalCheck $scalar $scalarSettings) 'original four-state comparison'
    [IO.File]::WriteAllText($scalarTb,$testbench)
    $scalarSettings.waveformAcceptance.locations.sample.anchor = 'if (observed !== expected)'
    Write-Host 'PASS Requires the original compiled four-state comparison before publishing X/Z expectations'

    $binding.driveTickSignal = 'terminal_observer.wrong_tick'
    Assert-InvalidTerminalEvidence (Invoke-TerminalCheck $scalar $scalarSettings) 'has no corresponding drive at tick 7'
    $binding.driveTickSignal = 'terminal_observer.drive_tick'
    Write-Host 'PASS Rejects a captured drive time with no corresponding observed inputs'

    [IO.File]::WriteAllText($scalarTb,$testbench.Replace('repeat (1)', 'repeat (2)'))
    Assert-InvalidTerminalEvidence (Invoke-TerminalCheck $scalar $scalarSettings) 'has no observer sample'
    [IO.File]::WriteAllText($scalarTb,$testbench)
    Write-Host 'PASS Rejects ambiguous missing rows when two assertions use the same site and final tick'

    [IO.File]::WriteAllText($scalarTb,$testbench.Replace('$finish;','#1; $finish;'))
    Assert-InvalidTerminalEvidence (Invoke-TerminalCheck $scalar $scalarSettings) 'simulation end|has no observer sample'
    Write-Host 'PASS Requires the recovered row to coincide with actual native simulation end'
} finally {
    if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($root)) -ceq $temp -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-terminal-sample-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
