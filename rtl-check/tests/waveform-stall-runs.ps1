#requires -Version 7.2
param([string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. "$kit/lib/WaveformHandshakes.ps1"
function Assert-Run($ok, [string]$name) {
    if (!$ok) { throw "Unexpected stall evidence in $name" }
}
function Get-Intervals([string[]]$Edges, [switch]$AllowCancel) {
    $channel = @{valid='v'; ready='r'; payload=@('d')}
    if ($AllowCancel) {
        $channel.holdCancellation = @{stalled=@{signal='c'; active=1}; withdrawal=@{signal='c'; active=1}}
    }
    $stats = [ordered]@{stalledEdges=0; possibleStallEdges=0; held=0; violations=0; indeterminate=0
        resetAborts=0; pending='none'; firstViolation=$null; cancellations=0}
    $w = @{rows=[Collections.Generic.List[object]]::new(); holds=@{stream=$stats}}
    foreach ($edge in $Edges) {
        # valid, ready, data, reset, cancellation
        $pin = @{v=$edge.Substring(0,1); r=$edge.Substring(1,1); d=$edge.Substring(2,1); c=$edge.Substring(4,1)}
        $reset = switch ($edge[3]) { '0' {'inactive'} '1' {'active'} default {'unknown'} }
        $state = if ($reset -eq 'inactive' -and $edge.StartsWith('11')) {'transfer'} else {'noTransfer'}
        $row = [ordered]@{pins=$pin; channels=@{stream=$state}; tick=([decimal]$w.rows.Count*10)}
        Add-RtlHandshakeHold $w 'stream' $channel $row $reset
        $w.rows.Add($row)
    }
    Measure-RtlStallRuns $w.rows 'stream' $stats
}
$r = Get-Intervals '00000','11000','1X000','X0000'
Assert-Run (!$r.total -and !$r.longest -and !$r.longestHeldToTransfer) 'idle'
'PASS Never turns a possible stall or immediate delivery into a run'
$r = Get-Intervals '10000','10000','11000','10100','10100','11100'
Assert-Run ($r.total -eq 2 -and $r.heldToTransfer -eq 2 -and $r.longest.edges -eq 2 -and
    $r.longest.fromTick -eq 0 -and $r.longest.lastTick -eq 10 -and $r.longest.endTick -eq 20) 'ties'
'PASS Counts two equal runs separately and keeps the earliest endpoint'
$r = Get-Intervals '10000','10000','10100','11100','10000','11000'
Assert-Run ($r.longest.violations -eq 1 -and $r.longest.edges -eq 3 -and $r.heldToTransfer -eq 1 -and
    $r.longestHeldToTransfer.edges -eq 1 -and $r.longestHeldToTransfer.endTick -eq 50) 'interior change'
$r = Get-Intervals '10000','11100'
Assert-Run ($r.endings.transfer -eq 1 -and $r.longest.violations -eq 1 -and !$r.longestHeldToTransfer) 'release change'
'PASS Keeps corrupted runs out of the held-to-delivery maximum including the release edge'
$r = Get-Intervals '10000','00110','10100','10100'
Assert-Run ($r.endings.reset -eq 1 -and $r.endings.windowEnd -eq 1 -and !$r.heldToTransfer -and
    $null -eq $r.longest.endTick -and $r.longest.ending -ceq 'windowEnd') 'reset'
'PASS Separates reset interruption and the open tail of a capture'
$r = Get-Intervals '10000','1X000','10000','11000','10100','10Zx0','10100','Z0000'
Assert-Run ($r.total -eq 4 -and $r.endings.uncertain -eq 3 -and $r.heldToTransfer -eq 1 -and
    $r.longestHeldToTransfer.fromTick -eq 20) 'unknown'
'PASS Unknown ready, reset or valid separates definite intervals'
$r = Get-Intervals '10001','00001','10100','00000' -AllowCancel
Assert-Run ($r.endings.cancelled -eq 1 -and $r.endings.withdrawn -eq 1 -and !$r.heldToTransfer) 'cancellation'
'PASS Distinguishes a configured cancellation from an illegal withdrawal'
$base = if ($EvidenceDir) { $EvidenceDir } else { [IO.Path]::GetTempPath() }
$out = [IO.Directory]::CreateDirectory("$base/wait $([guid]::NewGuid().ToString('N').Substring(0,8))").FullName
$config = "$kit/examples/evaluation/byte-divrem/wait-waveform.json"
$raw = & ([Environment]::ProcessPath) -NoProfile -File "$kit/rtl-check.ps1" check -Config $config -OutDir $out -Json
$code = $LASTEXITCODE
$run = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -Depth 100 -AsHashtable
$wave = $run.waveformAcceptance
Assert-Run ($code -eq 0 -and $run.status -ceq 'passed' -and $run.validation.status -ceq 'passed' -and
    $wave.status -ceq 'ready' -and $wave.handshakeCounts.output.transfers -eq 16) 'native replay'
$ledger = Get-Content -Raw -LiteralPath $wave.handshakeLedgerPath | ConvertFrom-Json -AsHashtable
$hold = $wave.handshakeHolds.output
Assert-Run ($hold.stalledEdges -eq 512 -and $hold.held -eq 512 -and $hold.runs.total -eq 2 -and
    $hold.runs.heldToTransfer -eq 2 -and $hold.runs.longest.edges -eq 256 -and
    $ledger.holds.output.runs.longestHeldToTransfer.edges -eq 256 -and
    (Select-String -LiteralPath $wave.stimulusPath -SimpleMatch '最长连续受阻 256 拍' -Quiet)) 'native durations'
'PASS Icarus distinguishes 512 total stalls from two 256-edge holds using the verified VCD'
