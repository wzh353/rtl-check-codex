#requires -Version 7.2
<#
.SYNOPSIS
Run the Windows release or extended regression, or list the inventory without launching any EDA tool.
.EXAMPLE
pwsh -NoProfile -File ./tools/test-local.ps1 -List
.EXAMPLE
pwsh -NoProfile -File ./tools/test-local.ps1 -Suite smoke,regressions
#>
[CmdletBinding()]
param(
    [string]$Yosys,
    [string]$QuartusMap = 'quartus_map',
    [string]$GowinShell = 'gw_sh',
    [string]$ModelSimBin,
    [string]$PdsShell = 'pds_shell',
    [string]$Verilator,
    [ValidateRange(1,8)][int]$Jobs = 3,
    [string]$OutDir,
    [string[]]$Suite,
    [ValidateSet('release','extended','all')][string]$Tier = 'release',
    [switch]$List
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3
$repo = Split-Path -Parent $PSScriptRoot
$kit = Join-Path $repo 'rtl-check'
$tests = Join-Path $kit 'tests'
$inventory = @(Import-Csv -LiteralPath (Join-Path $PSScriptRoot 'suites.csv'))
$files = @(Get-ChildItem -LiteralPath $tests -File -Filter '*.ps1' | ForEach-Object BaseName)
$changes = @(Compare-Object -CaseSensitive $files @($inventory.suite))
if ($changes.Count) { throw "Missing, extra or duplicate suites in tools/suites.csv: $($changes.InputObject -join ', ')" }

$allowed = 'Yosys','Yowasp','QuartusMap','GowinShell','ModelSimBin','PdsShell','Verilator','EvidenceDir'
foreach ($row in $inventory) {
    if ($row.suite -cnotmatch '^[a-z0-9-]+$' -or $row.tier -cnotin 'release','extended' -or !$row.purpose) {
        throw "Invalid suite metadata: $($row.suite)"
    }
    $options = @($row.options.Split(' ', [StringSplitOptions]::RemoveEmptyEntries))
    if ($options.Count) {
        $params = (Get-Command -Name (Join-Path $tests "$($row.suite).ps1") -CommandType ExternalScript).Parameters
        foreach ($option in $options) {
            if ($option -cnotin $allowed -or !$params.ContainsKey($option)) { throw "Unknown option $option for $($row.suite)" }
        }
    }
}
if (($List -or $Suite) -and !$PSBoundParameters.ContainsKey('Tier')) { $Tier = 'all' }
$selection = @($inventory | Where-Object { $Tier -eq 'all' -or $_.tier -eq $Tier })
if ($Suite) {
    $names = @($Suite -split ',' | ForEach-Object { $_.Trim() })
    foreach ($name in $names) {
        if ($name -notin $selection.suite) { throw "Unknown suite in $Tier selection: $name" }
    }
    $selection = @($selection | Where-Object suite -in $names)
}
if (!$selection.Count) { throw 'Empty test selection.' }
foreach ($row in $selection) {
    if ($row.expected -cnotmatch '^[1-9]\d*$') { throw "Unverified count for $($row.suite)" }
}
if ($List) { $selection; return }

. (Join-Path $kit 'lib/Environment.ps1')
Initialize-RtlToolPath
function Resolve-TestApplication([string]$Name) {
    (Get-Command -Name $Name -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
}
$required = @($selection.options -split ' ' | Where-Object { $_ } | Sort-Object -Unique)
$tools = @{}
if ('Yosys' -in $required -or 'Yowasp' -in $required) {
    if (!$Yosys) {
        $Yosys = if (Get-Command yowasp-yosys -CommandType Application -ErrorAction SilentlyContinue) { 'yowasp-yosys' } else { 'yosys' }
    }
    $tools.Yosys = $tools.Yowasp = Resolve-TestApplication $Yosys
    if ('Yowasp' -in $required -and [IO.Path]::GetFileNameWithoutExtension($tools.Yosys) -ine 'yowasp-yosys') {
        throw 'This selection requires the YoWASP launcher. Specify -Yosys with its path.'
    }
}
if ('QuartusMap' -in $required) { $tools.QuartusMap = Resolve-TestApplication $QuartusMap }
if ('GowinShell' -in $required) { $tools.GowinShell = Resolve-TestApplication $GowinShell }
if ('PdsShell' -in $required) { $tools.PdsShell = Resolve-TestApplication $PdsShell }
if ('ModelSimBin' -in $required) {
    if (!$ModelSimBin) { $ModelSimBin = Split-Path -Parent (Resolve-TestApplication 'vsim') }
    $tools.ModelSimBin = (Resolve-Path -LiteralPath $ModelSimBin).Path
    . (Join-Path $kit 'lib/ModelSim.ps1')
    Initialize-RtlModelSimTools @{ binDirectory = $tools.ModelSimBin }
}
if ('Verilator' -in $required) {
    . (Join-Path $kit 'lib/Verilator.ps1')
    $tools.Verilator = Find-RtlVerilator $Verilator
}
if (!$Suite) {
    foreach ($exe in 'iverilog','vvp','vcd2fst','fst2vcd') { $null = Resolve-TestApplication $exe }
    # Event sampling is mandatory for multiple release suites. A present
    # iverilog-vpi alone doesn't prove that it can find the compiler and headers.
    if ($Tier -ne 'extended') {
        $diagnosis = & ([Environment]::ProcessPath) -NoProfile -File "$kit/rtl-check.ps1" doctor -Profile events -Json
        if ($LASTEXITCODE) {
            $issues = ($diagnosis | ConvertFrom-Json).tools | Where-Object { $_.required -and $_.status -ne 'ready' } |
                ForEach-Object { "$($_.name) $($_.reason) $($_.hint)" }
            throw "Release preflight failed. $($issues -join ' ') Run rtl-check.ps1 doctor -Profile events."
        }
    }
}

if (!$OutDir) { $OutDir = Join-Path $repo ('tmp/regression-' + [guid]::NewGuid().ToString('N').Substring(0,8)) }
$round = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
if (Test-Path -LiteralPath $round) { throw "Use a new output directory: $round" }
$logs = [IO.Directory]::CreateDirectory((Join-Path $round 'logs')).FullName
$work = foreach ($row in $selection) {
    $tools.EvidenceDir = Join-Path $round ('e/{0:D3}' -f [array]::IndexOf($inventory,$row))
    $arguments = foreach ($key in $row.options.Split(' ', [StringSplitOptions]::RemoveEmptyEntries)) {
        "-$key"
        $tools[$key]
    }
    [pscustomobject]@{ name=$row.suite; tier=$row.tier; arguments=@($arguments); expected=[int]$row.expected }
}

$results = @($work | ForEach-Object -Parallel {
    $ErrorActionPreference = 'Stop'
    $log = Join-Path $using:logs "$($_.name).log"
    $test = Join-Path $using:tests "$($_.name).ps1"
    $options = $_.arguments
    $PSNativeCommandUseErrorActionPreference = $false
    $watch = [Diagnostics.Stopwatch]::StartNew()
    & ([Environment]::ProcessPath) -NoLogo -NoProfile -File $test @options *> $log
    $code = $LASTEXITCODE
    $passed = @(Select-String -LiteralPath $log -Pattern '^PASS ').Count
    $skipped = @(Select-String -LiteralPath $log -Pattern '^SKIP').Count
    $result = [ordered]@{
        suite=$_.name; tier=$_.tier; expected=$_.expected; passed=$passed; skipped=$skipped; exitCode=$code
        ok=($code -eq 0 -and $passed -eq $_.expected -and !$skipped)
        elapsedMs=$watch.ElapsedMilliseconds; logSha256=(Get-FileHash -LiteralPath $log).Hash
    }
    [IO.File]::WriteAllText("$log.json", ($result | ConvertTo-Json))
    [pscustomobject]$result
} -ThrottleLimit $Jobs)
$failed = @($results | Where-Object { !$_.ok } | ForEach-Object suite)
$summary = [ordered]@{
    groups=$results.Count; passed=[int]($results.passed | Measure-Object -Sum).Sum
    skipped=[int]($results.skipped | Measure-Object -Sum).Sum; failedSuites=$failed
    suites=@($results | Sort-Object suite)
}
[IO.File]::WriteAllText((Join-Path $round 'summary.json'), ($summary | ConvertTo-Json -Depth 5))
if ($failed.Count -or $results.Count -ne @($work).Count) {
    throw "Regression incomplete. Failed suites: $($failed -join ', '). See $round"
}
$unit = if ($summary.groups -eq 1) { 'suite' } else { 'suites' }
"PASS $($summary.passed) checks across $($summary.groups) $unit. Results in $round"
