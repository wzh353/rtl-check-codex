. (Join-Path $PSScriptRoot 'Waveform.ps1')
. (Join-Path $PSScriptRoot 'WaveformAcceptance.ps1')
. (Join-Path $PSScriptRoot 'Synthesis.ps1')
. (Join-Path $PSScriptRoot 'Netlist.ps1')
. (Join-Path $PSScriptRoot 'OutputGuards.ps1')
. (Join-Path $PSScriptRoot 'YowaspCache.ps1')
. (Join-Path $PSScriptRoot 'Formal.ps1')
. (Join-Path $PSScriptRoot 'Cdc.ps1')
. (Join-Path $PSScriptRoot 'Timing.ps1')
. (Join-Path $PSScriptRoot 'ModelSim.ps1')
. (Join-Path $PSScriptRoot 'UvmReport.ps1')
. (Join-Path $PSScriptRoot 'Board.ps1')
. (Join-Path $PSScriptRoot 'Pango.ps1')
. (Join-Path $PSScriptRoot 'PangoFitResources.ps1')
. (Join-Path $PSScriptRoot 'PangoIoTiming.ps1')
. (Join-Path $PSScriptRoot 'PangoNetlist.ps1')
. (Join-Path $PSScriptRoot 'PangoSdf.ps1')
. (Join-Path $PSScriptRoot 'PangoSdfCoverage.ps1')
. (Join-Path $PSScriptRoot 'PangoSdfRuntime.ps1')
. (Join-Path $PSScriptRoot 'QuartusSdf.ps1')
. (Join-Path $PSScriptRoot 'SdfWaveform.ps1')
. (Join-Path $PSScriptRoot 'Vendor.ps1')
. (Join-Path $PSScriptRoot 'Regression.ps1')
. (Join-Path $PSScriptRoot 'Verilator.ps1')

