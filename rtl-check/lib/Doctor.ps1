# Version probes use only non-interactive CLI programs. Never launch a vendor GUI or check out a licence.
function Read-RtlToolVersion([string]$Path, [string]$Flag) {
    $process = [Diagnostics.Process]::new()
    try {
        $start = $process.StartInfo
        $start.FileName = $Path
        $start.UseShellExecute = $false
        $start.CreateNoWindow = $true
        $start.RedirectStandardOutput = $start.RedirectStandardError = $true
        $start.RedirectStandardInput = $true
        $start.ArgumentList.Add($Flag)
        $null = $process.Start()
        $process.StandardInput.Close()
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit(15000)) {
            $process.Kill($true)
            throw 'Version probe timed out after 15 seconds.'
        }
        if ($process.ExitCode) { throw "Version probe exited with code $($process.ExitCode)." }
        $line = ($out.Result + [char]10 + $err.Result) -split '\r?\n' | Where-Object { $_.Trim() } | Select-Object -First 1
        if (!$line) { throw 'No version text was returned.' }
        $line.Trim()
    } finally { $process.Dispose() }
}

function Test-RtlEventBuilder {
    $id = 'rtl-doctor-' + [guid]::NewGuid().ToString('N')
    $base = (Get-Item -LiteralPath ([IO.Path]::GetTempPath())).FullName
    $directory = Join-Path $base $id
    $null = New-Item -ItemType Directory -Path $directory
    try {
        $build = Build-RtlWaveformEventModule (Find-RtlExecutable 'iverilog') $directory 20
        $module = Join-Path $directory 'event-probe/rtl_event.vpi'
        if ($build.timedOut -or $build.exitCode -ne 0 -or ![IO.File]::Exists($module) -or ![IO.FileInfo]::new($module).Length) {
            $detail = Get-Content -LiteralPath $build.stderr -First 2
            throw "Compiling rtl_event.c failed. $detail"
        }
        return $build.executable
    } finally {
        $actual = Get-Item -LiteralPath $directory -Force
        if ($actual.Parent.FullName -ne [IO.Path]::TrimEndingDirectorySeparator($base) -or $actual.Name -cne $id -or
            ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unexpected probe directory: $directory" }
        Remove-Item -LiteralPath $actual.FullName -Recurse -Force
    }
}

function Get-RtlToolReport([string]$Profile) {
    $required = @('pwsh','iverilog','vvp')
    if ($Profile -eq 'fast') { $required += 'yosys' }
    if ($Profile -eq 'repair') { $required += 'codex' }
    if ($Profile -eq 'events') { $required += 'iverilog-vpi' }
    $icarusHint = if ($IsWindows) { 'Run tools/bootstrap.ps1 -Icarus or add Icarus bin to PATH.' } else { 'Install iverilog and vvp on PATH.' }
    $definitions = @(
        @{id='pwsh'}
        @{id='iverilog'; flag='-V'; hint=$icarusHint}
        @{id='vvp'; flag='-V'; hint=$icarusHint}
        @{id='gcc'; flag='--version'; hint='Add the C compiler used by iverilog-vpi to PATH.'}
        @{id='iverilog-vpi'; hint='Install the Icarus VPI development files and a compatible C compiler on PATH.'}
        @{id='yosys'; aliases='yosys','yowasp-yosys'; flag='-V'; hint='Add Yosys or YoWASP Yosys to PATH. CI uses yowasp-yosys==0.71.0.0.post1285.'}
        @{id='verilator'; aliases=if ($IsWindows) { 'verilator.exe','verilator_bin.exe' } else { 'verilator' }; flag='--version'; hint='Install Verilator or set lint.executable.'}
        @{id='gtkwave'; hint='Add GTKWave bin to PATH to open waveforms.'}
        @{id='vcd2fst'; hint='Add GTKWave utilities to PATH for FST tests.'}
        @{id='fst2vcd'; hint='Add GTKWave utilities to PATH for FST tests.'}
        @{id='codex'; flag='--version'; hint='Add Codex CLI to PATH and sign in before running repair.'}
        @{id='node'; flag='--version'; hint='Add Node.js 20+ to PATH for MCP.'}
    )
    $items = foreach ($def in $definitions) {
        $id = $def.id
        $names = $def['aliases'] ?? $id
        $tool = Get-Command -Name $names -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        $path = if ($id -eq 'pwsh') { [Environment]::ProcessPath } elseif ($tool) { $tool.Source }
        $row = [ordered]@{ name=$id; required=$id -in $required; path=$path; version=$null; status='missing'; reason=$null; hint=$def['hint'] }
        if ($id -eq 'iverilog-vpi' -and $Profile -eq 'events') {
            try {
                $row.path = Test-RtlEventBuilder
                $row.status = 'ready'
                $row.hint = $null
            } catch {
                $row.status = 'error'
                $row.reason = $_.Exception.Message
            }
        } elseif (!$path) {
            $row.reason = 'No executable found on PATH or in the managed tool directories.'
        } else {
            try {
                if ($id -eq 'pwsh') {
                    $row.version = $PSVersionTable.PSVersion.ToString()
                } elseif ($def['flag']) {
                    $row.version = Read-RtlToolVersion $path $def.flag
                } else {
                    $row.version = [Diagnostics.FileVersionInfo]::GetVersionInfo($path).ProductVersion
                }
                $row.status = if ($def['flag'] -or $id -eq 'pwsh') { 'ready' } else { 'located' }
                $row.hint = $null
            } catch {
                $row.status = 'error'
                $row.reason = $_.Exception.Message
            }
        }
        [pscustomobject]$row
    }
    $missing = @($items | Where-Object { $_.required -and $_.status -ne 'ready' } | ForEach-Object { $_.name })
    [pscustomobject]@{ profile=$Profile; ready=($missing.Count -eq 0); missingRequired=$missing; toolRoots=@(Get-RtlToolRoots); tools=@($items) }
}

function Show-RtlToolReport($Report) {
    foreach ($item in $Report.tools) {
        $label = if ($item.required) { 'required' } else { 'optional' }
        Write-Output "[$($item.status)] $($item.name) ($label) $($item.path) $($item.version)".TrimEnd()
        if ($item.reason) { Write-Output "  $($item.reason) $($item.hint)" }
    }
    Write-Output "Profile $($Report.profile) ready = $($Report.ready)"
}
