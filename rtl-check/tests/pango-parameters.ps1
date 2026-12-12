#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$examples = Join-Path $kit 'examples/evaluation'
if (-not $PdsShell) {
    $PdsShell = (Get-Command pds_shell -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $tool = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($tool) { $ModelSimBin = Split-Path -Parent $tool.Source }
}
if (-not $PdsShell -or -not $ModelSimBin) { Write-Host 'SKIP Pango parameter integration requires PDS and ModelSim.'; exit 0 }

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Invoke-Check([string]$Config, [string]$Name, [int]$ExpectedCode) {
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $Config -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedCode) { throw "$Name returned $code. $($report.error) $($report.runDirectory)" }
    return $report
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pds-param-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$priorPath = $env:PATH
try {
    $env:PATH = ((Split-Path -Parent $PdsShell), $ModelSimBin, $priorPath) -join [IO.Path]::PathSeparator
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest (Join-Path $examples 'pango-parameters.json') `
        -Mode check -ReuseControls -Parallelism 2 -OutDir (Join-Path $root 'evaluation') -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $evaluation = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $evaluation.metrics.faultsAtExpectedStage -ne 1) { throw "PDS parameter calibration failed. $root" }
    $case = $evaluation.cases[0]
    $clean = Read-Data $case.control.reportPath
    $fault = Read-Data $case.fault.reportPath
    $top = $clean.initial.synthesis.elaboration
    $binding = $clean.initial.netlist.parameterBinding
    $value = $binding.values[0]
    $bits = '00000000000000000000000000000011'
    if ($top.configured.COUNTER_BITS -ne 3 -or $top.values.COUNTER_BITS.bits -cne $bits -or
        $binding.status -cne 'matched' -or $binding.instance -cne 'blink_tb.dut' -or $value.name -cne 'COUNTER_BITS' -or
        $value.rtl.bits -cne $bits -or $value.replay.bits -cne $bits -or $value.replay.description -cne 'Integer' -or
        $clean.initial.fit.board.matchedPinCount -ne 3 -or $clean.initial.timing.clocks.board_clk -ne 20 -or
        $clean.validation.status -cne 'passed') { throw 'The MES50HP build did not carry the measured hardware and public DUT variant into replay.' }
    Write-Host 'PASS Verifies the three-bit PDS, RTL and routed counter plus independent board acceptance'

    $failure = $fault.initial.netlist.check.firstError
    if ($fault.initial.netlist.parameterBinding.status -cne 'matched' -or $fault.initial.simulate.exitCode -ne 0 -or
        -not $failure.fromTestbench -or $failure.inputFile -cne 'blink_tb.sv' -or
        $failure.simulationTime -ne 51 -or $failure.simulationTimeUnit -cne 'ns' -or $fault.validation) {
        throw 'The matched variant did not preserve the original public fault at 51 ns.'
    }
    Write-Host 'PASS Locates the actual implementation-only polarity fault in the unchanged testbench'

    $offset = Join-Path $root 'offset'
    Copy-Item -LiteralPath (Join-Path $examples 'pango-offset') -Destination $offset -Recurse
    $config = Join-Path $offset 'rtlcheck.json'
    $profile = Read-Data $config
    $signed = Invoke-Check $config 'signed' 0
    $netlist = $signed.initial.netlist
    $bias = $netlist.parameterBinding.values | Where-Object name -CEQ 'BIAS'
    $mask = $netlist.parameterBinding.values | Where-Object name -CEQ 'MASK'
    $capacity = $netlist.parameterBinding.values | Where-Object name -CEQ 'CAPACITY'
    $probeArgs = $netlist.interface.rtl.elaborate.arguments
    $runArgs = $netlist.check.simulate.arguments
    foreach ($arg in '+CHECK_OFFSET', '-g/offset_tb/TEST_WIDTH=5', '-g/offset_tb/TEST_BIAS=-3') {
        if ($arg -cnotin $probeArgs -or $arg -cnotin $runArgs) { throw "The original public elaboration argument $arg was lost." }
    }
    if ($netlist.parameterBinding.status -cne 'matched' -or $bias.synthesized.bits -cne '1101' -or
        $bias.rtl.description -cne 'Signed Register [3:0]' -or $bias.replay.description -cne $bias.rtl.description -or
        $mask.synthesized.bits -cne '11111' -or $mask.replay.description -cne 'Register [0:4]' -or
        $capacity.synthesized.bits -cne '11111111' -or $capacity.replay.bits -cne '11111111' -or
        -not (Select-String -LiteralPath $netlist.check.simulate.stdout -SimpleMatch '# PANGO_OFFSET_PASS samples=32' -Quiet)) {
        throw 'The signed parameter, dependent ascending range or complete signed sweep did not match.'
    }
    Write-Host 'PASS Keeps signed and unsigned parameters, a dependent ascending range and the original suite arguments'

    $profile.synthesis.parameters.BIAS = -4
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $profile -Depth 10))
    $mismatch = Invoke-Check $config 'mismatch' 2
    $wrong = $mismatch.initial.netlist.parameterBinding.values | Where-Object name -CEQ 'BIAS'
    if ($mismatch.initial.netlist.reason -cne 'netlist_parameter_mismatch' -or $mismatch.initial.netlist.check -or
        $wrong.synthesized.bits -cne '1100' -or $wrong.rtl.bits -cne '1101' -or $wrong.replay) {
        throw 'The simulator qualified a netlist for a different hardware parameter.'
    }
    Write-Host 'PASS Rejects the different synthesized value before starting the functional testbench'

    $profile.synthesis.parameters.BIAS = 21
    $profile.synthesis.Remove('netlistSimulation')
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $profile -Depth 10))
    $truncated = Invoke-Check $config 'truncated' 2
    if ($truncated.initial.stage -cne 'synthesize' -or $truncated.initial.synthesis.process.exitCode -ne 0 -or
        $truncated.initial.synthesis.reason -cne 'synthesis_parameter_mismatch' -or
        $truncated.initial.synthesis.elaboration.values.BIAS.bits -cne '0101' -or $truncated.initial.fit) {
        throw 'A successful native compile qualified a truncated parameter.'
    }
    Write-Host 'PASS Rejects a parameter truncated by PDS despite the native tool returning success'

    if ($EvidenceDir) {
        $receipt = @{ control=$case.control.reportPath; fault=$case.fault.reportPath; signed=Join-Path $signed.runDirectory 'summary.json';
            mismatch=Join-Path $mismatch.runDirectory 'summary.json'; truncated=Join-Path $truncated.runDirectory 'summary.json' }
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt -Depth 5))
        Write-Host "Evidence in $root"
    }
}
finally {
    $env:PATH = $priorPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Apds-param-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
