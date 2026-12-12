function Read-RtlRoutedSdfHeader([string]$Path, [string]$Top, [string]$Vendor, [string]$Device) {
    $header = [ordered]@{ design=$null; timescale=$null; corner=$null }
    $delayFile = $false
    $cell = $false
    $reportedVendor = $null
    $part = $null
    $process = $null
    foreach ($line in [IO.File]::ReadLines($Path)) {
        if ($Vendor -ceq 'PDS' -and $line -match '^\s*//\s*(Slow|Fast|Typical) Corner\s*$') { $header.corner = $Matches[1].ToLowerInvariant() }
        elseif ($line -cmatch '^\s*//\s*Part Number:\s*(\S+)\s*$') { $part = $Matches[1] }
        elseif ($line -cmatch '^\s*\(\s*VENDOR\s+"([^"]+)"\s*\)\s*$') { $reportedVendor = $Matches[1] }
        elseif ($line -cmatch '^\s*\(\s*PROCESS\s+"([^"]+)"\s*\)\s*$') { $process = $Matches[1] }
        elseif ($line -cmatch '^\s*\(\s*DELAYFILE\s*$') { $delayFile = $true }
        elseif ($line -cmatch '^\s*\(\s*DESIGN\s+"([^"]+)"\s*\)\s*$') { $header.design = $Matches[1] }
        elseif ($line -cmatch '^\s*\(\s*TIMESCALE\s+(1|10|100)\s*(fs|ps|ns|us|ms|s)\s*\)\s*$') { $header.timescale = $Matches[1] + $Matches[2] }
        elseif ($line -cmatch '^\s*\(\s*CELL(?:\s|$)') { $cell = $true; break }
    }
    if (-not $delayFile -or -not $cell -or $header.design -cne $Top -or -not $header.timescale) {
        throw "The $Vendor SDF header must identify '$Top', a timescale, and a routed cell."
    }
    if ($Vendor -ceq 'Gowin') {
        if ($reportedVendor -cne 'Gowin' -or $part -ne $Device -or -not $process) {
            throw "The Gowin SDF header must identify part '$Device' and its process triplet. Reported part '$part'."
        }
        $header.part = $part
        $header.process = $process
    }
    return $header
}

function Read-RtlGowinSdfHeader([string]$Path, [string]$Top, [string]$Device) {
    Read-RtlRoutedSdfHeader $Path $Top 'Gowin' $Device
}

function Add-RtlRoutedSdfInput($Result, [string]$Top, [string]$Instance, [string]$Logs,
                                [string]$Vendor, [string]$Device, [string]$Selection = 'maximum') {
    $export = $Result['exportedSdfPath']
    $Result.sdf = [ordered]@{ status='pending'; instance=$Instance; selection=$Selection; actualSelection=$null; path=$null; sha256=$null;
        design=$null; timescale=$null; corner=$null; log=$null; coverageReport=$null; diagnostics=@() }
    $sdf = $Result.sdf
    if (-not $export -or -not [IO.File]::Exists($export) -or [IO.FileInfo]::new($export).Length -eq 0) {
        $sdf.status = 'missing'
        Set-RtlHardwareGateFailure $Result 'error' 'netlist_sdf_missing' "$Vendor did not produce the routed SDF file."
        return
    }
    $path = Join-Path $Logs ($Vendor.ToLowerInvariant() + '-timing.sdf')
    [IO.File]::Copy($export, $path)
    $sdf.path = $path
    $sdf.sha256 = (Get-FileHash -LiteralPath $path).Hash
    if ((Get-FileHash -LiteralPath $export).Hash -cne $sdf.sha256) {
        $sdf.status = 'input_changed'
        Set-RtlHardwareGateFailure $Result 'error' 'netlist_input_changed' 'The exported SDF changed during staging.'
        return
    }
    try {
        $header = if ($Vendor -ceq 'Quartus') { Read-RtlQuartusSdfHeader $path $Top $Device }
            else { Read-RtlRoutedSdfHeader $path $Top $Vendor $Device }
    }
    catch {
        $sdf.status = 'invalid'
        Set-RtlHardwareGateFailure $Result 'error' 'netlist_sdf_invalid' $_.Exception.Message
        return
    }
    foreach ($field in $header.Keys) { $sdf[$field] = $header[$field] }
    if ($Result['requestedCorner'] -and $header.corner -cne $Result.requestedCorner) {
        $sdf.status = 'wrong_corner'
        $reported = if ($header.corner) { $header.corner } else { 'unknown' }
        Set-RtlHardwareGateFailure $Result 'error' 'netlist_sdf_corner_mismatch' "The SDF header reports '$reported' for the requested '$($Result.requestedCorner)' corner."
    }
}

function Add-RtlPangoSdfInput($Result, [string]$Top, [string]$Instance, [string]$Logs) {
    Add-RtlRoutedSdfInput $Result $Top $Instance $Logs 'PDS'
}

