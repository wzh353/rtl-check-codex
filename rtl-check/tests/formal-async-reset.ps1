#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Async reset proof requires Yosys'; return } }
$base=if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-async-reset-'+[guid]::NewGuid().ToString('N').Substring(0,12)))).FullName
$fixture=Join-Path $kit 'examples/evaluation/reset-release'
foreach ($file in Get-ChildItem -LiteralPath $fixture -File) { [IO.File]::Copy($file.FullName,(Join-Path $root $file.Name)) }
function Read-ResetJson($Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Run-ResetCheck([string]$Name, $Config, [int]$ExpectedCode) {
    $path=Join-Path $root "$Name.json"
    [IO.File]::WriteAllText($path,($Config | ConvertTo-Json -Depth 12))
    $output=& ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code=$LASTEXITCODE
    $r=($output -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($ExpectedCode -ne $code) { throw "$Name expected exit $ExpectedCode, observed $code. $($r.runDirectory) $($r.initial.diagnostic)" }
    return $r
}
function Assert-ResetWitness($Proof, [string]$ResetPort, [string]$ActiveLevel) {
    $reset=$Proof.asyncReset
    if ($reset.status -cne 'modeled' -or $reset.sampling -cne 'held_input_level' -or $reset.inputs.Count -ne 1 -or
        $reset.inputs[0].port -cne $ResetPort -or $reset.inputs[0].activeLevel -ne [int]$ActiveLevel -or $reset.inputs[0].bits -ne 2 -or
        $Proof.reachedCount -ne 3 -or $Proof.reachedCoverCount -ne 2 -or $Proof.replay.status -cne 'reproduced') {
        throw 'The proof and the original RTL need two bound reset/release witnesses.'
    }
    $raw=(Read-ResetJson $Proof.preparedModel).modules[$Proof.modelTop]
    $sampled=(Read-ResetJson $reset.sampledModel).modules[$Proof.modelTop]
    if (@($raw.cells.Values | Where-Object type -CEQ '$adff').Count -lt 1 -or
        ($sampled.cells.Values | Where-Object type -CEQ '$adff') -or !(Test-RtlFormalClock $sampled 'clk')) {
        throw 'The archive needs both its original async model and its sampled SAT model.'
    }
    $trace=$Proof.replay.traces | Where-Object id -CEQ 'reset_asserted'
    $o=@(Read-ResetJson $trace.observationsPath)[-1]
    if ($o.timePs -ne 45000 -or $o.pins[$ResetPort] -cne $ActiveLevel -or $o.pins.clk -cne '0' -or $o.pins.released -cne '0' -or
        !(Test-Path -LiteralPath $trace.gtkwPath -PathType Leaf) -or (Get-FileHash -LiteralPath $trace.vcdPath).Hash -cne $trace.vcdSha256) {
        throw 'Reset release must already be low while the replay clock is still low.'
    }
}
try {
    $config=Read-ResetJson (Join-Path $root 'formal.json')
    $config.formal.executable=$Yosys
    $engines=@('icarus')
    if ($ModelSimBin) { $engines+='modelsim' }
    foreach ($engine in $engines) {
        if ($engine -ceq 'modelsim') { $config.simulator=@{engine=$engine;binDirectory=$ModelSimBin} }
        $r=Run-ResetCheck "$engine-low" $config 0
        Assert-ResetWitness $r.initial.formal 'arst_n' '0'
        if ($r.validation.status -cne 'passed' -or
            !(Select-String -LiteralPath $r.validation.simulate.stdout -Quiet -Pattern 'CHECKED_RESET_HISTORIES 64')) {
            throw 'Independent off-clock and rising-edge histories must still run.'
        }
    }
    Write-Host 'PASS Proves and replays a physical active-low reset before the rising edge, with 64 independent original histories'

    $design=Join-Path $root 'reset_release.sv'
    $formal=Join-Path $root 'reset_release_formal.sv'
    $rtl=[IO.File]::ReadAllText($design)
    $harness=[IO.File]::ReadAllText($formal)
    $config.top='reset_release'
    $config.Remove('testbenches')
    $config.Remove('validation')
    $config.Remove('simulator')
    [IO.File]::WriteAllText($design,$rtl.Replace('negedge arst_n','posedge arst').Replace('!arst_n','arst').Replace('wire clk, arst_n','wire clk, arst'))
    [IO.File]::WriteAllText($formal,$harness.Replace('input clk, arst_n','input clk, arst').Replace('!arst_n','arst').Replace('assume(arst_n)','assume(!arst)'))
    $r=Run-ResetCheck 'active-high' $config 0
    Assert-ResetWitness $r.initial.formal 'arst' '1'
    Write-Host 'PASS Records the opposite active level on a separate physical active-high reset'

    [IO.File]::WriteAllText($design,$rtl)
    [IO.File]::WriteAllText($formal,$harness.Replace('input clk, arst_n','input clk, arst_n, mask').Replace('reset_release dut(.*);',
        'reset_release dut(.clk(clk), .arst_n(arst_n & mask), .released(released));'))
    $r=Run-ResetCheck 'derived-reset' $config 2
    $f=$r.initial.formal
    if ($f.reason -cne 'unsupported_async_reset' -or $f.asyncReset.status -cne 'unsupported' -or !$f.asyncReset.site.file -or
        $f.asyncReset.sampledModel -or $f.replay.traces.Count) { throw 'An arbitrary derived reset must retain the original location and receive no sampled certificate.' }
    [IO.File]::WriteAllText($formal,$harness)
    [IO.File]::WriteAllText($design,$rtl.Replace('posedge clk','negedge clk'))
    $r=Run-ResetCheck 'falling-clock' $config 2
    if ($r.initial.formal.reason -cne 'unsupported_clock' -or $r.initial.formal.asyncReset) {
        throw 'Async reset handling must preserve the clock qualification.'
    }
    Write-Host 'PASS Distinguishes an unsupported derived reset from an unsupported falling clock'
} finally {
    if (!$EvidenceDir -and [IO.Path]::GetDirectoryName($root).TrimEnd('\','/') -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-async-reset-[a-f0-9]{12}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
