#requires -Version 7.2
param([string]$QuartusMap, [string]$GowinShell, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')

if (!$QuartusMap) { $QuartusMap = Get-Command quartus_map -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source }
if (!$GowinShell) { $GowinShell = Get-Command gw_sh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source }
if (!$QuartusMap -and !$GowinShell) { Write-Host 'SKIP CIC netlists require Quartus or Gowin'; return }

$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\') }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-cic-net-'+[guid]::NewGuid().ToString('N')))).FullName
$fixture = Join-Path $root 'cic-decimator'
$source = Join-Path $kit 'examples/evaluation/cic-decimator'

function Test-CicNetlist($Synthesis, [string]$ExpectedStage, [string[]]$ExpectedLibraries) {
    $vendor = $Synthesis.engine
    $config = Get-Content -Raw -LiteralPath (Join-Path $source 'rtlcheck.json') | ConvertFrom-Json -AsHashtable
    $Synthesis.top = 'cic_stream'
    $Synthesis.netlistSimulation = @{instance='audio_tb.dut'; regression='held-word'}
    if ($vendor -eq 'quartus') { $Synthesis.netlistSimulation.libraries = $ExpectedLibraries }
    $config.synthesis = $Synthesis
    $path = Join-Path $fixture "$vendor.json"
    [IO.File]::WriteAllText($path, ($config | ConvertTo-Json -Depth 20))
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $vendor) -TimeoutSeconds 120 -Json
    $exitCode = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $n = $r.initial.netlist
    if ($exitCode -ne 0 -or $r.status -cne 'passed' -or $r.validation.status -cne 'passed' -or $n.status -cne 'passed') {
        throw "$vendor CIC check failed in $($r.runDirectory). $($r.error) $($r.initial.diagnostic)"
    }
    if ($n.case -cne 'held-word' -or $n.sourceStage -cne $ExpectedStage -or $n.binding.instance -cne 'audio_tb.dut' -or
        $n.binding.source -cne $n.netlistPath -or $n.netlistSha256 -cne (Get-FileHash -LiteralPath $n.netlistPath).Hash -or
        $n.rtlSha256 -cne (Get-RtlInputDigest $source @('cic_stream.sv')) -or $n.testInputSha256 -cne (Get-RtlInputDigest $source @('audio_tb.sv')) -or
        $n.simulationParameters.parameters.MODE -ne 4 -or ($n.simulationParameters.plusArgs -join ',') -cne '+CIC_SEED=19' -or
        ($n.libraries.name -join ',') -cne ($ExpectedLibraries -join ',') -or $n.timingAnnotation -cne 'none' -or
        !(Select-String -LiteralPath $n.check.simulate.stdout -Pattern '^CIC_AUDIO mode=4 seed=19 accepted=48 retired=16 bubbles=20 blocked=29$' -Quiet)) {
        throw "$vendor netlist, libraries or original signed FIR checks differ. See $($r.runDirectory)"
    }
    Write-Host "PASS $vendor $ExpectedStage netlist replays the signed FIR, 48 inputs, 16 outputs and 29 stalled cycles in the original testbench"
    if ($EvidenceDir) { Write-Host (Join-Path $r.runDirectory 'summary.json') }
}

try {
    Copy-Item -LiteralPath $source -Destination $fixture -Recurse
    if ($QuartusMap) {
        Test-CicNetlist @{engine='quartus'; executable=$QuartusMap; family='Cyclone IV E'; device='EP4CE22F17C6'} 'quartus_eda' @('altera_primitives.v','cycloneive_atoms.v')
    }
    if ($GowinShell) {
        Test-CicNetlist @{engine='gowin'; executable=$GowinShell; device='GW1NR-LV9QN88PC6/I5'; deviceVariant='GW1NR-9C'} 'post_route' @('prim_sim.v')
    }
} finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root) -ceq $parent -and (Split-Path -Leaf $root) -cmatch '^rtl-cic-net-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
