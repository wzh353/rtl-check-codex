#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (-not $PdsShell) {
    $PdsShell = (Get-Command pds_shell -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $tool = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($tool) { $ModelSimBin = Split-Path -Parent $tool.Source }
}
if (-not $PdsShell -or -not $ModelSimBin) { Write-Host 'SKIP Pango functional replay requires PDS and ModelSim.'; exit 0 }

function Read-Data([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Confirm-Netlist($Report) {
    $fit = $Report.initial.fit
    $net = $Report.initial.netlist
    $interface = $net.interface
    if ($Report.initial.simulate.exitCode -ne 0 -or $fit.status -cne 'passed' -or $fit.process.stdout -cne $net.process.stdout -or
        $net.engine -cne 'pango' -or $net.libraryFamily -cne 'Logos' -or $net.sourceStage -cne 'post_route' -or
        $net.timingAnnotation -cne 'none' -or $net.case -cne 'primary' -or
        $net.exportedPath -cne (Join-Path (Split-Path -Parent (Split-Path -Parent $fit.reportPath)) 'generate_netlist/counter_sim.v') -or
        -not (Select-String -LiteralPath $net.process.stdout -SimpleMatch 'Process "Generate Netlist" done.' -Quiet)) {
        throw 'Expected the export from the same PDS implementation.'
    }
    if ((Get-FileHash -LiteralPath $net.exportedPath).Hash -cne $net.exportedSha256 -or
        (Get-FileHash -LiteralPath $net.netlistPath).Hash -cne $net.netlistSha256 -or
        $net.exportedSha256 -ceq $net.netlistSha256 -or -not $interface.reordered -or
        ($interface.rtl.ports.name -join ',') -cne 'clk,rst_n,en,count' -or
        ($interface.exported.ports.name -join ',') -cne 'count,clk,en,rst_n' -or
        $interface.method -cne 'modelsim_vlog_gen_xml') { throw 'Incorrect exported or rebound interface evidence.' }
    foreach ($receipt in $interface.rtl, $interface.exported) {
        if ((Get-FileHash -LiteralPath $receipt.path).Hash -cne $receipt.sha256) { throw 'Incorrect native interface fingerprint.' }
    }
    $raw = [IO.File]::ReadAllText($net.exportedPath)
    $bound = [IO.File]::ReadAllText($net.netlistPath)
    if ($raw.Substring($raw.IndexOf(');')) -cne $bound.Substring($bound.IndexOf(');'))) { throw 'The port-order correction modified the implementation.' }
    $source = Find-RtlModelSimInstanceSource $net.check $net.binding.module
    if ($net.binding.instance -cne 'counter_tb.dut' -or $net.binding.module -cne 'counter' -or
        $net.binding.source -cne $net.netlistPath -or $net.binding.method -cne 'modelsim_describe' -or
        -not (Test-RtlNetlistSource $source $net.netlistPath $net.check.compile)) { throw 'Incorrect native DUT binding.' }
    $working = $net.check.compile.workingDirectory
    if ((Get-FileHash -LiteralPath (Join-Path $working 'counter_tb.sv')).Hash -cne $testbenchHash -or
        $net.testInputSha256 -cne (Get-RtlInputDigest $working @('counter_tb.sv')) -or
        $net.rtlSha256 -cne (Get-RtlInputDigest (Join-Path $Report.runDirectory 'baseline') @('counter.sv')) -or
        ($net.check.compile.arguments -join ' ') -notmatch 'functional-bound\.vo' -or
        ($net.check.compile.arguments -join ' ') -match 'counter\.sv|counter_validation_tb\.sv') { throw 'The gate simulation did not use the intended inputs.' }
    foreach ($name in 'V_FFSYN.v', 'V_GRS.v', 'INT_LUTMUX2_UDP.v', 'INT_LUTMUX4_UDP.v') {
        if ($name -cnotin $net.libraries.name) { throw "Missing PDS model $name." }
    }
    foreach ($model in $net.libraries) {
        if ((Get-FileHash -LiteralPath $model.path).Hash -cne $model.sha256 -or
            (Get-FileHash -LiteralPath $model.installedPath).Hash -cne $model.sha256) { throw 'The PDS model bytes changed.' }
    }
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pds-func-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
$priorPath = $env:PATH
$toolDirs = (Split-Path -Parent $PdsShell), $ModelSimBin
$testbenchHash = (Get-FileHash -LiteralPath (Join-Path $kit 'examples/evaluation/counter/counter_tb.sv')).Hash
try {
    $env:PATH = ($toolDirs + $priorPath) -join [IO.Path]::PathSeparator
    $manifest = Join-Path $kit 'examples/evaluation/pango-netlist.json'
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $manifest -Mode check -ReuseControls `
        -Parallelism 2 -OutDir $root -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $evaluation = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne 0 -or $evaluation.metrics.faultsAtExpectedStage -ne 1) { throw "PDS functional calibration failed. $($evaluation.reportPath) $root" }
    $case = $evaluation.cases[0]
    $clean = Read-Data $case.control.reportPath
    $fault = Read-Data $case.fault.reportPath
    Confirm-Netlist $clean
    Confirm-Netlist $fault
    if ($clean.initial.netlist.status -cne 'passed' -or $clean.validation.status -cne 'passed') { throw 'The original public and independent checks must pass.' }
    Write-Host 'PASS Replays the original positional testbench on the PDS routed counter with the original primitive models'

    $failure = $fault.initial.netlist.check.firstError
    if ($fault.initial.stage -cne 'netlist' -or $fault.initial.netlist.reason -cne 'netlist_simulation_failed' -or
        -not $failure.fromTestbench -or $failure.inputFile -cne 'counter_tb.sv' -or $failure.simulationTimeUnit -cne 'ns' -or
        $failure.simulationTime -ne 36 -or $failure.message -cnotmatch 'expected=1 actual=2' -or $fault.validation) {
        throw 'Expected the original 36 ns assertion to expose the simulation-only increment override.'
    }
    Write-Host 'PASS Detects the synthesis-only +2 increment at the unchanged 36 ns assertion'

    $wave = $clean.waveformAcceptance
    $table = Get-Content -LiteralPath $wave.stimulusPath -Raw
    if ($wave.sampleCount -ne 261 -or $wave.vcdValueChecks -ne 783 -or $wave.rtlSha256 -cne $clean.initial.netlist.rtlSha256 -or
        $table -notmatch '\| Increment \| 30 ns \| 36 ns \| rst_n=1, en=1 \| count=1 \| count=1 \|' -or
        $table -notmatch '\| Increment \| 2580 ns \| 2586 ns \| rst_n=1, en=1 \| count=255 \| count=255 \|' -or
        $table -notmatch '\| Wrap 255 to 0 \| 2590 ns \| 2596 ns \| rst_n=1, en=1 \| count=0 \| count=0 \|' -or
        -not [IO.File]::Exists($wave.vcdPath) -or -not [IO.File]::Exists($wave.gtkwPath)) { throw 'Expected original RTL acceptance waveforms and samples.' }
    Write-Host 'PASS Verifies the accepted RTL and GTKWave evidence at 36 ns and on the 255-to-0 wrap at 2596 ns'

    $fixture = Join-Path $root 'port-names'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/counter') -Destination $fixture -Recurse
    $rtl = Join-Path $fixture 'counter.sv'
    $markedPorts = [IO.File]::ReadAllText($rtl) -creplace '\ben\b', 'Keys' -creplace '\bcount\b', 'Count'
    [IO.File]::WriteAllText($rtl, $markedPorts)
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config (Join-Path $fixture 'pango-netlist.json') `
        -OutDir (Join-Path $root 'port-name-runs') -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $named = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
    $interface = $named.initial.netlist.interface
    if ($code -ne 0 -or ($interface.rtl.ports.name -join ',') -cne 'clk,rst_n,Keys,Count' -or
        'Keys' -cnotin $interface.exported.ports.name -or 'Count' -cnotin $interface.exported.ports.name -or
        $named.initial.netlist.binding.instance -cne 'counter_tb.dut' -or $named.validation.status -cne 'passed') {
        throw "PDS replay did not preserve legal ports named Keys and Count. $($named.runDirectory)"
    }
    Write-Host 'PASS Preserves HDL port names that coincide with PowerShell dictionary members'
    if ($EvidenceDir) {
        $receipt = @{control=$case.control.reportPath; fault=$case.fault.reportPath; waveform=$wave;
            exportedNetlist=$clean.initial.netlist.exportedPath; boundNetlist=$clean.initial.netlist.netlistPath;
            matchingNames=Join-Path $named.runDirectory 'summary.json'}
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt -Depth 12))
        Write-Host "Evidence in $root"
    }
}
finally {
    $env:PATH = $priorPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Apds-func-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
