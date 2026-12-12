#requires -Version 7.2
param([string]$Yosys, [string]$ModelSimBin, [string]$EvidenceDir)
$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) {
    try { $Yosys = Find-RtlYosys '' } catch { Write-Host 'SKIP Native replay output guards require Yosys'; return }
}
$parent = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-guard-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
$source = Join-Path $root 'stream.sv'

function Read-Data($Path) {
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable
}

function Invoke-Case([string]$Label, $Config, [int]$Expected=0) {
    $path = Join-Path $root "$Label.json"
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $Config -Depth 18))
    $raw = & ([Environment]::ProcessPath) -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $path -OutDir (Join-Path $root $Label) -TimeoutSeconds 45 -Json
    $code = $LASTEXITCODE
    $report = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) {
        throw "$Label expected exit $Expected, received $code. $($report.error) $($report.runDirectory)"
    }
    $report
}

try {
    [IO.File]::WriteAllText($source, @'
module stream(input wire [2:0] mode, input wire request, ready, input wire [7:0] d,
    output wire [7:0] payload, output wire last, valid);
`ifdef FORMAL
    assign valid=request;
    assign payload=request ? d : 8'hA5;
    assign last=1'b1;
`else
    assign valid=mode==2 ? 1'b0 : mode==3 ? 1'bx : mode==4 ? 1'bz : request;
    assign payload=!request ? 8'b0010zx01 : mode==5 ? 8'b0101001x : mode>=2 ? 8'h00 : (mode==1 && !ready) ? (d ^ 8'h01) : d;
    assign last=request;
`endif
endmodule

`ifdef FORMAL
module stream_properties(input wire [2:0] mode, input wire request, ready, input wire [7:0] d,
    output wire [7:0] payload, output wire last, valid);
    stream dut(.*);
    always @* begin
        if (valid) connected: assert (payload==d);
        idle: cover (mode==0 && !request && ready && d==8'h53);
        active: cover (mode==0 && request && ready && d==8'h53);
        stalled: cover (mode==1 && request && !ready && d==8'h53);
        missing_valid: cover (mode==2 && request && ready && d==8'h53);
        valid_x: cover (mode==3 && request && ready && d==8'h53);
        valid_z: cover (mode==4 && request && ready && d==8'h53);
        payload_x: cover (mode==5 && request && ready && d==8'h53);
        exact_idle: cover (mode==0 && !request && ready && d==8'h53 && payload==8'hA5);
    end
endmodule
`endif
'@)
    $config = @{top='stream'; sources=@('stream.sv'); formal=@{
        top='stream_properties'; depth=1; executable=$Yosys; replay=@{dut='stream';reuseStimuli=$true};
        requiredCovers=@('idle','active','stalled','missing_valid','valid_x','valid_z','payload_x','exact_idle')
    }}
    $digest = (Get-FileHash -LiteralPath $source).Hash
    $previous = (Invoke-Case 'unqualified' $config).initial.formal
    $priorIdle = $previous.replay.traces.Where({$_.id -ceq 'idle'})[0]
    if ($priorIdle.status -cne 'diverged' -or $priorIdle.knownDifferenceBits -lt 1) {
        throw 'The baseline should compare the unqualified idle output.'
    }

    $config.formal.replay.outputGuards = [ordered]@{payload='valid';last='valid'}
    foreach ($engine in @('icarus') + @(if ($ModelSimBin) { 'modelsim' })) {
        if ($engine -ceq 'modelsim') { $config.simulator=@{engine=$engine;binDirectory=$ModelSimBin} }
        $proof = (Invoke-Case $engine $config).initial.formal
        $replay = $proof.replay
        $traces = @{}
        foreach ($trace in $replay.traces) { $traces.Add($trace.id,$trace) }
        $idle = $traces.idle
        $row = @(Read-Data $idle.observationsPath)[0]
        if ($proof.status -cne 'passed' -or $proof.inputSha256 -cne $previous.inputSha256 -or
            $proof.elaboration.sha256 -cne $previous.elaboration.sha256 -or $proof.reachedCoverCount -ne 8 -or
            (Get-FileHash -LiteralPath $source).Hash -cne $digest -or $idle.status -cne 'reproduced' -or $idle.knownDifferenceBits -ne 0 -or
            $replay.outputGuards.payload -cne 'valid' -or $idle.outputGuardChecks.inactive -ne 2 -or
            $idle.outputGuardChecks.inactiveBits -ne 9 -or $row.guardStates.valid.status -cne 'inactive' -or
            $row.guardStates.valid.solver -cne '0' -or $row.guardStates.valid.actual -cne '0' -or
            $row.pins.payload -cne '0010zx01' -or $row.pins.last -cne '0' -or $idle.vcdValueChecks -ne 9 -or
            !(Test-Path -LiteralPath $idle.gtkwPath) -or !(Select-String -LiteralPath $idle.vcdPath -Pattern 'b0*10zx01 ' -Quiet)) {
            throw "$engine lost idle evidence or scope. $($replay.diagnostic)"
        }
        Write-Host "PASS $engine excludes two inactive payloads from mismatch classification while retaining the original four-state samples"

        $active = $traces.active
        $stalled = $traces.stalled
        $missing = $traces.missing_valid
        $missRow = @(Read-Data $missing.observationsPath)[0]
        if ($active.status -cne 'reproduced' -or $active.outputGuardChecks.active -ne 2 -or
            $stalled.status -cne 'diverged' -or $stalled.firstDifference.port -cne 'payload' -or $stalled.knownDifferenceBits -ne 1 -or
            $missing.status -cne 'diverged' -or $missing.knownDifferenceBits -ne 1 -or $missing.firstDifference.port -cne 'valid' -or
            $missing.outputGuardChecks.mismatch -ne 2 -or $missRow.guardStates.valid.status -cne 'mismatch' -or $missRow.pins.payload -cne '00000000') {
            throw "$engine failed to distinguish a valid payload error under backpressure from a guard mismatch."
        }
        Write-Host "PASS $engine compares stalled valid data and attributes a missing valid bit to the guard"

        foreach ($symbol in 'x','z') {
            $trace = $traces["valid_$symbol"]
            $flags = @(Read-Data $trace.observationsPath)[0].guardStates.valid
            if ($trace.status -cne 'inconclusive' -or $trace.reason -cne 'unknown_output_guard' -or
                $trace.firstUnknownGuard.guard -cne 'valid' -or $trace.firstUnknownGuard.actual -cne $symbol -or
                $trace.knownDifferenceBits -ne 0 -or $trace.outputGuardChecks.unknown -ne 2 -or
                $flags.status -cne 'unknown' -or $flags.solver -cne '1' -or $flags.actual -cne $symbol) {
                throw "$engine did not preserve a guard of $symbol as inconclusive."
            }
        }
        $unknownPayload = $traces.payload_x
        $activeRow = @(Read-Data $unknownPayload.observationsPath)[0]
        if ($unknownPayload.status -cne 'inconclusive' -or $unknownPayload.reason -cne 'unknown_guarded_payload' -or
            $unknownPayload.outputGuardChecks.activeUnknownBits -ne 1 -or $activeRow.guardStates.valid.status -cne 'active' -or
            $unknownPayload.firstUnknownGuardedPayload.port -cne 'payload' -or $activeRow.pins.payload -cne '0101001x') {
            throw "$engine did not preserve an unconfirmed valid payload."
        }
        $exact = $traces.exact_idle
        if ($exact.status -cne 'diverged' -or $exact.endpoint.event -cne 'miss' -or $exact.knownDifferenceBits -ne 0 -or
            $exact.executionId -cne $idle.executionId -or $exact.vcdPath -cne $idle.vcdPath -or
            $replay.nativeRuns -ne 7 -or $replay.reusedTraces -ne 1) {
            throw "$engine waived a property comparison or conflated reused trace results."
        }
        Write-Host "PASS $engine reports unknown guards and valid payload bits while preserving property events on reused stimuli"
    }

    [void]$config.Remove('simulator')
    foreach ($invalid in @(@('valid'), @{payload='payload'}, @{payload='valid';valid='last'})) {
        $config.formal.replay.outputGuards = $invalid
        if ((Invoke-Case 'invalid-map' $config 2).error -notmatch 'outputGuards|unconditionally observed') {
            throw 'Malformed or recursive guard map was not diagnosed.'
        }
    }
    Write-Host 'PASS Rejects malformed, self-guarded and dependent guard maps at config load'

    foreach ($invalid in @(@{payload='missing'}, @{payload='d'}, @{last='payload'}, @{d='valid'})) {
        $config.formal.replay.outputGuards = $invalid
        $proof = (Invoke-Case 'invalid-interface' $config).initial.formal
        if ($proof.status -cne 'passed' -or $proof.replay.status -cne 'error' -or
            $proof.replay.reason -cne 'invalid_output_guard' -or $proof.replay.nativeRuns -ne 0) {
            throw 'Invalid interface configuration did not stop replay with a specific diagnostic.'
        }
    }
    Write-Host 'PASS Resolves guard ports against the formal top and reports invalid directions and widths'

    [IO.File]::WriteAllText((Join-Path $root 'port-names.sv'), @'
module port_names(input wire req, output wire Keys, Count, valid, output wire [1:0] Values, Data);
    assign Keys=req, Count=req, valid=req;
`ifdef FORMAL
    assign Values=2'b11, Data=2'b11;
`else
    assign Values=2'b0x, Data=2'b0z;
`endif
endmodule
`ifdef FORMAL
module names_properties(input wire req, output wire Keys, Count, valid, output wire [1:0] Values, Data);
    port_names dut(.*);
    always @* idle: cover(!req);
endmodule
`endif
'@)
    $names = @{top='port_names';sources=@('port-names.sv');formal=@{top='names_properties';depth=1;executable=$Yosys;
        requiredCovers=@('idle');replay=@{dut='port_names'}}}
    foreach ($map in @(@{Keys='Count';Values='valid';Data='Count'},@{Values='Keys';Data='Count'})) {
        $names.formal.replay.outputGuards = $map
        $artifact = (Invoke-Case 'port-names' $names).initial.formal.replay
        $trace = $artifact.traces[0]
        $rawNames = @(Read-Data $trace.observationsPath)[0]
        if ($artifact.status -cne 'reproduced' -or $trace.outputGuardChecks.inactive -ne $map.psbase.Count -or
            $rawNames.pins.Values -cne '0x' -or $rawNames.pins.Data -cne '0z') {
            throw 'A legal HDL port name collided with dictionary metadata.'
        }
    }
    Write-Host 'PASS Handles HDL port names that match dictionary member names'
} finally {
    if ($EvidenceDir) { Write-Host "Evidence at $root" }
    elseif ((Split-Path -Parent (Resolve-Path -LiteralPath $root).Path) -ceq [IO.Path]::TrimEndingDirectorySeparator($parent)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
