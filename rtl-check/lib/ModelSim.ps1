. (Join-Path $PSScriptRoot 'ModelSimAssertionEvents.ps1')

function Read-RtlSimulatorSettings([string]$Root, $Config, $Default = @{ engine = 'icarus' }) {
    if (-not $Config.Contains('simulator')) { return $Default }
    $settings = $Config['simulator']
    if ($settings -isnot [System.Collections.IDictionary] -or $settings['engine'] -cnotin @('icarus', 'modelsim')) {
        throw 'simulator.engine must be icarus or modelsim.'
    }
    foreach ($key in $settings.Keys) {
        if ($key -cne 'engine' -and ($key -cnotin @('binDirectory', 'libraries') -or $settings['engine'] -ne 'modelsim')) {
            throw "Unsupported simulator field '$key' for $($settings['engine'])."
        }
    }
    $bin = if ($settings.Contains('binDirectory')) {
        if ($settings['binDirectory'] -isnot [string] -or [string]::IsNullOrWhiteSpace($settings['binDirectory'])) {
            throw 'simulator.binDirectory must be a nonempty path to the ModelSim executable directory.'
        }
        [IO.Path]::GetFullPath($settings['binDirectory'], $Root)
    }
    if ($settings.Contains('libraries') -and $settings['libraries'] -isnot [array]) {
        throw 'simulator.libraries must be an ordered array of ModelSim library names or directory paths.'
    }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $libraries = @(foreach ($item in $settings['libraries']) {
        if ($item -isnot [string] -or [string]::IsNullOrWhiteSpace($item) -or $item -match '[\r\n\x00]') {
            throw 'Each simulator.libraries entry must be a nonempty library name or directory path.'
        }
        $library = if ($item -match '[/\\]') {
            $full = [IO.Path]::GetFullPath($item, $Root)
            if (-not [IO.Directory]::Exists($full)) { throw "ModelSim library directory not found: $full" }
            $full.Replace('\','/')
        } elseif ($item -cmatch '^[A-Za-z_][A-Za-z0-9_.$-]*$') { $item }
        else { throw "Invalid ModelSim library name: $item" }
        if (-not $seen.Add($library)) { throw "Duplicate ModelSim library: $library" }
        $library
    })
    return @{ engine = $settings['engine']; binDirectory = $bin; libraries = $libraries }
}

function Initialize-RtlModelSimTools($Settings) {
    $bin = $Settings.binDirectory
    if (-not $bin) { $bin = [IO.Path]::GetDirectoryName((Find-RtlExecutable 'vsim')) }
    foreach ($name in @('vlib', 'vlog', 'vsim')) {
        $file = if ($IsWindows) { "$name.exe" } else { $name }
        $path = Join-Path $bin $file
        if (-not [IO.File]::Exists($path)) { throw "ModelSim $name was not found in $bin." }
        $Settings[$name] = $path
    }
    $ini = Join-Path (Split-Path -Parent $bin) 'modelsim.ini'
    if (-not [IO.File]::Exists($ini)) { $ini = Join-Path $bin 'modelsim.ini' }
    if (-not [IO.File]::Exists($ini)) { throw "The ModelSim installation near $bin has no modelsim.ini." }
    $Settings.installationIni = $ini.Replace('\', '/')
}

function Get-RtlModelSimFirstError($Process, [string]$WorkDirectory) {
    $pattern = '^\s*(?:#\s*)?\*\*\s+(?:Error|Fatal)(?: \([^)]+\))?:\s*(?<detail>.*)$'
    $entry = Select-String -LiteralPath @($Process.stdout, $Process.stderr) -Pattern $pattern -List -Context 0,1 |
        Select-Object -First 1
    if (-not $entry) { return }
    $message = $entry.Matches[0].Groups['detail'].Value
    $file = $null
    $line = $null
    $time = $null
    $unit = $null
    $scope = $null
    $location = [regex]::Match($message, '^(?:\([a-z]+-\d+\)\s+)?"?(?<file>.+?)"?\((?<line>\d+)(?::\d+)?\):\s*')
    if ($location.Success) {
        $file = $location.Groups['file'].Value
        $line = [int]$location.Groups['line'].Value
    }
    if ($entry.Context -and $entry.Context.PostContext) {
        $next = $entry.Context.PostContext[0]
        $stamp = [regex]::Match($next, '^\s*#?\s*Time:\s*(?<time>\d+(?:\.\d+)?)\s*(?<unit>fs|ps|ns|us|ms|sec|s)\b')
        if ($stamp.Success) {
            $time = [decimal]::Parse($stamp.Groups['time'].Value, [Globalization.CultureInfo]::InvariantCulture)
            $unit = $stamp.Groups['unit'].Value
            $path = [regex]::Match($next, '\b(?:Scope|Instance):\s*(\S+)')
            if ($path.Success) { $scope = $path.Groups[1].Value }
            $position = [regex]::Match($next, '\bFile:\s*(.+?)\s+Line:\s*(\d+)\s*$')
            if ($position.Success) {
                $file = $position.Groups[1].Value.Trim('"')
                $line = [int]$position.Groups[2].Value
            }
        }
    }
    return [ordered]@{
        file = $file
        inputFile = Get-RtlDiagnosticInputFile $file $WorkDirectory
        line = $line
        simulationTime = $time
        simulationTimeUnit = $unit
        scope = $scope
        message = $message.Substring(0, [Math]::Min(2000, $message.Length))
        text = $entry.Line.Substring(0, [Math]::Min(2400, $entry.Line.Length))
        textHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($entry.Line)))
        log = $entry.Path
    }
}

