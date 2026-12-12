#requires -Version 7.2
param([string]$EvidenceDir, [string]$ModelSimBin)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$fixture = Join-Path $kit 'examples/evaluation/symmetric-fir'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('fir-sums-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$config = Get-Content -LiteralPath (Join-Path $fixture 'sums.json') -Raw | ConvertFrom-Json -AsHashtable
$design = 'symmetric_fir.sv'
$bench = 'fir_sums_tb.sv'
$inputs = @{}
foreach ($name in 'sums.json','spec.txt',$bench,$design) {
    $inputs[$name] = (Get-FileHash -LiteralPath (Join-Path $fixture $name)).Hash
}

# Exact binary division, followed by the host's midpoint-to-even operation.
# This calculation is independent of the window generator and the RTL.
$markers = @{}
$total = 0
foreach ($w in 4..12) {
    $half = 1 -shl ($w-1)
    $lo = -20*$half+2
    $hi = 20*$half-18
    $count = $hi-$lo+1
    $total += $count
    $under = $over = $neg = $pos = 0
    [long]$weighted = 0
    for ($n=$lo; $n -le $hi; $n++) {
        $v = [int][Math]::Round($n/16.0, [MidpointRounding]::ToEven)
        if ($v -lt -$half) { $under++; $v = -$half }
        if ($v -ge $half) { $over++; $v = $half-1 }
        if ($n%16 -eq -8) { $neg++ }
        if ($n%16 -eq 8) { $pos++ }
        $weighted += $v*($n-$lo+1)
    }
    $markers[$w] = "SUMS_PASS width=$w min=$lo max=$hi targets=$count accepted=$(5*$count) retired=$(5*$count) " +
        "first_ns=75 last_ns=$(25+50*$count) clip_lo=$under clip_hi=$over tie_neg=$neg tie_pos=$pos weighted=$weighted"
}
if ($total -ne 163349 -or $config.regressions.Count -ne 8) { throw 'Expected 163349 targets across nine widths.' }

function Invoke-SumsCheck([string]$Engine, $Mutation) {
    $id = if ($Mutation) { $Mutation.id } else { 'original' }
    $project = [IO.Directory]::CreateDirectory((Join-Path $root "$Engine-$id")).FullName
    foreach ($name in $inputs.Keys) {
        Copy-Item -LiteralPath (Join-Path $fixture $name) -Destination $project
    }
    $path = Join-Path $project 'sums.json'
    if ($Engine -ceq 'modelsim') {
        $settings = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
        $settings.simulator = @{engine='modelsim';binDirectory=[IO.Path]::GetFullPath($ModelSimBin)}
        [IO.File]::WriteAllText($path, ($settings | ConvertTo-Json -Depth 10))
    }
    if ($Mutation) {
        $file = Join-Path $project $design
        $text = [IO.File]::ReadAllText($file)
        if ([regex]::Matches($text, [regex]::Escape($Mutation.from)).Count -ne 1) { throw "Ambiguous edit $id." }
        [IO.File]::WriteAllText($file, $text.Replace($Mutation.from, $Mutation.to))
    }
    $raw = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $project 'out') -TimeoutSeconds 180 -Json
    $code = $LASTEXITCODE
    $r = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($r.initial.engine -cne $Engine -or $r.attempts.Count -or
        ($Mutation -and ($code -ne 1 -or $r.status -cne 'failed')) -or
        (!$Mutation -and ($code -ne 0 -or $r.status -cne 'passed' -or $r.initial.regressionsPassed -ne 8))) {
        throw "Unexpected check for $Engine $id. $($r.error) $($r.runDirectory)"
    }
    return $r.initial
}

