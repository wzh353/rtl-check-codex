#requires -Version 5.1
<#
.SYNOPSIS
Resolve PowerShell 7.2+ or install a pinned portable build on Windows. Returns the executable path.
.EXAMPLE
$pwshPath = & ./tools/bootstrap.ps1 -Icarus
.PARAMETER OfflineDirectory
Read the exact release filenames here without using the network. SHA-256 verification is mandatory.
.PARAMETER UserTools
Use ~/.rtl-check/tools for new installations so that multiple checkouts and Skills can share them.
#>
[CmdletBinding()]
param(
    [string]$Pwsh,
    [switch]$Icarus,
    [switch]$UserTools,
    [string]$OfflineDirectory
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3
$repo = Split-Path -Parent $PSScriptRoot
. (Join-Path $repo 'rtl-check/lib/Environment.ps1')
$roots = @(Get-RtlToolRoots)
$tools = if ($UserTools) { $roots[1] } else { $roots[0] }

function Get-VerifiedPackage([string]$Uri, [string]$Sha256, [string]$Stage) {
    $filename = [IO.Path]::GetFileName($Uri)
    $output = Join-Path $Stage $filename
    if ($OfflineDirectory) {
        Copy-Item -LiteralPath (Join-Path $OfflineDirectory $filename) -Destination $output
    } else {
        Write-Verbose "Downloading $Uri"
        $curl = Join-Path $env:SystemRoot 'System32/curl.exe'
        if ([IO.File]::Exists($curl)) {
            & $curl --disable --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --retry 2 --max-time 300 --output $output $Uri
            if ($LASTEXITCODE) { throw "Download failed for $Uri. Use -OfflineDirectory with the official packages." }
        } else {
            $tls = [Net.ServicePointManager]::SecurityProtocol
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                Invoke-WebRequest -Uri $Uri -UseBasicParsing -OutFile $output -TimeoutSec 300
            } finally { [Net.ServicePointManager]::SecurityProtocol = $tls }
        }
    }
    if ((Get-FileHash -LiteralPath $output -Algorithm SHA256).Hash -ine $Sha256) {
        throw "SHA-256 mismatch for $filename. No files from this package were executed or installed."
    }
    return $output
}

function Install-RtlPortable([string]$Name) {
    if (!$script:RtlOnWindows) { throw "Portable install of $Name requires Windows. Install the native package on this platform." }
    $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    if ($arch -notin 'AMD64','ARM64') { throw "Unsupported Windows architecture: $arch" }
    $null = [IO.Directory]::CreateDirectory($tools)
    if ((Get-Item -LiteralPath $tools -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link: $tools" }
    $target = Join-Path $tools $Name
    if (Test-Path -LiteralPath $target) { throw "Incomplete or outdated installation at '$target'. Move it aside before retrying." }
    $id = '.stage-' + [guid]::NewGuid().ToString('N')
    $stage = Join-Path $tools $id
    $null = New-Item -ItemType Directory -Path $stage
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        if ($Name -eq 'pwsh') {
            # https://github.com/PowerShell/PowerShell/releases/tag/v7.6.10
            $hash = @{
                x64   = '7D871531806EB1646264E4BBABD9F0C30C23355591BC756BB9909448C29AE166'
                arm64 = '1D36ECAC1D8F5AC9577CFDFC426AF41F3E90CBCA6C52445E7DB167F532B3A7AB'
            }
            $platform = if ($arch -eq 'ARM64') { 'arm64' } else { 'x64' }
            $zip = Get-VerifiedPackage "https://github.com/PowerShell/PowerShell/releases/download/v7.6.10/PowerShell-7.6.10-win-$platform.zip" $hash[$platform] $stage
            $payload = Join-Path $stage 'shell'
            [IO.Compression.ZipFile]::ExtractToDirectory($zip, $payload)
            if ((Get-RtlPwshVersion (Join-Path $payload 'pwsh.exe')) -ne [version]'7.6.10') { throw 'PowerShell version check failed.' }
        } else {
            # Match the Windows Icarus 12 and innoextract 1.9 WinGet manifests.
            $zip = Get-VerifiedPackage 'https://github.com/dscharrer/innoextract/releases/download/1.9/innoextract-1.9-windows.zip' '6989342C9B026A00A72A38F23B62A8E6A22CC5DE69805CF47D68AC2FEC993065' $stage
            $installer = Get-VerifiedPackage 'https://bleyer.org/icarus/iverilog-v12-20220611-x64_setup.exe' 'A614057374DFAED5DA0FE454CDEB410E54981FD85DBD28BD472F4CCB765DEB84' $stage
            $unpack = Join-Path $stage 'unpack'
            [IO.Compression.ZipFile]::ExtractToDirectory($zip, $unpack)
            & (Join-Path $unpack 'innoextract.exe') --silent --extract --output-dir $stage $installer
            if ($LASTEXITCODE) { throw 'Icarus extraction failed.' }
            $payload = Join-Path $stage 'app'
            foreach ($file in 'bin/iverilog.exe','bin/vvp.exe','gtkwave/bin/gtkwave.exe','gtkwave/bin/vcd2fst.exe','gtkwave/bin/fst2vcd.exe') {
                if (![IO.File]::Exists((Join-Path $payload $file))) { throw "Missing $file in the Icarus distribution." }
            }
        }
        [IO.Directory]::Move($payload, $target)
    } finally {
        $actual = (Get-Item -LiteralPath $stage -Force)
        if ($actual.Parent.FullName -ne $tools -or $actual.Name -cne $id -or
            ($actual.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unexpected staging directory: $stage" }
        Remove-Item -LiteralPath $actual.FullName -Recurse -Force
    }
}

$exe = Resolve-RtlPowerShell $Pwsh -AllowMissing
if (!$exe) {
    Install-RtlPortable 'pwsh'
    $exe = Resolve-RtlPowerShell
}
if ($Icarus) {
    Initialize-RtlToolPath $exe
    if (!(Get-Command iverilog -CommandType Application -ErrorAction SilentlyContinue) -or
        !(Get-Command vvp -CommandType Application -ErrorAction SilentlyContinue)) {
        Install-RtlPortable 'icarus'
        Initialize-RtlToolPath $exe
    }
}
$exe
