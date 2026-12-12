#requires -Version 5.1
# Run under Windows PowerShell in a dedicated process. The test never reuses a developer's install.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Yosys, [string]$OfflineDirectory)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -ne 5) { throw 'Run this test with Windows PowerShell 5.1.' }
$tools = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent $tools
$parent = [IO.Directory]::CreateDirectory((Join-Path $repo 'tmp')).FullName
$id = 'bootstrap test ' + [guid]::NewGuid().ToString('N')
$lab = Join-Path $parent $id
$bootstrap = Join-Path $lab 'tools/bootstrap.ps1'
$hostExe = Join-Path $PSHOME 'powershell.exe'
$env:RTL_CHECK_TOOL_HOME = Join-Path $lab 'empty-user-store'
$env:Path = "$env:SystemRoot\System32;$env:SystemRoot;$PSHOME"
if (Get-Command pwsh -ErrorAction SilentlyContinue) { throw 'Unexpected pwsh on the isolated PATH.' }
$Yosys = (Resolve-Path -LiteralPath $Yosys).Path
$opts = @('-NoProfile','-NonInteractive','-ExecutionPolicy','RemoteSigned','-File')

function Assert-Refusal([string]$Pattern, [string[]]$Arguments) {
    $ErrorActionPreference = 'Continue'
    $details = & $hostExe @opts @Arguments 2>&1
    if (!$LASTEXITCODE -or ($details -join ' ') -notmatch $Pattern) { throw "Expected $Pattern, got $details" }
}

