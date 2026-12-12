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
    Write-Host "SKIP Gray CDC checks require Yosys and Icarus. $($_.Exception.Message)"
    return
}
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('gray-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$source = Join-Path $kit 'examples/evaluation/async-fifo-flags'
$hashes = [ordered]@{}
foreach ($file in 'async_fifo4.sv','fifo_gray_formal.sv') {
    $hashes[$file] = (Get-FileHash -LiteralPath (Join-Path $source $file)).Hash
    Copy-Item -LiteralPath (Join-Path $source $file) -Destination $root
}

# A step is a pair of clock levels, reset and inputs. A physical edge sees
# the preceding data. No progress, duty-cycle or clock ratio is assumed.
$targets = [ordered]@{write_jump=8; read_jump=15; write_four=12; read_four=19
    write_wrap=26; read_wrap=33; coincident=10; stopped_reset=15}
$stateFields = 'wb','rb','wgray','rgray','wg1','wg2','rg1','rg2'
$sat = 'sat -set-at 1 wclk 0 -set-at 1 rclk 0 -set-at 1 rst_n 0 -show-ports'
$commands = @(
    'read_verilog -sv async_fifo4.sv'
    'proc'
    'expose ' + (($stateFields | ForEach-Object { "async_fifo4/$_" }) -join ' ')
    'read_verilog -formal -sv fifo_gray_formal.sv'
    'prep -top fifo_gray_formal -flatten'
    'check -assert'
    'memory_map'
    'opt'
    'clk2fflogic -nopeepopt'
    'opt_clean'
    'check -assert'
    # Private sampled-register names can contain literal backslashes in WaveJSON.
    'rename -enumerate'
    "$sat -seq 1 -tempinduct -maxsteps 5 -prove source_ok 1 -prove sync_ok 1 -prove flags_ok 1 -prove reset_ok 1 -verify -dump_vcd safety-failure.vcd"
    foreach ($name in $targets.Keys) {
        $steps = $targets[$name]
        # Exclude every shorter prefix, then require a witness at exactly N.
        "$sat -seq $($steps-1) -prove $name 0 -verify -dump_vcd $name-early.vcd"
        "$sat -seq $steps -prove $name 0 -prove-skip $($steps-1) -falsify -dump_json $name.json"
    }
)
[IO.File]::WriteAllLines((Join-Path $root 'gray.ys'), [string[]]$commands)
$run = Invoke-RtlFormalScript $tool 'gray.ys' $root (Join-Path $root 'sat') 180
$log = Get-Content -LiteralPath $run.stdout -Raw
$induction = [regex]::Match($log,'Base case for induction length (\d+) proven\.')
$outcomes = @([regex]::Matches($log,'SAT proof finished - .*: (SUCCESS|FAIL)!') | ForEach-Object { $_.Groups[1].Value })
if ($run.exitCode -ne 0 -or $run.timedOut -or !$induction.Success -or $log -cnotmatch 'Induction step proven: SUCCESS!' -or
    ($outcomes -join ',') -cne ((@('SUCCESS','FAIL') * $targets.Count) -join ',')) {
    throw "Gray CDC induction or shortest-prefix checks failed. $($run.stdout) $($run.stderr)"
}
Write-Host 'PASS Proves source updates, two-stage history, registered flags and asynchronous reset by induction'

$build = Invoke-RtlProcess $iverilog @('-g2012','-s','fifo_gray_replay','-o','replay.vvp','async_fifo4.sv','fifo_gray_formal.sv') $root (Join-Path $root 'iverilog') 30
if ($build.timedOut -or $build.exitCode -ne 0) { throw "Icarus build failed. $($build.stderr)" }
$stimuli = 'wclk','rclk','rst_n','wreq','rreq','wdata'
$ports = @{state='output'}
foreach ($pin in $stimuli) { $ports[$pin] = 'input' }
foreach ($name in $targets.Keys) { $ports[$name] = 'output' }

function Confirm-GrayReplay($Name, $Rows) {
    $trace = Join-Path $root "$Name-replay.vcd"
    $top = 'fifo_gray_replay'
    $dut = "$top.monitor.dut"
    $signals = @(
        foreach ($pin in $stimuli) { "$top.$pin" }
        foreach ($pin in $stateFields + @('wfull','rempty')) { "$dut.$pin" }
        "$top.$Name"
    )
    $header = Read-RtlWaveformAcceptanceVcd $trace $signals
    $edges = 0
    $records = @(foreach ($row in $Rows) {
        # Settled snapshots are 3 ns, 8 ns, ... . The physical clock change
        # precedes the snapshot by 2 ns. Validate pre-edge and settled values.
        $timeNs = 5*$row.step - 2
        if ($row.step -gt 1) {
            $previous = $Rows[$row.step-2]
            foreach ($clock in 'wclk','rclk') {
                if ($previous.inputs[$clock] -ceq $row.inputs[$clock]) { continue }
                $edge = if ($row.inputs[$clock] -ceq '1') { 'posedge' } else { 'negedge' }
                $edges++
                @{tick=(ConvertTo-RtlVcdTick ($timeNs-2) 'ns' $header.timescale); kind='Gray clock'
                    values=$values; edge=@{signal="$top.$clock";edge=$edge}}
            }
        }
        $values = @{}
        foreach ($pin in $stimuli) { $values["$top.$pin"] = $row.inputs[$pin] }
        $bits = $row.outputs.state
        for ($i=0; $i -lt $stateFields.Count; $i++) {
            $values["$dut.$($stateFields[$i])"] = $bits.Substring(3*$i,3)
        }
        $values["$dut.wfull"] = $bits.Substring(24,1)
        $values["$dut.rempty"] = $bits.Substring(25,1)
        $values["$top.$Name"] = $row.outputs[$Name]
        @{tick=(ConvertTo-RtlVcdTick $timeNs 'ns' $header.timescale); kind='Gray snapshot'; values=$values}
    })
    $checked = Confirm-RtlVcdRecords $trace $header $records -TrackEdges
    if ($checked -ne $records.Count*$signals.Count) { throw "Incomplete VCD checks for $Name." }
    $view = Join-Path $root "$Name-replay.gtkw"
    $lines = @('[*] GTKWave save file',('[dumpfile] "' + [IO.Path]::GetFileName($trace) + '"'),'@28')
    $lines += @($signals | ForEach-Object { $header.variables[$_].viewName })
    [IO.File]::WriteAllLines($view,[string[]]$lines)
    [ordered]@{vcd=$trace;vcdSha256=(Get-FileHash -LiteralPath $trace).Hash;gtkw=$view;timescale=$header.timescale
        openCommand=(Get-RtlGtkWaveOpenCommand $trace $view);clockEdges=$edges;valueChecks=$checked}
}

$checks = @(foreach ($name in $targets.Keys) {
    $steps = $targets[$name]
    $path = Join-Path $root "$name.json"
    $rows = ConvertTo-RtlFormalWitnessSteps (Read-RtlFormalWitness $path $steps) $ports $steps
    if ($rows.Count -ne $steps -or $rows[0].inputs.rst_n -cne '0' -or $rows[-1].outputs[$name] -cne '1') {
        throw "Invalid $name witness. $path"
    }
    $vectors = foreach ($row in $rows) {
        $word = (@(foreach ($pin in $stimuli) { $row.inputs[$pin] }) + $row.outputs.state) -join ''
        if ($word -cnotmatch '^[01]{39}$') { throw "Malformed vector at step $($row.step) for $name." }
        $word
    }
    [IO.File]::WriteAllLines((Join-Path $root "$name.mem"),[string[]]$vectors)
    $replay = Invoke-RtlProcess $vvp @('replay.vvp',"+target=$name","+steps=$steps") $root (Join-Path $root $name) 30
    if ($replay.exitCode -ne 0 -or $replay.timedOut -or
        "PASS replay $name earliest=$steps" -cnotin (Get-Content -LiteralPath $replay.stdout)) {
        throw "Icarus did not reproduce $name. $($replay.stdout) $($replay.stderr)"
    }
    $wave = Confirm-GrayReplay $name $rows
    $result = [ordered]@{target=$name;excludedThrough=$steps-1;earliest=$steps;witness=$path;replay=$replay;wave=$wave}
    if ($name -match '^(write|read)_') {
        $offset = if ($name.StartsWith('write')) {15} else {21}
        $result.stage2Before = $rows[-2].outputs.state.Substring($offset,3)
        $result.stage2After = $rows[-1].outputs.state.Substring($offset,3)
    }
    $result
})
foreach ($file in $hashes.Keys) {
    foreach ($folder in $root,$source) {
        if ((Get-FileHash -LiteralPath (Join-Path $folder $file)).Hash -cne $hashes[$file]) { throw "Changed snapshot $file." }
    }
}
$summary = [ordered]@{sourceSha256=$hashes;process=$run;build=$build;inductionLength=[int]$induction.Groups[1].Value
    scope='Two-state digital control only. Step 1 both clocks low and reset asserted. Later clocks, requests, reset and input words arbitrary. Edges consume previous inputs.'
    stateLayout='wb rb wgray rgray wg1 wg2 rg1 rg2 wfull rempty';checks=$checks}
[IO.File]::WriteAllText((Join-Path $root 'summary.json'),($summary | ConvertTo-Json -Depth 10))
Write-Host 'PASS Falsifies destination onehot0 at the earliest write-to-read and read-to-write samples, steps 8 and 15'
Write-Host 'PASS Replays four-position skips in both directions, including wrapped 4 to 0 crossings'
Write-Host 'PASS Replays simultaneous transfers and a complete reset pulse without either clock moving'
Write-Host "Evidence $root"