function Get-RtlModelSimErrorCount($Process) {
    $line = Select-String -LiteralPath @($Process.stdout, $Process.stderr) -Pattern '^\s*(?:#\s*)?Errors:\s*(\d+),\s*Warnings:\s*\d+\s*$' |
        Select-Object -Last 1
    if ($line) { return [int]$line.Matches[0].Groups[1].Value }
}

function Test-RtlModelSimSetupFailure($FirstError) {
    $configuration = 'failed to open -modelsimini file'
    $licensing = '(?:(?:unable|failed|could not) to check\s*out\b[^\r\n]{0,80}\blicen[cs]e|licen[cs]e checkout fail|no valid licen[cs]e)'
    $library = '\(vlog-9\) Problem while writing token file'
    return $FirstError -and $FirstError.message -match "$configuration|$licensing|$library"
}

function Set-RtlModelSimFailure($Report, $Process, [string]$Status, [string]$Message) {
    $Report.status = $Status
    $Report.diagnostic = Get-RtlDiagnostics $Process $Message $Report.firstError
}

function Get-RtlModelSimLibraryArguments($Project) {
    foreach ($library in $Project.Simulator['libraries']) { '-L'; $library }
}

function Get-RtlModelSimCompileArguments($Project, [string]$Ini, [string[]]$ExtraSources) {
    '-modelsimini'; $Ini; '-sv'; '-work'; 'work'
    Get-RtlModelSimLibraryArguments $Project
    foreach ($dir in $Project.IncludeDirs) { "+incdir+./$dir" }
    foreach ($define in $Project.Defines) { '-define'; $define }
    Get-RtlSimulationSourceArguments $Project
    foreach ($source in $ExtraSources) { $source }
}

function Get-RtlModelSimRunArguments($Project, [string]$Ini, [string]$ScriptName, [string[]]$ExtraTops, [switch]$BatchReplay) {
    '-modelsimini'; $Ini
    if ($BatchReplay) { '-batch'; '-syncio' } else { '-c' }
    '-t'; 'fs'; '-onfinish'; 'stop'; '-lic_noqueue'
    Get-RtlModelSimLibraryArguments $Project
    if ($Project.Waveform -or $Project['InspectInstance']) { '-voptargs=+acc' }
    if ($Project['SdfAnnotation']) {
        $sdfOptions = @{minimum='-sdfmin';typical='-sdftyp';maximum='-sdfmax'}
        $sdfOptions[($Project.SdfAnnotation['selection'] ?? 'maximum')]
        '/' + $Project.SdfAnnotation.instance.Replace('.', '/') + '=' + $Project.SdfAnnotation.file
        '-sdfreport=' + $Project.SdfAnnotation.report
        '+sdf_verbose'
        '+ntc_warn'
    }
    Get-RtlParameterArguments $Project "-g/$($Project.Top)/"
    "work.$($Project.Top)"
    foreach ($top in $ExtraTops) { "work.$top" }
    '-do'; "do $ScriptName"
    if ($Project.Testbenches.Count) { foreach ($argument in $Project['PlusArgs']) { $argument } }
}

