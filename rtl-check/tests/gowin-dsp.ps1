#requires -Version 7.2
param([string]$GowinShell, [string]$ModelSimBin, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (-not $GowinShell) {
    $GowinShell = (Get-Command gw_sh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source
}
if (-not $ModelSimBin) {
    $vsim = Get-Command vsim -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsim) { $ModelSimBin = Split-Path -Parent $vsim.Source }
}
if (-not $GowinShell -or -not $ModelSimBin) { Write-Host 'SKIP Gowin DSP requires gw_sh and ModelSim.'; exit 0 }

function Invoke-Case([string]$Name, [int]$Expected, [string]$Mode = 'check') {
    [IO.File]::WriteAllText($config, (ConvertTo-Json -InputObject $settings -Depth 12))
    $raw = pwsh -NoProfile -File (Join-Path $kit 'rtl-check.ps1') $Mode -Config $config -OutDir (Join-Path $root $Name) -TimeoutSeconds 85 -Json
    $code = $LASTEXITCODE
    $result = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $Expected) { throw "$Name returned $code. $($result.error) $($result.initial.diagnostic) $($result.runDirectory)" }
    return $result
}

$base = if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetTempPath() }
$root = [IO.Directory]::CreateDirectory((Join-Path $base ('gowin-dsp-' + [guid]::NewGuid().ToString('N').Substring(0, 8)))).FullName
try {
    $project = Join-Path $root 'project'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/gowin-signed-mac') -Destination $project -Recurse
    $config = Join-Path $project 'rtlcheck.json'
    $rtl = Join-Path $project 'signed_mac.sv'
    $settings = [IO.File]::ReadAllText($config) | ConvertFrom-Json -AsHashtable
    $settings.synthesis.executable = $GowinShell
    $settings.simulator.binDirectory = $ModelSimBin
    $limits = $settings.synthesis.dspBlocks
    $healthy = Invoke-Case 'inferred-mac' 0
    $fit = $healthy.initial.fit
    $dsp = $fit.dspBlocks
    $uses = $dsp.counts
    $instance = $dsp.placements[0]
    $runs = $healthy.initial.netlist.selectionRuns
    if ($fit.status -cne 'passed' -or $uses.DSP.used -ne 1 -or $uses.DSP.available -ne 10 -or
        $uses.MULTADDALU18X18.used -ne 1 -or $dsp.placements.Count -ne 1 -or
        $dsp.logic.used -ne 1 -or $instance.primitive -cne 'MULTADDALU18X18' -or
        ($runs.status -join ',') -cne 'passed,passed,passed' -or $healthy.validation.status -cne 'passed' -or
        -not (Select-String -LiteralPath $healthy.validation.cases[0].check.simulate.stdout -Pattern 'MAC_PROFILE checks=326 positive_wraps=[1-9]\d* negative_wraps=[1-9]\d*' -Quiet)) {
        throw 'Expected one placed fused MAC and successful native timed replays and an independent signed wrap sweep.'
    }
    Write-Host 'PASS Fits the signed MAC in one DSP and validates its original timed and independent accumulation behavior'

    $reportLines = [IO.File]::ReadAllLines($fit.reportPath)
    $placedLines = [IO.File]::ReadAllLines($fit.placementPath)
    $voLines = [IO.File]::ReadAllLines($dsp.netlistPath)
    if ($dsp.reportSha256 -cne (Get-FileHash -LiteralPath $fit.reportPath).Hash -or
        $dsp.placementSha256 -cne (Get-FileHash -LiteralPath $fit.placementPath).Hash -or
        $dsp.netlistSha256 -cne (Get-FileHash -LiteralPath $dsp.netlistPath).Hash -or
        $runs[-1].exportedSha256 -cne $dsp.netlistSha256 -or
        $reportLines[$uses.DSP.line - 1].Trim() -cne $uses.DSP.text -or
        $reportLines[$uses.MULTADDALU18X18.line - 1].Trim() -cne $uses.MULTADDALU18X18.text -or
        $placedLines[$instance.line - 1].Trim() -cne $instance.text -or
        $voLines[$instance.netlistLine - 1] -notmatch "^MULTADDALU18X18\s+$([regex]::Escape($instance.instance))\s*\(") {
        throw 'Physical count, instance, placement or waveform was detached from its original artifact.'
    }
    Write-Host 'PASS Binds the physical count and fused primitive to the same post-route report, placed site and simulation netlist'

    $saved = [IO.File]::ReadAllText($rtl)
    $manifest = [IO.File]::ReadAllText((Join-Path $kit 'examples/evaluation/gowin-dsp.json')) | ConvertFrom-Json -AsHashtable
    $edit = $manifest.cases[0].mutations[0]
    [IO.File]::WriteAllText($rtl, $saved.Replace($edit.before, $edit.after))
    $fault = Invoke-Case 'fabric' 1
    if ($fault.initial.fit.reason -cne 'dsp_block_limit' -or $fault.initial.stage -cne 'fit' -or
        $fault.initial.simulate.exitCode -ne 0 -or $fault.initial.fit.dspBlocks.counts.DSP.used -ne 0 -or
        $fault.initial.fit.dspBlocks.counts.DSP.source -cne 'post_place' -or
        $fault.initial.fit.dspBlocks.counts.MULTADDALU18X18.used -ne 0 -or
        $fault.initial.fit.dspBlocks.logic.used -ne 515 -or $fault.initial.netlist -or $fault.validation) {
        throw 'A measured fabric implementation should fail only the configured DSP gate.'
    }
    Write-Host 'PASS Rejects the functionally equivalent zero-DSP fabric implementation at fit'

    $timed = $settings.synthesis.netlistSimulation
    $settings.synthesis.Remove('netlistSimulation')
    $settings.synthesis.dspBlocks = @{DSP=@{max=0}}
    $zero = Invoke-Case 'fabric-functional' 0
    if ($zero.initial.fit.dspBlocks.counts.DSP.used -ne 0 -or $zero.validation.status -cne 'passed' -or
        -not (Select-String -LiteralPath $zero.validation.cases[0].check.simulate.stdout -Pattern 'MAC_PROFILE checks=326 positive_wraps=[1-9]\d* negative_wraps=[1-9]\d*' -Quiet)) {
        throw 'The diagnostic copy should conserve signed accumulation while measuring zero DSPs.'
    }
    Write-Host 'PASS Confirms the fabric version on the same independent signed sweep and zero-DSP policy'

    [IO.File]::WriteAllText($rtl, $saved)
    $settings.synthesis.dspBlocks = @{DSP=@{min=11}}
    $over = Invoke-Case 'capacity' 2 'repair'
    if ($over.initial.fit.reason -cne 'dsp_block_capacity' -or $over.attempts.Count -ne 0) {
        throw 'The measured 10-block capacity should reject an impossible constraint before calling Codex.'
    }
    Write-Host 'PASS Rejects a minimum above the native ten-unit device capacity before repair'

    $brokenReport = Join-Path $root 'omitted-dsp.rpt.txt'
    $withoutDsp = $reportLines | Where-Object { $_ -cnotmatch '^\s*(?:DSP|--MULTADDALU18X18)\s*\|' }
    [IO.File]::WriteAllLines($brokenReport, [string[]]$withoutDsp)
    $broken = @{status='passed';reportPath=$brokenReport;placementPath=$fit.placementPath;process=$fit.process}
    Add-RtlGowinDspEvidence $broken $limits $settings.synthesis.device $dsp.netlistPath 'signed_mac'
    if ($broken.reason -cne 'unrecognized_dsp_blocks' -or $broken.status -cne 'error') {
        throw 'A missing DSP section cannot be counted as zero if the same route has a placed DSP.'
    }
    Write-Host 'PASS Rejects sparse summary evidence when an original routed DSP is present'

    $settings.top = 'signed_mac'
    $settings.testbenches = @()
    $settings.simulator = @{engine='icarus'}
    foreach ($field in 'waveform','passMarker','validation') { $settings.Remove($field) }
    $settings.synthesis.dspBlocks = @{DSP=@{min=0.5;max=0.5};MULT9X9=@{min=2;max=2}}
    [IO.File]::WriteAllText($rtl, @'
module signed_mac(input wire signed [7:0] a,b,c, output wire signed [15:0] x,y);
    assign x = a * b;
    assign y = a * c;
endmodule
'@)
    $packed = Invoke-Case 'packed-fraction' 0
    $resources = $packed.initial.fit.dspBlocks
    if ($resources.counts.DSP.used -ne 0.5 -or $resources.counts.MULT9X9.used -ne 2 -or $resources.placements.Count -ne 2 -or
        $resources.placements[0].site -cne $resources.placements[1].site -or $resources.placements[0].location -ceq $resources.placements[1].location) {
        throw 'Two independent logical multipliers should share only half a native DSP resource.'
    }
    Write-Host 'PASS Accepts an exact fractional DSP bound with two distinct packed multiplier instances'

    $settings.synthesis.dspBlocks = @{DSP=@{min=2;max=2};MULT36X36=@{min=1;max=1}}
    [IO.File]::WriteAllText($rtl, @'
module signed_mac(input wire signed [18:0] a,b, output wire [18:0] x);
    wire signed [37:0] product = a * b;
    assign x = product[37:19] ^ product[18:0];
endmodule
'@)
    $wide = Invoke-Case 'wide-multiplier' 0
    if ($wide.initial.fit.dspBlocks.counts.DSP.used -ne 2 -or $wide.initial.fit.dspBlocks.counts.MULT36X36.used -ne 1 -or
        $wide.initial.fit.dspBlocks.placements.Count -ne 1) { throw 'The wide multiplier should occupy two physical DSP units.' }
    Write-Host 'PASS Preserves two physical units for a single wide multiplier instance'

    $settings.synthesis.dspBlocks = @{DSP=@{min=0.25;max=0.25};MULT9X9=@{min=1;max=1}}
    $settings.synthesis.ramBlocks = @{BSRAM=@{min=1;max=1}}
    [IO.File]::WriteAllText($rtl, @'
module signed_mac(input clk, input we,
    input [7:0] adr, input signed [7:0] x, y, output reg signed [15:0] z);
    reg signed [7:0] mem [0:255];
    reg signed [7:0] mem_read;
    always @(posedge clk) begin
        if (we) mem[adr] <= x;
        mem_read <= mem[adr];
        z <= mem_read * y;
    end
endmodule
'@)
    $mixed = Invoke-Case 'mixed-placements' 0
    if ($mixed.initial.fit.ramBlocks.counts.BSRAM.used -ne 1 -or
        $mixed.initial.fit.dspBlocks.counts.DSP.used -ne 0.25 -or
        $mixed.initial.fit.dspBlocks.placementSha256 -cne $mixed.initial.fit.ramBlocks.placementSha256) {
        throw 'A common placement file must support both gated resource types.'
    }
    Write-Host 'PASS Verifies BSRAM and a quarter DSP from the same mixed placement report'

    foreach ($bad in @(@{DSP=@{min=-1}}, @{DSP=@{min=0.5;max=0.25}}, @{MULT9X9=@{min=0.5}}, @{ALU=@{min=1}})) {
        $message = try { $null = Read-RtlGowinDspLimits $bad } catch { $_.Exception.Message }
        if ($message -notmatch 'dspBlocks') { throw 'An invalid DSP range or unsupported primitive was accepted.' }
    }
    $settings.synthesis.Remove('ramBlocks')
    $settings.synthesis.implementation = $false
    $conflict = Invoke-Case 'synthesis-only' 2
    if ($conflict.initial -or $conflict.error -notmatch 'DSP block limits require place and route') {
        throw 'An explicit synthesis-only flow cannot enforce routed DSP counts.'
    }
    Write-Host 'PASS Validates native DSP ranges and rejects synthesis-only with placed resource requirements'

    if ($EvidenceDir) {
        $receipt = [ordered]@{healthy=(Join-Path $healthy.runDirectory 'summary.json');fault=(Join-Path $fault.runDirectory 'summary.json')
            zero=(Join-Path $zero.runDirectory 'summary.json');packed=(Join-Path $packed.runDirectory 'summary.json')
            wide=(Join-Path $wide.runDirectory 'summary.json');mixed=(Join-Path $mixed.runDirectory 'summary.json')
            capacity=(Join-Path $over.runDirectory 'summary.json')}
        [IO.File]::WriteAllText((Join-Path $root 'evidence.json'), (ConvertTo-Json -InputObject $receipt))
        Write-Host "Evidence in $root"
    }
} finally {
    if (-not $EvidenceDir) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetRelativePath($base, $target) -cmatch '\Agowin-dsp-[a-f0-9]{8}\z') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
