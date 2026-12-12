#requires -Version 7.2
param([string]$Yosys, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Equivalence.ps1')
if (!$Yosys) { try { $Yosys = Find-RtlYosys '' } catch { Write-Host 'SKIP Staged equivalence requires Yosys'; return } }
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-staged-equivalence-' + [guid]::NewGuid().ToString('N').Substring(0,12)))).FullName
function Read-TestJson([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Invoke-StartupAudit([string]$Name, [array]$Cases) {
    $manifest = Join-Path $root "$Name.json"
    foreach ($case in $Cases) { $case.equivalence.executable = $Yosys }
    [IO.File]::WriteAllText($manifest, (@{cases=$Cases} | ConvertTo-Json -Depth 14))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $manifest `
        -Mode testbench -ReuseControls -Parallelism 2 -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    return @{code=$code; report=$report}
}
try {
    $examples = Join-Path $kit 'examples/evaluation'
    Copy-Item -LiteralPath (Join-Path $examples 'staged-startup') -Destination $root -Recurse
    $cases = (Read-TestJson (Join-Path $examples 'staged-startup-equivalence.json')).cases
    $audit = Invoke-StartupAudit 'comparison' $cases
    if ($audit.report.error) { throw $audit.report.error }
    $same, $different, $omitted = $audit.report.cases.equivalence
    $startup = $same.bounded.startup
    if ($audit.code -ne 1 -or $audit.report.detectionCounts.survived -ne 3 -or $same.outcome -cne 'inductive_equivalent' -or
        !$same.outputsDefined -or $same.induction.outcome -cne 'proved' -or $same.bounded.firstComparedStep -ne 4 -or
        $startup.Count -ne 3 -or $startup[0].por_n -cne '0' -or $startup[0].init_aux -cne '1' -or
        $startup[1].init_aux -cne '0' -or $startup[2].init_aux -cne '1' -or ($startup.data -join ',') -cne '10,01,11') {
        throw "Startup constraints must define the induction base after three frames. $($audit.report.runDirectory)"
    }
    Write-Host 'PASS Binds all startup input drives and starts the induction base after the third frame'

    $shortest = $different.shortestWitness
    $replay = $different.replay
    if ($different.outcome -cne 'different' -or $shortest.status -cne 'verified' -or $shortest.step -ne 5 -or
        $shortest.provedThroughStep -ne 4 -or $shortest.prefixProof.exitCode -ne 0 -or $replay.status -cne 'reproduced' -or
        $replay.witnessSource -cne 'shortest' -or $replay.firstDifference.timePs -ne 41000 -or
        $replay.firstDifference.outputs[0].port -cne 'slot' -or !$replay.control.gtkwPath -or !$replay.fault.gtkwPath) {
        throw "The earliest corrupted write must replay at 41 ns after the independently proved frame 4. $($audit.report.runDirectory)"
    }
    $samples = @(Read-TestJson $replay.observationsPath)
    if ($samples.Count -ne 5 -or ($samples.compared -join ',') -cne 'False,False,False,True,True' -or
        $samples[0].control.icarusOutputs.slot -cne 'xx' -or $samples[2].fault.icarusOutputs.slot -cne 'xx' -or
        $samples[3].control.icarusOutputs.slot -cne '00' -or $samples[3].fault.icarusOutputs.slot -cne '00' -or
        ($samples[0..2].drives.data -join ',') -cne '10,01,11' -or $replay.control.vcdValueChecks -ne 35 -or $replay.fault.vcdValueChecks -ne 35) {
        throw 'Icarus must preserve the startup drives, unknown outputs and settled first comparison in both waveforms.'
    }
    Write-Host 'PASS Proves the prefix and replays the first corrupted write with the complete four-state startup trace'

    $undefined = @(Read-TestJson $omitted.stepsPath)
    if ($omitted.outcome -cne 'inconclusive' -or $omitted.reason -cne 'undefined_output' -or
        $omitted.bounded.firstComparedStep -ne 2 -or !$undefined[1].compared -or $undefined[1].controlOutputs.slot -cne 'xx') {
        throw 'First-frame initialization alone must expose the undefined slot.'
    }
    Write-Host 'PASS Preserves the undefined-output verdict when the initialization phases are omitted'

    $baseBound = @{clock='clk'; reset='por_n'; resetValue=0; depth=3}
    $invalid = @(
        @{startup=@{init_aux=1}}
        @{startup=@(@{clk=0})}
        @{startup=@(@{por_n=1})}
        @{startup=@(@{data='0x'})}
        @{startup=@(@{init_aux=$true})}
        @{startup=@(@{},@{},@{})}
    )
    foreach ($config in $invalid) {
        $errorText = try { $null = Read-RtlBoundedEquivalenceSettings ($baseBound + $config) } catch { $_.Exception.Message }
        if ($errorText -cnotmatch 'equivalence\.bounded\.(startup|depth)') { throw 'Malformed startup must produce a configuration error.' }
    }
    $wrongWidth = $cases[0]
    $wrongWidth.equivalence.bounded.startup[1].data = '101'
    $rejected = Invoke-StartupAudit 'wrong-width' @($wrongWidth)
    $shape = $rejected.report.cases[0].equivalence
    if ($rejected.code -ne 1 -or $shape.reason -cne 'invalid_startup_input' -or $shape.process -or
        $shape.diagnostic -cnotmatch 'step 2.*data.*2-bit') { throw 'A vector with the wrong startup width must be rejected before comparison.' }
    Write-Host 'PASS Rejects malformed startup, a vacuous bound and mismatched elaborated input widths'

    $trace = Read-TestJson $shortest.witnessPath
    $signal = $trace.signal | Where-Object name -CEQ 'in_init_aux'
    if ($signal.wave[3] -cne '1') { throw 'Expected an initialization pulse in the third witness frame.' }
    $signal.wave = $signal.wave.Substring(0,3) + '0' + $signal.wave.Substring(4)
    $tampered = Join-Path $root 'wrong-third-frame.json'
    [IO.File]::WriteAllText($tampered, ($trace | ConvertTo-Json -Depth 14))
    $errorText = try { $null = @(Read-RtlEquivalenceMiterFrames $tampered $different -UseWitnessDepth) } catch { $_.Exception.Message }
    if ($errorText -cnotmatch 'init_aux.*step 3') { throw 'A mismatched later startup drive must be rejected before replay.' }
    Write-Host 'PASS Detects a changed startup drive in the third frame of a native solver witness'

    $cases = (Read-TestJson (Join-Path $examples 'staged-startup-equivalence.json')).cases
    $blocked = $cases[0]
    $blocked.equivalence.inputHolds = @(@{valid='push'; ready='ready'; payload=@('data')})
    $blocked.equivalence.bounded.startup[1].push = 1
    $illegal = Invoke-StartupAudit 'illegal-hold' @($blocked)
    $blockedResult = $illegal.report.cases[0].equivalence
    if ($illegal.code -ne 1 -or $blockedResult.outcome -cne 'inconclusive' -or $blockedResult.reason -cne 'inconsistent_startup' -or
        $blockedResult.inputsFeasible -ne $false -or $blockedResult.witnessPath) { throw 'A startup that violates a selected input hold must not certify an empty domain.' }
    Write-Host 'PASS Keeps an infeasible startup and input-hold combination from producing a proof'
} finally {
    if (!$EvidenceDir -and [IO.Path]::GetDirectoryName($root).TrimEnd('\','/') -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-staged-equivalence-[a-f0-9]{12}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
