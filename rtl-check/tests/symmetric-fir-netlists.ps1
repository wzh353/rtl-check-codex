#requires -Version 7.2
param([string]$QuartusMap,[string]$GowinShell,[string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$source=Join-Path $kit 'examples/evaluation/symmetric-fir'
$base=if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('fir-netlists-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
if (!$QuartusMap) { $QuartusMap=Get-Command quartus_map -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source }
if (!$GowinShell) { $GowinShell=Get-Command gw_sh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source }
if (!$QuartusMap -and !$GowinShell) { Write-Host 'SKIP FIR netlist checks require Quartus or Gowin'; return }
function Confirm-FirNetlist($Options,[string]$Stage,[string[]]$Libraries) {
    $name=$Options.engine
    $inputDir=Join-Path $root "project-$name"
    Copy-Item -LiteralPath $source -Destination $inputDir -Recurse
    $path=Join-Path $inputDir 'rtlcheck.json'
    $config=Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
    $Options.top='symmetric_fir'
    $Options.netlistSimulation=@{instance='fir_tb.dut';regression='elastic'}
    if ($name -ceq 'quartus') { $Options.netlistSimulation.libraries=$Libraries }
    $config.synthesis=$Options
    [IO.File]::WriteAllText($path,($config | ConvertTo-Json -Depth 20))
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -TimeoutSeconds 180 -OutDir (Join-Path $root $name) -Json
    $exitCode=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $n=$r.initial.netlist
    if ($exitCode -ne 0 -or $r.status -cne 'passed' -or $n.status -cne 'passed' -or $r.validation.passedCount -ne 3) {
        throw "$name FIR replay failed in $($r.runDirectory). $($r.error) $($r.initial.diagnostic)"
    }
    $w=$r.waveformAcceptance
    if ($n.case -cne 'elastic' -or $n.binding.instance -cne 'fir_tb.dut' -or $n.binding.source -cne $n.netlistPath -or
        $n.sourceStage -cne $Stage -or $n.timingAnnotation -cne 'none' -or $n.simulationParameters.parameters.MODE -ne 4 -or
        $n.netlistSha256 -cne (Get-FileHash -LiteralPath $n.netlistPath).Hash -or ($n.libraries.name -join ',') -cne ($Libraries -join ',') -or
        $n.rtlSha256 -cne (Get-RtlInputDigest $source @('symmetric_fir.sv')) -or $n.testInputSha256 -cne (Get-RtlInputDigest $source @('fir_tb.sv')) -or
        !(Select-String -LiteralPath $n.check.simulate.stdout -Pattern '^FIR_PASS mode=4 edges=17 accepted=8 delivered=6 flushed=2$' -Quiet) -or
        $w.status -cne 'ready' -or $w.orderedPipelineCounts.delivered -ne 6 -or $w.orderedPipelineCounts.discardedOnReset -ne 2) {
        throw "$name functional replay or independent RTL waveform evidence differs. $($r.runDirectory)"
    }
    Write-Host "PASS $name $Stage netlist matches the original 17 FIR checks across stalls and synchronous flush"
    Write-Host (Join-Path $r.runDirectory 'summary.json')
}
if ($QuartusMap) {
    Confirm-FirNetlist @{engine='quartus';executable=$QuartusMap;family='Cyclone IV E';device='EP4CE22F17C6'} 'quartus_eda' @('altera_primitives.v','cycloneive_atoms.v')
}
if ($GowinShell) {
    Confirm-FirNetlist @{engine='gowin';executable=$GowinShell;device='GW1NR-LV9QN88PC6/I5';deviceVariant='GW1NR-9C'} 'post_route' @('prim_sim.v')
}
