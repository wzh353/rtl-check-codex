#requires -Version 7.2
param([string]$Yosys, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Equivalence.ps1')
if (!$Yosys) { try { $Yosys = Find-RtlYosys '' } catch { Write-Host 'SKIP Initial reset equivalence requires Yosys'; return } }
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('rtl-initial-resets-' + [guid]::NewGuid().ToString('N').Substring(0,12)))).FullName
function Read-TestJson([string]$Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }
function Invoke-InitialResetAudit([string]$Name, [array]$Cases) {
    $manifest = Join-Path $root "$Name.json"
    foreach ($case in $Cases) { $case.equivalence.executable = $Yosys }
    [IO.File]::WriteAllText($manifest, (@{cases=$Cases} | ConvertTo-Json -Depth 12))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Manifest $manifest `
        -Mode testbench -ReuseControls -Parallelism 2 -OutDir (Join-Path $root $Name) -TimeoutSeconds 75 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    return @{code=$code; report=$report}
}
try {
    $examples = Join-Path $kit 'examples/evaluation'
    Copy-Item -LiteralPath (Join-Path $examples 'dual-reset') -Destination $root -Recurse
    $cases = (Read-TestJson (Join-Path $examples 'dual-reset-equivalence.json')).cases
    $run = Invoke-InitialResetAudit 'comparison' $cases
    $equal, $different, $omitted = $run.report.cases.equivalence
    if ($run.code -ne 1 -or $run.report.detectionCounts.survived -ne 3 -or $equal.outcome -cne 'inductive_equivalent' -or
        $equal.outputsDefined -ne $true -or $equal.induction.outcome -cne 'proved' -or
        $equal.bounded.initialResets.Count -ne 2 -or $equal.bounded.initialResets.rst_n -ne 0 -or
        $equal.bounded.initialResets.aux_reset -ne 1) {
        throw "Both startup reset drives must participate in the base case: $($run.report.runDirectory)"
    }
    Write-Host 'PASS Uses both startup resets in the defined-output base proof and closes temporal induction'

    $short = $different.shortestWitness
    $replay = $different.replay
    if ($different.outcome -cne 'different' -or $short.status -cne 'verified' -or $short.step -ne 3 -or
        $short.provedThroughStep -ne 2 -or $replay.status -cne 'reproduced' -or $replay.witnessSource -cne 'shortest' -or
        $replay.firstDifference.timePs -ne 21000 -or $replay.firstDifference.outputs[0].port -cne 'right_pin' -or
        $replay.firstDifference.outputs[0].control -cne '1' -or $replay.firstDifference.outputs[0].fault -cne '0') {
        throw "The synchronous-only auxiliary reset must reproduce at the first legal frame: $($run.report.runDirectory)"
    }
    $frames = @(Read-TestJson $short.stepsPath)
    $samples = @(Read-TestJson $replay.observationsPath)
    if ($frames[0].inputs.rst_n -cne '0' -or $frames[0].inputs.aux_reset -cne '1' -or $frames[-1].inputs.aux_reset -cne '1' -or
        $samples[0].control.inputs.aux_reset -cne '1' -or $samples[0].fault.inputs.rst_n -cne '0' -or
        $samples[-1].control.inputs.clk -cne '0' -or $samples[-1].fault.inputs.clk -cne '0' -or
        $replay.control.vcdValueChecks -ne 21 -or $replay.fault.vcdValueChecks -ne 21) {
        throw 'Replay waveforms must sample the shared startup drives and the actual pre-edge difference.'
    }
    Write-Host 'PASS Finds and replays the earliest auxiliary reset difference with both initial drives'

    if ($omitted.outcome -cne 'inconclusive' -or $omitted.reason -cne 'undefined_output' -or
        $omitted.bounded.initialResets.Count -ne 1 -or !(Test-Path -LiteralPath $omitted.undefinedWitnessPath -PathType Leaf)) {
        throw 'Omitting an independent reset must preserve an undefined-output witness.'
    }
    Write-Host 'PASS Keeps the omitted auxiliary initialization visible as an undefined output'

    $valid = @{clock='clk'; reset='rst_n'; resetValue=0; depth=3; initialResets=@{rst_n=0; aux_reset=1}}
    if ((Read-RtlBoundedEquivalenceSettings $valid).initialResets.Count -ne 2) { throw 'Redundant equal reset drives should collapse.' }
    foreach ($invalid in @(@{rst_n=1}, @{clk=0}, @{aux_reset='1'}, @{aux_reset=$true}, @('aux_reset'))) {
        $bad = $valid.Clone()
        $bad.initialResets = $invalid
        $errorText = try { $null = Read-RtlBoundedEquivalenceSettings $bad } catch { $_.Exception.Message }
        if ($errorText -cnotmatch 'equivalence\.bounded\.initialResets') { throw 'Invalid startup drive must produce a configuration diagnostic.' }
    }
    $cases[0].equivalence.bounded.initialResets = @{left_pin=1}
    $guard = Invoke-InitialResetAudit 'invalid-port' @($cases[0])
    $invalid = $guard.report.cases[0].equivalence
    if ($guard.code -ne 1 -or $invalid.outcome -cne 'inconclusive' -or $invalid.reason -cne 'invalid_reset' -or
        $invalid.diagnostic -cnotmatch 'left_pin' -or $invalid.process) { throw 'An output cannot be used as an initial reset drive.' }
    Write-Host 'PASS Rejects invalid initial reset values, conflicts and non-input ports before solving'

    $damaged = Read-TestJson $short.witnessPath
    $pin = $damaged.signal | Where-Object name -CEQ 'in_aux_reset'
    if ($pin.wave[1] -cne '1') { throw 'The first native witness frame must assert the auxiliary reset.' }
    $pin.wave = $pin.wave.Substring(0,1) + '0' + $pin.wave.Substring(2)
    $damagedPath = Join-Path $root 'wrong-initial-drive.json'
    [IO.File]::WriteAllText($damagedPath, ($damaged | ConvertTo-Json -Depth 14))
    $errorText = try { $null = @(Read-RtlEquivalenceMiterFrames $damagedPath $different -UseWitnessDepth) } catch { $_.Exception.Message }
    if ($errorText -cnotmatch 'initial drive.*aux_reset') { throw 'A witness with the wrong auxiliary reset must be refused before replay.' }
    Write-Host 'PASS Rejects a solver witness whose additional reset drive disagrees with its declared startup condition'
} finally {
    if (!$EvidenceDir -and [IO.Path]::GetDirectoryName($root).TrimEnd('\','/') -eq [IO.Path]::GetFullPath($base).TrimEnd('\','/') -and
        [IO.Path]::GetFileName($root) -cmatch '^rtl-initial-resets-[a-f0-9]{12}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
