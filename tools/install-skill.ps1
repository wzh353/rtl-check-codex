#requires -Version 5.1
<#
.SYNOPSIS
Install the tracked RTL skill from a local tag, main, or a commit on main.
.EXAMPLE
pwsh -NoProfile -File ./tools/install-skill.ps1 -Ref main
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][string]$Ref = 'main',
    [ValidateNotNullOrEmpty()][string]$CodexHome = (Join-Path $HOME '.codex'),
    [string]$Pwsh
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
Set-StrictMode -Version 3
$repo = Split-Path -Parent $PSScriptRoot
if ($PSVersionTable.PSVersion -lt [version]'7.2' -or $Pwsh) {
    . (Join-Path $repo 'rtl-check/lib/Environment.ps1')
    Invoke-RtlEntryPoint $PSCommandPath $PSBoundParameters
    exit $LASTEXITCODE
}
$gitOptions = @('--no-replace-objects', '-C', $repo, '-c', 'core.autocrlf=false', '-c', 'core.eol=lf')
$root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CodexHome)
$skills = Join-Path $root 'skills'
$target = Join-Path $skills 'rtl-check-repair'
$backup = Join-Path $root 'rtl-check-repair-backup'

function Resolve-InstallCommit {
    $top = & git @gitOptions rev-parse --show-toplevel
    if ($LASTEXITCODE -or [IO.Path]::GetFullPath($top) -ne $repo) { throw "Expected a Git checkout at $repo." }
    if ($Ref -ceq 'main') {
        $name = 'refs/heads/main'
    } else {
        $name = "refs/tags/$Ref"
        & git @gitOptions check-ref-format $name
        if ($LASTEXITCODE) { throw "Invalid tag name: $Ref" }
    }
    # Exact refs only. A branch called refs/tags/v1 must never be treated as a v1 tag.
    & git @gitOptions show-ref --quiet --verify -- $name
    if (!$LASTEXITCODE) {
        $object = & git @gitOptions show-ref --hash --verify -- $name
        if ($LASTEXITCODE) { throw "Cannot read $name." }
        $id = & git @gitOptions rev-parse --verify --end-of-options "$object^{commit}"
        if ($LASTEXITCODE) { throw "$name does not select a commit." }
        return [pscustomobject]@{id=$id; tag=if ($Ref -cne 'main') { $Ref }}
    }
    if ($Ref -notmatch '^[0-9a-f]{7,64}$') { throw "Expected a local tag, main, or commit SHA: $Ref" }
    $id = & git @gitOptions rev-parse --verify --end-of-options "$Ref^{commit}"
    if ($LASTEXITCODE -or !$id.StartsWith($Ref, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Unknown or ambiguous commit: $Ref"
    }
    $tags = & git @gitOptions tag --points-at $id
    if ($LASTEXITCODE) { throw 'Cannot inspect local tags.' }
    if (!$tags) {
        $main = & git @gitOptions show-ref --hash --verify -- refs/heads/main
        if ($LASTEXITCODE) { throw 'Local main is missing.' }
        & git @gitOptions merge-base --is-ancestor $id $main
        if ($LASTEXITCODE) { throw "Commit is neither tagged nor on main: $id" }
    }
    return [pscustomobject]@{id=$id; tag=$null}
}

function Assert-RealDirectory([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a directory without redirection: $Path"
    }
}

function Assert-Installation([string]$Path) {
    Assert-RealDirectory $Path
    if (Get-ChildItem -LiteralPath $Path -Force -Recurse -Attributes ReparsePoint) {
        throw "Refusing to replace a linked skill tree: $Path"
    }
    foreach ($file in 'SKILL.md', 'agents/openai.yaml', 'references/project-guide.md', 'scripts/rtl-check/rtl-check.ps1') {
        if (![IO.File]::Exists((Join-Path $Path $file))) { throw "Incomplete skill: $Path ($file)" }
    }
    if ([IO.File]::ReadAllText((Join-Path $Path 'SKILL.md')) -cnotmatch '(?m)^name:\s*rtl-check-repair\s*$') {
        throw "Unexpected skill identity: $Path"
    }
}

function Export-InstallTree([string]$Commit, [string]$Stage, [string]$Archive) {
    # Read a single, resolved Git object. Never copy an untracked or modified working file.
    $paths = @('skill/SKILL.md','skill/agents','skill/references','rtl-check')
    # Earlier tags do not contain the Windows bootstrapper.
    if (& git @gitOptions ls-tree --name-only $Commit -- tools/bootstrap.ps1) { $paths += 'tools/bootstrap.ps1' }
    if ($LASTEXITCODE) { throw "Cannot inspect the skill at $Commit." }
    & git @gitOptions archive --format=zip "--output=$Archive" $Commit -- @paths
    if ($LASTEXITCODE) { throw "Cannot export the skill at $Commit." }
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        foreach ($entry in $zip.Entries) {
            $path = $entry.FullName
            if ($path.EndsWith('/') -or $path -match '(^|/)(node_modules|__pycache__|\.rtlcheck[^/]*|tmp)/') { continue }
            if ($path -match '[:\\]|(^|/)\.\.?/' -or (($entry.ExternalAttributes -shr 16) -band 0xf000) -eq 0xa000) {
                throw "Unsafe archive member: $path"
            }
            if ($path.StartsWith('skill/', [StringComparison]::Ordinal)) { $relative = $path.Substring(6) }
            elseif ($path.StartsWith('rtl-check/', [StringComparison]::Ordinal) -or $path -ceq 'tools/bootstrap.ps1') {
                $relative = "scripts/$path"
            }
            else { throw "Unexpected archive member: $path" }
            $out = [IO.Path]::GetFullPath($relative, $Stage)
            if (!$out.StartsWith($Stage + [IO.Path]::DirectorySeparatorChar, [StringComparison]::Ordinal)) {
                throw "Archive member outside installation: $path"
            }
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($out))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $out, $false)
        }
    } finally { $zip.Dispose() }
    Assert-Installation $Stage
}

