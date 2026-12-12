#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')
if (!$Yosys) {
    try { $Yosys = Find-RtlYosys '' } catch { Write-Host 'SKIP Native replay masks require Yosys'; return }
}
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-mask-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$source = Join-Path $root 'mask.sv'

function Read-Data($Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable }

function Invoke-Case([string]$Name, $Config, [int]$Expected=0) {
    $path = Join-Path $root "$Name.json"
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $Config -Depth 14))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Name) -TimeoutSeconds 45 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) { throw "$Name expected exit $Expected, received $code. $($report.error) $($report.runDirectory)" }
    $report
}

try {
    $rtl = @'
module mask_probe(input wire [2:0] mode, input wire request, ready,
    output wire [63:32] data, output wire [-2:1] keep, output wire valid);
`ifdef FORMAL
    assign valid = request;
    assign keep = 4'b0011;
    assign data = 32'hABCD3412;
`else
    assign valid = mode == 6 ? 1'bz : request;
    assign keep = !request ? 4'bxzxz : mode == 3 ? 4'b0111 : mode == 5 ? 4'bxz11 : 4'b0011;
    assign data = {16'b00xz010100xz0101,
        mode == 1 ? 16'h3413 : mode == 4 ? 16'b001101000001001x : 16'h3412};
`endif
endmodule

`ifdef FORMAL
module mask_property(input wire [2:0] mode, input wire request, ready,
    output wire [63:32] data, output wire [-2:1] keep, output wire valid);
    mask_probe dut(.*);
    always @* begin
        if (valid) bytes_spec: assert(data[47:32] == 16'h3412);
        partial: cover(mode == 0 && request && !ready);
        actual_property: cover(mode == 0 && request && !ready && data[61]);
        corrupted: cover(mode == 1 && request && !ready);
        idle: cover(mode == 2 && !request && !ready);
        wrong_keep: cover(mode == 3 && request && !ready);
        unknown_byte: cover(mode == 4 && request && !ready);
        unknown_keep: cover(mode == 5 && request && !ready);
        unknown_valid: cover(mode == 6 && request && !ready);
    end
endmodule

module repair_property(input wire [2:0] mode, input wire request, ready,
    output wire [63:32] data, output wire [-2:1] keep, output wire valid);
    mask_probe dut(.*);
    always @* begin
        assume(mode == 1 && request && !ready);
        bad_byte: assert(data[39:32] == 8'h11);
    end
endmodule
`endif
'@
    [IO.File]::WriteAllText($source, $rtl)
    $digest = (Get-FileHash -LiteralPath $source).Hash
    $config = @{top='mask_probe'; sources=@('mask.sv'); formal=@{top='mask_property'; depth=1; executable=$Yosys;
        requiredCovers=@('partial','actual_property','corrupted','idle','wrong_keep','unknown_byte','unknown_keep','unknown_valid');
        replay=@{dut='mask_probe';reuseStimuli=$true;outputGuards=@{data='valid';keep='valid'}}}}
    $baseline = (Invoke-Case 'whole' $config).initial.formal
    if (($baseline.replay.traces | Where-Object id -CEQ 'partial').status -cne 'diverged') {
        throw 'The whole-port control did not reproduce the partial byte false positive.'
    }
    $config.formal.replay.outputMasks = @{data=@{mask='keep';bitsPerLane=8}}
    foreach ($engine in @('icarus') + @(if ($ModelSimBin) { 'modelsim' })) {
        if ($engine -ceq 'modelsim') { $config.simulator=@{engine=$engine;binDirectory=$ModelSimBin} }
        $report = Invoke-Case $engine $config
        $proof = $report.initial.formal
        $artifacts = $proof.replay
        $traces = @{}
        foreach ($trace in $artifacts.traces) { $traces.Add($trace.id,$trace) }
        $partial = $traces.partial
        $row = @(Read-Data $partial.observationsPath)[0]
        $mask = $row.maskStates.data
        $counts = $partial.outputMaskChecks
        if ($proof.status -cne 'passed' -or $proof.inputSha256 -cne $baseline.inputSha256 -or
            $proof.elaboration.sha256 -cne $baseline.elaboration.sha256 -or $proof.reachedCoverCount -ne 8 -or
            (Get-FileHash -LiteralPath $source).Hash -cne $digest -or $artifacts.outputMasks.data.bitsPerLane -ne 8 -or
            $partial.status -cne 'reproduced' -or $partial.knownDifferenceBits -ne 0 -or $partial.unknownBits -ne 0 -or
            $row.pins.data -cne '00xz010100xz01010011010000010010' -or $row.pins.valid -cne '1' -or $row.pins.ready -cne '0' -or
            $mask.mask -cne 'keep' -or $mask.solver -cne '0011' -or $mask.actual -cne '0011' -or $mask.comparedLanes -cne '0011' -or
            $counts.activeLanes -ne 2 -or $counts.inactiveLanes -ne 2 -or $counts.inactiveBits -ne 16 -or
            !(Test-Path -LiteralPath $partial.gtkwPath -PathType Leaf) -or
            !(Select-String -LiteralPath $partial.vcdPath -Pattern 'b0*xz010100xz01010011010000010010 ' -Quiet)) {
            throw "$engine did not preserve inactive-byte waveforms with an unchanged proof. $($report.runDirectory)"
        }
        Write-Host "PASS $engine compares only the selected stalled lanes on the same proof while preserving X/Z in VCD and samples"

        $corrupt = $traces.corrupted
        $mismatch = $traces.wrong_keep
        if ($corrupt.status -cne 'diverged' -or $corrupt.knownDifferenceBits -ne 1 -or $corrupt.firstDifference.port -cne 'data' -or
            $corrupt.firstDifference.offsetFromMsb -ne 31 -or $corrupt.firstDifference.declaredBit -ne 32 -or
            $corrupt.firstDifference.lane -ne 0 -or $corrupt.firstDifference.maskBit -ne 1 -or
            $mismatch.status -cne 'diverged' -or $mismatch.knownDifferenceBits -ne 1 -or $mismatch.firstDifference.port -cne 'keep' -or
            $mismatch.outputMaskChecks.mismatchLanes -ne 1) { throw "$engine failed to distinguish payload corruption and a changed mask." }
        Write-Host "PASS $engine catches a stalled active-byte error with its declared indices and independently catches a mask mismatch"

        $unknown = $traces.unknown_keep
        $unknownData = $traces.unknown_byte
        $maskRow = @(Read-Data $unknown.observationsPath)[0].maskStates.data
        $idle = $traces.idle
        $idleRow = @(Read-Data $idle.observationsPath)[0]
        if ($unknown.status -cne 'inconclusive' -or $unknown.reason -cne 'unknown_output_mask' -or
            $unknown.firstUnknownMask.lane -ne 3 -or $unknown.firstUnknownMask.maskBit -ne -2 -or $unknown.firstUnknownMask.actual -cne 'x' -or
            $unknown.firstUnknownMask.solver -cne '0' -or $unknown.outputMaskChecks.unknownLanes -ne 2 -or
            $maskRow.actual -cne 'xz11' -or $maskRow.comparedLanes -cne '0011' -or
            $unknownData.status -cne 'inconclusive' -or $unknownData.reason -cne 'unknown_masked_payload' -or
            $unknownData.firstUnknownMaskedPayload.declaredBit -ne 32 -or $unknownData.outputMaskChecks.activeUnknownBits -ne 1 -or
            $idle.status -cne 'reproduced' -or $idleRow.pins.keep -cne 'xzxz' -or $idle.outputMaskChecks.activeLanes -ne 0 -or
            $idle.outputMaskChecks.unknownLanes -ne 0 -or $traces.unknown_valid.reason -cne 'unknown_output_guard') {
            throw "$engine mishandled the distinct validity, mask and active payload unknowns. $($report.runDirectory)"
        }
        Write-Host "PASS $engine preserves four-state validity, mask and active payload semantics at the same sample"

        $event = $traces.actual_property
        if ($event.status -cne 'inconclusive' -or $event.endpoint.event -cne 'unknown' -or $event.knownDifferenceBits -ne 0 -or
            $event.executionId -cne $partial.executionId -or $event.vcdPath -cne $partial.vcdPath -or $artifacts.reusedTraces -ne 1) {
            throw "$engine applied mask semantics to a raw property event or reused a different experiment."
        }
        Write-Host "PASS $engine preserves raw property observation even for a shared masked replay"
    }

    [void]$config.Remove('simulator')
    $proofSettings = $config.formal
    $proofSettings.top = 'repair_property'
    [void]$proofSettings.Remove('requiredCovers')
    $failure = Invoke-Case 'feedback' $config 1
    $project = Read-RtlProject (Join-Path $root 'feedback.json')
    $prompt = New-RtlRepairPrompt $project @('mask.sv') $root '' $failure.initial.firstError $null $null $failure.initial
    $context = (($prompt -split '\r?\n')[-1] | ConvertFrom-Json -AsHashtable).formalContext
    $point = $context.nativeReplay.trace.firstDifference
    if ($context.nativeReplay.outputMasks.data.mask -cne 'keep' -or $context.nativeReplay.trace.outputMaskChecks.inactiveBits -ne 16 -or
        $context.nativeReplay.trace.observations[0].maskStates.data.comparedLanes -cne '0011' -or
        $point.declaredBit -ne 32 -or $point.maskBit -ne 1 -or $context.nativeReplay.trace.observations[0].timePs -ne 5000) {
        throw 'Repair feedback lost the same-sample byte mask, the raw output or the declared bit.'
    }
    $wide = @{firstDifference=@{step=1; port='data'; offsetFromMsb=255; solver='0'*256; actual=('0'*255+'1');
        mask='keep'; maskBit=-3; lane=0; declaredBit=32}}
    $compact = Get-RtlFeedbackDifference $wide 'firstDifference' @(@{name='data'; msbIndex=287; lsbIndex=32})
    if ($compact.actual.Length -ne 32 -or $compact.actual[-1] -cne '1' -or $compact.declaredBit -ne 32 -or
        $compact.maskBit -ne -3 -or $compact.lane -ne 0 -or $compact.mask -cne 'keep') {
        throw 'Wide feedback discarded lane metadata while trimming the sampled value.'
    }
    Write-Host 'PASS Repair feedback retains the sampled byte mask, time and original indices'

    $reverse = $rtl.Replace('[63:32]','[-9:22]').Replace('[-2:1]','[9:6]').Replace('[39:32]','[15:22]').Replace('[61]','[-7]')
    [IO.File]::WriteAllText($source, $reverse)
    $reversed = (Invoke-Case 'reversed' $config 1).initial.formal.replay.traces[0].firstDifference
    if ($reversed.declaredBit -ne 22 -or $reversed.maskBit -ne 6 -or $reversed.offsetFromMsb -ne 31) {
        throw 'Packed direction or declared offset changed the correspondence of the least-significant lane.'
    }
    [IO.File]::WriteAllText($source, $rtl)
    Write-Host 'PASS Uses packed significance for ascending data and descending offset masks'

    foreach ($mask in @(@{mask='keep';bitsPerLane='8'}, @{mask='data';bitsPerLane=8}, @{mask='keep';bitsPerLane=0}, @{mask='keep';bitsPerLane=8;extra=1})) {
        $proofSettings.replay.outputMasks.data = $mask
        if ((Invoke-Case 'bad-grammar' $config 2).error -cnotmatch 'outputMasks|mask') { throw 'Invalid mask grammar was accepted.' }
    }
    $proofSettings.replay.outputMasks.data = @{mask='keep';bitsPerLane=8}
    $proofSettings.replay.outputGuards.Remove('keep')
    if ((Invoke-Case 'different-qualifiers' $config 2).error -cnotmatch 'outputMasks|guard') { throw 'Inconsistent scalar guards were accepted.' }
    $proofSettings.replay.outputGuards.keep = 'valid'
    Write-Host 'PASS Rejects malformed, recursive and inconsistently qualified masks'

    $proofSettings.replay.outputMasks.data.bitsPerLane = 4
    $invalid = (Invoke-Case 'width' $config 1).initial.formal
    if ($invalid.reason -cne 'assertion_failed' -or $invalid.replay.reason -cne 'invalid_output_mask' -or
        $invalid.replay.status -cne 'error' -or $invalid.replay.nativeRuns -ne 0) { throw 'Elaborated mask width error changed the formal decision or ran native replay.' }
    Write-Host 'PASS Validates the full width against elaborated ports before starting replay'
} finally {
    if ($EvidenceDir) { Write-Host "Evidence at $root" }
    elseif ((Split-Path -Parent (Resolve-Path -LiteralPath $root).Path) -ceq [IO.Path]::TrimEndingDirectorySeparator($parent)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
