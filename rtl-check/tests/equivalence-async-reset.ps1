#requires -Version 7.2
param([string]$Yosys, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Async reset equivalence requires Yosys'; return } }
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-reset-equivalence-'+[guid]::NewGuid().ToString('N').Substring(0,12)))).FullName
function Read-TestJson([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Invoke-ResetAudit([string]$Name, [array]$Cases) {
    $manifest = Join-Path $root "$Name.json"
    foreach ($case in $Cases) { $case.equivalence.executable = $Yosys }
    [IO.File]::WriteAllText($manifest, (@{cases=$Cases} | ConvertTo-Json -Depth 12))
    $options = @('-Manifest',$manifest,'-Mode','testbench','-ReuseControls','-Parallelism','2',
        '-OutDir',(Join-Path $root $Name),'-TimeoutSeconds','75','-Json')
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') @options
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    return @{code=$code; report=$r}
}
try {
    $examples = Join-Path $kit 'examples/evaluation'
    Copy-Item -LiteralPath (Join-Path $examples 'reset-release') -Destination (Join-Path $root 'reset-release') -Recurse
    $cases = (Read-TestJson (Join-Path $examples 'reset-equivalence.json')).cases
    $run = Invoke-ResetAudit 'comparison' $cases
    $result = $run.report
    $same, $different = $result.cases.equivalence
    if ($result.detectionCounts.survived -ne 2 -or $run.code -ne 0 -or $same.outcome -cne 'inductive_equivalent' -or
        $same.control.asyncReset.inputs[0].port -cne 'arst_n' -or $same.fault.asyncReset.inputs[0].activeLevel -ne 0 -or
        $same.induction.outcome -cne 'proved') {
        throw "The held-reset miter must prove and inductively close the equivalent control: $($result.runDirectory)"
    }
    Write-Host 'PASS Proves the equivalent asynchronous reset logic and closes temporal induction from the declared reset'
    $witness = $different.shortestWitness
    $replay = $different.replay
    if ($different.outcome -cne 'different' -or $different.control.asyncReset.status -cne 'modeled' -or $different.fault.asyncReset -or
        $witness.status -cne 'verified' -or $witness.step -ne 4 -or $witness.provedThroughStep -ne 3 -or
        $replay.status -cne 'reproduced' -or $replay.firstDifference.timePs -ne 31000 -or $replay.firstDifference.outputs[0].port -cne 'released') {
        throw "The synchronous-clear change must reproduce at the earliest reset reassertion: $($result.runDirectory)"
    }
    $rows = @(Read-TestJson $replay.observationsPath)
    $end = $rows[-1]
    if ($end.drives.arst_n -cne '0' -or $end.control.inputs.clk -cne '0' -or $end.fault.inputs.clk -cne '0' -or
        $end.control.icarusOutputs.released -cne '0' -or $end.fault.icarusOutputs.released -cne '1' -or
        $different.miter.renamedSignals.Count -lt 1 -or
        (Read-TestJson $different.witnessPath).signal.name -cnotcontains 'gold_released' -or
        (Read-TestJson $witness.witnessPath).signal.name -cnotcontains 'gate_released' -or
        $witness.modelSha256 -cne (Get-FileHash -LiteralPath $witness.modelPath).Hash) {
        throw 'Flattened state names must leave both solver witnesses parseable and retain reported port names.'
    }
    foreach ($side in 'control','fault') {
        $trace = $replay[$side]
        if ($trace.inputSha256 -cne $different[$side].inputSha256 -or $trace.vcdValueChecks -ne 12 -or
            !(Test-Path -LiteralPath $trace.gtkwPath -PathType Leaf) -or
            (Get-FileHash -LiteralPath $trace.vcdPath).Hash -cne $trace.vcdSha256 -or
            ([IO.File]::ReadAllLines($trace.gtkwPath) -cnotcontains ('[dumpfile] "'+$trace.vcdPath.Replace('\','/')+'"')) -or
            !$trace.openCommand.Contains($trace.gtkwPath)) {
            throw "The $side GTKWave view must bind the original native comparison trace."
        }
    }
    Write-Host 'PASS Reproduces the shortest synchronous-clear difference on frame 4 and verifies both original GTKWave views'

    $file = Join-Path $root 'reset-release/reset_release.sv'
    $rtl = [IO.File]::ReadAllText($file)
    $derived = $rtl.Replace('output reg released','input wire inhibit, output reg released').Replace('    reg first_stage;',
        ('    wire gated_reset = arst_n & inhibit;'+[Environment]::NewLine+'    reg first_stage;')).Replace('negedge arst_n','negedge gated_reset').Replace('!arst_n','!gated_reset')
    [IO.File]::WriteAllText($file,$derived)
    $smoke = Join-Path $root 'reset-release/reset_smoke_tb.sv'
    [IO.File]::WriteAllText($smoke, [IO.File]::ReadAllText($smoke).Replace('dut(.*)', "dut(.inhibit(1'b1), .*)"))
    $guard = Invoke-ResetAudit 'derived' @($cases[0])
    $restricted = $guard.report.cases[0].equivalence
    if ($guard.code -ne 1 -or $guard.report.detectionCounts.survived -ne 1 -or $restricted.outcome -cne 'inconclusive' -or
        $restricted.reason -cne 'unsupported_async_reset' -or $restricted.control.asyncReset.status -cne 'unsupported' -or
        [IO.Path]::GetFileName($restricted.control.asyncReset.site.file) -cne 'reset_release.sv' -or
        $restricted.control.asyncReset.site.line -ne 4 -or $restricted.witnessPath) {
        throw 'A derived asynchronous reset must retain its physical source location and stay outside the supported sampling model.'
    }
    Write-Host 'PASS Reports the physical source of a derived asynchronous reset before attempting equivalence'
} finally {
    if (!$EvidenceDir -and [IO.Path]::GetDirectoryName($root).TrimEnd('\','/') -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-reset-equivalence-[a-f0-9]{12}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