function Resolve-RtlProjectItem([string]$Root, $Name, [switch]$Directory) {
    if ($Name -isnot [string] -or [string]::IsNullOrWhiteSpace($Name) -or [IO.Path]::IsPathRooted($Name)) {
        throw "Expected a path relative to the configuration directory: $Name"
    }
    $fullPath = [IO.Path]::GetFullPath($Name, $Root)
    $relative = [IO.Path]::GetRelativePath($Root, $fullPath).Replace('\', '/')
    if ($relative -eq '..' -or $relative.StartsWith('../') -or [IO.Path]::IsPathRooted($relative)) {
        throw "Path is outside the configuration directory: $Name"
    }
    if ($Directory) {
        if (-not [IO.Directory]::Exists($fullPath)) { throw "Directory not found: $fullPath" }
    }
    elseif (-not [IO.File]::Exists($fullPath)) {
        throw "File not found: $fullPath"
    }
    return $relative
}

function Read-RtlTestSuite([string]$Root, $Config, [string[]]$Sources) {
    if ($Config['top'] -isnot [string] -or $Config['top'] -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z') {
        throw 'Set top to the name of the testbench module, or the RTL top module for compile-only checks.'
    }
    if ($Config.Contains('testbenches') -and $Config['testbenches'] -isnot [array]) {
        throw 'testbenches must be an array.'
    }
    $benches = @(foreach ($path in $Config['testbenches']) { Resolve-RtlProjectItem $Root $path })
    if (@($Sources + $benches | Sort-Object -Unique).Count -ne ($Sources.Count + $benches.Count)) {
        throw 'List each compilation input only once across sources and testbenches.'
    }
    $marker = if ($Config.Contains('passMarker')) { $Config['passMarker'] } else { 'RTL_CHECK_PASS' }
    if ($marker -isnot [string] -or [string]::IsNullOrWhiteSpace($marker) -or $marker -match '[\r\n]') {
        throw 'passMarker must be a nonempty single line.'
    }
    $waveform = if ($Config.Contains('waveform')) {
        if ($benches.Count -eq 0) { throw 'waveform requires a testbench.' }
        Read-RtlWaveformSettings $Config['waveform'] $Config['top']
    }
    if ($Config.Contains('requireUvmSummary') -and ($Config['requireUvmSummary'] -isnot [bool] -or
        ($Config['requireUvmSummary'] -and -not $benches.Count))) {
        throw 'requireUvmSummary must be a boolean and requires a testbench when enabled.'
    }
    return @{ Root = $Root; Top = $Config['top']; Sources = $Sources; Testbenches = $benches; PassMarker = $marker
        Waveform = $waveform; RequireUvmSummary = [bool]$Config['requireUvmSummary'] }
}

function Read-RtlMacroDefinitions($Config, [string]$FieldName) {
    if ($Config.Contains('defines') -and $Config['defines'] -isnot [array]) {
        throw "$FieldName must be an array."
    }
    foreach ($define in $Config['defines']) {
        if ($define -isnot [string] -or $define -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*(=[^\r\n]*)?\z') {
            throw "Expected a macro NAME or NAME=VALUE in $FieldName."
        }
        $define
    }
}

function Read-RtlPlusArguments($Config, [string]$FieldName) {
    if ($Config.Contains('plusArgs') -and $Config['plusArgs'] -isnot [array]) {
        throw "$FieldName must be an array."
    }
    foreach ($argument in $Config['plusArgs']) {
        if ($argument -isnot [string] -or $argument -cnotmatch '\A\+[A-Za-z_][A-Za-z0-9_]*(=[^\r\n\x00]*)?\z') {
            throw "Expected +NAME or +NAME=VALUE in $FieldName."
        }
        $argument
    }
}

function Read-RtlParameters($Config, [string]$FieldName) {
    if (-not $Config.Contains('parameters')) { return [ordered]@{} }
    $parameters = $Config['parameters']
    if ($parameters -isnot [System.Collections.IDictionary]) {
        throw "$FieldName must be an object of integer parameter overrides."
    }
    foreach ($name in $parameters.psbase.Keys) {
        if ($name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z') {
            throw "Expected a Verilog parameter name in $FieldName, got '$name'."
        }
        if ($parameters[$name] -isnot [int] -and $parameters[$name] -isnot [long]) {
            throw "$FieldName requires an integer value for '$name'."
        }
    }
    return $parameters
}

function Read-RtlProject([string]$ConfigPath) {
    $root = [IO.Path]::GetDirectoryName($ConfigPath)
    $bytes = [IO.File]::ReadAllBytes($ConfigPath)
    $configText = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF)
    $config = ConvertFrom-Json -InputObject $configText -AsHashtable
    if ($config -isnot [System.Collections.IDictionary]) { throw 'Expected a JSON configuration object.' }
    if ($config['sources'] -isnot [array] -or $config['sources'].Count -eq 0) {
        throw 'Set sources to a nonempty array of RTL filenames.'
    }
    foreach ($key in @('supportFiles', 'includeDirs', 'repairFiles', 'simulationSources')) {
        if ($config.Contains($key) -and $config[$key] -isnot [array]) { throw "$key must be an array." }
    }

    $sources = @(foreach ($path in $config['sources']) { Resolve-RtlProjectItem $root $path })
    $project = Read-RtlTestSuite $root $config $sources
    $models = @(foreach ($path in $config['simulationSources']) {
        $file = Resolve-RtlProjectItem $root $path
        if ([IO.Path]::GetExtension($file) -notin @('.v', '.sv')) { throw "Expected a Verilog simulation source: $path" }
        $file
    })
    $compilationInputs = $models + $sources + $project.Testbenches
    if ($models.Count -gt 0 -and @($compilationInputs | Sort-Object -Unique).Count -ne $compilationInputs.Count) {
        throw 'List each compilation input only once across sources, simulationSources and testbenches.'
    }
    $project.SimulationSources = $models
    $support = @(foreach ($path in $config['supportFiles']) { Resolve-RtlProjectItem $root $path })
    $includeDirs = @(foreach ($path in $config['includeDirs']) { Resolve-RtlProjectItem $root $path -Directory })
    $defines = @(Read-RtlMacroDefinitions $config 'defines')
    $specification = if ($config.Contains('specification')) { Resolve-RtlProjectItem $root $config['specification'] }
    $configName = [IO.Path]::GetFileName($ConfigPath)
    $project.SupportFiles = $support
    $project.IncludeDirs = $includeDirs
    $project.Defines = $defines
    $project.PlusArgs = @(Read-RtlPlusArguments $config 'plusArgs')
    $project.Parameters = Read-RtlParameters $config 'parameters'
    $project.Specification = $specification
    $project.RepairFiles = $config['repairFiles']
    $project.Simulator = Read-RtlSimulatorSettings $root $config
    $project.ConfigName = $configName
    $project.ConfigBytes = $bytes
    $project.Synthesis = if ($config.Contains('synthesis')) { Read-RtlSynthesisSettings $root $config['synthesis'] }
    $constraints = if ($project.Synthesis) { $project.Synthesis.constraintFiles }
    $project.InputFiles = @($compilationInputs + $support + $specification + $configName + $constraints |
        Where-Object { $_ } | Sort-Object -Unique)
    $project.Regressions = @(if ($config.Contains('regressions')) {
        Read-RtlNamedSuites $project $config['regressions'] 'regressions'
    })
    $project.Formal = if ($config.Contains('formal')) { Read-RtlFormalSettings $project $config['formal'] }
    $project.Cdc = if ($config.Contains('cdc')) { Read-RtlCdcSettings $project $config['cdc'] }
    $project.Lint = if ($config.Contains('lint')) { Read-RtlVerilatorSettings $project $config['lint'] }
    $project.Validation = @(Read-RtlValidationSuites $project $config)
    if ($project.Synthesis -and $config['synthesis'].Contains('netlistSimulation')) {
        $project.Synthesis.netlistSimulation = Read-RtlNetlistSimulationSettings $project $config['synthesis']['netlistSimulation']
    }
    $project.WaveformAcceptance = if ($config.Contains('waveformAcceptance')) {
        Read-RtlWaveformAcceptanceSettings $project $config['waveformAcceptance']
    }
    return $project
}

function Get-RtlBaselineFiles($Project) {
    $inputs = @(
        Get-RtlPublicFiles $Project
        foreach ($suite in $Project['Validation']) { $suite.InputFiles }
        if ($Project['WaveformAcceptance']) { $Project.WaveformAcceptance.observer }
    )
    return @($inputs | Sort-Object -Unique)
}

function Get-RtlInputDigest([string]$Root, [string[]]$InputFiles) {
    $entries = @(foreach ($file in $InputFiles) {
        $path = Join-Path $Root $file
        if (-not [IO.File]::Exists($path)) { return }
        "$file $((Get-FileHash -LiteralPath $path).Hash)"
    })
    $data = [Text.Encoding]::UTF8.GetBytes(($entries -join "`n"))
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($data))
}

