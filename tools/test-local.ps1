#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Yosys,
    [Parameter(Mandatory)][string]$QuartusMap,
    [Parameter(Mandatory)][string]$GowinShell,
    [Parameter(Mandatory)][string]$ModelSimBin,
    [ValidateRange(1,8)][int]$Jobs = 4,
    [string]$OutDir,
    [string[]]$Suite
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$kit = Join-Path $repo 'rtl-check'
. (Join-Path $kit 'lib/Environment.ps1')
Initialize-RtlToolPath
if (!$OutDir) { $OutDir = Join-Path $repo ('tmp/regression-' + [guid]::NewGuid().ToString('N').Substring(0,8)) }
$round = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
if (Test-Path -LiteralPath $round) { throw "Use a new output directory: $round" }
$yosys = (Get-Command -Name $Yosys -CommandType Application).Source
$map = (Get-Command -Name $QuartusMap -CommandType Application).Source
$GowinShell = (Get-Command -Name $GowinShell -CommandType Application).Source
$modelsim = (Resolve-Path -LiteralPath $ModelSimBin).Path
foreach ($exe in 'iverilog','vvp','vcd2fst','fst2vcd') { $null = Get-Command $exe -CommandType Application }
$logs = [IO.Directory]::CreateDirectory((Join-Path $round 'logs')).FullName

# Recorded PASS counts from the last pre-migration release. No cached results.
$cases = [ordered]@{
    'waveform-stall-runs'=@{count=7;args=@('-EvidenceDir',(Join-Path $round 'wait'))}
    'board'=@{count=11;args=@('-QuartusMap',$map)}
    'board-literal-assignments'=@{count=6;args=@('-QuartusMap',$map,'-EvidenceDir',(Join-Path $round 'qsf'))}
    'quartus-io-placement'=@{count=6;args=@('-QuartusMap',$map,'-EvidenceDir',(Join-Path $round 'pin'))}
    'divrem'=@{count=5;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'division'))}
    'waveform-division-unit'=@{count=4;args=@()}
    'cordic-phase'=@{count=5;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'phase'))}
    'waveform-phase-vector-unit'=@{count=2;args=@()}
    'timequest-reset'=@{count=14;args=@('-QuartusMap',$map,'-EvidenceDir',(Join-Path $round 'recovery'))}
    'timequest-reset-evidence'=@{count=5;args=@('-QuartusMap',$map,'-EvidenceDir',(Join-Path $round 'reset-evidence'))}
    'timing'=@{count=14;args=@('-QuartusMap',$map)}
    'timequest-skew'=@{count=10;args=@('-QuartusMap',$map)}
    'reset-chains'=@{count=14;args=@('-Yosys',$yosys,'-EvidenceDir',(Join-Path $round 'reset-chains'))}
    'waveform-reset-causes'=@{count=12;args=@('-ModelSimBin',$modelsim)}
    'modelsim-reset-causes'=@{count=10;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'reset-modelsim'))}
    'formal-async-reset'=@{count=3;args=@('-Yosys',$yosys,'-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'reset-formal'))}
    'equivalence-async-reset'=@{count=3;args=@('-Yosys',$yosys,'-EvidenceDir',(Join-Path $round 'reset-eq'))}
    'equivalence-initial-resets'=@{count=5;args=@('-Yosys',$yosys,'-EvidenceDir',(Join-Path $round 'reset-initial'))}
    'gray-crossings'=@{count=11;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'gray-cases'))}
    'async-gray-formal'=@{count=4;args=@('-Yosys',$yosys,'-EvidenceDir',(Join-Path $round 'gray-formal-cases'))}
    'async-fifo-flags'=@{count=6;args=@('-Yosys',$yosys,'-ModelSimBin',$modelsim)}
    'fifo-collisions'=@{count=4;args=@('-ModelSimBin',$modelsim)}
    'axis-frame-cdc'=@{count=14;args=@('-Yosys',$yosys,'-ModelSimBin',$modelsim,'-QuartusMap',$map,'-EvidenceDir',(Join-Path $round 'cdc-frames'))}
    'cdc'=@{count=15;args=@('-Yosys',$yosys,'-ModelSimBin',$modelsim)}
    'queue-boundary'=@{count=12;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'queue-cases'))}
    'queue-boundary-formal'=@{count=2;args=@('-Yosys',$yosys,'-EvidenceDir',(Join-Path $round 'queue-formal-cases'))}
    'fir-sums'=@{count=10;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'sum-cases'))}
    'fir-widths'=@{count=7;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'width-cases'))}
    'fir-width-masking'=@{count=4;args=@('-Yosys',$yosys,'-EvidenceDir',(Join-Path $round 'mask-cases'))}
    'ordered-pipeline'=@{count=10;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'ordered-cases'))}
    'symmetric-fir'=@{count=5;args=@('-EvidenceDir',(Join-Path $round 'fir-cases'))}
    'symmetric-fir-netlists'=@{count=2;args=@('-QuartusMap',$map,'-GowinShell',$GowinShell,'-EvidenceDir',(Join-Path $round 'vendor-cases'))}
    'axis-length-diagnosis'=@{count=5;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'diagnosis-cases'))}
    'axis-frame-length'=@{count=14;args=@('-Yowasp',$yosys,'-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'length-cases'))}
    'evaluation-profiles'=@{count=16;args=@('-Yosys',$yosys,'-ModelSimBin',$modelsim)}
    'codex-diagnostics'=@{count=4;args=@()}
    'repair'=@{count=33;args=@()}
    'frame-arb'=@{count=6;args=@('-Yosys',$yosys,'-ModelSimBin',$modelsim)}
    'skid-stream'=@{count=5;args=@('-ModelSimBin',$modelsim)}
    'batch'=@{count=6;args=@()}
    'evaluation'=@{count=23;args=@()}
    'axis-stream-conservation'=@{count=8;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'axis-stream-cases'))}
    'axis-narrow'=@{count=3;args=@('-EvidenceDir',(Join-Path $round 'axis-narrow-cases'))}
    'uart-receiver-sampling'=@{count=4;args=@('-EvidenceDir',(Join-Path $round 'uart-receiver-cases'))}
    'uart-frames'=@{count=9;args=@('-EvidenceDir',(Join-Path $round 'uart-line-cases'))}
    'i2c-clock-stretch'=@{count=4;args=@('-EvidenceDir',(Join-Path $round 'i2c-clock-cases'))}
    'spi-frames'=@{count=10;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'spi-mode-cases'))}
    'modelsim-source-assertions'=@{count=11;args=@('-ModelSimBin',$modelsim,'-EvidenceDir', (Join-Path $round 'source-assertion-cases'))}
    'waveform-compiled-assertions'=@{count=27;args=@('-EvidenceDir',(Join-Path $round 'compiled-tests'))}
    'waveform-terminal-sample'=@{count=10;args=@('-EvidenceDir',(Join-Path $round 'terminal-cases'))}
    'waveform-acceptance'=@{count=13;args=@()}
    'waveform-sample-events'=@{count=13;args=@('-ModelSimBin',$modelsim)}
    'waveform-drive-events'=@{count=14;args=@('-ModelSimBin',$modelsim)}
    'waveform-drive-sources'=@{count=12;args=@('-ModelSimBin',$modelsim)}
    'modelsim-startup-assertion-events'=@{count=4;args=@('-ModelSimBin',$modelsim,'-EvidenceDir',(Join-Path $round 'modelsim-startup'))}
}

