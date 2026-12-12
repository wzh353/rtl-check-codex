#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Symbolic input checks require Yosys'; return } }
$temp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$base=if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { $temp }
$root=[IO.Directory]::CreateDirectory((Join-Path $base ('rtl-symbolic-inputs-'+[guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$project=Join-Path $root 'ram'
Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/ram') -Destination $project -Recurse
$config=Join-Path $project 'symbolic.json'
$hdl=Join-Path $project 'byte_ram.sv'
$original=[IO.File]::ReadAllText($hdl)
$before='if (wr_mask[lane]) rd_data[8*lane +: 8] <= wr_data[8*lane +: 8];'
$mutation=$original.Replace($before,"if (lane == 0 && wr_mask[lane]) rd_data[8*lane +: 8] <= wr_data[8*lane +: 8];")
$inputs=@('byte_ram.sv','byte_ram_symbolic_formal.sv','byte_ram_tb.sv','byte_ram_high_byte_tb.sv','spec.txt')
$template=[IO.File]::ReadAllText($config)
function Read-Data([string]$Path) { [IO.File]::ReadAllText($Path)|ConvertFrom-Json -AsHashtable }
function Check([string]$Name,[string]$Engine,[int]$Expected,[switch]$PublicOnly) {
    $settings=$template|ConvertFrom-Json -AsHashtable
    $settings.formal.executable=$Yosys
    if ($Engine -ceq 'modelsim') { $settings.simulator=@{engine='modelsim';binDirectory=$ModelSimBin} }
    if ($PublicOnly) { $settings.Remove('formal') }
    [IO.File]::WriteAllText($config,(ConvertTo-Json -InputObject $settings -Depth 16))
    $digest=Get-RtlInputDigest $project $inputs
    $output=& pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 100 -Json
    $code=$LASTEXITCODE
    $r=($output -join "`n")|ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected -or (Get-RtlInputDigest $project $inputs) -cne $digest) {
        throw "Unexpected exit $code for $Name. $($r.error) $($r.initial.diagnostic) $($r.runDirectory)"
    }
    $r
}
function Confirm-Replay($Formal,[string]$Id) {
    $replay=$Formal.replay
    $trace=$replay.traces|Where-Object id -CEQ $Id
    if ($Formal.symbolicInputs.Count -ne 7 -or $replay.symbolicInputs.Count -ne 7 -or $trace.status -cne 'reproduced' -or
        $trace.symbolicValueChecks -ne 7*$trace.step -or $trace.knownDifferenceBits -or !$trace.vcdValueChecks -or !$trace.gtkwPath) {
        throw "Missing symbolic reconstruction for '$Id'. $($replay.diagnostic) $($trace.diagnostic)"
    }
    $write=$replay.symbolicInputs|Where-Object {$_.netNames -ccontains 'writes.selected'}
    $read=$replay.symbolicInputs|Where-Object {$_.netNames -ccontains 'reads.selected'}
    $watch=$replay.symbolicInputs|Where-Object kind -CEQ 'anyconst'
    if (!$write -or !$read -or $write.source -cne $read.source -or $write.witnessSignal -ceq $read.witnessSignal -or
        $write.kind -cne 'anyseq' -or $read.kind -cne 'anyseq' -or $watch.width -ne 2) {
        throw 'Two uses of one source declaration were merged or the formal constant was lost.'
    }
    $observations=@(Read-Data $trace.observationsPath)
    $witness=@(Read-Data $trace.stepsPath)
    $prior=$observations[0].symbolicInputs[$watch.witnessSignal]
    $view=[IO.File]::ReadAllText($trace.gtkwPath)
    foreach ($source in $replay.symbolicInputs) {
        $key=$source.witnessSignal
        if (!$view.Contains($source.vcdSignal)) { throw 'The GTKWave view does not select a replayed symbolic signal.' }
        for ($i=0; $i -lt $trace.step; $i++) {
            $row=$observations[$i]
            if ($row.pins.Contains($key) -or $witness[$i].inputs.Contains($key) -or
                $row.symbolicInputs[$key] -cne $witness[$i].symbolicInputs[$key] -or
                $row.symbolicInputs[$key] -cnotmatch '^[01]+$' -or $row.symbolicInputs[$key].Length -ne $source.width -or
                $row.symbolicInputs[$watch.witnessSignal] -cne $prior) {
                throw "The symbolic value differs from the witness or appeared as a physical pin at step $($row.step)."
            }
        }
    }
    [ordered]@{trace=$trace;rows=$observations;write=$write.witnessSignal;read=$read.witnessSignal;watch=$watch.witnessSignal}
}

try {
    $engines=@('icarus')
    if ($ModelSimBin) { $engines+='modelsim' }
    foreach ($engine in $engines) {
        [IO.File]::WriteAllText($hdl,$original)
        $good=Check "$engine-control" $engine 0
        $f=$good.initial.formal
        if ($f.status -cne 'passed' -or !$f.assumptionsFeasible -or $f.reachedCount -ne 3 -or
            $f.reachedCoverCount -ne 2 -or $good.validation.status -cne 'passed') {
            throw "The original RAM did not pass proof and validation. $($good.runDirectory)"
        }
        $forward=Confirm-Replay $f 'forwards_high_byte'
        $separate=Confirm-Replay $f 'separates_addresses'
        $held=$separate.rows[-2].symbolicInputs
        if ($forward.rows[-1].pins.rd_data -cne '1010101100110100' -or $separate.rows[-1].pins.rd_data -cne '0001001000110100' -or
            $held[$separate.write] -ceq $held[$separate.read] -or $held[$separate.read] -cne $held[$separate.watch]) {
            throw 'The coverage does not demonstrate a high-byte collision and a distinct-address read.'
        }
        Write-Host "PASS $engine replays both address instances and the constant watched address in the two RAM covers"

        [IO.File]::WriteAllText($hdl,$mutation)
        $bad=Check "$engine-mutation" $engine 1
        $f=$bad.initial.formal
        if ($bad.initial.stage -cne 'formal' -or $f.reason -cne 'assertion_failed' -or $f.violations[0].id -cne 'high_byte_matches') {
            throw "The mutation did not fail the original high-byte property. $($bad.runDirectory)"
        }
        $failure=Confirm-Replay $f 'high_byte_matches'
        $pending=$failure.rows[-2].symbolicInputs
        $writeData=($f.replay.symbolicInputs|Where-Object {$_.netNames -ccontains 'wr_data'}).witnessSignal
        $writeMask=($f.replay.symbolicInputs|Where-Object {$_.netNames -ccontains 'wr_mask'}).witnessSignal
        if ($pending[$failure.write] -cne $pending[$failure.read] -or $pending[$writeMask][0] -cne '1' -or
            $failure.rows[-1].pins.rd_data.Substring(0,8) -ceq $pending[$writeData].Substring(0,8) -or
            $failure.trace.endpoint.condition -cne '0') {
            throw 'The replay failed before reproducing the stale high byte.'
        }
        Write-Host "PASS $engine reproduces the stale high byte from the exact previous-cycle symbolic write"
    }

    $independent=Check 'independent-mutation' 'icarus' 1 -PublicOnly
    if ($independent.initial.status -cne 'passed' -or $independent.validation.failedCase -cne 'high-byte-forwarding') {
        throw "The independent high-byte test did not distinguish the mutation. $($independent.runDirectory)"
    }
    Write-Host 'PASS The independent byte-enable acceptance catches the mutation missed by the public case'

    $frames=@(@{step=1;symbolicInputs=@{choice='01'}},@{step=2;symbolicInputs=@{choice='x1'}})
    $choices=@(@{witnessSignal='choice';kind='anyconst';name='address';width=2})
    $target=@{}
    if ((Confirm-RtlFormalSymbolicWitness $choices $frames $target) -or $target.reason -cne 'unknown_symbolic_input' -or
        $target.firstUnknownSymbolicInput.step -ne 2 -or $target.firstUnknownSymbolicInput.solver -cne 'x1') {
        throw 'A four-state witness was silently driven as a concrete input.'
    }
    $frames[1].symbolicInputs.choice='10'
    $rejected=$false
    try { $null=Confirm-RtlFormalSymbolicWitness $choices $frames @{} }
    catch { if ($_.Exception.Message -match 'constant symbolic input.*changed') { $rejected=$true } else { throw } }
    if (!$rejected) { throw 'A changing anyconst witness was accepted.' }
    Write-Host 'PASS Unknown and inconsistent symbolic witness values are detected before simulation'
    if ($EvidenceDir) { Write-Host "Evidence: $root" }
} finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root) -ceq $temp -and (Split-Path -Leaf $root) -cmatch '^rtl-symbolic-inputs-[0-9a-f]{8}$') {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