function Remove-RtlEmbeddedSdf([string]$Netlist, [string]$ExportedSdf, [string]$Vendor, [switch]$Required) {
    # Use ModelSim's scoped command line to apply the SDF once to the chosen DUT.
    $file = [regex]::Escape([IO.Path]::GetFileName($ExportedSdf))
    $statement = [regex]::new('(?m)^[ \t]*initial[ \t]+\$sdf_annotate\([ \t]*"' + $file + '"[ \t]*\);[ \t]*\r?\n')
    if ($Required -and $statement.Matches($Netlist).Count -ne 1) {
        throw "The $Vendor netlist must contain one annotation for '$([IO.Path]::GetFileName($ExportedSdf))'."
    }
    $text = $statement.Replace($Netlist, '', 1)
    if ($text -cmatch '\$sdf_annotate\s*\(') { throw "The $Vendor netlist contains an unexpected embedded SDF annotation." }
    return $text
}

function Confirm-RtlSdfAnnotation($Result, $Check, [string]$Logs) {
    $sdf = $Result.sdf
    $selection = $sdf['selection'] ?? 'maximum'
    $process = $Check['simulate'] ?? $Check['elaborate']
    $sdf.log = $process.stdout
    $apply = 0
    $selected = 0
    $reportedSelection = $null
    $success = 0
    $wrongTarget = $false
    $ran = $false
    $marker = "$($Check['instanceInspection']) begin"
    $diagnostics = [Collections.Generic.List[object]]::new()
    $blocking = $false
    foreach ($log in $process.stdout, $process.stderr) {
        foreach ($line in [IO.File]::ReadLines($log)) {
            if ($line -ceq $marker) { $ran = $true }
            if ($line -cmatch '^# Applying SDF file "([^"]+)" to instance "([^"]+)"\.\s*$') {
                $file = $Matches[1]
                $instance = $Matches[2].TrimStart('/').Replace('/', '.')
                if ($ran -or $instance -cne $sdf.instance -or -not (Test-RtlNetlistSource $file $sdf.path $process)) { $wrongTarget = $true }
                else { $apply++ }
            } elseif ($line -cmatch '^# Reading (minimum|typical|maximum) timing from compiled SDF file "([^"]+)"\.\s*$') {
                $reported = $Matches[1]
                if ($ran -or -not (Test-RtlNetlistSource $Matches[2] $sdf.path $process)) { $wrongTarget = $true }
                else { $selected++; $reportedSelection = $reported }
            } elseif ($line -cmatch '^# \*\* Note: \(vsim-3587\) SDF Backannotation Successfully Completed\.\s*$') {
                if ($ran) { $wrongTarget = $true } else { $success++ }
            } elseif ($line -match '^\s*(?:#\s*)?\*\*\s+(?<level>Warning|Error|Fatal)(?: \([^)]+\))?:\s*\((?<code>vsim-SDF-\d+|vsim-8756)\)\s*(?<text>.*)$') {
                $diagnostics.Add([ordered]@{ severity=$Matches.level; code=$Matches.code; text=$Matches.text })
                if ($Matches.code -ne 'vsim-8756' -or $Matches.level -ne 'Warning') { $blocking = $true }
            }
        }
    }
    $sdf.diagnostics = $diagnostics.ToArray()
    $sdf.actualSelection = if ($selected -eq 1) { $reportedSelection }
    $coverage = Join-Path $Logs 'sdf-report.txt'
    if ([IO.File]::Exists($coverage)) { $sdf.coverageReport = $coverage }
    # ModelSim can log the same target while loading instances and while annotating.
    if ($apply -eq 0 -or $sdf.actualSelection -cne $selection -or $success -ne 1 -or $wrongTarget -or $blocking) {
        $sdf.status = 'failed'
        $Result.status = 'error'
        $Result.reason = 'netlist_sdf_annotation_error'
        $message = "ModelSim did not verify $selection-delay SDF annotation for '$($sdf.instance)' before the public run."
        $Result.diagnostic = Get-RtlDiagnostics $process $message $Check.firstError
        return
    }
    $sdf.status = 'applied'
}

function Confirm-RtlPangoSdfAnnotation($Result, $Check, [string]$Logs) {
    Confirm-RtlSdfAnnotation $Result $Check $Logs
}

function Add-RtlPangoSdfWaveform($Result, $Check, $Settings, [string]$Logs) {
    Add-RtlSdfWaveform $Result $Check $Settings $Logs
}

function Select-RtlSdfRun($Runs) {
    $selected = $Runs | Where-Object status -CEQ 'error' | Select-Object -First 1
    if (-not $selected) { $selected = $Runs | Where-Object status -CNE 'passed' | Select-Object -First 1 }
    if (-not $selected) { $selected = $Runs[0] }
    return @{} + $selected
}