$source = Resolve-InstallCommit
$null = [IO.Directory]::CreateDirectory($root)
Assert-RealDirectory $root
$root = (Get-Item -LiteralPath $root -Force).FullName
$lock = [IO.FileStream]::new((Join-Path $root '.rtl-check-repair.lock'), [IO.FileMode]::CreateNew,
    [IO.FileAccess]::Write, [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose)
$name = '.rtl-check-install-' + [guid]::NewGuid().ToString('N')
$temp = Join-Path $root $name
$stage = Join-Path $temp 'payload'
$prior = Join-Path $temp 'prior'
$created = $saved = $moved = $installed = $false
try {
    $null = [IO.Directory]::CreateDirectory($skills)
    Assert-RealDirectory $skills
    $replace = Test-Path -LiteralPath $target
    if ($replace) { Assert-Installation $target }
    if (Test-Path -LiteralPath $backup) { Assert-Installation $backup }

    $null = New-Item -ItemType Directory -Path $temp
    $created = $true
    Export-InstallTree $source.id $stage (Join-Path $temp 'source.zip')
    $version = [ordered]@{commit=$source.id; ref=$Ref; tag=$source.tag; installedAtUtc=[DateTime]::UtcNow.ToString('o')}
    [IO.File]::WriteAllText((Join-Path $stage 'VERSION'), ($version | ConvertTo-Json))

    # Keep the previous backup recoverable until the new directory is in place.
    try {
        if ($replace) {
            if (Test-Path -LiteralPath $backup) {
                [IO.Directory]::Move($backup, $prior)
                $saved = $true
            }
            [IO.Directory]::Move($target, $backup)
            $moved = $true
        }
        [IO.Directory]::Move($stage, $target)
        $installed = $true
    } catch {
        if ($moved) { [IO.Directory]::Move($backup, $target) }
        if ($saved) { [IO.Directory]::Move($prior, $backup); $saved = $false }
        throw
    }
} finally {
    try {
        # If rollback itself failed, leave the recoverable backup in place.
        if ($created -and ($installed -or !$saved)) {
            Assert-RealDirectory $temp
            $actual = (Resolve-Path -LiteralPath $temp).Path
            if ([IO.Path]::GetDirectoryName($actual) -cne $root -or [IO.Path]::GetFileName($actual) -cne $name) {
                throw "Unexpected staging path: $actual"
            }
            Remove-Item -LiteralPath $actual -Recurse -Force
        }
    } finally { $lock.Dispose() }
}
[ordered]@{installed=$target; backup=if (Test-Path -LiteralPath $backup) { $backup }; version=$version} | ConvertTo-Json