$null = New-Item -ItemType Directory -Path $lab
try {
    foreach ($file in 'tools/bootstrap.ps1','tools/install-skill.ps1','rtl-check/lib/Environment.ps1','rtl-check/lib/Doctor.ps1','rtl-check/rtl-check.ps1') {
        $dest = Join-Path $lab $file
        $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $dest))
        Copy-Item -LiteralPath (Join-Path $repo $file) -Destination $dest
    }
    Assert-Refusal 'bootstrap\.ps1' @((Join-Path $lab 'rtl-check/rtl-check.ps1'),'doctor')
    Assert-Refusal 'bootstrap\.ps1' @((Join-Path $lab 'tools/install-skill.ps1'),'-CodexHome',(Join-Path $lab 'unused'))
    if (Test-Path (Join-Path $lab 'unused')) { throw 'An install started before checking the host.' }
    'PASS Missing shell reports the bootstrap command before check or install'
    $broken = Join-Path $lab 'bad archive'
    $null = [IO.Directory]::CreateDirectory($broken)
    foreach ($arch in 'x64','arm64') {
        [IO.File]::WriteAllText((Join-Path $broken "PowerShell-7.6.10-win-$arch.zip"), 'bad hash')
    }
    Assert-Refusal 'SHA-256 mismatch' @($bootstrap,'-OfflineDirectory',$broken)
    if (Get-ChildItem -LiteralPath "$lab/.tools" -Force) { throw 'A failed verification leaked files.' }
    'PASS A corrupt package cannot publish an executable or leave a staging tree'

    $source = if ($OfflineDirectory) { '-OfflineDirectory', $OfflineDirectory }
    $exe = & $hostExe @opts $bootstrap @source
    if ($LASTEXITCODE -or $exe -ne (Join-Path $lab '.tools/pwsh/pwsh.exe')) { throw "Unexpected bootstrap result $exe" }
    $coldCli = Join-Path $lab 'rtl-check/rtl-check.ps1'
    $missing = & $hostExe @opts $coldCli doctor -Json
    if ($LASTEXITCODE -ne 2) { throw "Missing compiler should return 2: $missing" }
    $diagnosis = $missing -join [Environment]::NewLine | ConvertFrom-Json
    $compiler = $diagnosis.tools | Where-Object name -eq 'iverilog'
    if ($diagnosis.ready -or ($diagnosis.missingRequired -join ',') -ne 'iverilog,vvp' -or
        $compiler.status -ne 'missing' -or $compiler.hint -notmatch 'bootstrap\.ps1 -Icarus') {
        throw 'The isolated doctor did not distinguish optional tools from the missing Icarus pair.'
    }
    Assert-Refusal 'Unsupported option' @($coldCli,'doctor','-Config','not-a-project.json')
    'PASS Local-only host returns actionable diagnostics and rejects project options in doctor mode'

    $installed = & $hostExe @opts $bootstrap -Icarus @source
    if ($LASTEXITCODE -or $installed -cne $exe) { throw 'Icarus setup did not preserve the portable host.' }
    $again = & $hostExe @opts $bootstrap -Icarus -OfflineDirectory $broken
    if ($LASTEXITCODE -or $again -cne $exe) { throw 'A warm install should not access any package.' }
    Assert-Refusal 'PowerShell 7\.2' @($bootstrap,'-Pwsh',$hostExe)
    'PASS Cold install resolves local PowerShell and Icarus and rejects an invalid explicit host'

    $env:RTL_CHECK_TOOL_HOME = Join-Path $lab '.tools'
    $cli = Join-Path $repo 'rtl-check/rtl-check.ps1'
    # Match the small environment inherited by a stdio MCP server.
    $savedOS = $env:OS
    $savedExtensions = $env:PATHEXT
    try {
        $env:OS = $env:PATHEXT = $null
        $result = & $hostExe @opts $coldCli doctor -Profile check -Pwsh $exe -Json
    } finally {
        $env:OS = $savedOS
        $env:PATHEXT = $savedExtensions
    }
    if ($LASTEXITCODE) { throw "Doctor failed: $result" }
    $report = $result -join [Environment]::NewLine | ConvertFrom-Json
    $expected = Join-Path $lab '.tools/icarus/bin/iverilog.exe'
    if (!$report.ready -or ($report.tools | Where-Object name -eq 'iverilog').path -ne $expected -or
        ($report.tools | Where-Object name -eq 'pwsh').path -ne $exe) {
        throw 'The doctor did not resolve both bootstrapped tools.'
    }
    'PASS Finds managed tools when the client does not forward OS or PATHEXT'
    $repair = & $hostExe @opts $coldCli doctor -Profile repair -Json
    if ($LASTEXITCODE -ne 2 -or (($repair -join [Environment]::NewLine | ConvertFrom-Json).missingRequired -join ',') -ne 'codex') {
        throw "Missing Codex should prevent repair but allow ordinary checks: $repair"
    }
    'PASS Repair profile requires Codex CLI while check can run without it'
    if (Get-Command pwsh -ErrorAction SilentlyContinue) { throw 'The bootstrapper polluted the calling shell.' }
    $savedPath = $env:PATH
    try {
        . (Join-Path $lab 'rtl-check/lib/Environment.ps1')
        Initialize-RtlToolPath
        if ((Get-Command pwsh -CommandType Application).Source -ne $exe -or
            (Get-Command iverilog -CommandType Application).Source -ne $expected) {
            throw 'A 5.1 terminal could not prepare the PATH used by native tests.'
        }
        'PASS Explicit shell initialization exposes both the portable host and Icarus to child processes'
    } finally { $env:PATH = $savedPath }
    # A developer checkout may already contain its own .tools. Keep pwsh off
    # PATH and pin the just-verified compiler ahead of that checkout's tools.
    $env:PATH = "$(Split-Path -Parent $expected);$(Join-Path $lab '.tools/icarus/gtkwave/bin');$savedPath"
    $failed = & $hostExe @opts $cli check -Pwsh $exe -Config (Join-Path $repo 'rtl-check/examples/counter/rtlcheck.json') -OutDir "$lab/reports" -Json
    if ($LASTEXITCODE -ne 1 -or ($failed -join [Environment]::NewLine | ConvertFrom-Json).status -ne 'failed') {
        throw 'The launcher must preserve the fault status and exit code.'
    }
    'PASS PowerShell 5.1 forwards typed arguments, JSON and failed RTL exit codes'
    & $exe -NoProfile -File (Join-Path $tools 'test-fast.ps1') -Yosys $Yosys
    if ($LASTEXITCODE) { throw 'The bootstrapped fast suite failed.' }
} finally {
    $actual = Get-Item -LiteralPath $lab -Force
    if ($actual.Parent.FullName -ne $parent -or $actual.Name -cne $id -or
        ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unexpected test directory: $lab" }
    Remove-Item -LiteralPath $actual.FullName -Recurse -Force
}
