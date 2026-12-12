#requires -Version 7.2
param([string]$Yosys, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')

try {
    $tool = [IO.Path]::GetFullPath((Find-RtlYosys $Yosys))
    $iverilog = Find-RtlExecutable iverilog
    $vvp = Find-RtlExecutable vvp
} catch {
    if ($_.Exception.Message -notlike '*was not found*') { throw }
    Write-Host "SKIP queue boundaries require Yosys with read_slang and Icarus. $($_.Exception.Message)"
    return
}
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('queue-formal-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$probe = Invoke-RtlYosysProcess $tool @('-Q','-p','help read_slang') $root (Join-Path $root 'slang') 90
if ($probe.timedOut -or $probe.exitCode -ne 0) { throw "Yosys frontend probe failed. $($probe.stderr)" }
if (!(Select-String -LiteralPath $probe.stdout -Pattern '^\s*read_slang\s+\[' -Quiet)) {
    Write-Host "SKIP queue boundaries require Yosys with read_slang. See $($probe.stdout)"
    return
}

# Dedicated profile, not a generic rtl-check project. The unchanged DUT
# uses SystemVerilog function return syntax requiring the Slang frontend.
$src = Join-Path $kit 'examples/evaluation/queue'
$hashes = [ordered]@{}
foreach ($file in 'formal-boundaries.json','stream_queue.sv','queue_formal.sv') {
    $path = Join-Path $src $file
    $hashes[$file] = (Get-FileHash -LiteralPath $path).Hash
    Copy-Item -LiteralPath $path -Destination $root
}
$config = Get-Content -LiteralPath (Join-Path $root 'formal-boundaries.json') -Raw | ConvertFrom-Json
$width = [int]$config.width
$covers = $config.covers
if ($width -ne 8 -or ($config.cases.depth -join ',') -cne '1,5' -or
    ($covers -join ',') -cne 'empty_offer,full_turnover,reset_recovery') {
    throw 'Incomplete queue boundary profile.'
}

function Export-QueueStimulus([string]$Name, [int]$Steps, [int]$Width) {
    $ports = @{rst_n='input';in_valid='input';in_data='input';in_last='input';out_ready='input';
        in_ready='output';out_valid='output';out_data='output';out_last='output'}
    $ports[$Name] = 'output'
    $trace = Read-RtlFormalWitness (Join-Path $work "$Name.json") $Steps
    $rows = ConvertTo-RtlFormalWitnessSteps $trace $ports $Steps
    if ($rows.Count -ne $Steps -or $rows[0].inputs.rst_n -cne '0' -or $rows[-1].outputs[$Name] -cne '1') {
        throw "Missing reset or final $Name cover in $work."
    }
    $bits = foreach ($row in $rows) {
        $i = $row.inputs
        $o = $row.outputs
        $word = @($i.rst_n,$i.in_valid,$i.in_data,$i.in_last,$i.out_ready,
                  $o.in_ready,$o.out_valid,$o.out_data,$o.out_last) -join ''
        if ($word.Length -ne 2*$Width+7 -or $word -cmatch '[^01]') {
            throw "Invalid $Name witness at step $($row.step) in $work."
        }
        $word
    }
    [IO.File]::WriteAllLines((Join-Path $work "$Name.mem"), [string[]]$bits)
}

$checks = @(foreach ($case in $config.cases) {
    $depth = [int]$case.depth
    $steps = [int]$case.steps
    if ($steps -lt [Math]::Max(2*$depth+3,$depth+5)) { throw "Too few SAT steps for DEPTH=$depth." }
    $work = [IO.Directory]::CreateDirectory((Join-Path $root "depth-$depth")).FullName
    foreach ($file in 'stream_queue.sv','queue_formal.sv') {
        Copy-Item -LiteralPath (Join-Path $root $file) -Destination $work
    }
    # Only the first reset edge is fixed. No driver stability, traffic or
    # later reset assumptions. Each cover must hold on the last sampled step.
    $sat = "sat -set-def-inputs -set-init-def -seq $steps -set-at 1 rst_n 0 -show-ports"
    $commands = @(
        "read_slang -j 1 --top queue_formal -G DEPTH=$depth -G DATA_WIDTH=$width stream_queue.sv queue_formal.sv"
        'prep -top queue_formal -flatten'
        'check -assert'
        'memory_map'
        'opt'
        'dffunmap'
        'opt_clean'
        "$sat -prove ready_ok 1 -prove valid_ok 1 -prove word_ok 1 -prove held_ok 1 -prove-skip 1 -verify -dump_vcd failure.vcd"
        foreach ($name in $covers) {
            "$sat -prove $name 0 -prove-skip $($steps-1) -falsify -dump_vcd $name.vcd -dump_json $name.json"
        }
    )
    [IO.File]::WriteAllLines((Join-Path $work 'queue.ys'), [string[]]$commands)
    $run = Invoke-RtlFormalScript $tool 'queue.ys' $work (Join-Path $work 'sat') 180
    $outcomes = @(Select-String -LiteralPath $run.stdout -Pattern 'SAT proof finished - .*: (SUCCESS|FAIL)!' |
        ForEach-Object { $_.Matches[0].Groups[1].Value })
    if ($run.timedOut -or $run.exitCode -ne 0 -or ($outcomes -join ',') -cne 'SUCCESS,FAIL,FAIL,FAIL') {
        throw "Bounded safety or cover failed at DEPTH=$depth. $($run.stdout) $($run.stderr)"
    }

    $buildArgs = @('-g2012','-s','queue_replay',"-Pqueue_replay.DEPTH=$depth",
        "-Pqueue_replay.DATA_WIDTH=$width","-Pqueue_replay.STEPS=$steps",'-o','replay.vvp','stream_queue.sv','queue_formal.sv')
    $build = Invoke-RtlProcess $iverilog $buildArgs $work (Join-Path $work 'iverilog') 30
    if ($build.timedOut -or $build.exitCode -ne 0) { throw "Icarus build failed. $($build.stderr)" }
    $replays = @(foreach ($name in $covers) {
        Export-QueueStimulus $name $steps $width
        $replay = Invoke-RtlProcess $vvp @('replay.vvp',"+target=$name") $work (Join-Path $work $name) 30
        $pass = "PASS replay $name DEPTH=$depth STEPS=$steps"
        if ($replay.timedOut -or $replay.exitCode -ne 0 -or
            $pass -cnotin (Get-Content -LiteralPath $replay.stdout)) {
            throw "Icarus replay failed. $($replay.stdout) $($replay.stderr)"
        }
        $satWave = Join-Path $work "$name.vcd"
        $simWave = Join-Path $work "$name-replay.vcd"
        foreach ($wave in $satWave,$simWave) {
            if (!(Select-String -LiteralPath $wave -Pattern '^\$enddefinitions' -Quiet)) { throw "Missing witness in $wave." }
        }
        [ordered]@{cover=$name;satWave=$satWave;replayWave=$simWave;replay=$replay}
    })
    foreach ($file in 'stream_queue.sv','queue_formal.sv') {
        if ((Get-FileHash -LiteralPath (Join-Path $work $file)).Hash -cne $hashes[$file]) { throw "Changed snapshot $file." }
    }
    Write-Host "PASS queue DEPTH=$depth WIDTH=$width STEPS=$steps bounded safety, 3 covers, 3 Icarus replays"
    [ordered]@{depth=$depth;steps=$steps;process=$run;build=$build;replays=$replays}
})
foreach ($file in $hashes.Keys) {
    if ((Get-FileHash -LiteralPath (Join-Path $src $file)).Hash -cne $hashes[$file]) { throw "Source changed in $src. $file" }
}
$summary = [ordered]@{sourceSha256=$hashes;width=$width;checks=$checks;
    scope='Binary inputs, initial synchronous reset, then unconstrained. Compare ready and valid every step from 2, data and last only while valid.'}
[IO.File]::WriteAllText((Join-Path $root 'summary.json'),($summary | ConvertTo-Json -Depth 10))
Write-Host "Evidence $root"