function Invoke-RtlSdfReplay($Context, $Job, [Diagnostics.Stopwatch]$Clock) {
    Assert-RtlCheckActive
    $started = $Clock.ElapsedMilliseconds
    $result = Invoke-RtlNetlistSimulation $Context.project $Context.report $Context.build $Context.reference $Context.logs `
        $Context.timeout $Context.compiler $Context.simulator $Job.export "netlist/$($Job.name)" $Job.selection $Job['publicCase']
    return [ordered]@{ index=$Job.index; result=$result; error=$null
        window=[ordered]@{ name=$Job.name; startMs=$started; endMs=$Clock.ElapsedMilliseconds } }
}

function Invoke-RtlSdfReplays($Project, $Report, [string]$Build, [string]$ReferenceRoot, [string]$LogDirectory,
                              [int]$TimeoutSeconds, [string]$Compiler, [string]$Simulator, [object[]]$Jobs, [string]$ResultField) {
    $settings = $Project.Synthesis.netlistSimulation
    $sdfCases = $settings['sdfCases']
    if ($sdfCases) {
        $index = 0
        $Jobs = @(foreach ($id in $sdfCases.Keys) {
            foreach ($job in $Jobs) {
                @{index=$index; name="$id/$($job.name)"; selection=$job.selection; publicCase=@{id=$id;instance=$sdfCases[$id]}
                    export=if ($job.export) { @{} + $job.export }}
                $index++
            }
        })
    }
    $parallelism = $settings['parallelism'] ?? 1
    $workers = [Math]::Min($parallelism, $Jobs.Count)
    $context = @{ project=$Project; report=$Report; build=$Build; reference=$ReferenceRoot; logs=$LogDirectory
        timeout=$TimeoutSeconds; compiler=$Compiler; simulator=$Simulator }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $completed = if ($workers -eq 1) {
        foreach ($job in $Jobs) { Invoke-RtlSdfReplay $context $job $clock }
    } else {
        Write-RtlProgress "Running up to $workers ModelSim SDF replays concurrently..." 'netlist'
        $library = Join-Path $PSScriptRoot 'Check.ps1'
        # Restore local dictionaries in each runspace so PowerShell's parameter adapters have no shared objects.
        $inputJson = ConvertTo-Json -InputObject $context -Compress -Depth 100
        $requests = @(foreach ($job in $Jobs) { ConvertTo-Json -InputObject $job -Compress -Depth 100 })
        $results = @($requests | ForEach-Object -ThrottleLimit $workers -Parallel {
            $ErrorActionPreference = 'Stop'
            Set-StrictMode -Version 3.0
            $index = -1
            try {
                $job = ConvertFrom-Json -InputObject $_ -AsHashtable
                $index = $job.index
                . $using:library
                function Write-RtlProgress {}
                $inputs = ConvertFrom-Json -InputObject $using:inputJson -AsHashtable
                Invoke-RtlSdfReplay $inputs $job $using:clock
            } catch {
                [ordered]@{ index=$index; error=$_ }
            }
        })
        Assert-RtlCheckActive
        if ($results.Count -ne $Jobs.Count) { throw 'ModelSim did not return one result for each scheduled SDF replay.' }
        $results | Sort-Object { $_.index }
    }
    $clock.Stop()
    $runs = @(foreach ($entry in $completed) {
        if ($entry.error) { throw $entry.error }
        $entry.result
    })
    $result = Select-RtlSdfRun $runs
    $result[$ResultField] = $runs
    $result.sdfExecution = [ordered]@{parallelism=$parallelism; effectiveParallelism=$workers
        elapsedMs=$clock.ElapsedMilliseconds; runs=@($completed.window)}
    return $result
}

function Invoke-RtlSdfCornerChecks($Project, $Report, [string]$Build, [string]$ReferenceRoot, [string]$LogDirectory,
                                       [int]$TimeoutSeconds, [string]$Compiler, [string]$Simulator, $NativeExport) {
    $common = @{} + $NativeExport
    $common.Remove('cornerArtifacts')
    $index = 0
    $jobs = @(foreach ($artifact in $NativeExport.cornerArtifacts) {
        $export = @{} + $common
        $export.requestedCorner = $artifact.corner
        $export.exportedPath = $artifact.netlistPath
        $export.exportedSdfPath = $artifact.sdfPath
        @{ index=$index; name=$artifact.corner; selection='maximum'; export=$export }
        $index++
    })
    return Invoke-RtlSdfReplays $Project $Report $Build $ReferenceRoot $LogDirectory $TimeoutSeconds $Compiler $Simulator $jobs 'cornerRuns'
}

function Invoke-RtlGowinSdfSelectionChecks($Project, $Report, [string]$Build, [string]$ReferenceRoot, [string]$LogDirectory,
                                           [int]$TimeoutSeconds, [string]$Compiler, [string]$Simulator) {
    $index = 0
    $jobs = @(foreach ($selection in $Project.Synthesis.netlistSimulation.sdfSelections) {
        @{ index=$index; name=$selection; selection=$selection; export=$null }
        $index++
    })
    return Invoke-RtlSdfReplays $Project $Report $Build $ReferenceRoot $LogDirectory $TimeoutSeconds $Compiler $Simulator $jobs 'selectionRuns'
}