function Copy-RtlInputs($Project, [string]$SourceRoot, [string]$DestinationRoot,
                        [switch]$WithValidation, [string[]]$Files) {
    $null = [IO.Directory]::CreateDirectory($DestinationRoot)
    $includeDirs = if ($WithValidation) {
        Get-RtlProjectSuites $Project | ForEach-Object { $_.IncludeDirs } | Select-Object -Unique
    } else { $Project.IncludeDirs }
    foreach ($dir in $includeDirs) {
        $null = [IO.Directory]::CreateDirectory((Join-Path $DestinationRoot $dir))
    }
    $inputs = if ($PSBoundParameters.ContainsKey('Files')) { $Files }
    elseif ($WithValidation) { Get-RtlBaselineFiles $Project }
    else { $Project.InputFiles }
    foreach ($relative in $inputs) {
        Assert-RtlCheckActive
        $destination = Join-Path $DestinationRoot $relative
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
        [IO.File]::Copy((Join-Path $SourceRoot $relative), $destination)
    }
}

function Write-RtlSnapshotBytes([string]$Path, [byte[]]$Bytes) {
    # File.Copy preserves the input's read-only attribute. Only the private
    # snapshot being overlaid needs to accept writes.
    $file=[IO.FileInfo]::new($Path)
    if ($file.Exists -and $file.IsReadOnly) { $file.IsReadOnly=$false }
    [IO.File]::WriteAllBytes($Path,$Bytes)
}

function Write-RtlFiles([string]$Root, [System.Collections.IDictionary]$Files) {
    foreach ($relative in $Files.Keys) {
        $path = Join-Path $Root $relative
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        Write-RtlSnapshotBytes $path $Files[$relative]
    }
}

function Assert-RtlCheckActive([string]$CancellationFile = $env:RTL_CHECK_CANCEL_FILE) {
    if ($CancellationFile -and [IO.File]::Exists($CancellationFile)) {
        throw [OperationCanceledException]::new('The RTL operation was cancelled before publication.')
    }
}

function New-RtlToolPath([string]$WorkingDirectory, [string]$AliasTarget = $WorkingDirectory, [switch]$AsciiPath, [switch]$PreferShortPath, [switch]$IcarusInstall) {
    $working = [IO.Path]::GetFullPath($WorkingDirectory)
    $path = @{ working = $working; execution = $working; junction = $null; target = $null }
    # Leave space for internal filenames. ModelSim 10.7 uses narrow work library paths,
    # and PDS can fail to start child tools from a non-ASCII directory.
    $unsafe = if ($IcarusInstall) { '[^a-zA-Z0-9_:.\\/+-]' } else { '[^\x00-\x7f]' }
    if ($IcarusInstall) { $AsciiPath = $true }
    $needsAscii = $AsciiPath -and $working -match $unsafe
    if (-not $IsWindows -or ($working.Length -lt 144 -and !$needsAscii -and !$PreferShortPath)) { return $path }
    $target = [IO.Path]::GetFullPath($AliasTarget)
    $relative = [IO.Path]::GetRelativePath($target, $working)
    if ([IO.Path]::IsPathRooted($relative) -or $relative -match '^\.\.(?:[/\\]|$)') {
        throw 'The native working directory must be inside the proposed alias target.'
    }
    if ($AsciiPath -and $relative -match $unsafe) {
        $target = $working
        $relative = '.'
    }
    $root = [IO.DirectoryInfo]::new([IO.Path]::GetTempPath())
    $roots = if ($AsciiPath) {
        while ($root -and $root.FullName -match $unsafe) { $root = $root.Parent }
        if ($root) { $root.FullName }
        Join-Path ([Environment]::GetFolderPath('Windows')) 'Temp'
    } else { $root.FullName }
    $lastFailure = $null
    foreach ($base in $roots | Select-Object -Unique) {
        if (![IO.Directory]::Exists($base) -or ($AsciiPath -and $base -match $unsafe)) { continue }
        $distance = [IO.Path]::GetRelativePath($target, $base)
        if (![IO.Path]::IsPathRooted($distance) -and $distance -notmatch '^\.\.(?:[/\\]|$)') { continue }
        $alias = Join-Path $base ('rtlw-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
        $execution = if ($relative -eq '.') { $alias } else { Join-Path $alias $relative }
        if (!$needsAscii -and $execution.Length -ge $working.Length) { continue }
        if (!$IcarusInstall) { $null = [IO.Directory]::CreateDirectory($target) }
        try { $junction = New-Item -ItemType Junction -Path $alias -Target $target -ErrorAction Stop }
        catch [UnauthorizedAccessException], [IO.IOException] { $lastFailure = $_; continue }
        $path.junction = $junction.FullName
        $path.target = $target
        $path.execution = $execution
        return $path
    }
    if ($lastFailure) { throw $lastFailure }
    if ($needsAscii) { throw 'No writable ASCII directory is available for the temporary EDA path.' }
    return $path
}

function Restore-RtlReportedToolPath($Process, $Path) {
    if ($Process -and $Path.junction) {
        $Process.executionDirectory = $Path.execution
        $Process.workingDirectory = $Path.working
    }
}

function Remove-RtlToolPath($Path) {
    if (-not $Path.junction) { return }
    $entry = Get-Item -LiteralPath $Path.junction
    if ($entry.LinkType -ne 'Junction' -or [IO.Path]::GetFullPath([string]$entry.Target) -ne $Path.target) {
        throw "The temporary EDA path changed before cleanup: $($Path.junction)"
    }
    [IO.Directory]::Delete($Path.junction, $false)
}

# Icarus writes the install path of system.vpi into the compiled image. Keep each
# alias until all simulations and replays in this invocation have finished.
$script:RtlIcarusInstalls = @{}
function Close-RtlIcarusInstalls {
    foreach ($alias in $script:RtlIcarusInstalls.Values) { Remove-RtlToolPath $alias }
    $script:RtlIcarusInstalls.Clear()
}

function Find-RtlExecutable([string]$Name) {
    $command = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) { throw "Executable '$Name' was not found. Add it to PATH." }
    return $command.Source
}

