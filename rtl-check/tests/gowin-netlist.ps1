#requires -Version 7.2
param([string]$GowinShell, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (-not $GowinShell) {
    $tool = Get-Command gw_sh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($tool) { $GowinShell = $tool.Source }
}
if (-not $GowinShell) { Write-Host 'SKIP Gowin netlist integration requires gw_sh.'; exit 0 }
if (-not $ModelSimBin) {
    $tool = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($tool) { $ModelSimBin = Split-Path -Parent $tool.Source }
}
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-gwnet-' + [guid]::NewGuid().ToString('N')))).FullName
$previousPath = $env:PATH
$example = Join-Path $kit 'examples/evaluation/gowin-ddr'
$config = Join-Path $root 'project/rtlcheck.json'
function Read-Data($Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }
function Test-Case($Settings, $Name, $Expected) {
    [IO.File]::WriteAllText($config, ($Settings | ConvertTo-Json -Depth 12))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) { throw "$Name returned $code. $($r.error) $($r.runDirectory)" }
    $r
}
function Confirm-Netlist($Report, $Engine, $Method) {
    $gate = $Report.initial.netlist
    $fit = $Report.initial.fit
    $library = $gate.libraries[0]
    if ($gate.engine -cne 'gowin' -or $gate.sourceStage -cne 'post_route' -or $gate.timingAnnotation -cne 'none' -or
        $gate.case -cne 'edge-order' -or $fit.status -cne 'passed' -or $gate.process.stdout -cne $fit.process.stdout -or
        $gate.binding.instance -cne 'edges_tb.dut' -or $gate.binding.method -cne $Method -or
        $gate.binding.module -cne 'ddr_tx' -or $gate.binding.source -cne $gate.netlistPath -or
        (Get-FileHash -LiteralPath $gate.exportedPath).Hash -cne $gate.netlistSha256 -or
        (Get-FileHash -LiteralPath $gate.netlistPath).Hash -cne $gate.netlistSha256 -or
        $gate.exportedPath -cne (Join-Path $fit.artifactDirectory 'gowin/impl/pnr/rtlcheck.vo')) { throw 'Unbound routed netlist.' }
    if ($gate.libraryFamily -cne 'gw1n' -or $gate.libraries.Count -ne 1 -or $library.name -cne 'prim_sim.v' -or
        (Get-FileHash -LiteralPath $library.path).Hash -cne $library.sha256 -or
        (Get-FileHash -LiteralPath $library.installedPath).Hash -cne $library.sha256) { throw 'Unbound functional primitive library.' }
    $arguments = $gate.check.compile.arguments -join ' '
    if ($gate.check.engine -cne $Engine -or $arguments -match 'ddr_tx\.sv|matrix_tb\.sv' -or
        $arguments -notmatch 'functional\.vo' -or $arguments -notmatch 'prim_sim\.v') { throw 'Incorrect replay inputs.' }
    $hwRoot = Split-Path -Parent $fit.artifactDirectory
    $tbRoot = Join-Path (Split-Path -Parent $gate.netlistPath) 'work'
    if ($gate.synthesisInputSha256 -cne (Get-RtlInputDigest $hwRoot $gate.synthesisInputs) -or
        $gate.rtlSha256 -cne (Get-RtlInputDigest $hwRoot @('ddr_tx.sv')) -or
        $gate.testInputSha256 -cne (Get-RtlInputDigest $tbRoot @('edges_tb.sv')) -or
        (Get-FileHash -LiteralPath (Join-Path $example 'edges_tb.sv')).Hash -cne (Get-FileHash -LiteralPath (Join-Path $tbRoot 'edges_tb.sv')).Hash) { throw 'Incorrect input fingerprints.' }
    $p = $gate.simulationParameters
    if ($p.engine -cne $Engine -or $p.top -cne 'edges_tb' -or $p.defines -cnotcontains 'PORTABLE_DDR' -or
        $p.plusArgs -cnotcontains '+DDR_SEED=41' -or $p.parameters.EXTRA_FRAMES -ne 13 -or $p.passMarker -cne 'EDGES_PASS') { throw 'Lost original test settings.' }
    if ($Engine -eq 'modelsim') {
        $evidence = $gate.check.simulate.stdout
        $source = Find-RtlModelSimInstanceSource $gate.check $gate.binding.module
    } else {
        $evidence = Join-Path (Split-Path -Parent $gate.netlistPath) 'simulation.vvp'
        $source = Find-RtlVvpInstanceSource $evidence $gate.binding.instance $gate.binding.module
    }
    if (-not (Test-RtlNetlistSource $source $gate.netlistPath $gate.check.compile)) { throw 'Saved elaboration evidence disagrees.' }
    $handle = [IO.File]::Open($evidence, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
    $handle.Dispose()
}
try {
    $env:PATH = (Split-Path -Parent $GowinShell) + [IO.Path]::PathSeparator + $env:PATH
    Copy-Item -LiteralPath $example -Destination (Split-Path -Parent $config) -Recurse
    $settings = Read-Data $config
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest (Join-Path $kit 'examples/evaluation/gowin-ddr.json') -Mode check -Parallelism 2 -ReuseControls -OutDir (Join-Path $root 'calibration') -TimeoutSeconds 90 -Json
    $code = $LASTEXITCODE
    $ev = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -or $ev.metrics.controlRuns -ne 1 -or $ev.metrics.faultsAtExpectedStage -ne 2) { throw 'DDR mutation calibration failed.' }
    $positive = Read-Data $ev.cases[0].control.reportPath
    Confirm-Netlist $positive 'icarus' 'vvp_scope'
    if (-not (Select-String -LiteralPath $positive.initial.netlist.check.simulate.stdout -SimpleMatch 'DDR_EDGES seed=41 extra=13 compared=34' -Quiet) -or
        -not (Select-String -LiteralPath $positive.validation.cases[0].check.simulate.stdout -SimpleMatch 'DDR_MATRIX transitions=1024 frames=2048 edges=4096' -Quiet)) { throw 'Incomplete public or independent coverage.' }
    Write-Host 'PASS Binds the original seeded suite and physical DUT to the routed Gowin netlist'
    foreach ($case in $ev.cases) {
        $r = Read-Data $case.fault.reportPath
        Confirm-Netlist $r 'icarus' 'vvp_scope'
        $err = $r.initial.netlist.firstError
        $tick = if ($case.id -ceq 'swapped-pad-edges') { 26000 } else { 51000 }
        if ($r.initial.simulate.exitCode -ne 0 -or $r.initial.regressionsPassed -ne 1 -or $r.initial.fit.status -cne 'passed' -or
            $r.initial.netlist.reason -cne 'netlist_simulation_failed' -or $r.validation -or $err.simulationTime -ne $tick -or
            -not $err.fromTestbench -or $err.inputFile -cne 'edges_tb.sv') { throw "Lost original DDR assertion for $($case.id)." }
        Write-Host "PASS Rejects $($case.id) at the original gate-level assertion"
    }
    if ($ModelSimBin) {
        $settings.regressions[0].simulator = @{engine='modelsim'; binDirectory=$ModelSimBin}
        $ms = Test-Case $settings 'modelsim' 0
        Confirm-Netlist $ms 'modelsim' 'modelsim_describe'
        if (-not (Select-String -LiteralPath $ms.initial.netlist.check.simulate.stdout -SimpleMatch 'DDR_EDGES seed=41 extra=13 compared=34' -Quiet)) { throw 'Missing ModelSim sweep.' }
        Write-Host 'PASS Verifies the routed source with ModelSim describe and reuses the original test parameters'
        $settings.regressions[0].Remove('simulator')
    }
    $settings.synthesis.netlistSimulation.instance = 'edges_tb.absent'
    $absent = Test-Case $settings 'wrong-instance' 2
    if ($absent.initial.netlist.reason -cne 'instance_not_elaborated' -or $absent.initial.netlist.check.status -cne 'passed' -or $absent.validation) { throw 'Unbound top incorrectly qualified.' }
    Write-Host 'PASS Rejects a passing scoreboard when the declared routed instance is absent'
    $settings.synthesis.netlistSimulation.instance = 'edges_tb.dut'
    $settings.synthesis.ramBlocks = @{BSRAM=@{min=1}}
    $blocked = Test-Case $settings 'ram-first' 1
    if ($blocked.initial.stage -cne 'fit' -or $blocked.initial.fit.reason -cne 'ram_block_limit' -or $blocked.initial.netlist) { throw 'A later stage overwrote a placement failure.' }
    Write-Host 'PASS Preserves a failed layout requirement before the optional replay'
    $settings.synthesis.Remove('ramBlocks')
    $settings.synthesis.implementation = $false
    $conflict = Test-Case $settings 'no-route' 2
    if ($conflict.initial -or $conflict.error -notmatch 'requires place and route') { throw 'Accepted contradictory stage settings.' }
    $settings.synthesis.Remove('implementation')
    $settings.synthesis.netlistSimulation.libraries = @('prim_tsim.v')
    $wrong = Test-Case $settings 'wrong-library' 2
    if ($wrong.initial -or $wrong.error -notmatch 'prim_sim\.v') { throw 'Accepted timing library for functional replay.' }
    $settings.synthesis.netlistSimulation.Remove('libraries')
    $settings.synthesis.deviceVariant = 'GW2AR-18'
    $different = Test-Case $settings 'wrong-family' 2
    if ($different.initial -or $different.error -notmatch 'disagree') { throw 'Accepted an inconsistent primitive family.' }
    Write-Host 'PASS Rejects conflicting implementation settings, timing libraries and mismatched device families'

    $real = Read-RtlProject (Join-Path $example 'rtlcheck.json')
    $real.Synthesis.executable = $GowinShell
    Initialize-RtlGowinNetlistSimulation $real.Synthesis
    $fit = @{} + $positive.initial.fit
    $fit.artifactDirectory = Join-Path $root 'empty'
    $pnr = [IO.Directory]::CreateDirectory((Join-Path $fit.artifactDirectory 'gowin/impl/pnr')).FullName
    [IO.File]::WriteAllText((Join-Path $pnr 'rtlcheck.vg'), 'unused synthesis export')
    foreach ($name in 'missing', 'empty') {
        if ($name -eq 'empty') { [IO.File]::WriteAllText((Join-Path $pnr 'rtlcheck.vo'), '') }
        $gate = Invoke-RtlNetlistSimulation $real @{fit=$fit} $root $example (Join-Path $root "no-output-$name") 10 '' ''
        if ($gate.reason -cne 'missing_netlist' -or $gate.status -cne 'error' -or $gate.binding -or $gate.check) { throw 'Missing output qualified.' }
    }
    Write-Host 'PASS Requires a fresh nonempty post-route Verilog export before simulator invocation'
    if ($EvidenceDir) {
        $receipt = @{control=$ev.cases[0].control.reportPath; faults=@($ev.cases | ForEach-Object {$_.fault.reportPath});
            modelSim=if ($ModelSimBin) { Join-Path $ms.runDirectory 'summary.json' }; unbound=(Join-Path $absent.runDirectory 'summary.json')}
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), ($receipt | ConvertTo-Json -Depth 5))
    }
}
finally {
    $env:PATH = $previousPath
    if (-not $EvidenceDir -and [IO.Path]::GetDirectoryName($root) -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -match '^rtl-gwnet-[0-9a-f]{32}$') { [IO.Directory]::Delete($root, $true) }
}
