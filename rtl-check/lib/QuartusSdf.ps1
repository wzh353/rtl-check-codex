function Read-RtlQuartusSdfManifest([string]$Path, [string]$ArtifactDirectory) {
    $lines = @([IO.File]::ReadLines($Path) | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($lines.Count -lt 4 -or $lines[0] -cne 'set tool_name "ModelSim (Verilog)"' -or
        $lines[1] -cne 'set corner_file_list {' -or $lines[-1] -cne '}') {
        throw 'Quartus did not report a ModelSim Verilog timing corner list.'
    }
    $row = [regex]::new('^\{\{"(?<corner>(?:Slow|Fast) -[A-Z0-9]+ \d+(?:\.\d+)?V -?\d+ Model)"\}\s+\{(?<netlist>[A-Za-z0-9_][A-Za-z0-9_.-]*\.vo)\s+(?<sdf>[A-Za-z0-9_][A-Za-z0-9_.-]*\.sdo)\}\}$')
    $corners = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $files = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    for ($i = 2; $i -lt $lines.Count - 1; $i++) {
        $item = $row.Match($lines[$i])
        if (-not $item.Success) { throw 'The Quartus timing manifest contains an invalid corner entry.' }
        $corner = $item.Groups['corner'].Value
        if (-not $corners.Add($corner)) { throw "Quartus declared '$corner' more than once." }
        $pair = [ordered]@{ corner=$corner }
        foreach ($kind in 'netlist', 'sdf') {
            $name = $item.Groups[$kind].Value
            if (-not $files.Add($name)) { throw "Quartus reused '$name' across timing corners." }
            $file = [IO.FileInfo]::new((Join-Path $ArtifactDirectory $name))
            if (-not $file.Exists -or $file.Length -eq 0 -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "Quartus did not export a standalone '$name' for '$corner'."
            }
            $pair[$kind + 'Path'] = $file.FullName
        }
        $pair
    }
}

function Read-RtlQuartusSdfHeader([string]$Path, [string]$Top, [string]$Device) {
    $header = Read-RtlRoutedSdfHeader $Path $Top 'Quartus' $Device
    $lines = @(foreach ($line in [IO.File]::ReadLines($Path)) {
        if ($line -cmatch '^\s*\(\s*CELL(?:\s|$)') { break }
        $line
    })
    $text = $lines -join [char]10
    $corner = [regex]::Matches($text, '(?m)^// This file contains (Slow|Fast) Corner delays for the design using part (\S+),\n// with speed grade ([A-Z0-9]+), core voltage (\d+(?:\.\d+)?)V, and temperature (-?\d+) Celsius[ \t]*$')
    if ($corner.Count -ne 1 -or $corner[0].Groups[2].Value -cne $Device -or
        $text -cnotmatch '(?m)^\s*\(VENDOR "Altera"\)[ \t]*$') {
        throw "The Quartus SDF header must identify the model and temperature for '$Device'."
    }
    $info = $corner[0].Groups
    $header.corner = '{0} -{1} {2}V {3} Model' -f $info[1].Value, $info[3].Value, $info[4].Value, $info[5].Value
    $header.part = $info[2].Value
    $header.temperatureC = [int]$info[5].Value
    return $header
}

function Invoke-RtlQuartusNetlistExport($Project, $Report, [string]$Build, [string]$Logs, [int]$TimeoutSeconds, [switch]$Timed) {
    $name = [IO.Path]::GetFileNameWithoutExtension($Report.synthesis.qsfPath)
    $mode = if ($Timed) { 'timing' } else { 'functional' }
    $functional = if ($Timed) { 'off' } else { 'on' }
    $directory = "rtlcheck-$mode"
    $arguments = @($name, '--simulation', '--tool=modelsim', '--format=verilog', "--functional=$functional",
        '--write_settings_files=off', "--output_directory=$directory")
    $null = [IO.Directory]::CreateDirectory($Logs)
    Write-RtlProgress "Generating the Quartus $mode netlist..." 'netlist'
    $process = Invoke-RtlProcess $Project.Synthesis.netlistSimulation.writer $arguments $Build (Join-Path $Logs 'quartus_eda') $TimeoutSeconds
    $result = Get-RtlQuartusResult $process "$mode netlist export" '\bEDA Netlist Writer was successful\.' $TimeoutSeconds $Project.Synthesis.failOnWarnings
    $result.sourceStage = if ($Timed) { 'post_route' } else { 'quartus_eda' }
    $result.exportedPath = Join-Path $Build "$directory/$name.vo"
    return $result
}

function Set-RtlQuartusSimulationNetlist($Result, [string]$Logs) {
    try {
        $text = Remove-RtlEmbeddedSdf ([IO.File]::ReadAllText($Result.netlistPath)) $Result.exportedSdfPath 'Quartus' -Required
        $bound = Join-Path $Logs 'timing-bound.vo'
        [IO.File]::WriteAllText($bound, $text)
        $Result.netlistPath = $bound
        $Result.netlistSha256 = (Get-FileHash -LiteralPath $bound).Hash
    } catch {
        $Result.sdf.status = 'failed'
        Set-RtlHardwareGateFailure $Result 'error' 'netlist_sdf_annotation_error' $_.Exception.Message
    }
}

function Invoke-RtlQuartusSdfCornerChecks($Project, $Report, [string]$Build, [string]$ReferenceRoot, [string]$LogDirectory,
                                          [int]$TimeoutSeconds, [string]$Compiler, [string]$Simulator) {
    $settings = $Project.Synthesis.netlistSimulation
    $logs = Join-Path $LogDirectory 'netlist'
    $result = Invoke-RtlQuartusNetlistExport $Project $Report $Build $logs $TimeoutSeconds -Timed
    $result.engine = 'quartus'
    $result.timingAnnotation = 'sdf'
    $result.case = $settings.regression ?? 'primary'
    $result.check = $null
    if ($result.status -cne 'passed') {
        if ($result.status -ceq 'failed' -and $result.process.exitCode -eq 0 -and -not $result.process.timedOut) {
            $result.reason = 'blocking_warning'
        } else {
            $result.status = 'error'
            $result.reason = 'netlist_export_error'
        }
        return $result
    }
    $manifest = [IO.Path]::ChangeExtension($result.exportedPath, '.sft')
    $snapshot = Join-Path $logs ([IO.Path]::GetFileName($manifest))
    try {
        [IO.File]::Copy($manifest, $snapshot)
        $sha = (Get-FileHash -LiteralPath $snapshot).Hash
        if ($sha -cne (Get-FileHash -LiteralPath $manifest).Hash) { throw 'The Quartus timing manifest changed during staging.' }
        $artifacts = @(Read-RtlQuartusSdfManifest $snapshot ([IO.Path]::GetDirectoryName($manifest)))
    } catch {
        Set-RtlHardwareGateFailure $result 'error' 'netlist_sdf_manifest_invalid' $_.Exception.Message
        return $result
    }
    $result.cornerManifest = [ordered]@{ path=$snapshot; sha256=$sha; corners=@($artifacts.corner) }
    $result.cornerArtifacts = $artifacts
    if ($settings.sdfCorners) {
        $missing = @($settings.sdfCorners | Where-Object { $_ -cnotin $artifacts.corner })
        if ($missing.Count) {
            $message = "Quartus did not export the requested corner '$($missing[0])'. See '$snapshot' for the available models."
            Set-RtlHardwareGateFailure $result 'error' 'netlist_sdf_corner_unavailable' $message
            return $result
        }
        $result.cornerArtifacts = @(foreach ($name in $settings.sdfCorners) { $artifacts | Where-Object corner -CEQ $name })
    }
    return Invoke-RtlSdfCornerChecks $Project $Report $Build $ReferenceRoot $LogDirectory $TimeoutSeconds $Compiler $Simulator $result
}