function Wait-RtlOperation([scriptblock]$Wait, [Diagnostics.Stopwatch]$Watch, [long]$DeadlineMs,
                           [string]$CancellationFile) {
    do {
        Assert-RtlCheckActive $CancellationFile
        $remainingMs = [int][Math]::Max(0, $DeadlineMs - $Watch.ElapsedMilliseconds)
        $waitMs = if ($CancellationFile) { [Math]::Min($remainingMs, 100) } else { $remainingMs }
        if (& $Wait $waitMs) { return $true }
    } while ($remainingMs -gt $waitMs)
    Assert-RtlCheckActive $CancellationFile
    return $false
}

function Enter-RtlInputLock {
    # Projects can share RTL files despite using different configuration directories.
    $mutex = [Threading.Mutex]::new($false, 'local-rtl-check-publication')
    $owned = $false
    try {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        try { $owned = Wait-RtlOperation { param($ms) $mutex.WaitOne($ms) } $watch 10000 $env:RTL_CHECK_CANCEL_FILE }
        catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { throw 'Another RTL operation is copying or publishing inputs. Try again.' }
        return $mutex
    }
    finally {
        if (-not $owned) { $mutex.Dispose() }
    }
}

function Exit-RtlInputLock([Threading.Mutex]$Mutex) {
    try { $Mutex.ReleaseMutex() }
    finally { $Mutex.Dispose() }
}

function Copy-RtlProjectBaseline($Project, [string]$DestinationRoot) {
    $mutex = Enter-RtlInputLock
    try {
        Copy-RtlInputs $Project $Project.Root $DestinationRoot -WithValidation
        Write-RtlSnapshotBytes (Join-Path $DestinationRoot $Project.ConfigName) $Project.ConfigBytes
    }
    finally { Exit-RtlInputLock $mutex }
}

function Stop-RtlChildProcess([Diagnostics.Process]$Process) {
    if (-not $Process.HasExited) {
        try { $Process.Kill($true) }
        catch [InvalidOperationException] { if (-not $Process.HasExited) { throw } }
    }
    if (-not $Process.WaitForExit(5000)) { throw 'Unable to stop the RTL child process.' }
}

function Invoke-RtlProcess([string]$Executable, [string[]]$Arguments, [string]$WorkingDirectory,
                           [string]$LogPrefix, [double]$TimeoutSeconds, [string]$InputText = '',
                           [System.Collections.IDictionary]$Environment) {
    $cancellationFile = $env:RTL_CHECK_CANCEL_FILE
    Assert-RtlCheckActive $cancellationFile
    $settings = [Diagnostics.ProcessStartInfo]::new($Executable)
    $settings.WorkingDirectory = $WorkingDirectory
    $settings.UseShellExecute = $false
    $settings.CreateNoWindow = $true
    $settings.RedirectStandardInput = $true
    $settings.RedirectStandardOutput = $true
    $settings.RedirectStandardError = $true
    $settings.StandardInputEncoding = [Text.UTF8Encoding]::new($false)
    foreach ($argument in $Arguments) { $settings.ArgumentList.Add($argument) }
    if ($Environment) {
        foreach ($key in $Environment.Keys) { $settings.Environment[$key] = $Environment[$key] }
    }

    $stdout = "$LogPrefix.stdout.log"
    $stderr = "$LogPrefix.stderr.log"
    $process = [Diagnostics.Process]::new()
    $process.StartInfo = $settings
    $outLog = [IO.File]::Create($stdout)
    $errLog = $null
    $captureTasks = $null
    $started = $false
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $limitMs = [long][Math]::Ceiling($TimeoutSeconds * 1000)
    try {
        $errLog = [IO.File]::Create($stderr)
        # Icarus 12 runs its helper programs through cmd without quoting the install root.
        # Alias the distribution (bin and lib together), keeping the original path in reports.
        if ($IsWindows -and $Executable -match '[\\/]bin[\\/](?:iverilog(?:-vpi)?|vvp)\.exe$' -and
            $Executable -match '[^a-zA-Z0-9_:.\\/+-]') {
            $distribution = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($Executable))
            if (!$script:RtlIcarusInstalls.ContainsKey($distribution)) {
                $script:RtlIcarusInstalls[$distribution] = New-RtlToolPath $distribution -IcarusInstall
            }
            $settings.FileName = Join-Path $script:RtlIcarusInstalls[$distribution].execution ('bin/' + [IO.Path]::GetFileName($Executable))
        }
        $started = $process.Start()
        $outTask = $process.StandardOutput.BaseStream.CopyToAsync($outLog)
        $errTask = $process.StandardError.BaseStream.CopyToAsync($errLog)
        $captureTasks = [Threading.Tasks.Task[]]@($outTask, $errTask)
        $inputWritten = $true
        if ($InputText) {
            $payload = [Text.Encoding]::UTF8.GetBytes($InputText)
            $inputWrite = $process.StandardInput.BaseStream.WriteAsync($payload, 0, $payload.Length)
            try {
                $inputWritten = Wait-RtlOperation { param($ms) $inputWrite.Wait($ms) } $watch $limitMs $cancellationFile
            }
            catch [AggregateException] {
                # A child that closes its input early can still report its exit code and diagnostics.
                if ($_.Exception.GetBaseException() -isnot [IO.IOException]) { throw }
            }
        }
        if ($inputWritten) { $process.StandardInput.Close() }

        $timedOut = -not $inputWritten -or -not (Wait-RtlOperation { param($ms) $process.WaitForExit($ms) } $watch $limitMs $cancellationFile)
        if ($timedOut) { Stop-RtlChildProcess $process }
        $drained = Wait-RtlOperation { param($ms) [Threading.Tasks.Task]::WaitAll($captureTasks, $ms) } $watch ($watch.ElapsedMilliseconds + 5000) $cancellationFile
        if (-not $drained) {
            throw "Could not finish collecting output from $Executable."
        }
        return [ordered]@{
            executable = $Executable
            arguments = $Arguments
            workingDirectory = $WorkingDirectory
            exitCode = if (-not $timedOut) { $process.ExitCode }
            timedOut = $timedOut
            elapsedMs = $watch.ElapsedMilliseconds
            stdout = $stdout
            stderr = $stderr
        }
    }
    catch [OperationCanceledException] {
        if ($started) { Stop-RtlChildProcess $process }
        if ($captureTasks) {
            try { $null = [Threading.Tasks.Task]::WaitAll($captureTasks, 1000) }
            catch [AggregateException] {
                # A reader may see a closed pipe after the child is stopped.
            }
        }
        throw
    }
    finally {
        if ($started -and -not $process.HasExited) {
            try { $process.Kill($true) } catch [InvalidOperationException] {}
        }
        $process.Dispose()
        $outLog.Dispose()
        if ($errLog) { $errLog.Dispose() }
    }
}

