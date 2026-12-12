#requires -Version 7.2
param([string]$Verilator, [string]$EvidenceDir)

$ErrorActionPreference = 'Stop'
$kit = Split-Path -Parent $PSScriptRoot
$cli = Join-Path $kit 'rtl-check.ps1'
$example = Join-Path $kit 'examples/evaluation/signed-saturating-add'
$base = if ($EvidenceDir) { [IO.Directory]::CreateDirectory($EvidenceDir).FullName } else { [IO.Path]::GetTempPath() }
$work = [IO.Directory]::CreateDirectory((Join-Path $base ('有符号 位宽-' + [guid]::NewGuid().ToString('N').Substring(0,8)))).FullName

function Read-TestJson([string]$Path) {
    [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
}
function Write-TestJson([string]$Path, $Value) {
    [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $Value -Depth 20))
}
function Invoke-LintCase([string]$Name, [string]$Config, [int]$ExpectedExit) {
    $callArgs = @('check','-Config',$Config,'-OutDir',(Join-Path $work $Name),'-Json')
    $result = & pwsh -NoProfile -File $cli @callArgs
    $code = $LASTEXITCODE
    $report = ($result -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($code -ne $ExpectedExit) { throw "Unexpected exit code $code in $Name. $($report.error) $($report.runDirectory)" }
    return $report
}

try {
    $project = Join-Path $work 'project'
    Copy-Item -LiteralPath $example -Destination $project -Recurse
    $config = Join-Path $project 'rtlcheck.json'
    $settings = Read-TestJson $config
    if ($Verilator) {
        $settings.lint.executable = (Resolve-Path -LiteralPath $Verilator).Path
        Write-TestJson $config $settings
    }
    $protected = @(Get-ChildItem -LiteralPath $project -File | Where-Object Name -cne 'signed_sat_add.sv' | Get-FileHash)
    $healthy = Invoke-LintCase 'control' $config 0
    if ($healthy.initial.lint.status -cne 'passed' -or $healthy.initial.lint.errorCount -ne 0 -or
        $healthy.validation.status -cne 'passed' -or
        ![IO.File]::ReadAllText($healthy.validation.simulate.stdout).Contains('SIGNED_SAT_PASS pairs=65536')) {
        throw 'Lint must preserve both real simulation checks.'
    }
    'PASS healthy lint, public simulation and independent exhaustive simulation'

    $rtl = Join-Path $project 'signed_sat_add.sv'
    $initial = [IO.File]::ReadAllText($rtl)
    [IO.File]::WriteAllText($rtl,$initial.Replace('logic signed [WIDTH:0] widened_sum;','logic signed [WIDTH-1:0] widened_sum;'))
    $bad = Invoke-LintCase 'truncated' $config 1
    $diagnostic = $bad.initial.firstError
    if ($bad.status -cne 'failed' -or $bad.initial.stage -cne 'lint' -or $bad.initial.compile -or $bad.validation -or
        $diagnostic.code -cne 'WIDTHTRUNC' -or $diagnostic.inputFile -cne 'signed_sat_add.sv' -or
        $diagnostic.line -ne 13 -or $diagnostic.column -lt 1 -or ![IO.File]::Exists($diagnostic.log)) {
        throw "The lint failure lost its original source location. $($bad.runDirectory)"
    }
    'PASS configured WIDTH rejects real truncation before simulation with file, line and column'

    $settings.lint.warningsAsErrors = @()
    Write-TestJson $config $settings
    $advisory = Invoke-LintCase 'advisory' $config 1
    if ($advisory.initial.lint.status -cne 'passed' -or !$advisory.initial.lint.warningCount -or
        $advisory.initial.stage -cne 'simulate' -or
        !$advisory.initial.firstError.message.Contains('a=127 b=1 expected sum=127 sat=1 actual sum=-128 sat=0')) {
        throw "An advisory must leave the original assertion active. $($advisory.runDirectory)"
    }
    'PASS advisory warning leaves the overflow assertion active'

    $settings.lint.warningsAsErrors = @('RTLCHECKUNKNOWN')
    Write-TestJson $config $settings
    $invalid = Invoke-LintCase 'unknown-rule' $config 2
    if ($invalid.status -cne 'error' -or $invalid.initial.lint.reason -cne 'lint_tool_failed' -or
        !$invalid.initial.firstError.message.Contains('Unknown warning specified')) {
        throw "A tool option error must not become a repairable design failure. $($invalid.runDirectory)"
    }
    'PASS unsupported warning is a tool error'

    $shared = [IO.Directory]::CreateDirectory((Join-Path $work 'shared options')).FullName
    $include = [IO.Directory]::CreateDirectory((Join-Path $shared 'include dir')).FullName
    [IO.File]::WriteAllText((Join-Path $include 'lint_value.svh'),@'
`define CHECKED_VALUE `CONFIG_VALUE
'@)
    [IO.File]::WriteAllText((Join-Path $shared 'width module.sv'),@'
`include "lint_value.svh"
module width_probe #(parameter integer WIDTH = 1)(output wire [WIDTH-1:0] data);
    assign data = WIDTH'(`CHECKED_VALUE);
endmodule
'@)
    $sharedConfig = Join-Path $shared 'rtlcheck.json'
    $sharedSettings = [ordered]@{
        top='width_probe'; sources=@('width module.sv'); includeDirs=@('include dir');
        supportFiles=@('include dir/lint_value.svh'); defines=@('CONFIG_VALUE=511');
        parameters=@{WIDTH=9}; lint=@{top='width_probe'; warningsAsErrors=@('WIDTH')}
    }
    if ($Verilator) { $sharedSettings.lint.executable = (Resolve-Path -LiteralPath $Verilator).Path }
    Write-TestJson $sharedConfig $sharedSettings
    $options = Invoke-LintCase 'shared-options' $sharedConfig 0
    $lintArguments = $options.initial.lint.process.arguments
    if ('-GWIDTH=9','-DCONFIG_VALUE=511','-I./include dir','./width module.sv' |
        Where-Object { $_ -cnotin $lintArguments }) { throw 'Lint did not bind the shared RTL inputs and parameters.' }
    'PASS shared defines, include paths, spaced filenames and same-top parameters'

    [IO.File]::WriteAllText($rtl,$initial)
    $originalConfig = Read-TestJson (Join-Path $example 'rtlcheck.json')
    if ($Verilator) { $originalConfig.lint.executable = (Resolve-Path -LiteralPath $Verilator).Path }
    if ($Verilator) { Write-TestJson $config $originalConfig }
    else { [IO.File]::Copy((Join-Path $example 'rtlcheck.json'),$config,$true) }
    foreach ($inputFile in $protected) {
        if ($inputFile.Hash -cne (Get-FileHash -LiteralPath $inputFile.Path).Hash) {
            throw "Original input changed: $($inputFile.Path)"
        }
    }
    'PASS testbenches, specification and project inputs retain their original bytes'
    if ($EvidenceDir) { "Evidence $work" }
}
finally {
    if (!$EvidenceDir) {
        $resolvedWork = Get-Item -LiteralPath $work
        if ($resolvedWork.Parent.FullName -cne [IO.Path]::TrimEndingDirectorySeparator($base) -or
            ($resolvedWork.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unsafe test cleanup path: $work" }
        Remove-Item -LiteralPath $resolvedWork.FullName -Recurse -Force
    }
}
