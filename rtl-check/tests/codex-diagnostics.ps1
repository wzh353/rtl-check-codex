#requires -Version 7.2
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
$toolRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $toolRoot 'lib/Check.ps1')
. (Join-Path $toolRoot 'lib/Repair.ps1')

function Find-RtlExecutable([string]$Name) {
    if ($Name -cne 'codex') { throw "Unexpected program lookup $Name." }
    return 'test-codex'
}

function Write-RtlProgress([string]$Message, [string]$Phase) {}

function Invoke-RtlProcess([string]$Executable, [string[]]$Arguments, [string]$WorkingDirectory,
                           [string]$LogPrefix, [int]$TimeoutSeconds, [string]$InputText) {
    if ($Executable -cne 'test-codex') { throw "Unexpected command $Executable." }
    [IO.File]::WriteAllText("$LogPrefix.stdout.log",'private proposal text')
    [IO.File]::WriteAllLines("$LogPrefix.stderr.log",@(
        'preflight warning','OpenAI Codex v0.1.0','--------','model: test-model','--------','user',
        $InputText,'model: forged-after-header','private transcript text',$TerminalError
    ))
    return @{stderr="$LogPrefix.stderr.log"; stdout="$LogPrefix.stdout.log"; arguments=$Arguments;
        exitCode=if (!$Expired) { 1 }; timedOut=[bool]$Expired}
}

function Invoke-FailedRepair([string]$Name, [string]$TerminalError, [string]$Reason, [switch]$Expired) {
    $run = Join-Path $root $Name
    $summary = @{runDirectory=$run;initial=@{stage='simulate';diagnostic='Bad count.'};
        attempts=[Collections.Generic.List[object]]::new();applied=$false}
    try {
        Invoke-RtlRepair $project $summary $baseline @('counter.sv') 'iverilog' 'vvp' $schema 15 3 2 'test-model'
        throw 'The failed CLI unexpectedly returned a proposal.'
    } catch {
        if ($summary.attempts.Count -ne 1 -or $summary.attempts[0].status -cne 'codex_error') { throw }
        $attempt = $summary.attempts[0]
        if ($_.Exception.Message -cne $attempt.error -or $attempt.error -match 'private|counter_tb|module counter|forged' -or
            $attempt.codexInfo.requestedModel -cne 'test-model' -or $attempt.codexInfo.reportedModel -cne 'test-model' -or
            $attempt.codexInfo.cliVersion -cne '0.1.0' -or $attempt.codexInfo.failureReason -cne $Reason -or
            !$attempt.codexInvoked -or $summary.applied -or
            !(Select-String -LiteralPath $attempt.codex.stderr -Pattern 'private transcript text' -Quiet)) {
            throw "Incorrect local log or public diagnostic for $Name."
        }
        return $attempt
    }
}

$root = Join-Path ([IO.Path]::GetTempPath()) ("rtl-codex-diagnostics-" + [guid]::NewGuid().ToString('N'))
$baseline = Join-Path $root 'baseline'
$fixture = Join-Path $toolRoot 'examples/counter'
$project = Read-RtlProject (Join-Path $fixture 'rtlcheck.json')
$schema = Join-Path $toolRoot 'repair-response.schema.json'
try {
    Copy-RtlProjectBaseline $project $baseline
    $unsupported = "ERROR: The 'test-model' model is not supported when using Codex with a ChatGPT account."
    $blocked = Invoke-FailedRepair 'model' $unsupported 'model_unsupported'
    if ($blocked.error -cnotmatch 'test-model') { throw 'The model name is missing from the CLI error.' }
    Write-Host 'PASS Identifies the rejected model without copying the prompt or proposal into the error'
    $timeout = Invoke-FailedRepair 'timeout' $unsupported 'timeout' -Expired
    if ($timeout.error -cne 'Codex timed out after 3 s.') { throw 'The deadline must take precedence.' }
    Write-Host 'PASS Reports the actual Codex timeout even when stderr contains an earlier model error'
    $other = Invoke-FailedRepair 'unknown' ($unsupported.Replace('test-model','other-model')) 'process_error'
    if ($other.error -cnotmatch 'exit code 1') { throw 'The process exit code is missing.' }
    Write-Host 'PASS Preserves unknown errors locally and avoids attributing another model to the request'
    $noHeader = Get-RtlCodexInfo @{exitCode=0;timedOut=$false} ''
    if ($noHeader.reportedModel -or $noHeader.requestedModel -or $noHeader.cliVersion -or $noHeader.failureReason) {
        throw 'An absent session header must leave the model and version unspecified.'
    }
    Write-Host 'PASS Leaves missing model metadata unspecified on a successful process'
} finally {
    if ([IO.Directory]::Exists($root)) {
        $target = (Resolve-Path -LiteralPath $root).Path
        if ([IO.Path]::GetDirectoryName($target) -eq [IO.Path]::GetTempPath().TrimEnd([IO.Path]::DirectorySeparatorChar) -and
            [IO.Path]::GetFileName($target) -cmatch '^rtl-codex-diagnostics-[a-f0-9]{32}$') {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
    }
}