function Get-RtlDiagnosticInputFile([string]$File, [string]$WorkDirectory) {
    if (-not $File -or -not $WorkDirectory) { return }
    try {
        $path = [IO.Path]::GetFullPath($File, $WorkDirectory)
        $relative = [IO.Path]::GetRelativePath($WorkDirectory, $path).Replace('\', '/')
        if (-not [IO.Path]::IsPathRooted($relative) -and $relative -notmatch '^\.\.(?:/|$)') { $relative }
    }
    catch [ArgumentException] {}
    catch [NotSupportedException] {}
}

function Get-RtlIcarusCompileHint([string]$Message) {
    switch -Regex ($Message -replace '^error:\s*', '') {
        '^syntax error\b' {
            return @{ category = 'syntax'; inspection = 'Inspect the reported token and the preceding statement for an incomplete expression, delimiter, or block.' }
        }
        '^Include file .+ not found\b' {
            return @{ category = 'missing_include'; inspection = 'Check the include spelling, staged supportFiles, and includeDirs against the actual header location.' }
        }
        '^Unknown module type:' {
            return @{ category = 'unknown_module'; inspection = 'Match the instantiated module name to its declaration and check that its source or simulation model is in the compilation inputs.' }
        }
        '^Unable to bind (?:wire/reg/memory|parameter)\b' {
            return @{ category = 'unresolved_name'; inspection = 'Check the identifier spelling, declaration scope, and any conditional declaration in the named instance.' }
        }
        '^port\b.+\bis not a port of\b' {
            return @{ category = 'port_mismatch'; inspection = 'Compare the named connection on the instance with the port declaration in the module it instantiates.' }
        }
    }
}

function Get-RtlFirstError($Process, [string]$Stage, [string]$WorkDirectory) {
    $location = '(?:(?<file>.+?):(?<line>\d+):\s*)?'
    if ($Stage -eq 'compile') {
        $logs = @($Process.stderr, $Process.stdout)
        $pattern = '^\s*' + $location + '(?<message>(?:syntax error|error\b|fatal\b|sorry\b|Include file\b.*\bnot found\b).*)$'
    } else {
        $logs = @($Process.stdout, $Process.stderr)
        $pattern = '^\s*(?:ERROR|FATAL):\s*' + $location + '(?<message>.*)$'
    }
    $entry = Select-String -LiteralPath $logs -Pattern $pattern -CaseSensitive -List -Context 0,1 | Select-Object -First 1
    if (-not $entry) { return }
    $groups = $entry.Matches[0].Groups
    $file = if ($groups['file'].Success) { $groups['file'].Value }
    $simulationTime = $null
    $scope = $null
    if ($Stage -eq 'simulate' -and $entry.Context -and $entry.Context.PostContext) {
        $timeLine = [regex]::Match($entry.Context.PostContext[0], '^\s*Time:\s*(\d+)\s+Scope:\s*(.+?)\s*$')
        $parsed = [ulong]0
        if ($timeLine.Success -and [ulong]::TryParse($timeLine.Groups[1].Value, [ref]$parsed)) {
            $simulationTime = $parsed
            $scope = $timeLine.Groups[2].Value
        }
    }
    $first = [ordered]@{
        file = $file
        inputFile = Get-RtlDiagnosticInputFile $file $WorkDirectory
        line = if ($groups['line'].Success) { [int]$groups['line'].Value }
        simulationTime = $simulationTime
        scope = $scope
        message = $groups['message'].Value.Substring(0, [Math]::Min(2000, $groups['message'].Length))
        text = $entry.Line.Substring(0, [Math]::Min(2400, $entry.Line.Length))
        textHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($entry.Line)))
        log = $entry.Path
    }
    if ($Stage -eq 'compile' -and -not $Process.timedOut) {
        $hint = Get-RtlIcarusCompileHint $first.message
        if ($hint) { $first.compilerHint = $hint }
    }
    return $first
}

