$script:RtlYowaspCheckedCaches = [Collections.Generic.HashSet[string]]::new(
    $(if ($IsWindows) { [StringComparer]::OrdinalIgnoreCase } else { [StringComparer]::Ordinal }))

function Get-RtlYowaspCacheDirectory([string]$WorkingDirectory) {
    if ($null -ne $env:YOWASP_CACHE_DIR) {
        if (!$env:YOWASP_CACHE_DIR) { return [IO.Path]::GetFullPath($WorkingDirectory) }
        return [IO.Path]::GetFullPath($env:YOWASP_CACHE_DIR, $WorkingDirectory)
    }
    $profilePath = [Environment]::GetFolderPath('UserProfile')
    if ($IsWindows) {
        return Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'YoWASP/Cache'
    }
    if ($IsMacOS) { return Join-Path $profilePath 'Library/Caches/YoWASP' }
    $base = if ($env:XDG_CACHE_HOME) { $env:XDG_CACHE_HOME } else { Join-Path $profilePath '.cache' }
    return [IO.Path]::GetFullPath((Join-Path $base 'YoWASP'), $WorkingDirectory)
}

function Get-RtlYowaspMutexName([string]$Directory) {
    $identity = [IO.Path]::TrimEndingDirectorySeparator($Directory)
    if ($IsWindows) { $identity = $identity.ToUpperInvariant() }
    $digest = [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($identity))
    return 'rtl-check-yowasp-' + [Convert]::ToHexString($digest)
}

function Invoke-RtlYosysProcess([string]$Executable, [string[]]$Arguments, [string]$WorkingDirectory,
                                [string]$LogPrefix, [int]$TimeoutSeconds) {
    if ([IO.Path]::GetFileNameWithoutExtension($Executable) -ine 'yowasp-yosys') {
        return Invoke-RtlProcess $Executable $Arguments $WorkingDirectory $LogPrefix $TimeoutSeconds
    }

    $cancellationFile = $env:RTL_CHECK_CANCEL_FILE
    Assert-RtlCheckActive $cancellationFile
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $limitMs = [long]$TimeoutSeconds * 1000
    $directory = [IO.Path]::TrimEndingDirectorySeparator((Get-RtlYowaspCacheDirectory $WorkingDirectory))
    $environment = @{ YOWASP_CACHE_DIR = $directory }
    $key = $directory + [char]0 + [IO.Path]::GetFullPath($Executable)
    $cache = [ordered]@{ directory=$directory; status='reused'; waitMs=0; probe=$null }

    if (!$script:RtlYowaspCheckedCaches.Contains($key)) {
        $mutex = [Threading.Mutex]::new($false, (Get-RtlYowaspMutexName $directory))
        $owned = $false
        try {
            try { $owned = Wait-RtlOperation { param($ms) $mutex.WaitOne($ms) } $watch $limitMs $cancellationFile }
            catch [Threading.AbandonedMutexException] { $owned = $true }
            $cache.waitMs = $watch.ElapsedMilliseconds
            $remaining = $limitMs - $cache.waitMs
            if ($owned -and $remaining -gt 0) {
                $probe = Invoke-RtlProcess $Executable @('-V') $WorkingDirectory "$LogPrefix.yowasp" ($remaining / 1000.0) -Environment $environment
                if ($probe.timedOut -or $probe.exitCode -ne 0) {
                    $cache.status = if ($probe.timedOut) { 'initialization_timeout' } else { 'initialization_failed' }
                    $probe.yowaspCache = $cache
                    return $probe
                }
                $cache.status = 'checked'
                $cache.probe = $probe
                $null = $script:RtlYowaspCheckedCaches.Add($key)
            } else {
                $cache.status = 'lock_timeout'
            }
        }
        finally {
            try { if ($owned) { $mutex.ReleaseMutex() } }
            finally { $mutex.Dispose() }
        }
    }

    Assert-RtlCheckActive $cancellationFile
    $remaining = $limitMs - $watch.ElapsedMilliseconds
    if ($cache.status -ceq 'lock_timeout' -or $remaining -le 0) {
        $stdout = "$LogPrefix.stdout.log"
        $stderr = "$LogPrefix.stderr.log"
        $message = if ($cache.status -ceq 'lock_timeout') { 'Timed out waiting to initialize the shared YoWASP cache.' }
            else { 'The time budget expired during YoWASP cache initialization.' }
        [IO.File]::WriteAllText($stdout, '')
        [IO.File]::WriteAllText($stderr, $message)
        return [ordered]@{ executable=$Executable; arguments=$Arguments; workingDirectory=$WorkingDirectory;
            exitCode=$null; timedOut=$true; elapsedMs=$watch.ElapsedMilliseconds; stdout=$stdout; stderr=$stderr;
            yowaspCache=$cache; started=$false }
    }
    $process = Invoke-RtlProcess $Executable $Arguments $WorkingDirectory $LogPrefix ($remaining / 1000.0) -Environment $environment
    $process.yowaspCache = $cache
    return $process
}
