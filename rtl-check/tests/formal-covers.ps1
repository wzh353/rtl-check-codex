#requires -Version 7.2
param([string]$Yosys,[string]$ModelSimBin)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Formal coverage requires Yosys'; return } }
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$root=[IO.Directory]::CreateDirectory((Join-Path $temp ('rtl-cover-'+[guid]::NewGuid().ToString('N')))).FullName
function Read-Result([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
function Test-Formal($Settings,[int]$Code) {
    [IO.File]::WriteAllText($config,($Settings|ConvertTo-Json -Depth 15))
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir $root -TimeoutSeconds 60 -Json
    $exitCode=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if ($exitCode -ne $Code) {throw "Exit $exitCode, expected $Code. $($r.error) $($r.initial.formal.diagnostic)"}
    $r
}
function Test-Matrix {
    $raw=& pwsh -NoProfile -File (Join-Path $kit 'rtl-evaluate.ps1') -Mode testbench -Manifest $manifest -ReuseControls -Parallelism 2 -OutDir $root -Json
    $exitCode=$LASTEXITCODE
    $r=($raw -join [Environment]::NewLine)|ConvertFrom-Json -AsHashtable
    if ($exitCode -ne 0 -or $r.metrics.controlsPassed -ne 10 -or $r.metrics.controlRuns -ne 5) {throw "Receiver evaluation failed: $($r.error)"}
    $r
}
try {
    $examples=Join-Path $kit 'examples/evaluation'
    $fixture=Join-Path $root 'elastic'
    Copy-Item -LiteralPath (Join-Path $examples 'elastic') -Destination $fixture -Recurse
    $manifest=Join-Path $root 'valid-first.json'
    Copy-Item -LiteralPath (Join-Path $examples 'valid-first.json') -Destination $manifest
    $config=Join-Path $fixture 'initiative-formal.json'
    $harness=Join-Path $fixture 'initiative_formal.sv'
    $original=[IO.File]::ReadAllText($harness)
    $s=Read-Result $config
    $s.formal.executable=$Yosys
    $names=@($s.formal.requiredCovers)
    $good=Test-Formal $s 0
    $proof=$good.initial.formal
    if ($proof.reachedCount -ne 3 -or $proof.reachedCoverCount -ne 2 -or $proof.covers.Count -ne 2 -or $good.validation.status -cne 'passed') {throw 'Incomplete assertion and cover results.'}
    foreach ($c in $proof.covers) {
        $steps=Read-Result $c.stepsPath
        $trace=Read-Result $c.witnessPath
        if (!$c.required -or !$c.reached -or $c.file -cne 'initiative_formal.sv' -or !$c.line -or $c.witnessStep -ne $steps[-1].step -or
            $c.witnessStep -gt $proof.depth -or !(Test-Path -LiteralPath $c.vcdPath) -or $c.signal -cnotin $trace.signal.name -or
            $steps[-1].outputs.out_valid -cne '1') {throw "Invalid cover witness for $($c.id)."}
        $ready=$steps[-1].inputs.out_ready
        if (($c.id -ceq 'valid_before_ready' -and $ready -cne '0') -or ($c.id -ceq 'delivery_after_two_stalls' -and $ready -cne '1')) {throw 'Witness ends on the wrong handshake.'}
    }
    Write-Host 'PASS Produces independent positive witnesses for a valid offer before ready and delivery after two stalled edges'

    $s.formal.depth=4
    $short=(Test-Formal $s 2).initial.formal
    if ($short.reason -cne 'required_cover_not_reached' -or $short.reachedCount -ne 3 -or $short.reachedCoverCount -ne 1 -or
        $short.missingRequiredCovers.Count -ne 1 -or $short.missingRequiredCovers[0] -cne 'delivery_after_two_stalls') {throw 'The required witness escaped the configured bound.'}
    $s.formal.depth=7
    [IO.File]::WriteAllText($harness,$original.Replace('if (!seen) assume (!rst_n);','if (!seen) begin assume (!rst_n); assume (rst_n); end'))
    $vacuous=(Test-Formal $s 2).initial.formal
    if ($vacuous.reason -cne 'inconsistent_assumptions' -or $vacuous.assumptionsFeasible -ne $false -or $vacuous.reachedCoverCount) {throw 'An inconsistent environment produced coverage.'}
    Write-Host 'PASS Checks the finite witness depth and rejects incompatible assumptions before reporting coverage'

    [IO.File]::WriteAllText($harness,$original.Replace('if (!seen) assume (!rst_n);','if (!seen) assume (!rst_n); assume (!out_ready);'))
    $s.formal.requiredCovers=@('valid_before_ready')
    $limited=(Test-Formal $s 0).initial.formal
    $miss=$limited.covers|Where-Object id -CEQ 'delivery_after_two_stalls'
    if ($limited.reachedCoverCount -ne 1 -or $miss.reached -ne $false -or $miss.required -or $miss.stepsPath -or $miss.witnessStep) {throw 'An informational unreachable cover changed proof success.'}
    $s.formal.requiredCovers=$names
    $required=(Test-Formal $s 2).initial.formal
    if ($required.reason -cne 'required_cover_not_reached' -or !$required.assumptionsFeasible -or $required.violations.Count -or
        $required.missingRequiredCovers -cnotcontains 'delivery_after_two_stalls' -or $required.reachedCoverCount -ne 1) {throw 'Required coverage miss or its scope was lost.'}
    Write-Host 'PASS Distinguishes optional coverage, missing required coverage and feasible permanent backpressure'

    [IO.File]::WriteAllText($harness,$original.Replace('if (!seen) assume (!rst_n);','if (!seen) assume (!rst_n); if (out_ready) impossible_pair: cover (!out_ready);'))
    $s.formal.requiredCovers=@('valid_before_ready','impossible_pair')
    $split=(Test-Formal $s 2).initial.formal
    $impossible=$split.covers|Where-Object id -CEQ 'impossible_pair'
    if ($split.reason -cne 'required_cover_not_reached' -or $impossible.reached -ne $false -or $impossible.vcdPath) {throw 'Enable and condition were credited on different steps.'}
    $s.formal.requiredCovers=@('VALID_BEFORE_READY')
    if ((Test-Formal $s 2).initial.formal.reason -cne 'unknown_cover') {throw 'A misspelled case-sensitive cover label passed.'}
    Write-Host 'PASS Requires enable and condition on the same step and resolves required cover labels case-sensitively'

    [IO.File]::WriteAllText($harness,$original.Replace('assert (out_valid && {out_last,out_data}==previous_input);','assert (!out_valid);').Replace('if (!seen) assume (!rst_n);','if (!seen) assume (!rst_n); assume (!out_ready);'))
    $s.formal.requiredCovers=$names
    $bad=(Test-Formal $s 1).initial.formal
    if ($bad.reason -cne 'assertion_failed' -or $bad.violations.id -cnotcontains 'offer_due' -or !(Test-Path -LiteralPath $bad.counterexamplePath) -or
        $bad.missingRequiredCovers -cnotcontains 'delivery_after_two_stalls') {throw 'A cover diagnostic masked an assertion counterexample.'}
    Write-Host 'PASS Preserves a genuine assertion failure and its counterexample when a required cover is also unreachable'

    [IO.File]::WriteAllText($harness,($original -replace '(?m)^\s*if \(seen[^\r\n]*\bassert\s*\([^\r\n]+;\r?$',''))
    $coverOnly=(Test-Formal $s 0).initial.formal
    if (!$coverOnly.coverOnly -or $coverOnly.properties.Count -ne 0 -or $coverOnly.reachedCoverCount -ne 2) {throw 'Explicit cover-only verification failed.'}
    $s.formal.Remove('requiredCovers')
    if ((Test-Formal $s 2).initial.formal.reason -cne 'no_assertions') {throw 'An unrequested cover-only run satisfied the assertion gate.'}
    Write-Host 'PASS Allows explicitly required cover-only harnesses and preserves the empty assertion guard by default'

    $icarus=Test-Matrix
    $expected=@('survived,survived,public_detected,public_detected,validation_only','survived,public_detected,public_detected,public_detected,validation_only')
    for($i=0;$i -lt 2;$i++) {if (($icarus.profileComparison.rows[$i].outcomes.psbase.Values -join ',') -cne $expected[$i]) {throw "Wrong receiver detection row $i."}}
    $public=$icarus.cases|Where-Object id -CEQ 'closed.waits-for-ready'
    $r=Read-Result $public.control.reportPath
    $closed=$r.initial.regressions|Where-Object id -CEQ 'held-closed'
    if (!$closed -or !(Select-String -LiteralPath $closed.check.simulate.stdout -SimpleMatch 'INITIATIVE sent=1 received=0 first_valid=1 first_ready=-1' -Quiet)) {throw 'Closed receiver did not verify a pending offer with zero completed transfers.'}
    Write-Host 'PASS Separates an always-ready, periodically ready, reactive and permanently closed receiver for both source faults'
    if ($ModelSimBin) {
        $projectConfig=Join-Path $fixture 'initiative.json'
        $sim=Read-Result $projectConfig
        $sim.simulator=@{engine='modelsim';binDirectory=$ModelSimBin}
        [IO.File]::WriteAllText($projectConfig,($sim|ConvertTo-Json -Depth 10))
        $second=Test-Matrix
        for($i=0;$i -lt 10;$i++){
            $a=$icarus.cases[$i];$b=$second.cases[$i]
            if ($a.id -cne $b.id -or $a.detection.outcome -cne $b.detection.outcome -or $a.observedFailure.message -cne $b.observedFailure.message -or
                $a.faultRtlSha256 -cne $b.faultRtlSha256 -or (Read-Result $b.fault.reportPath).initial.engine -cne 'modelsim') {throw "Different receiver evidence for $($a.id)."}
        }
        Write-Host 'PASS Reproduces all ten receiver outcomes and original fault messages in ModelSim'
    }
} finally {
    $target=[IO.Path]::GetFullPath($root)
    if ([IO.Path]::GetDirectoryName($target) -ceq $temp -and [IO.Path]::GetFileName($target) -cmatch '^rtl-cover-[0-9a-f]{32}$') {Remove-Item -LiteralPath $target -Recurse -Force}
}
