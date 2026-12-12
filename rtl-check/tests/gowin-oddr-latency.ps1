#requires -Version 7.2
param([string]$GowinShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
if (-not $GowinShell) {
    $GowinShell = (Get-Command gw_sh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $GowinShell -or -not $ModelSimBin) { Write-Host 'SKIP Gowin ODDR latency requires gw_sh and ModelSim.'; exit 0 }
. (Join-Path $kit 'lib/Check.ps1')

$example = Join-Path $kit 'examples/evaluation/gowin-ddr'
$device = Read-RtlProject (Join-Path $example 'sdf-repair-cases.json')
$device.Synthesis.executable = $GowinShell
Initialize-RtlGowinNetlistSimulation $device.Synthesis
$model = $device.Synthesis.netlistSimulation.models[0]
$bench = Join-Path $example 'oddr_latency_tb.sv'
$hash = (Get-FileHash -LiteralPath $model).Hash
$benchHash = (Get-FileHash -LiteralPath $bench).Hash
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('oddr-latency-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$work = [IO.Directory]::CreateDirectory((Join-Path $root 'probe')).FullName
[IO.File]::Copy($model, (Join-Path $work 'prim_tsim.v'))
[IO.File]::Copy($bench, (Join-Path $work 'oddr_latency_tb.sv'))
$config = Join-Path $work 'rtlcheck.json'
$signals = @('oddr_latency_tb.clk','oddr_latency_tb.d0','oddr_latency_tb.d1','oddr_latency_tb.q0')
$settings = [ordered]@{top='oddr_latency_tb';sources=@('prim_tsim.v');testbenches=@('oddr_latency_tb.sv');
    simulator=@{engine='modelsim';binDirectory=$ModelSimBin};passMarker='ODDR_NATIVE_LATENCY_PASS';waveform=@{signals=$signals}}
[IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 8))
$probe = Read-RtlProject $config
Initialize-RtlModelSimTools $probe.Simulator
$before = Get-RtlInputDigest $work @('prim_tsim.v','oddr_latency_tb.sv')
$check = Invoke-RtlModelSimCheck $probe $work $root 60 'oddr.vcd'
if ($check.status -cne 'passed' -or $check.stage -cne 'simulate' -or $check.exitCode -ne 0) {
    throw "The installed ODDR timing model did not pass the pulse experiment. $($check.diagnostic) $root"
}

$log = $check.simulate.stdout
$captures = @(foreach ($line in [IO.File]::ReadLines($log)) {
    if ($line -cmatch '^# ODDR_CAPTURE\|(\d+)\|(\d+)\|([01])\|([01])$') {
        [ordered]@{timeNs=[int]$Matches[1];frame=[int]$Matches[2];d0=$Matches[3];d1=$Matches[4]}
    }
})
$samples = @(foreach ($line in [IO.File]::ReadLines($log)) {
    if ($line -cmatch '^# ODDR_SAMPLE\|(\d+)\|(\d+)\|(rise|fall)\|([01])$') {
        [ordered]@{timeNs=[int]$Matches[1];frame=[int]$Matches[2];half=$Matches[3];q0=$Matches[4]}
    }
})
$d0 = @($captures | Where-Object d0 -CEQ '1')
$d1 = @($captures | Where-Object d1 -CEQ '1')
$rise = @($samples | Where-Object { $_.half -ceq 'rise' -and $_.q0 -ceq '1' })
$fall = @($samples | Where-Object { $_.half -ceq 'fall' -and $_.q0 -ceq '1' })
if ($captures.Count -ne 7 -or $samples.Count -ne 14 -or $d0.Count -ne 1 -or $d1.Count -ne 1 -or
    $rise.Count -ne 1 -or $fall.Count -ne 1 -or $d0[0].timeNs -ne 100 -or $d1[0].timeNs -ne 140 -or
    $rise[0].timeNs -ne 196 -or $fall[0].timeNs -ne 256 -or
    ($rise[0].frame - $d0[0].frame) -ne 2 -or ($fall[0].frame - $d1[0].frame) -ne 2) {
    throw 'Each isolated input pulse must appear exactly two frames later on its own half-edge.'
}
Write-Host 'PASS Measures two output frames of delay on both halves of the installed ODDR timing model'

$vcd = Join-Path $work 'oddr.vcd'
$header = Read-RtlWaveformAcceptanceVcd $vcd $signals
$view = Join-Path $root 'oddr.gtkw'
$viewLines = @(('[dumpfile] "' + $vcd.Replace('\','/') + '"'), '[timestart] 0', '@28')
$viewLines += @($signals | ForEach-Object { $header.variables[$_].viewName })
[IO.File]::WriteAllLines($view, [string[]]$viewLines)
$records = @(foreach ($row in $captures) {
    @{tick=(ConvertTo-RtlVcdTick $row.timeNs 'ns' $header.timescale);kind='ODDR capture';
        values=@{'oddr_latency_tb.clk'='1';'oddr_latency_tb.d0'=$row.d0;'oddr_latency_tb.d1'=$row.d1}}
}; foreach ($row in $samples) {
    $level = if ($row.half -ceq 'rise') { '1' } else { '0' }
    @{tick=(ConvertTo-RtlVcdTick $row.timeNs 'ns' $header.timescale);kind='ODDR sample';
        values=@{'oddr_latency_tb.clk'=$level;'oddr_latency_tb.q0'=$row.q0}}
})
$checks = Confirm-RtlVcdRecords $vcd $header @($records | Sort-Object tick)
if ($checks -ne 49) { throw "The measurement log and VCD must agree on all 49 values. Found $checks." }
Write-Host 'PASS Confirms both ODDR half-edges against the same-run ModelSim VCD and saves a GTKWave view'

if ((Get-FileHash -LiteralPath $model).Hash -cne $hash -or (Get-FileHash -LiteralPath $bench).Hash -cne $benchHash -or
    (Get-FileHash -LiteralPath (Join-Path $work 'prim_tsim.v')).Hash -cne $hash -or
    (Get-RtlInputDigest $work @('prim_tsim.v','oddr_latency_tb.sv')) -cne $before) {
    throw 'The installed model or measured probe changed during simulation.'
}
$proof = [ordered]@{status='measured';primitive='ODDR';family=$device.Synthesis.netlistSimulation.libraryFamily;
    model=$model;modelSha256=$hash;testbenchSha256=$benchHash;inputSha256=$before;
    simulator=$check.simulate.executable;log=$log;vcd=$vcd;gtkw=$view;command=(Get-RtlGtkWaveOpenCommand $vcd $view);
    timebase=$header.timescale;clockPeriodNs=($captures[1].timeNs-$captures[0].timeNs);valueChecks=$checks;
    measurements=@(
        [ordered]@{input='D0';half='rise';frames=($rise[0].frame-$d0[0].frame);capture=$d0[0];sample=$rise[0]}
        [ordered]@{input='D1';half='fall';frames=($fall[0].frame-$d1[0].frame);capture=$d1[0];sample=$fall[0]}
    );captures=$captures;samples=$samples}
$path = Join-Path $root 'evidence.json'
[IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $proof -Depth 10))
Write-Host "PASS Binds the measured delay to the exact model and unchanged testbench. $path"
