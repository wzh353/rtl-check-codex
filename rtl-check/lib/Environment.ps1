# Keep this file ASCII and compatible with Windows PowerShell 5.1.
# Both the repository and the installed Skill put rtl-check/ beside tools/.
$script:RtlOnWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
# The SDK may omit OS and PATHEXT. Resolve EXEs before the first 5.1 version
# probe as well as in the 7.x process, which can inherit only .CPL.
if ($script:RtlOnWindows -and (!$env:PATHEXT -or $env:PATHEXT -match '^;?\.CPL$')) {
    $env:PATHEXT = '.COM;.EXE;.BAT;.CMD;.CPL'
}

function Get-RtlToolRoots {
    $base = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    Join-Path $base '.tools'
    if ($env:RTL_CHECK_TOOL_HOME) {
        if (![IO.Path]::IsPathRooted($env:RTL_CHECK_TOOL_HOME) -or
            ($script:RtlOnWindows -and $env:RTL_CHECK_TOOL_HOME -notmatch '^(?:[a-z]:[\\/]|\\\\)')) {
            throw 'RTL_CHECK_TOOL_HOME must be an absolute directory.'
        }
        $path = [IO.Path]::GetFullPath($env:RTL_CHECK_TOOL_HOME)
        if ($path -eq [IO.Path]::GetPathRoot($path)) { $path }
        else { $path.TrimEnd([IO.Path]::DirectorySeparatorChar) }
    } else { Join-Path $HOME '.rtl-check/tools' }
}

function Get-RtlPwshVersion([string]$Path) {
    if (![IO.File]::Exists($Path)) { return }
    try {
        $output = & $Path -NoLogo -NonInteractive -NoProfile -Command '$PSVersionTable.PSVersion.ToString()' 2>$null
        if (!$LASTEXITCODE -and "$output" -match '^\d+\.\d+\.\d+(\.\d+)?$') { return [version]"$output" }
    } catch { return }
}

function Resolve-RtlPowerShell([string]$Explicit, [switch]$AllowMissing) {
    if ($Explicit) {
        $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Explicit)
        if ((Get-RtlPwshVersion $path) -ge [version]'7.2') { return $path }
        throw "Expected a working PowerShell 7.2+ executable at '$path'. Correct -Pwsh or omit it."
    }
    $exe = if ($script:RtlOnWindows) { 'pwsh.exe' } else { 'pwsh' }
    $candidates = @(
        Get-Command $exe -All -CommandType Application -ErrorAction SilentlyContinue | ForEach-Object { $_.Source }
        foreach ($root in Get-RtlToolRoots) { Join-Path $root "pwsh/$exe" }
    )
    foreach ($path in $candidates) {
        if ((Get-RtlPwshVersion $path) -ge [version]'7.2') { return $path }
    }
    if ($AllowMissing) { return }
    $scriptPath = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'tools/bootstrap.ps1'
    throw "PowerShell 7.2+ was not found. On Windows run powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ""$scriptPath"". On Linux or macOS install pwsh and add it to PATH."
}

function Invoke-RtlEntryPoint([string]$ScriptPath, [System.Collections.IDictionary]$Parameters) {
    $exe = Resolve-RtlPowerShell $Parameters['Pwsh']
    $options = foreach ($key in $Parameters.Keys) {
        if ($key -eq 'Pwsh') { continue }
        $value = $Parameters[$key]
        if ($value -is [switch]) {
            if ($value) { "-$key" }
        } else { "-$key"; [string]$value }
    }
    # Forward typed parameters, never evaluate a reconstructed command string.
    & $exe -NoProfile -NonInteractive -File $ScriptPath @options
}

function Initialize-RtlToolPath([string]$PwshPath) {
    $suffix = if ($script:RtlOnWindows) { '.exe' } else { '' }
    $pythonBin = if ($suffix) { 'Scripts' } else { 'bin' }
    $search = $env:PATH -split [IO.Path]::PathSeparator
    # The same helper is used from a 5.1 terminal before invoking npm's native tests.
    if (!$PwshPath -and $PSVersionTable.PSVersion -lt [version]'7.2') {
        $PwshPath = Resolve-RtlPowerShell -AllowMissing
    }
    $hostDir = if ($PwshPath) { Split-Path -Parent $PwshPath } else { $PSHOME }
    $extra = @(
        if ($hostDir -notin $search) { $hostDir }
        foreach ($root in Get-RtlToolRoots) {
            foreach ($name in 'icarus/bin/iverilog','icarus/gtkwave/bin/gtkwave','gtkwave/bin/gtkwave',
                "yosys/$pythonBin/yowasp-yosys",'yosys/bin/yosys','verilator/bin/verilator','verilator/bin/verilator_bin','gcc/bin/gcc') {
                $exe = Join-Path $root ($name + $suffix)
                if ([IO.File]::Exists($exe)) {
                    $dir = Split-Path -Parent $exe
                    if ($dir -notin $search) { $dir }
                }
            }
        }
    )
    if ($extra.Count) {
        $env:PATH = (@($search | Where-Object { $_ }) + @($extra | Select-Object -Unique)) -join [IO.Path]::PathSeparator
    }
}
