#requires -Version 7.2
param([string]$Yowasp,[string]$ModelSimBin,[string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
$cli = Join-Path $kit 'rtl-check.ps1'
$pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
$examples = Join-Path $kit 'examples/evaluation'
$fixture = Join-Path $examples 'axis-frame-length'
$config = Join-Path $fixture 'rtlcheck.json'
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('frame-length-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-Report([string]$Path) { Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable }
function Write-Config([string]$Path, $Value) { [IO.File]::WriteAllText($Path, ($Value | ConvertTo-Json -Depth 18)) }
function Run-Check([string]$Path,[string]$Name,[int]$ExpectedExit=0,[int]$Seconds=150,$Environment,[string]$Mode='check') {
    $output = Join-Path $root $Name
    $argsForCheck = @('-NoProfile','-File',$cli,$Mode,'-Config',$Path,'-Json','-TimeoutSeconds',"$Seconds",'-OutDir',$output)
    if ($Mode -ceq 'repair') { $argsForCheck += @('-MaxAttempts','1') }
    $process = Invoke-RtlProcess $pwsh $argsForCheck $root (Join-Path $root "$Name.check") 170 -Environment $Environment
    $r = Read-Report $process.stdout
    if ($process.timedOut -or $process.exitCode -ne $ExpectedExit) {
        throw "$Name returned $($process.exitCode). $($r.error) $($r.initial.diagnostic) $($r.runDirectory)"
    }
    return $r
}

function Assert-Wave($Report,[string]$Timescale,[int]$TicksPerNs) {
    $w = $Report.waveformAcceptance
    if ($Report.status -cne 'passed' -or $Report.validation.passedCount -ne 3 -or $w.status -cne 'ready' -or
        $w.timescale -cne $Timescale -or $w.sampleCount -ne 25 -or $w.vcdEdgeChecks -ne 25 -or $w.vcdValueChecks -ne 135 -or
        $w.handshakeCounts.input.transfers -ne 10 -or $w.handshakeCounts.result.transfers -ne 3 -or
        $w.handshakeHolds.input.held -ne 3 -or $w.handshakeHolds.result.held -ne 3 -or $w.handshakeHolds.result.resetAborts -ne 1) {
        throw "The frame-length waveform did not match its accepted test. $($w.diagnostic)"
    }
    $ledger = Read-Report $w.handshakeLedgerPath
    if ($ledger.samples.Count -ne 17 -or $ledger.vcdSha256 -cne (Get-FileHash -LiteralPath $w.vcdPath).Hash) {
        throw 'The ledger did not cover the original VCD and all seventeen clocks.'
    }
    foreach ($point in @(
        @{ns=55;pins=@{s_ready='1';s_keep='1011';m_valid='1';m_ready='1';m_length='0000'}},
        @{ns=95;pins=@{s_ready='0';m_valid='1';m_length='1111';m_overflow='0'}},
        @{ns=145;pins=@{s_keep='0000';s_last='1';s_ready='1';m_valid='1';m_ready='1';m_length='1111';m_overflow='1'}},
        @{ns=155;pins=@{m_valid='1';m_length='0000';m_overflow='0'}}
    )) {
        $row = @($ledger.samples | Where-Object tick -EQ ($point.ns*$TicksPerNs))
        if ($row.Count -ne 1) { throw "Missing ledger row at $($point.ns) ns." }
        $signals = @($point.pins.Keys | ForEach-Object { "axis_frame_length_tb.$_" })
        $value = Read-RtlVcdTrace $w.vcdPath $signals 4 $point.ns 'ns'
        foreach ($pin in $point.pins.Keys) {
            $name = "axis_frame_length_tb.$pin"
            if ($row[0].pins[$name] -cne $point.pins[$pin] -or $value.valuesBeforeFailure[$name] -cne $point.pins[$pin]) {
                throw "Wrong observed $pin at $($point.ns) ns."
            }
        }
    }
}

$portable = Run-Check $config 'portable'
Assert-Wave $portable '1ps' 1000
Write-Host 'PASS The Icarus waveform distinguishes the exact limit, overflow and replacement by an empty result'

$expectedMarkers = @(
    'FRAME_LENGTH_SCOREBOARD_PASS lanes=4 count_bits=4 beats=134 results=42 bytes=265 empty=3 exact=3 overflow=3 blocked=51 replaced=18 resets=2',
    'FRAME_LENGTH_SCOREBOARD_PASS lanes=4 count_bits=2 beats=131 results=42 bytes=253 empty=3 exact=6 overflow=21 blocked=51 replaced=18 resets=2',
    'FRAME_LENGTH_SCOREBOARD_PASS lanes=7 count_bits=3 beats=243 results=154 bytes=840 empty=3 exact=3 overflow=17 blocked=163 replaced=130 resets=2'
)
$actualMarkers = @($portable.validation.cases | ForEach-Object {
    (Select-String -LiteralPath $_.check.simulate.stdout -Pattern '^FRAME_LENGTH_SCOREBOARD_PASS ').Line
})
if (($actualMarkers -join [char]10) -cne ($expectedMarkers -join [char]10)) { throw 'Unexpected independent scoreboard histories.' }
Write-Host 'PASS The three independent scoreboards check 238 frames totaling 1,358 valid bytes'

$manifest = Join-Path $examples 'axis-frame-length.json'
$argsForMatrix = @('-NoProfile','-File',(Join-Path $kit 'rtl-evaluate.ps1'),'-Manifest',$manifest,'-Mode','testbench',
    '-ReuseControls','-Parallelism','2','-OutDir',(Join-Path $root 'matrix'),'-Json')
$matrixProcess = Invoke-RtlProcess $pwsh $argsForMatrix $root (Join-Path $root 'matrix.check') 200
$matrix = Read-Report $matrixProcess.stdout
if ($matrixProcess.exitCode -ne 0 -or $matrix.status -cne 'completed' -or $matrix.profileComparison.cellCount -ne 14 -or
    $matrix.metrics.controlsPassed -ne 14 -or $matrix.metrics.faultsAtExpectedStage -ne 12) {
    throw "Unexpected mutation outcomes. $($matrix.error) $($matrix.runDirectory)"
}
foreach ($public in ($matrix.cases | Where-Object profileId -CEQ 'public')) {
    $id = $public.mutationId
    $independent = $matrix.cases | Where-Object id -CEQ "independent.$id"
    if (-not ($public.controlRtlMatched -and $public.faultRtlMatched -and
              $independent.controlRtlMatched -and $independent.faultRtlMatched) -or
        $public.faultRtlSha256 -cne $independent.faultRtlSha256) {
        throw "Public and independent profiles did not check the same fault for $id."
    }
    $failure = $public.expectedFailure
    if ($failure.stage -ceq 'validation') {
        if ($public.detection.outcome -cne 'survived' -or $independent.detection.outcome -cne 'validation_only' -or
            $independent.observedFailure.validation -cne $failure.validation -or
            -not $independent.observedFailure.message.Contains($failure.messageContains)) {
            throw "Independent validation missed the intended failure for $id."
        }
    } elseif ($public.detection.outcome -cne 'public_detected' -or $independent.detection.outcome -cne 'public_detected' -or
        $public.observedFailure.stage -cne 'simulate' -or -not $public.observedFailure.message.Contains($failure.messageContains)) {
        throw "Expected public testbench failure for $id."
    }
    Write-Host "PASS $id"
}

if ($ModelSimBin) {
    $workspace = Join-Path $root 'modelsim-input'
    Copy-Item -LiteralPath $fixture -Destination $workspace -Recurse
    $nativePath = Join-Path $workspace 'rtlcheck.json'
    $native = Read-Report $nativePath
    $native.simulator = @{engine='modelsim';binDirectory=(Resolve-Path -LiteralPath $ModelSimBin).Path}
    Write-Config $nativePath $native
    Assert-Wave (Run-Check $nativePath 'modelsim') '1fs' 1000000
    Write-Host 'PASS ModelSim preserves the frame-count check values and handshake ledger'
}

if ($Yowasp) {
    $exe = (Resolve-Path -LiteralPath $Yowasp).Path
    if ([IO.Path]::GetFileNameWithoutExtension($exe) -ine 'yowasp-yosys') { throw 'Provide the YoWASP Yosys launcher.' }
    $proofInput = Join-Path $root 'formal-input'
    Copy-Item -LiteralPath $fixture -Destination $proofInput -Recurse
    $cases = @(foreach ($width in 'wide','narrow') {
        $name = "formal-$width.json"
        $path = Join-Path $proofInput $name
        $proof = Read-Report $path
        $proof.formal.executable = $exe
        Write-Config $path $proof
        @{id=$width;config=$name}
    })
    $batchManifest = Join-Path $proofInput 'batch.json'
    Write-Config $batchManifest @{cases=$cases}
    $cacheRoot = Join-Path $root 'cache with spaces'
    $environment = @{YOWASP_CACHE_DIR=$cacheRoot}
    $argsForBatch = @('-NoProfile','-File',(Join-Path $kit 'rtl-batch.ps1'),'-Manifest',$batchManifest,'-Mode','check','-Parallelism','2',
        '-TimeoutSeconds','150','-Json','-OutDir',(Join-Path $root 'cold-batch'))
    $run = Invoke-RtlProcess $pwsh $argsForBatch $root (Join-Path $root 'cold-batch.check') 180 -Environment $environment
    $batch = Read-Report $run.stdout
    if ($run.exitCode -ne 0 -or $batch.metrics.finalPassed -ne 2 -or $batch.metrics.errors -ne 0) {
        throw "The cold batch failed. $($batch.runDirectory)"
    }
    $compiled = 0
    $earliest = @{wide=6;narrow=3}
    foreach ($case in $batch.cases) {
        $formal = (Read-Report $case.reportPath).initial.formal
        $prepare = $formal.prepare
        $cache = $prepare.yowaspCache
        $cover = $formal.covers | Where-Object id -CEQ 'exact_limit'
        if ($formal.status -cne 'passed' -or $formal.depth -ne 7 -or $formal.properties.Count -ne 4 -or
            $formal.reachedCoverCount -ne 4 -or $formal.replay.status -cne 'reproduced' -or $formal.replay.traces.Count -ne 4 -or
            $cover.earliest.status -cne 'verified' -or $cover.earliest.step -ne $earliest[$case.id] -or
            $cover.earliest.provedThroughStep -ne ($earliest[$case.id]-1) -or
            $cache.status -cne 'checked' -or $cache.directory -cne $cacheRoot -or $cache.probe.arguments[0] -cne '-V' -or
            $formal.process.yowaspCache.status -cne 'reused' -or $formal.process.yowaspCache.probe -or
            (Select-String -LiteralPath $prepare.stderr -Pattern 'Preparing to run' -Quiet)) {
            throw "Incorrect bounded proof, replay or cache binding for $($case.id). $($case.reportPath)"
        }
        if (Select-String -LiteralPath $cache.probe.stderr -Pattern 'Preparing to run' -Quiet) { $compiled++ }
    }
    if ($compiled -ne 1) { throw "The shared cold cache compiled $compiled times instead of once." }
    Write-Host 'PASS A cold parallel batch compiles once and proves both widths with eight reproduced cover traces'

    $narrowPath = Join-Path $proofInput 'formal-narrow.json'
    $repairPath = Join-Path $proofInput 'repair-check.json'
    $repairConfig = Read-Report $config
    $repairConfig.formal = (Read-Report (Join-Path $proofInput 'formal-wide.json')).formal
    Write-Config $repairPath $repairConfig
    $otherCache = Join-Path $root 'held-cache'
    $hold = [Threading.Mutex]::new($false, (Get-RtlYowaspMutexName $otherCache))
    if (!$hold.WaitOne(0)) { $hold.Dispose(); throw 'The test cache lock was already held.' }
    try {
        $timed = Run-Check $repairPath 'lock-timeout' 2 3 @{YOWASP_CACHE_DIR=$otherCache} 'repair'
        $timedFormal = $timed.initial.formal
        if ($timed.status -cne 'error' -or $timed.attempts.Count -ne 0 -or $timedFormal.reason -cne 'formal_preparation_timeout' -or
            $timedFormal.prepare.yowaspCache.status -cne 'lock_timeout' -or $timedFormal.prepare.started -ne $false -or
            $timedFormal.prepare.yowaspCache.probe) {
            throw "A blocked YoWASP cache should time out without classifying an RTL fault. $($timed.runDirectory)"
        }

        $other = Run-Check $narrowPath 'independent-cache' 0 150 $environment
        if ($other.initial.formal.status -cne 'passed' -or $other.initial.formal.prepare.yowaspCache.directory -cne $cacheRoot) {
            throw 'Holding the lock of one directory should leave another cache usable.'
        }
        Write-Host 'PASS A held cache uses the command deadline without starting Codex and leaves another cache usable'

        $cancelFile = Join-Path $root 'cancel-cache-wait'
        $cancelOutput = Join-Path $root 'cancel'
        $signalJob = Start-Job -ArgumentList $cancelOutput,$cancelFile -ScriptBlock {
            param($Directory,$Signal)
            $until = [DateTime]::UtcNow.AddSeconds(35)
            do {
                if ([IO.Directory]::Exists($Directory) -and
                    @([IO.Directory]::EnumerateFiles($Directory,'prepare.ys',[IO.SearchOption]::AllDirectories)).Count) {
                    [IO.File]::WriteAllText($Signal,'cancel')
                    return
                }
                Start-Sleep -Milliseconds 80
            } while ([DateTime]::UtcNow -lt $until)
            throw 'The checker never reached YoWASP preparation.'
        }
        try {
            $cancelled = Run-Check $narrowPath 'cancel' 2 60 @{YOWASP_CACHE_DIR=$otherCache;RTL_CHECK_CANCEL_FILE=$cancelFile}
            $null = Receive-Job -Job $signalJob -Wait -ErrorAction Stop
        } finally {
            Remove-Job -Job $signalJob -Force
        }
        if ($cancelled.stopReason -cne 'cancelled' -or $cancelled.attempts.Count -ne 0 -or (Test-Path -LiteralPath $otherCache)) {
            throw "The cancelled cache wait started a tool or a repair. $($cancelled.runDirectory)"
        }
        Write-Host 'PASS Cancels a waiting checker before YoWASP starts'
    } finally {
        $hold.ReleaseMutex()
        $hold.Dispose()
    }

    $rtl = Join-Path $proofInput 'axis_frame_length.sv'
    $source = [IO.File]::ReadAllText($rtl)
    $bad = $source.Replace("total > SUM_BITS'(MAX_LENGTH)", "total >= SUM_BITS'(MAX_LENGTH)")
    if ($bad -ceq $source) { throw 'Missing exact-limit mutation anchor.' }
    [IO.File]::WriteAllText($rtl,$bad)
    $refuted = Run-Check $narrowPath 'formal-counterexample' 1 150 $environment
    $formal = $refuted.initial.formal
    $trace = $formal.replay.traces | Where-Object id -CEQ 'correct_overflow'
    $last = (Read-Report $trace.observationsPath)[-1]
    if ($formal.reason -cne 'assertion_failed' -or $formal.firstError.inputFile -cne 'axis_frame_length_formal.sv' -or
        $trace.status -cne 'reproduced' -or $trace.step -ne $last.step -or
        $last.pins.m_length -cne '11' -or $last.pins.m_overflow -cne '1' -or $last.target.condition -cne '0' -or
        -not [IO.File]::Exists($trace.vcdPath)) {
        throw "The native counterexample did not reproduce overflow at the exact 2-bit limit. $($refuted.runDirectory)"
    }
    Write-Host 'PASS Icarus reproduces the formal overflow counterexample at a measured count of three'
}

Write-Host "Evidence $root"