function Add-RtlIcarusErrorTimescale($FirstError, [string]$Program, [string]$WorkDirectory) {
    if (-not $FirstError -or $null -eq $FirstError.simulationTime) { return }
    # Native Time/Scope lines use the compiled program's global precision, independent of $timeformat.
    $artifact = [IO.Path]::GetFullPath($Program, $WorkDirectory)
    $header = Get-Content -LiteralPath $artifact -TotalCount 8 -ErrorAction SilentlyContinue |
        Select-String -Pattern '^:vpi_time_precision\s+(?<sign>[+-]?)\s*(?<exponent>[0-9]{1,2});\s*$' -CaseSensitive |
        Select-Object -First 1
    if (-not $header) { return }
    $groups = $header.Matches[0].Groups
    $exponent = [int]$groups['exponent'].Value
    if ($groups['sign'].Value -ceq '-') { $exponent = -$exponent }
    if ($exponent -lt -15 -or $exponent -gt 2) { return }
    $index = [int][Math]::Ceiling(-$exponent / 3.0)
    $unit = @('s','ms','us','ns','ps','fs')[$index]
    $multiple = @(1,10,100)[$exponent + 3*$index]
    $FirstError.simulationTimescale = "$multiple$unit"
    if ($multiple -eq 1) { $FirstError.simulationTimeUnit = $unit }
}

function Get-RtlDiagnostics($Process, [string]$Message, $FirstError) {
    $parts = @($Message)
    if ($FirstError) {
        $parts += $FirstError.text
        if ($FirstError['compilerHint']) {
            $parts += "RTL check hint [$($FirstError.compilerHint.category)] $($FirstError.compilerHint.inspection)"
        }
    }
    foreach ($path in @($Process.stdout, $Process.stderr)) {
        $tail = (Get-Content -LiteralPath $path -Tail 16 -Encoding utf8 |
            Where-Object { -not $FirstError -or $_ -cne $FirstError.text }) -join "`n"
        if ($tail.Length -gt 4000) { $tail = "...`n" + $tail.Substring($tail.Length - 4000) }
        if ($tail) { $parts += $tail }
    }
    return ($parts -join "`n")
}

function Add-RtlMemoryLoadFailure($Project, $Report, [string]$WorkDirectory, [switch]$CheckSupportFiles) {
    if (-not $Report.simulate -or $Report.timedOut -or $Report.status -eq 'error') { return }
    $pattern = if ($Report.engine -eq 'modelsim') {
        '^\s*(?:#\s*)?\*\*\s+(?:Warning|Error)(?: \([^)]+\))?:\s*\(vsim-7\)\s+Failed to open readmem file "(?<file>[^"]+)" in read mode\.\s*$'
    } else {
        '^\s*ERROR:\s+.+?:\d+:\s+\$readmem[hb]:\s+Unable to open (?<file>.+) for reading\.\s*$'
    }
    $entry = Select-String -LiteralPath @($Report.simulate.stdout, $Report.simulate.stderr) -Pattern $pattern -List |
        Select-Object -First 1
    if (-not $entry) { return }

    $filename = $entry.Matches[0].Groups['file'].Value
    $relative = if ($CheckSupportFiles -and $Project['Root'] -and -not [IO.Path]::IsPathRooted($filename)) {
        Get-RtlDiagnosticInputFile $filename $Project.Root
    }
    $missing = if ($relative -and $relative -cnotin $Project['InputFiles'] -and
        [IO.File]::Exists((Join-Path $Project.Root $relative)) -and -not [IO.File]::Exists((Join-Path $WorkDirectory $relative))) {
        $relative
    }
    $Report.memoryLoadFailure = [ordered]@{ file = $filename; missingSupportFile = $missing; text = $entry.Line.Trim(); log = $entry.Path }
    $Report.status = if ($missing) { 'error' } else { 'failed' }
    $message = if ($missing) {
        "Memory initialization file '$missing' exists in the project. List it in supportFiles for this simulation suite."
    } else { "Simulation could not read memory initialization file '$filename'." }
    if (-not $Report.firstError -or $Report.firstError.text -cne $Report.memoryLoadFailure.text) { $message += " $($Report.memoryLoadFailure.text)" }
    $Report.diagnostic = Get-RtlDiagnostics $Report.simulate $message $Report.firstError
}

function Get-RtlCompileArguments($Project, [string]$Program, [string[]]$AdditionalTops = @()) {
    $compileArgs = @('-g2012', '-grelative-include', '-Wall', '-s', $Project.Top, '-o', $Program)
    foreach ($top in $AdditionalTops) { $compileArgs += @('-s', $top) }
    foreach ($dir in $Project.IncludeDirs) { $compileArgs += @('-I', "./$dir") }
    foreach ($define in $Project.Defines) { $compileArgs += "-D$define" }
    $compileArgs += @(Get-RtlParameterArguments $Project "-P$($Project.Top).")
    $compileArgs += @(Get-RtlSimulationSourceArguments $Project)
    return $compileArgs
}

function Get-RtlParameterArguments($Project, [string]$Prefix) {
    foreach ($name in $Project['Parameters'].psbase.Keys) {
        $value = ConvertTo-RtlParameterLiteral $Project.Parameters[$name]
        "$Prefix$name=$value"
    }
}

function Get-RtlSimulationSourceArguments($Project) {
    foreach ($source in (@($Project['SimulationSources']) + $Project.Sources + $Project.Testbenches)) {
        if ($source) { "./$source" }
    }
}

function Get-RtlVvpArguments($Project, [string]$Program) {
    '-N'
    $Program
    foreach ($argument in $Project['PlusArgs']) { $argument }
}

