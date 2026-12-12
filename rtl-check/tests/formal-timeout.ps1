#requires -Version 7.2
param([string]$Yosys, [string]$EvidenceDir)
$ErrorActionPreference='Stop'
$kit=Split-Path -Parent $PSScriptRoot
. (Join-Path $kit 'lib/Check.ps1')
if (!$Yosys) { try { $Yosys=Find-RtlYosys '' } catch { Write-Host 'SKIP Formal timeout evidence requires Yosys'; return } }
$parent=if ($EvidenceDir) { [IO.Path]::GetFullPath($EvidenceDir) } else { [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('/','\') }
$root=[IO.Directory]::CreateDirectory((Join-Path $parent ('rtl-sat-time-'+[guid]::NewGuid().ToString('N')))).FullName
$nativeInvoke=${function:Invoke-RtlFormalScript}
function Write-RtlProgress($Message,$Phase) {}
# Run the actual generated SAT prefix to obtain native markers, results and
# witness files. Inject the process watchdog outcome at a chosen boundary, so
# these reporting tests are independent of machine speed and solver version.
function Invoke-RtlFormalScript($Executable,$Script,$Work,$LogPrefix,$TimeoutSeconds) {
    if ($Script -eq 'prepare.ys') {
        $r=& $nativeInvoke $Executable $Script $Work $LogPrefix $TimeoutSeconds
        if ($mode -eq 'prepare') { $r.timedOut=$true; $r.exitCode=-1 }
        return $r
    }
    $lines=@([IO.File]::ReadAllLines((Join-Path $Work $Script)))
    $boundary=if ($mode -in 'first','damaged') { 'cover-1' } else { 'proof' }
    $marker=@(Select-String -LiteralPath (Join-Path $Work $Script) -Pattern "^log \S+ $boundary$")
    if ($marker.Count -ne 1) { throw 'Expected SAT marker missing.' }
    $index=$marker[0].LineNumber-1
    [IO.File]::WriteAllLines((Join-Path $Work 'partial.ys'),[string[]]$lines[0..$index])
    $r=& $nativeInvoke $Executable 'partial.ys' $Work $LogPrefix $TimeoutSeconds
    if ($r.exitCode -ne 0 -or $r.timedOut) { throw 'The real SAT queries failed before the selected boundary.' }
    if ($mode -eq 'damaged') { [IO.File]::WriteAllText((Join-Path $Work 'cover-0.json'), '{}') }
    if ($mode -eq 'badlog') { [IO.File]::AppendAllText($r.stdout,($lines[$index].Substring(4)+[Environment]::NewLine)) }
    $r.timedOut=$true
    $r.exitCode=-1
    return $r
}
try {
    $fixture=Join-Path $root 'cic'
    Copy-Item -LiteralPath (Join-Path $kit 'examples/evaluation/cic-decimator') -Destination $fixture -Recurse
    $path=Join-Path $fixture 'formal.json'
    $config=Get-Content -Raw -LiteralPath $path|ConvertFrom-Json -AsHashtable
    $config.formal.executable=$Yosys
    [IO.File]::WriteAllText($path,($config|ConvertTo-Json -Depth 14))
    $project=Read-RtlProject $path
    foreach ($mode in 'complete-prefix','first','damaged','badlog','prepare') {
        $result=Invoke-RtlFormalCheck $project $fixture $null (Join-Path $root $mode) 40
        if ($result.status -cne 'error' -or $result.violations.Count -or $result.stepsPath -or !$result.process.timedOut) { throw "Published a proof or counterexample for $mode." }
        if ($mode -eq 'prepare') {
            if ($result.reason -cne 'formal_preparation_timeout' -or $result.Contains('queryProgress') -or $result.proofModel) { throw 'Model preparation timeout misclassified.' }
            continue
        }
        $p=$result.queryProgress
        if ($result.reason -cne 'formal_solver_timeout' -or $p.total -ne 8) { throw "Wrong watchdog classification for $mode." }
        if ($mode -eq 'badlog') {
            if ($p.logStatus -cne 'unverified' -or $null -ne $p.completed -or $null -ne $result.assumptionsFeasible -or $result.reachedCoverCount) { throw 'Accepted a duplicate SAT marker.' }
            continue
        }
        if ($p.logStatus -cne 'verified_prefix' -or !$result.assumptionsFeasible -or $result.reachedCount -ne 4 -or $result.missingRequiredCovers.Count) { throw 'Lost verified enables or treated an unfinished cover as unreachable.' }
        if ($mode -eq 'complete-prefix') {
            if ($p.completed -ne 7 -or $p.active -cne 'proof' -or $result.reachedCoverCount -ne 2 -or
                @($result.covers|Where-Object { !$_.stepsPath -or !(Test-Path -LiteralPath $_.stepsPath) }).Count) { throw 'Lost native cover files before the interrupted joint proof.' }
        } elseif ($p.completed -ne 6 -or $p.active -cne 'cover-1' -or $null -ne $result.covers[1].reached -or $result.covers[1].stepsPath) { throw 'An unfinished native query has a verdict.' }
        if ($mode -eq 'first' -and $result.reachedCoverCount -ne 1) { throw 'Missing the first witnessed cover.' }
        if ($mode -eq 'damaged' -and ($result.reachedCoverCount -or !$result.coverDiagnostic -or $result.covers[0].stepsPath)) { throw 'Published an incomplete cover artifact.' }
    }
    Write-Host 'PASS Retains completed SAT activation and cover evidence across a watchdog boundary while keeping unfinished results unknown'
    Write-Host 'PASS Rejects malformed native markers and damaged witnesses and distinguishes preparation from solver timeouts'
} finally {
    if (!$EvidenceDir -and (Split-Path -Parent $root) -ceq $parent -and (Split-Path -Leaf $root) -cmatch '^rtl-sat-time-[0-9a-f]{32}$') { Remove-Item -LiteralPath $root -Recurse -Force }
}