function Read-RtlModelSimParameters($Check) {
    $values = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $process = $Check['simulate'] ?? $Check['elaborate']
    if (-not $process -or -not $Check['parameterInspection']) { return $values }
    $marker = [regex]::Escape($Check.parameterInspection)
    foreach ($line in [IO.File]::ReadLines($process.stdout)) {
        if ($line -cnotmatch "^$marker\|(?<name>[A-Za-z_][A-Za-z0-9_`$]*)\|(?<bits>[01xz]+)\|(?<type>[^|]+)$") { continue }
        $name = $Matches.name
        if ($values.Contains($name)) { throw "ModelSim reported parameter '$name' more than once." }
        $values.Add($name, [ordered]@{ bits = $Matches.bits; description = $Matches.type })
    }
    return $values
}

function Invoke-RtlModelSimCheck($Project, [string]$WorkDirectory, [string]$LogDirectory, [int]$TimeoutSeconds,
                                [string]$VcdName = '', [string[]]$ExtraTops, [string[]]$ExtraSources, [switch]$CaptureEnd,
                                [string[]]$AssertionCommands, [switch]$DebugDataflow, [string]$InterfaceTop,
                                [string]$AssertionFinish = 'rtl_event_finish_startup', [switch]$PreferBatchReplay) {
    # Dataflow optimization writes nested debug database paths on Windows.
    $path = New-RtlToolPath $WorkDirectory ([IO.Path]::GetDirectoryName($LogDirectory)) -AsciiPath -PreferShortPath:$DebugDataflow
    try {
        $report = Invoke-RtlModelSimNative $Project $path.execution $LogDirectory $TimeoutSeconds $VcdName $ExtraTops $ExtraSources `
            -CaptureEnd:$CaptureEnd -AssertionCommands $AssertionCommands -DebugDataflow:$DebugDataflow -InterfaceTop $InterfaceTop `
            -AssertionFinish $AssertionFinish -PreferBatchReplay:$PreferBatchReplay
        if ($InterfaceTop) {
            if ($report['interfacePath']) { $report.interfacePath = Join-Path $WorkDirectory ([IO.Path]::GetFileName($report.interfacePath)) }
        } else {
            Add-RtlUvmReport $report $path.execution -Required:([bool]$Project['RequireUvmSummary'])
        }
        foreach ($step in @('library', 'compile', 'elaborate', 'simulate', 'wlfConversion', 'interfaceExport')) {
            Restore-RtlReportedToolPath $report[$step] $path
        }
        return $report
    }
    finally { Remove-RtlToolPath $path }
}

