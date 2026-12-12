#requires -Version 7.2
param([string]$PdsShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
if (-not $PdsShell) {
    $PdsShell = (Get-Command pds_shell -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $PdsShell -or -not $ModelSimBin) { Write-Host 'SKIP Multi-case Pango replay requires PDS and ModelSim.'; exit 0 }
. (Join-Path $kit 'lib/Check.ps1')
. (Join-Path $kit 'lib/Repair.ps1')

function Invoke-PhasePair([string]$Name, [int]$Expected) {
    $json = & pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') check -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 115 -Json
    $code = $LASTEXITCODE
    $run = ($json -join "`n") | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) { throw "$Name returned $code. $($run.error) $($run.initial.diagnostic) $($run.runDirectory)" }
    $layout = $run.initial.netlist
    $replays = $layout.cornerRuns
    if (($replays.case -join ',') -cne 'nominal,nominal,late,late' -or
        ($replays.requestedCorner -join ',') -cne 'slow,fast,slow,fast' -or
        ($layout.sdfExecution.runs.name -join ',') -cne 'nominal/slow,nominal/fast,late/slow,late/fast' -or
        $layout.sdfExecution.effectiveParallelism -ne 2 -or $run.initial.regressionsPassed -ne 2 -or
        @($replays.process.stdout | Sort-Object -Unique).Count -ne 1 -or
        @($replays.waveform.path | Sort-Object -Unique).Count -ne 4 -or
        $replays[0].exportedPath -cne $replays[2].exportedPath -or $replays[1].exportedPath -cne $replays[3].exportedPath -or
        $replays[0].sdf.sha256 -cne $replays[2].sdf.sha256 -or $replays[1].sdf.sha256 -cne $replays[3].sdf.sha256 -or
        ($replays.simulationParameters.parameters.RESET_DRIVE_PS -join ',') -cne '63280,63280,63289,63289') {
        throw "The two phases did not use the same physical layout and their own simulation inputs. $($run.runDirectory)"
    }
    return $run
}

function Get-PhaseRepairInputs($Run) {
    $definition = Read-RtlProject $config
    $check = $Run.initial
    $prompt = New-RtlRepairPrompt $definition $definition.RepairFiles $project $check.diagnostic $check.firstError $null $null $check
    return ($prompt -split '\r?\nProject inputs and diagnostic data:\r?\n', 2)[1] | ConvertFrom-Json -AsHashtable
}

$priorPath = $env:PATH
$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('pango-sdf-cases-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName
try {
    $env:PATH = ((Split-Path -Parent $PdsShell), $ModelSimBin, $priorPath) -join [IO.Path]::PathSeparator
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/pango-ddr-capture') -Destination $project -Recurse
    $config = Join-Path $project 'runtime-phase-pair.json'
    $control = Invoke-PhasePair 'control' 0
    if (($control.initial.netlist.cornerRuns.status -join ',') -cne 'passed,passed,passed,passed' -or $control.validation.status -cne 'passed') {
        throw 'Both phases and both corners must pass before independent acceptance.'
    }
    Write-Host 'PASS Runs both public phases at both corners of one routed build before independent acceptance'

    $rtl = Join-Path $project 'ddr_capture_runtime.v'
    $initial = [IO.File]::ReadAllText($rtl)
    $mutant = $initial.Replace(".DELAY_STEP(7'd5)", ".DELAY_STEP(7'd6)")
    if ($initial -ceq $mutant) { throw 'The tap mutation did not apply.' }
    [IO.File]::WriteAllText($rtl, $mutant)
    $fault = Invoke-PhasePair 'fault' 1
    $gate = $fault.initial.netlist
    $edge = $gate.waveform.setupEdges
    if (($gate.cornerRuns.status -join ',') -cne 'passed,passed,failed,passed' -or $gate.case -cne 'late' -or
        $gate.sdf.corner -cne 'slow' -or $gate.reason -cne 'netlist_sdf_timing_violation' -or $fault.validation -or
        $edge.status -cne 'matched' -or $edge.intervalFs -ne 284000 -or $edge.limitFs -ne 285000) {
        throw "The late phase did not reject the marginal tap. $($fault.runDirectory)"
    }
    $payload = Get-PhaseRepairInputs $fault
    if ($payload.netlistContext.case -cne 'late' -or $payload.elaborationParameters.RESET_DRIVE_PS -ne 63289 -or
        $payload.waveformContext.setupEdges.data.tick -ne 65069000 -or $payload.netlistContext.sdf.sha256 -cne $gate.sdf.sha256) {
        throw 'Codex received a different public phase than the one that failed the routed check.'
    }
    Write-Host 'PASS Rejects one named phase with the other passing and gives Codex the real failed phase'

    $settings = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json -AsHashtable
    $settings.synthesis.timing.inputSetupHold[0].maxSetupNs = -5
    $settings.synthesis.netlistSimulation.replayOnTimingFailure = $true
    $config = Join-Path $project 'runtime-phase-diagnostic.json'
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 16))
    $diagnostic = Invoke-PhasePair 'diagnostic' 1
    $context = Get-PhaseRepairInputs $diagnostic
    if ($diagnostic.initial.stage -cne 'timing' -or $diagnostic.validation -or -not $context.netlistContext.diagnosticOnly -or
        $context.netlistContext.case -cne 'late' -or $context.elaborationParameters.RESET_DRIVE_PS -ne 63289 -or
        $context.waveformContext.setupEdges.intervalFs -ne 284000) {
        throw "Static timing must remain the acceptance failure while Codex receives the late-phase evidence. $($diagnostic.runDirectory)"
    }
    Write-Host 'PASS Retains the static timing failure and the real named phase in a diagnostic-only replay'

    if ($EvidenceDir) {
        $proof = [ordered]@{control=(Join-Path $control.runDirectory 'summary.json');fault=(Join-Path $fault.runDirectory 'summary.json');
            cornerRuns=@($gate.cornerRuns | Select-Object case,requestedCorner,status,exportedPath,exportedSdfPath,netlistSha256,testInputSha256,simulationParameters);
            timing=$edge; view=$gate.waveform.gtkwPath; command=$gate.waveform.openCommand; promptPhase=$payload.elaborationParameters.RESET_DRIVE_PS;
            diagnostic=(Join-Path $diagnostic.runDirectory 'summary.json')}
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $proof -Depth 9))
        Write-Host "Evidence in $root"
    }
} finally {
    $env:PATH = $priorPath
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Apango-sdf-cases-[a-f0-9]{8}\z') { Remove-Item -LiteralPath $target -Recurse -Force }
    }
}
