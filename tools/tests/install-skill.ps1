#requires -Version 7.2
# Exercise the real installer against an isolated local Git history and fake Codex home.
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
if ($env:GIT_DIR -or $env:GIT_WORK_TREE -or $env:GIT_INDEX_FILE -or $env:GIT_COMMON_DIR -or $env:GIT_OBJECT_DIRECTORY) {
    throw 'Run the installer tests outside a Git hook with no Git path overrides.'
}
$tools = Split-Path -Parent $PSScriptRoot
$tmp = [IO.Directory]::CreateDirectory((Join-Path (Split-Path -Parent $tools) 'tmp')).FullName
if ((Get-Item -LiteralPath $tmp -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected temporary root $tmp" }
$name = 'install-test-' + [guid]::NewGuid().ToString('N')
$lab = Join-Path $tmp $name
$repo = Join-Path $lab 'source tree'
$codex = Join-Path $lab 'Codex home'
$target = Join-Path $codex 'skills/rtl-check-repair'
$backup = Join-Path $codex 'rtl-check-repair-backup'
$script = Join-Path $repo 'tools/install-skill.ps1'
$entry = 'scripts/rtl-check/rtl-check.ps1'
$before = [Text.Encoding]::UTF8.GetBytes("line1`r`nline2`n")
$second = [Text.Encoding]::UTF8.GetBytes("second`n")

function Assert-Install($Condition, [string]$Message) {
    if (!$Condition) { throw "$Message. Fixture: $lab" }
}
function Invoke-TestGit {
    $output = & git -C $repo -c "core.hooksPath=$lab/hooks" -c core.autocrlf=false -c commit.gpgSign=false -c tag.gpgSign=false @args
    Assert-Install (!$LASTEXITCODE) "git $args"
    $output
}
function Invoke-TestInstall([string]$Ref, [string]$Failure = '') {
    $params = @('-NoProfile','-File',$script,'-CodexHome',$codex)
    if ($Ref) { $params += @('-Ref', $Ref) }
    $output = & ([Environment]::ProcessPath) @params 2>&1
    $code = $LASTEXITCODE
    if ($Failure) {
        Assert-Install ($code -ne 0 -and ($output -join ' ') -match $Failure) "Expected $Failure for $Ref, got $output"
        return
    }
    Assert-Install (!$code) "Failed to install $Ref, got $output"
    $receipt = $output | ConvertFrom-Json
    $version = Get-Content -Raw -LiteralPath "$target/VERSION" | ConvertFrom-Json
    Assert-Install ($receipt.installed -ceq $target -and $receipt.version.commit -ceq $version.commit -and
        [DateTimeOffset]::Parse($version.installedAtUtc).Year -ge 2020) 'Missing version data'
    $version.commit
}
function Assert-Content([string]$Tree, [byte[]]$Expected) {
    $actual = [IO.File]::ReadAllBytes((Join-Path $Tree $entry))
    Assert-Install ([Convert]::ToHexString($actual) -ceq [Convert]::ToHexString($Expected)) "Wrong installed bytes in $Tree"
}

$null = New-Item -ItemType Directory -Path $lab
foreach ($dir in 'tools','rtl-check/node_modules','skill/references','skill/agents','skill/scripts') {
    $null = [IO.Directory]::CreateDirectory("$repo/$dir")
}
Copy-Item -LiteralPath "$tools/install-skill.ps1" -Destination $script
[IO.File]::WriteAllText("$repo/skill/SKILL.md","---`nname: rtl-check-repair`n---`n")
[IO.File]::WriteAllText("$repo/skill/agents/openai.yaml",'agent')
[IO.File]::WriteAllText("$repo/skill/references/project-guide.md",'guide')
[IO.File]::WriteAllText("$repo/skill/scripts/extra.txt",'excluded')
[IO.File]::WriteAllText("$repo/rtl-check/node_modules/extra.txt",'excluded')
[IO.File]::WriteAllBytes("$repo/rtl-check/rtl-check.ps1",$before)
Invoke-TestGit init -q -b main
Assert-Install ([IO.Path]::GetFullPath((Invoke-TestGit rev-parse --show-toplevel)) -ceq $repo) 'Wrong fixture repo'
Invoke-TestGit config --local user.name 'Installer test'
Invoke-TestGit config --local user.email 'installer@example.invalid'
Invoke-TestGit add -f .
Invoke-TestGit commit -q -m initial
$initial = Invoke-TestGit rev-parse HEAD
[IO.File]::WriteAllText("$repo/tools/bootstrap.ps1",'from-main')
Invoke-TestGit add tools/bootstrap.ps1
[IO.File]::WriteAllBytes("$repo/rtl-check/rtl-check.ps1",$second)
Invoke-TestGit commit -qam second
$main = Invoke-TestGit rev-parse HEAD
Invoke-TestGit switch -qc feature
[IO.File]::WriteAllText("$repo/rtl-check/rtl-check.ps1",'feature')
Invoke-TestGit commit -qam feature
$feature = Invoke-TestGit rev-parse HEAD
[IO.File]::WriteAllText("$repo/rtl-check/rtl-check.ps1",'dirty')
[IO.File]::WriteAllText("$repo/tools/bootstrap.ps1",'dirty')
[IO.File]::WriteAllText("$repo/rtl-check/untracked.ps1",'untracked')
Assert-Install ((Invoke-TestInstall) -ceq $main) 'Default must resolve main even on another branch'
Assert-Content $target $second
Assert-Install ([IO.File]::ReadAllText("$target/scripts/tools/bootstrap.ps1") -ceq 'from-main') 'Bootstrap came from the wrong revision'
Assert-Install (!(Test-Path $backup) -and !(Test-Path "$target/scripts/extra.txt") -and
    !(Test-Path "$target/scripts/rtl-check/node_modules") -and !(Test-Path "$target/scripts/rtl-check/untracked.ps1")) 'Unexpected files'
'PASS Installs a clean main snapshot from a dirty feature checkout'
Invoke-TestInstall 'feature' 'Expected a local tag'
Invoke-TestInstall $feature 'neither tagged nor on main'
Assert-Content $target $second
Assert-Install (!(Test-Path $backup)) 'Rejected versions rotated the backup'
'PASS Rejects an unmerged branch and untagged commit without touching the installation'
Assert-Install ((Invoke-TestInstall $initial) -ceq $initial) 'Older main commit'
Assert-Install (!(Test-Path "$target/scripts/tools/bootstrap.ps1")) 'Older version inherited a new bootstrapper'
Assert-Content $target $before
Assert-Content $backup $second
'PASS Preserves exact file bytes and backs up the previous install'
Invoke-TestGit tag -a snapshot -m snapshot $feature
Assert-Install ((Invoke-TestInstall 'snapshot') -ceq $feature) 'Annotated tag'
Assert-Install ((Get-Content -LiteralPath "$target/VERSION" -Raw | ConvertFrom-Json).tag -ceq 'snapshot') 'Missing tag data'
Assert-Content $target ([Text.Encoding]::UTF8.GetBytes('feature'))
Assert-Content $backup $before
Assert-Install ((Invoke-TestInstall $feature) -ceq $feature) 'Tagged commit by SHA'
'PASS Accepts a tagged commit outside main and rotates a single backup'
[IO.File]::WriteAllText("$repo/skill/SKILL.md",'name: other-skill')
Invoke-TestGit commit -q -m broken -- skill/SKILL.md
Invoke-TestGit tag invalid-payload
$unchanged = (Get-FileHash "$backup/VERSION").Hash
Invoke-TestInstall 'invalid-payload' 'Unexpected skill identity'
Assert-Content $target ([Text.Encoding]::UTF8.GetBytes('feature'))
Assert-Install ((Get-FileHash "$backup/VERSION").Hash -ceq $unchanged -and
    @(Get-ChildItem -Force -LiteralPath $codex).Count -eq 2) 'Failed installation leaked files or changed the backup'
'PASS Rejects a bad payload before switching directories'

# Inject a failure in this fixture's installer after the old directories have moved.
$current = (Get-FileHash "$target/VERSION").Hash
$failure = [IO.File]::ReadAllText($script).Replace('[IO.Directory]::Move($stage, $target)', "throw 'switch failure'")
[IO.File]::WriteAllText($script, $failure)
Invoke-TestInstall 'main' 'switch failure'
Assert-Install ((Get-FileHash "$target/VERSION").Hash -ceq $current -and
    (Get-FileHash "$backup/VERSION").Hash -ceq $unchanged -and
    @(Get-ChildItem -Force -LiteralPath $codex).Count -eq 2) 'Rollback failed to restore both directories'
'PASS Restores the current skill and previous backup on a failed directory switch'

$resolved = (Resolve-Path -LiteralPath $lab).Path
if ([IO.Path]::GetDirectoryName($resolved) -cne $tmp -or [IO.Path]::GetFileName($resolved) -cne $name -or
    (Get-Item -LiteralPath $lab -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected path $resolved" }
Remove-Item -LiteralPath $resolved -Recurse -Force