function Invoke-RtlModelSimNative($Project, [string]$WorkDirectory, [string]$LogDirectory, [int]$TimeoutSeconds,
                                 [string]$VcdName, [string[]]$ExtraTops, [string[]]$ExtraSources, [switch]$CaptureEnd,
                                 [string[]]$AssertionCommands, [switch]$DebugDataflow, [string]$InterfaceTop,
                                 [string]$AssertionFinish, [switch]$PreferBatchReplay) {
    $settings = $Project.Simulator
    $report = New-RtlCheckReport 'modelsim'
    $report.library = $null
    $report.elaborate = $null
    $id = [guid]::NewGuid().ToString('N')
    $library = "rtlcheck_$id"
    $ini = "$library.ini"
    $config = @('[Library]', "work = $library", "others = $($settings.installationIni)")
    [IO.File]::WriteAllLines((Join-Path $WorkDirectory $ini), [string[]]$config)

    # The Windows simulator also uses its temporary directory for transcript I/O.
    $nativeEnvironment = if ($IsWindows -and ($env:TEMP -match '[^\x00-\x7f]' -or $env:TMP -match '[^\x00-\x7f]')) {
        $report.nativeTempDirectory = [IO.Directory]::CreateDirectory((Join-Path $WorkDirectory "$library.tmp")).FullName
        @{ TEMP=$report.nativeTempDirectory; TMP=$report.nativeTempDirectory }
    }
    $process = Invoke-RtlProcess $settings.vlib @($library) $WorkDirectory (Join-Path $LogDirectory 'vlib') $TimeoutSeconds -Environment $nativeEnvironment
    $report.library = $process
    $report.exitCode = $process.exitCode
    $report.timedOut = $process.timedOut
    if ($process.timedOut -or $process.exitCode -ne 0 -or -not [IO.Directory]::Exists((Join-Path $WorkDirectory $library))) {
        $report.firstError = Get-RtlModelSimFirstError $process $WorkDirectory
        Set-RtlModelSimFailure $report $process 'error' 'ModelSim could not initialize the isolated work library.'
        return $report
    }

    $arguments = @(Get-RtlModelSimCompileArguments $Project $ini $ExtraSources)
    if ($AssertionCommands) { $arguments = @('-linedebug') + $arguments }
    $process = Invoke-RtlProcess $settings.vlog $arguments $WorkDirectory (Join-Path $LogDirectory 'compile') $TimeoutSeconds -Environment $nativeEnvironment
    $report.compile = $process
    $report.exitCode = $process.exitCode
    $report.timedOut = $process.timedOut
    $report.firstError = Get-RtlModelSimFirstError $process $WorkDirectory
    $errorCount = Get-RtlModelSimErrorCount $process
    if ($process.timedOut) {
        Set-RtlModelSimFailure $report $process 'failed' "ModelSim compilation timed out after $TimeoutSeconds s."
        return $report
    }
    if (Test-RtlModelSimSetupFailure $report.firstError) {
        Set-RtlModelSimFailure $report $process 'error' 'ModelSim could not use its work library, configuration or license.'
        return $report
    }
    if (($Project['RequireUvmSummary'] -or $settings['libraries']) -and $report.firstError -and
        $report.firstError.inputFile -cin $Project.Testbenches -and $report.firstError.message -match 'Could not find the package \(uvm_pkg\)') {
        Set-RtlModelSimFailure $report $process 'error' 'The testbench could not import uvm_pkg. Check simulator.libraries or simulationSources.'
        return $report
    }
    if ($null -eq $errorCount) {
        Set-RtlModelSimFailure $report $process 'error' 'ModelSim did not return a conclusive compiler result.'
        return $report
    }
    if ($process.exitCode -ne 0 -or $report.firstError -or $errorCount -ne 0) {
        Set-RtlModelSimFailure $report $process 'failed' 'ModelSim compilation failed.'
        return $report
    }

    if ($InterfaceTop) {
        # vlog exports the interface from the already compiled work library.
        $file = "$library-interface.xml"
        $arguments = @('-modelsimini', $ini, '-work', 'work', '-gen_xml', $InterfaceTop, $file)
        $process = Invoke-RtlProcess $settings.vlog $arguments $WorkDirectory (Join-Path $LogDirectory 'interface') $TimeoutSeconds -Environment $nativeEnvironment
        $report.interfaceExport = $process
        $report.interfacePath = Join-Path $WorkDirectory $file
        $report.exitCode = $process.exitCode
        $report.timedOut = $process.timedOut
        $report.firstError = Get-RtlModelSimFirstError $process $WorkDirectory
        if ($process.timedOut -or $process.exitCode -ne 0 -or $report.firstError -or
            -not [IO.File]::Exists($report.interfacePath)) {
            Set-RtlModelSimFailure $report $process 'error' "ModelSim could not export the interface for '$InterfaceTop'."
            return $report
        }
        if (-not $Project['InspectParameters']) {
            $report.status = 'passed'
            return $report
        }
    }

    $simulate = $Project.Testbenches.Count -gt 0 -and -not $Project['ElaborateOnly']
    $started = "RTL_CHECK_MODELSIM_LOADED_$id"
    $completed = "RTL_CHECK_MODELSIM_DONE_$id"
    $startupWave = "RTL_CHECK_MODELSIM_STARTUP_WAVE_$id"
    $startupWlfName = "$library-startup.wlf"
    $scriptName = "$library.do"
    $commands = @('onerror {quit -force -code 2}', 'onbreak {resume}', "puts {$started}")
    $instance = $Project['InspectInstance']
    if ($instance) {
        $marker = "RTL_CHECK_MODELSIM_INSTANCE_$id"
        $report.instanceInspection = $marker
        $instancePath = '/' + $instance.Replace('.', '/')
        $commands += @("puts {$marker begin}", "describe {$instancePath}", "puts {$marker end}")
        if ($Project['InspectParameters']) {
            $report.parameterInspection = "RTL_CHECK_MODELSIM_PARAMETER_$id"
            foreach ($name in $Project.InspectParameters) {
                $parameterPath = "$instancePath/$name"
                $commands += @(
                    "set rtl_bits [string tolower [examine -radix binary {$parameterPath}]]"
                    "set rtl_type [string trim [describe {$parameterPath}]]"
                    ('puts [format {%s|%s|%s|%s} {' + $report.parameterInspection + '} {' + $name + '} $rtl_bits $rtl_type]')
                )
                $expected = if ($Project['ExpectedParameters']) { $Project.ExpectedParameters[$name] }
                if ($expected) {
                    $commands += 'if {$rtl_bits ne {' + $expected.bits + '} || $rtl_type ne {' + $expected.description + '}} {quit -force -code 3}'
                }
            }
        }
    }
    if ($VcdName) {
        $commands += @("vcd file {$VcdName}", 'vcd limit 33554432')
        $nativeSignals = @($Project.Waveform.signals | ForEach-Object { '/' + $_.Replace('.', '/') })
        foreach ($signal in $nativeSignals) {
            $commands += if ($Project['NativeVcd']) { "if {[llength [find signals {$signal}]]} {vcd add {$signal}}" } else { "vcd add {$signal}" }
        }
        if ($Project['NativeVcdPins']) {
            foreach ($signal in $Project.NativeVcdPins.Values) {
                if (-not $signal) { continue }
                $commands += @(('set rtlcheck_timing_pin ' + (ConvertTo-RtlModelSimTclString $signal)),
                    'if {[llength [find signals $rtlcheck_timing_pin]] == 1} {vcd add $rtlcheck_timing_pin}')
            }
        }
    }
    if ($AssertionCommands) {
        $commands += @("set rtl_event_vcd {$VcdName}", "set rtl_event_startup_list {$VcdName.startup.lst}") + $AssertionCommands + @(
            'run -all', $AssertionFinish)
    } elseif ($simulate) { $commands += 'run -all' }
    if ($VcdName) {
        if ($CaptureEnd -and $AssertionCommands) {
            $signalList = $nativeSignals -join ' '
            $commands += @('if {$now == 0} {', "    rtl_event_log_startup_wave {$signalList}",
                "    puts {$startupWave}", '} else {vcd checkpoint}')
        } elseif ($CaptureEnd) { $commands += 'vcd checkpoint' }
        $commands += 'vcd flush'
    }
    $commands += @("puts {$completed}", 'quit -force -code 0')
    [IO.File]::WriteAllLines((Join-Path $WorkDirectory $scriptName), [string[]]$commands)

    $batchReplay = $false
    if ($PreferBatchReplay) {
        $options = Invoke-RtlProcess $settings.vsim @('-help') $WorkDirectory (Join-Path $LogDirectory 'vsim-options') `
            ([Math]::Min(5,$TimeoutSeconds)) -Environment $nativeEnvironment
        $logs = @($options.stdout,$options.stderr)
        # Keep the console's I/O synchronization during the batch replay.
        $batchReplay = !$options.timedOut -and $options.exitCode -eq 0 -and
            (Select-String -LiteralPath $logs -Pattern '^\s*-batch\s' -CaseSensitive -Quiet) -and
            (Select-String -LiteralPath $logs -Pattern '^\s*-syncio\s' -CaseSensitive -Quiet)
        $report.modelsimReplayMode = if ($batchReplay) { 'batch' } else { 'console' }
    }
    $arguments = @(Get-RtlModelSimRunArguments $Project $ini $scriptName $ExtraTops -BatchReplay:$batchReplay)
    if ($CaptureEnd -and $AssertionCommands) { $arguments = @('-wlf', $startupWlfName) + $arguments }
    if ($DebugDataflow) { $arguments = @('-debugdb') + $arguments }
    $logName = if ($simulate) { 'simulate' } else { 'elaborate' }
    $process = Invoke-RtlProcess $settings.vsim $arguments $WorkDirectory (Join-Path $LogDirectory $logName) $TimeoutSeconds -Environment $nativeEnvironment
    $report.exitCode = $process.exitCode
    $report.timedOut = $process.timedOut
    $loaded = Select-String -LiteralPath $process.stdout -Pattern ("^" + $started + '$') -CaseSensitive -Quiet
    if ($simulate -and $loaded) {
        $report.stage = 'simulate'
        $report.simulate = $process
    } else {
        $report.elaborate = $process
    }
    $report.firstError = Get-RtlModelSimFirstError $process $WorkDirectory
    $errorCount = Get-RtlModelSimErrorCount $process
    $rejected = if (-not $process.timedOut -and $Project['Parameters'] -and $Project.Parameters.psbase.Count) {
        Select-String -LiteralPath @($process.stdout, $process.stderr) `
            -Pattern '\*\*\s+(?:Warning|Error)(?: \([^)]+\))?:\s*\((?:vsim|vopt)-3040\)\s+Vopt command line generic/parameter\b.+\bnot found in design' -List |
            Select-Object -First 1
    }
    if ($process.timedOut) {
        Set-RtlModelSimFailure $report $process 'failed' "ModelSim $($report.stage) timed out after $TimeoutSeconds s."
    } elseif ($rejected) {
        Set-RtlModelSimFailure $report $process 'error' "ModelSim could not apply a top-level parameter. $($rejected.Line.Trim())"
    } elseif (-not $loaded -and (Test-RtlModelSimSetupFailure $report.firstError)) {
        Set-RtlModelSimFailure $report $process 'error' 'ModelSim could not use its configuration or license.'
    } elseif (-not $loaded -and ($report.firstError -or $errorCount -gt 0)) {
        Set-RtlModelSimFailure $report $process 'failed' 'ModelSim could not elaborate the requested design hierarchy.'
    } elseif ($report.firstError -or $errorCount -gt 0) {
        Set-RtlModelSimFailure $report $process 'failed' 'ModelSim reported a simulation error.'
    } elseif ($simulate -and (Select-String -LiteralPath $process.stdout -Pattern '^\s*#\s*\*\*\s+Note:\s+\$stop\b' -Quiet)) {
        Set-RtlModelSimFailure $report $process 'failed' 'Simulation encountered an explicit $stop.'
    } elseif (-not $loaded -or $process.exitCode -ne 0 -or $null -eq $errorCount -or
              -not (Select-String -LiteralPath $process.stdout -Pattern ("^" + $completed + '$') -CaseSensitive -Quiet)) {
        Set-RtlModelSimFailure $report $process 'error' 'ModelSim did not return a conclusive run result.'
    } elseif ($simulate -and -not (Select-String -LiteralPath $process.stdout -Pattern ('^# ' + [regex]::Escape($Project.PassMarker) + '$') -CaseSensitive -Quiet)) {
        Set-RtlModelSimFailure $report $process 'failed' "Simulation ended without the success line: $($Project.PassMarker)"
    } else {
        $report.status = 'passed'
    }
    if ($report.status -ceq 'passed' -and $CaptureEnd -and $AssertionCommands -and
        (Select-String -LiteralPath $process.stdout -Pattern ("^$startupWave" + '$') -CaseSensitive -Quiet)) {
        # At a time-zero-only finish, ModelSim leaves the native VCD header open.
        $tool = if ($IsWindows) { 'wlf2vcd.exe' } else { 'wlf2vcd' }
        $executable = Join-Path (Split-Path -Parent $settings.vsim) $tool
        $vcdFromWlf = "$library-startup.vcd"
        if (![IO.File]::Exists($executable) -or ![IO.File]::Exists((Join-Path $WorkDirectory $startupWlfName))) {
            $report.wlfConversionError = 'The ModelSim tick-zero replay requires its native WLF file and wlf2vcd.'
        } else {
            $conversion = Invoke-RtlProcess $executable @('-o',$vcdFromWlf,$startupWlfName) $WorkDirectory `
                (Join-Path $LogDirectory 'wlf2vcd') $TimeoutSeconds -Environment $nativeEnvironment
            $report.wlfConversion = $conversion
            if ($conversion.timedOut -or $conversion.exitCode -ne 0 -or ![IO.File]::Exists((Join-Path $WorkDirectory $vcdFromWlf))) {
                $report.wlfConversionError = Get-RtlDiagnostics $conversion 'Could not export the ModelSim startup WLF to VCD.'
            } else { $report.startupVcd = $vcdFromWlf }
        }
    }
    return $report
}