function New-RtlCheckReport([string]$Engine) {
    return [ordered]@{
        engine = $Engine
        status = 'failed'
        stage = 'compile'
        exitCode = $null
        timedOut = $false
        firstError = $null
        diagnostic = $null
        compile = $null
        simulate = $null
        memoryLoadFailure = $null
        waveform = $null
        regressions = @()
        regressionsPassed = 0
        failedRegression = $null
        synthesis = $null
        fit = $null
        timing = $null
        netlist = $null
        formal = $null
    }
}

function Invoke-RtlIcarusCheck($Project, [string]$WorkDirectory, [string]$LogDirectory,
                              [string]$Compiler, [string]$Simulator, [int]$TimeoutSeconds,
                              [string[]]$AdditionalTops = @(), [string[]]$AdditionalSources = @(), [switch]$AssertionEvents, $WaveformSource) {
    $path = New-RtlToolPath $WorkDirectory $LogDirectory
    try {
        # Resolve the compiler output through the same working directory as the source files.
        $program = Join-Path $LogDirectory 'simulation.vvp'
        if ($path.junction) { $program = [IO.Path]::GetRelativePath($path.working, $program).Replace('\', '/') }
        $report = Invoke-RtlIcarusNative $Project $path.execution $LogDirectory $Compiler $Simulator $TimeoutSeconds `
            $program $AdditionalTops $AdditionalSources -AssertionEvents:$AssertionEvents -WaveformSource $WaveformSource
        Add-RtlUvmReport $report $path.execution -Required:([bool]$Project['RequireUvmSummary'])
        Restore-RtlReportedToolPath $report.compile $path
        Restore-RtlReportedToolPath $report.simulate $path
        return $report
    }
    finally { Remove-RtlToolPath $path }
}

function Invoke-RtlIcarusNative($Project, [string]$WorkDirectory, [string]$LogDirectory,
                               [string]$Compiler, [string]$Simulator, [int]$TimeoutSeconds,
                               [string]$Program, [string[]]$AdditionalTops, [string[]]$AdditionalSources, [switch]$AssertionEvents, $WaveformSource) {
    # Keep the output binary outside the sources and runtime data.
    $compileArgs = @(Get-RtlCompileArguments $Project $Program $AdditionalTops) + $AdditionalSources
    if ($AssertionEvents) { $compileArgs = @('-pfileline=1') + $compileArgs }
    $result = Invoke-RtlProcess $Compiler $compileArgs $WorkDirectory (Join-Path $LogDirectory 'compile') $TimeoutSeconds
    $report = New-RtlCheckReport 'icarus'
    $report.compile = $result
    $report.exitCode = $result.exitCode
    $report.timedOut = $result.timedOut
    if (-not $result.timedOut -and $Project['Parameters'] -and $Project.Parameters.psbase.Count) {
        $rejected = Select-String -LiteralPath @($result.stderr, $result.stdout) `
            -Pattern '\b(?:warning|error):\s*(?:parameter\b.+\bnot found in\b|Cannot override localparam\b)' -List |
            Select-Object -First 1
        if ($rejected) {
            $report.status = 'error'
            $report.firstError = Get-RtlFirstError $result 'compile' $WorkDirectory
            $report.diagnostic = Get-RtlDiagnostics $result "Icarus could not apply a top-level parameter. $($rejected.Line.Trim())" $report.firstError
            return $report
        }
    }
    if ($result.timedOut -or $result.exitCode -ne 0) {
        $message = if ($result.timedOut) { "Compilation timed out after $TimeoutSeconds s." } else { 'Compilation failed.' }
        $report.firstError = Get-RtlFirstError $result 'compile' $WorkDirectory
        $report.diagnostic = Get-RtlDiagnostics $result $message $report.firstError
        return $report
    }
    if ($Project.Testbenches.Count -eq 0) {
        $report.status = 'passed'
        return $report
    }

    if ($WaveformSource) {
        try {
            $WaveformSource.program = New-RtlWaveformSourceProgram $WaveformSource.plan $WaveformSource.locations $LogDirectory
            $Program = [IO.Path]::ChangeExtension($Program, 'sourced.vvp')
        } catch {
            # Still replay original assertions so invalid provenance has a diagnostic VCD.
            $WaveformSource.error = $_.Exception.Message
        }
    }
    $arguments = @(Get-RtlVvpArguments $Project $Program)
    if ($AssertionEvents) { $arguments = @('-M','../event-probe','-m','rtl_event') + $arguments }
    $result = Invoke-RtlProcess $Simulator $arguments $WorkDirectory (Join-Path $LogDirectory 'simulate') $TimeoutSeconds
    $report.stage = 'simulate'
    $report.simulate = $result
    $report.exitCode = $result.exitCode
    $report.timedOut = $result.timedOut
    $report.firstError = Get-RtlFirstError $result 'simulate' $WorkDirectory
    Add-RtlIcarusErrorTimescale $report.firstError $Program $WorkDirectory
    $message = if ($result.timedOut) {
        "Simulation timed out after $TimeoutSeconds s."
    } elseif ($result.exitCode -ne 0) {
        'Simulation failed.'
    } elseif ($report.firstError) {
        'Simulation reported an assertion error.'
    } elseif (-not (Select-String -LiteralPath $result.stdout -Pattern ('^' + [regex]::Escape($Project.PassMarker) + '$') -CaseSensitive -Quiet)) {
        "Simulation ended without the success line: $($Project.PassMarker)"
    }
    if ($message) {
        $report.diagnostic = Get-RtlDiagnostics $result $message $report.firstError
    } else {
        $report.status = 'passed'
    }
    return $report
}

function Invoke-RtlSimulationCheck($Project, [string]$WorkDirectory, [string]$LogDirectory,
                                   [string]$Compiler, [string]$Simulator, [int]$TimeoutSeconds,
                                   [string]$ReferenceRoot, [System.Collections.IDictionary]$Overrides) {
    $report = if ($Project['Simulator'] -and $Project.Simulator.engine -eq 'modelsim') {
        Invoke-RtlModelSimCheck $Project $WorkDirectory $LogDirectory $TimeoutSeconds -VcdName $Project['NativeVcd']
    } else {
        Invoke-RtlIcarusCheck $Project $WorkDirectory $LogDirectory $Compiler $Simulator $TimeoutSeconds
    }
    Add-RtlMemoryLoadFailure $Project $report $WorkDirectory -CheckSupportFiles:(-not $Overrides)
    if ($report.stage -eq 'simulate' -and $report.firstError) {
        $report.firstError.fromTestbench = $report.firstError.inputFile -cin $Project.Testbenches
    }
    if ($report.status -eq 'failed' -and $report.stage -eq 'simulate' -and $Project['Waveform'] -and -not $Project['NativeVcd']) {
        $report.waveform = Invoke-RtlFailureWaveform $Project $report $ReferenceRoot $Overrides $LogDirectory $Compiler $Simulator $TimeoutSeconds
    }
    return $report
}

function Invoke-RtlCheck($Project, [string]$WorkDirectory, [string]$LogDirectory,
                         [string]$Compiler, [string]$Simulator, [int]$TimeoutSeconds,
                         [string]$ReferenceRoot, [System.Collections.IDictionary]$Overrides) {
    $lint = if ($Project['Lint']) {
        Invoke-RtlVerilatorLint $Project $WorkDirectory $LogDirectory $TimeoutSeconds
    }
    if ($lint -and $lint.status -ne 'passed') {
        $report = New-RtlCheckReport $Project.Simulator.engine
        Set-RtlHardwareStage $report 'lint' $lint
        return $report
    }
    $report = Invoke-RtlSimulationCheck $Project $WorkDirectory $LogDirectory $Compiler $Simulator $TimeoutSeconds $ReferenceRoot $Overrides
    if ($lint) { $report['lint'] = $lint }
    if ($report.status -ne 'passed') { return $report }
    Invoke-RtlPublicRegressions $Project $report $LogDirectory $Compiler $Simulator $TimeoutSeconds $ReferenceRoot $Overrides
    if ($report.status -eq 'passed' -and $Project['Cdc']) {
        $cdc = Invoke-RtlCdcCheck $Project $ReferenceRoot $Overrides $LogDirectory $TimeoutSeconds
        Set-RtlHardwareStage $report 'cdc' $cdc
    }
    if ($report.status -eq 'passed') {
        Add-RtlSynthesisResult $Project $report $ReferenceRoot $Overrides $LogDirectory $TimeoutSeconds $Compiler $Simulator
    }
    if ($report.status -eq 'passed' -and $Project['Formal']) {
        $formal = Invoke-RtlFormalCheck $Project $ReferenceRoot $Overrides $LogDirectory $TimeoutSeconds
        if ($Project.Formal['replay']) {
            Add-RtlFormalReplay $Project $formal $WorkDirectory $LogDirectory $Compiler $Simulator $TimeoutSeconds
        }
        Set-RtlHardwareStage $report 'formal' $formal
    }
    return $report
}

function Invoke-RtlValidation($Project, $Summary, [string]$Baseline, [string]$Compiler, [string]$Simulator,
                              [int]$TimeoutSeconds, [System.Collections.IDictionary]$Files) {
    $suites = $Project.Validation
    if (-not $suites.Count) { return $true }

    Write-RtlProgress 'Running independent validation...' 'validation'
    $root = Join-Path $Summary.runDirectory 'validation'
    $named = if ($suites[0]['Id']) {
        [ordered]@{
            status = 'running'
            configuredCount = $suites.Count
            passedCount = 0
            failedCase = $null
            cases = [Collections.Generic.List[object]]::new()
        }
    }
    if ($named) { $Summary.validation = $named }

    for ($index = 0; $index -lt $suites.Count; $index++) {
        $suite = $suites[$index]
        $logs = if ($named) { Join-Path $root ('{0:D2}-{1}' -f ($index + 1), $suite.Id) } else { $root }
        $work = Join-Path $logs 'work'
        try {
            Copy-RtlInputs $suite $Baseline $work
            if ($Files) { Write-RtlFiles $work $Files }
            $check = Invoke-RtlSimulationCheck $suite $work $logs $Compiler $Simulator $TimeoutSeconds $Baseline $Files
        }
        catch [OperationCanceledException] {
            if ($named) { $named.status = 'cancelled' }
            throw
        }
        catch {
            if ($named) {
                $named.status = 'error'
                $named.failedCase = $suite.Id
            }
            throw
        }
        if ($named) {
            $named.cases.Add([ordered]@{ id = $suite.Id; check = $check })
        } else { $Summary.validation = $check }
        if ($check.status -eq 'passed') {
            if ($named) { $named.passedCount++ }
            continue
        }
        $diagnostic = $check.diagnostic
        if ($named) {
            $named.status = $check.status
            $named.failedCase = $suite.Id
            $diagnostic = "Independent validation '$($suite.Id)' failed. $diagnostic"
        }
        if ($check.status -eq 'error') { throw $diagnostic }
        $Summary.stopReason = 'validation_failed'
        Write-RtlProgress $diagnostic
        return $false
    }
    if ($named) { $named.status = 'passed' }
    return $true
}
