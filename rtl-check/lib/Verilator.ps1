function Read-RtlVerilatorSettings($Project, $Settings) {
    if ($Settings -isnot [System.Collections.IDictionary]) { throw 'lint must be an object.' }
    if ($Settings.Keys | Where-Object { $_ -cnotin @('engine','top','executable','parameters','warningsAsErrors') }) {
        throw 'lint accepts engine, top, executable, parameters and warningsAsErrors.'
    }
    if ($Settings.Contains('engine') -and $Settings['engine'] -cne 'verilator') {
        throw 'lint.engine must be verilator.'
    }
    $top = $Settings['top']
    if ($top -isnot [string] -or $top -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z') {
        throw 'Set lint.top to the name of the RTL module to elaborate.'
    }
    $executable = $Settings['executable']
    if ($Settings.Contains('executable') -and ($executable -isnot [string] -or
        [string]::IsNullOrWhiteSpace($executable) -or -not [IO.Path]::IsPathFullyQualified($executable))) {
        throw 'lint.executable must be an absolute path to Verilator.'
    }
    if ($Settings.Contains('warningsAsErrors') -and $Settings['warningsAsErrors'] -isnot [array]) {
        throw 'lint.warningsAsErrors must be an array of Verilator warning names.'
    }
    $warnings = @(foreach ($name in $Settings['warningsAsErrors']) {
        if ($name -isnot [string] -or $name -cnotmatch '\A[A-Z][A-Z0-9_]*\z') {
            throw 'lint.warningsAsErrors must contain Verilator names such as WIDTH or WIDTHTRUNC.'
        }
        $name
    })
    $parameters = if (!$Settings.Contains('parameters') -and $top -ceq $Project.Top) { $Project.Parameters }
        else { Read-RtlParameters $Settings 'lint.parameters' }
    return [ordered]@{ engine='verilator'; top=$top; executable=$executable;
        parameters=$parameters; warningsAsErrors=$warnings }
}

function Find-RtlVerilator([string]$Executable) {
    if ($Executable) {
        if (-not [IO.File]::Exists($Executable)) { throw "Verilator executable was not found: $Executable" }
        return $Executable
    }
    $names = if ($IsWindows) { @('verilator.exe','verilator_bin.exe') } else { @('verilator') }
    $command = Get-Command -Name $names -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $command) { throw 'Verilator was not found. Set lint.executable or add it to PATH.' }
    return $command.Source
}

function Get-RtlVerilatorRoot([string]$Executable) {
    if ($env:VERILATOR_ROOT) { return [IO.Path]::GetFullPath($env:VERILATOR_ROOT) }
    if ($IsWindows -and [IO.Path]::GetFileName($Executable) -ieq 'verilator_bin.exe') {
        $prefix = Split-Path -Parent (Split-Path -Parent $Executable)
        $share = Join-Path $prefix 'share/verilator'
        if ([IO.File]::Exists((Join-Path $share 'include/verilated_std.sv'))) { return $share }
    }
}

function Read-RtlVerilatorDiagnostics($Process, [string]$WorkingDirectory) {
    $pattern = '^%(?<severity>Error|Warning)(?:-(?<code>[A-Z0-9_]+))?:\s+(?:(?<file>.+?):(?<line>\d+)(?::(?<column>\d+))?:\s+)?(?<message>.*)$'
    foreach ($entry in Select-String -LiteralPath @($Process.stderr,$Process.stdout) -Pattern $pattern -CaseSensitive) {
        $fields = $entry.Matches[0].Groups
        $message = $fields['message'].Value
        if ($message -clike 'Exiting due to *') { continue }
        $file = if ($fields['file'].Success) { $fields['file'].Value }
        [ordered]@{
            severity = $fields['severity'].Value.ToLowerInvariant()
            code = if ($fields['code'].Success) { $fields['code'].Value }
            file = $file
            inputFile = Get-RtlDiagnosticInputFile $file $WorkingDirectory
            line = if ($fields['line'].Success) { [int]$fields['line'].Value }
            column = if ($fields['column'].Success) { [int]$fields['column'].Value }
            message = $message.Substring(0,[Math]::Min(2000,$message.Length))
            text = $entry.Line.Substring(0,[Math]::Min(2400,$entry.Line.Length))
            textHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($entry.Line)))
            log = $entry.Path
        }
    }
}

function Invoke-RtlVerilatorLint($Project, [string]$WorkDirectory, [string]$LogDirectory, [int]$TimeoutSeconds) {
    $settings = $Project.Lint
    $executable = Find-RtlVerilator $settings.executable
    $root = Get-RtlVerilatorRoot $executable
    $arguments = @(
        '--lint-only'; '--top-module'; $settings.top; '-Wno-fatal'
        foreach ($warning in $settings.warningsAsErrors) { "-Werror-$warning" }
        foreach ($define in $Project.Defines) { "-D$define" }
        foreach ($include in $Project.IncludeDirs) { "-I./$include" }
        foreach ($parameter in $settings.parameters.psbase.GetEnumerator()) { "-G$($parameter.Key)=$($parameter.Value)" }
        foreach ($source in $Project.Sources) { "./$source" }
    )
    $toolPath = New-RtlToolPath $WorkDirectory $LogDirectory -AsciiPath
    $rootPath = $null
    try {
        $environment = @{}
        if ($root) {
            $environment.VERILATOR_ROOT = $root
            # The native Windows binary can escape spaces in its built-in include paths.
            if ($IsWindows -and [IO.Directory]::Exists($root) -and $root -match '[\s\u0080-\uffff]') {
                $rootPath = New-RtlToolPath $root -AsciiPath -PreferShortPath
                $environment.VERILATOR_ROOT = $rootPath.execution
            }
        }
        $process = Invoke-RtlProcess $executable $arguments $toolPath.execution (Join-Path $LogDirectory 'lint') $TimeoutSeconds -Environment $environment
        $items = @(Read-RtlVerilatorDiagnostics $process $toolPath.execution)
        Restore-RtlReportedToolPath $process $toolPath
    }
    finally {
        if ($rootPath) { Remove-RtlToolPath $rootPath }
        Remove-RtlToolPath $toolPath
    }
    $errors = @($items | Where-Object severity -ceq 'error')
    $first = $errors | Select-Object -First 1
    $status = 'passed'
    $reason = $null
    $message = $null
    if ($process.timedOut) {
        $status = 'error'; $reason = 'lint_timeout'; $message = "Verilator lint timed out after $TimeoutSeconds s."
    }
    elseif ($process.exitCode -ne 0) {
        if ($first -and $first.inputFile -and [IO.File]::Exists((Join-Path $WorkDirectory $first.inputFile))) {
            $status = 'failed'; $reason = 'rtl_lint_failed'; $message = 'Verilator reported an RTL lint error.'
        } else {
            $status = 'error'; $reason = 'lint_tool_failed'; $message = 'Verilator could not complete lint.'
        }
    }
    return [ordered]@{
        engine = 'verilator'; top = $settings.top; status = $status; reason = $reason
        warningsAsErrors = $settings.warningsAsErrors; toolRoot = $root
        process = $process; firstError = $first
        warningCount = @($items | Where-Object severity -ceq 'warning').Count; errorCount = $errors.Count
        diagnostics = $items
        diagnostic = if ($message) { Get-RtlDiagnostics $process $message $first }
    }
}