foreach ($name in $Suite) {
    if (!$cases.Contains($name)) { throw "Unknown suite: $name" }
}
$work = foreach ($name in $cases.Keys) {
    if (!$Suite -or $name -in $Suite) {
        [pscustomobject]@{ name=$name; arguments=$cases[$name].args; expected=$cases[$name].count }
    }
}
$results = @($work | ForEach-Object -Parallel {
    $ErrorActionPreference = 'Stop'
    $log = Join-Path $using:logs "$($_.name).log"
    $test = Join-Path $using:kit "tests/$($_.name).ps1"
    $options = $_.arguments
    $PSNativeCommandUseErrorActionPreference = $false
    & pwsh -NoLogo -NoProfile -File $test @options *> $log
    $code = $LASTEXITCODE
    $passed = @(Select-String -LiteralPath $log -Pattern '^PASS ').Count
    $skipped = @(Select-String -LiteralPath $log -Pattern '^SKIP').Count
    $result = [ordered]@{
        suite=$_.name; expected=$_.expected; passed=$passed; skipped=$skipped; exitCode=$code
        ok=($code -eq 0 -and $passed -eq $_.expected -and !$skipped)
        logSha256=(Get-FileHash -LiteralPath $log).Hash
    }
    [IO.File]::WriteAllText("$log.json", ($result | ConvertTo-Json))
    [pscustomobject]$result
} -ThrottleLimit $Jobs)
$failed = @($results | Where-Object { !$_.ok })
$summary = [ordered]@{
    groups=$results.Count; passed=[int]($results.passed | Measure-Object -Sum).Sum
    skipped=[int]($results.skipped | Measure-Object -Sum).Sum; failedSuites=@($failed | ForEach-Object { $_.suite })
    suites=@($results | Sort-Object suite)
}
[IO.File]::WriteAllText((Join-Path $round 'summary.json'), ($summary | ConvertTo-Json -Depth 5))
if ($failed.Count -or $results.Count -ne @($work).Count) {
    throw "Regression incomplete. Failed suites: $($failed.suite -join ', '). See $round"
}
"PASS $($summary.passed) checks across $($summary.groups) suites. Results in $round"