function Confirm-Width($Check, [string]$Engine, [int]$Width) {
    $definition = if ($Width -eq 4) { $config } else { $config.regressions[$Width-5] }
    $prefix = if ($Engine -ceq 'modelsim') { '# ' } else { '' }
    $seen = @([IO.File]::ReadAllLines($Check.simulate.stdout) -clike ($prefix+'SUMS_PASS*'))
    if ($Check.status -cne 'passed' -or $Check.engine -cne $Engine -or
        $definition.parameters.WIDTH -ne $Width -or $definition.passMarker -cne $markers[$Width] -or
        $seen.Count -ne 1 -or $seen[0] -cne ($prefix+$markers[$Width]) -or
        ($Engine -ceq 'icarus' -and $Check.compile.arguments -cnotcontains "-Pfir_sums_tb.WIDTH=$Width") -or
        ($Engine -ceq 'modelsim' -and $Check.simulate.arguments -cnotcontains "-g/fir_sums_tb/WIDTH=$Width")) {
        throw "Coverage or terminal time differs at width $Width. $($Check.simulate.stdout)"
    }
    foreach ($file in $design,$bench) {
        if ((Get-FileHash -LiteralPath (Join-Path $Check.compile.workingDirectory $file)).Hash -cne $inputs[$file]) {
            throw "Unexpected input $file at width $Width."
        }
    }
}

$faults = @(
    @{id='last'; from='if (rounded > HI)'; to="if (!in_valid) out_sample <= '0; else if (rounded > HI)"; ns=15075
      expected='Wrong output W=4 ordinal=1504 tick=15075 ns sum=142 expected=7 actual=0'},
    @{id='surplus'; from='out_valid <= pair_valid;'; to='out_valid <= pair_valid || out_valid;'; ns=15085
      expected='Bad handshake W=4 tick=15085 ns ready=1 valid=1 expected_valid=0'},
    @{id='odd'; from='reg signed [WIDTH:0] outer_pair, inner_pair;'; to='reg signed [2*(WIDTH/2):0] outer_pair, inner_pair;'; ns=75
      expected='Wrong output W=5 ordinal=4 tick=75 ns sum=-318 expected=-16 actual=-10'},
    @{id='early'; from='pair_valid <= 0;'; to='pair_valid <= 0; $finish;'}
)
$engines = @('icarus')
if ($ModelSimBin) { $engines += 'modelsim' }
foreach ($engine in $engines) {
    $run = Invoke-SumsCheck $engine $null
    Confirm-Width $run $engine 4
    foreach ($w in 5..12) {
        $item = $run.regressions[$w-5]
        if ($item.id -cne "width-$w") { throw "Expected width-$w." }
        Confirm-Width $item.check $engine $w
    }
    Write-Host "PASS $engine matches 163349 reachable numerator targets and 816745 outputs from 4 to 12 bits"
    foreach ($fault in $faults) {
        $result = Invoke-SumsCheck $engine $fault
        $failed = $result
        if ($fault.id -ceq 'odd') {
            if ($result.failedRegression -cne 'width-5' -or $result.regressions.Count -ne 1 -or
                !([IO.File]::ReadAllLines($result.simulate.stdout) -clike ('*'+$markers[4]))) {
                throw "Expected the odd-width fault to pass width 4 and fail width 5 on $engine."
            }
            $failed = $result.regressions[0].check
        }
        if ($failed.stage -cne 'simulate' -or $failed.status -cne 'failed' -or
            (Select-String -LiteralPath $failed.simulate.stdout -Pattern '^(# )?SUMS_PASS' -Quiet)) {
            throw "Unexpected $($fault.id) failure. $($failed.simulate.stdout)"
        }
        if ($fault.id -ceq 'early') {
            if (!$failed.diagnostic.StartsWith("Simulation ended without the success line: $($markers[4])", [StringComparison]::Ordinal)) {
                throw "Expected an incomplete coverage marker on $engine."
            }
            Write-Host "PASS $engine rejects early termination before the exact coverage marker"
            continue
        }
        $first = $failed.firstError
        $scale = switch -CaseSensitive ($first.simulationTimeUnit) { 'fs' {1000000} 'ps' {1000} 'ns' {1} default {throw 'Unknown simulation time unit.'} }
        if (!$first.fromTestbench -or $first.inputFile -cne $bench -or $first.scope -cne 'fir_sums_tb.tick' -or
            $first.message -cne $fault.expected -or $first.simulationTime -ne [long]$fault.ns*$scale) {
            throw "Wrong $($fault.id) rejection on $engine. $($failed.simulate.stdout)"
        }
        Write-Host "PASS $engine detects $($fault.id) at $($fault.ns) ns with the expected sample and assertion"
    }
}
foreach ($name in $inputs.Keys) {
    if ((Get-FileHash -LiteralPath (Join-Path $fixture $name)).Hash -cne $inputs[$name]) { throw "Modified input $name." }
}
Write-Host "Evidence $root"
