#requires -Version 7.2
<#
.SYNOPSIS
Measure existing Codex RTL backups and top-level legacy tmp directories without following links.
.DESCRIPTION
Read-only on the inputs. Outputs inventory.csv and README.md to a separate local
directory. Byte totals count regular file entries, not unique data or allocated blocks.
An inaccessible subtree is logged and the command reports an incomplete inventory.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LegacyTmp,
    [string]$CodexHome = (Join-Path $HOME '.codex'),
    [string]$OutputDirectory = (Join-Path (Split-Path -Parent $PSScriptRoot) 'tmp/legacy-inventory')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$started = [DateTimeOffset]::Now
function Get-PlainPath([string]$Path) {
    $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $node = [IO.DirectoryInfo]::new($full)
    while ($node) {
        if ($node.Exists -and $node.Attributes.HasFlag([IO.FileAttributes]::ReparsePoint)) {
            throw "Refusing linked root or ancestor: $($node.FullName)"
        }
        $node = $node.Parent
    }
    [IO.Path]::TrimEndingDirectorySeparator($full)
}
$homeDir = Get-PlainPath $CodexHome
$tmpDir = Get-PlainPath $LegacyTmp
$out = Get-PlainPath $OutputDirectory
foreach ($inputRoot in $homeDir, $tmpDir) {
    if (![IO.Directory]::Exists($inputRoot)) { throw "Directory not found: $inputRoot" }
    $relative = [IO.Path]::GetRelativePath($inputRoot, $out)
    if (![IO.Path]::IsPathRooted($relative) -and $relative -notmatch '^\.\.([\\/]|$)') {
        throw "Output must be outside $inputRoot"
    }
}
$null = [IO.Directory]::CreateDirectory($out)
$csv = Join-Path $out 'inventory.csv'
$report = Join-Path $out 'README.md'
foreach ($file in $csv, $report) {
    if (Test-Path -LiteralPath $file) { throw "Use a fresh output directory. File exists: $file" }
}

# Enumerate in managed code to avoid constructing PowerShell objects for millions
# of files. Each folder has its own error boundary. Hidden and system files count.
if (!('RtlInventory.DirectorySize' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Collections.Generic;
namespace RtlInventory {
    public class DirectorySize {
        public long Bytes, Files, Links, Errors;
        public string FirstError;
        public bool HasEnvironment;

        public static DirectorySize Read(FileSystemInfo item) {
            var result = new DirectorySize();
            var pending = new Stack<FileSystemInfo>();
            pending.Push(item);
            while (pending.Count != 0) {
                var entry = pending.Pop();
                try {
                    if ((entry.Attributes & FileAttributes.ReparsePoint) != 0) {
                        result.Links++;
                        continue;
                    }
                    var dir = entry as DirectoryInfo;
                    if (dir == null) {
                        result.Bytes += ((FileInfo)entry).Length;
                        result.Files++;
                        continue;
                    }
                    foreach (var child in dir.EnumerateFileSystemInfos()) {
                        if ((child.Attributes & FileAttributes.ReparsePoint) != 0) {
                            result.Links++;
                            continue;
                        }
                        switch (child.Name.ToLowerInvariant()) {
                            case "node_modules": case "pyvenv.cfg":
                            case "site-packages": case "verification-env.ps1":
                            case "yowasp-yosys.exe": case "codex.exe":
                                result.HasEnvironment = true;
                                break;
                        }
                        if (child is DirectoryInfo) {
                            pending.Push(child);
                        } else {
                            result.Bytes += ((FileInfo)child).Length;
                            result.Files++;
                        }
                    }
                } catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException) {
                    result.Errors++;
                    if (result.FirstError == null)
                        result.FirstError = entry.FullName + " - " + ex.Message;
                }
            }
            return result;
        }
    }
}
'@
}

function Read-LegacyEntry([IO.FileSystemInfo]$Entry, [string]$Group) {
    $s = [RtlInventory.DirectorySize]::Read($Entry)
    [pscustomobject]@{
        Group = $Group
        Path = $Entry.FullName
        LastWriteUtc = $Entry.LastWriteTimeUtc.ToString('o')
        LogicalBytes = $s.Bytes
        GiB = [math]::Round($s.Bytes / 1GB, 6)
        Files = $s.Files
        SkippedLinks = $s.Links
        EnvironmentHint = $s.HasEnvironment
        ReadErrors = $s.Errors
        FirstError = $s.FirstError
    }
}
$backups = [IO.DirectoryInfo]::new($homeDir).GetFileSystemInfos('rtl-check-*backup*')
$dirs = [IO.DirectoryInfo]::new($tmpDir).GetDirectories()
$rows = @(
    foreach ($item in $backups) {
        $group = switch -Wildcard ($item.Name) {
            'rtl-check-skill-backup-*' { 'Skill'; break }
            'rtl-check-mcp-backup-*' { 'MCP'; break }
            'rtl-check-repair-backup' { 'Fixed'; break }
            default { 'Backup' }
        }
        Read-LegacyEntry $item $group
    }
    foreach ($dir in $dirs) {
        $group = if ($dir.Name -like 'rtl-*') { 'RTL' } else { 'Other' }
        Read-LegacyEntry $dir $group
    }
)
$rows = @($rows | Sort-Object Group, @{Expression='LogicalBytes'; Descending=$true}, Path)
if ($rows.Count) { $rows | Export-Csv -LiteralPath $csv -Encoding utf8BOM -NoClobber }
else { [IO.File]::WriteAllText($csv, 'Group,Path,LastWriteUtc,LogicalBytes,GiB,Files,SkippedLinks,EnvironmentHint,ReadErrors,FirstError') }

function Get-Total($Entries, [string]$Property) {
    if (!$Entries.Count) { return 0L }
    [long]($Entries | Measure-Object -Property $Property -Sum).Sum
}
$backupRows = @($rows | Where-Object Group -NotIn 'RTL','Other')
$rtlRows = @($rows | Where-Object Group -EQ RTL)
$otherRows = @($rows | Where-Object Group -EQ Other)
$hints = @($rtlRows | Where-Object EnvironmentHint)
$errorCount = Get-Total $rows ReadErrors
function Format-Row([string]$Name, $Items) {
    $bytes = Get-Total $Items LogicalBytes
    "| $Name | $($Items.Count) | $bytes | $([math]::Round($bytes / 1GB, 3)) | $(Get-Total $Items Files) | $(Get-Total $Items SkippedLinks) | $(Get-Total $Items ReadErrors) |"
}
$finished = [DateTimeOffset]::Now
$summary = @(
    '# RTL 迁移前的只读空间盘点'
    ''
    "扫描时间为 $($started.ToString('yyyy-MM-dd HH:mm:ss zzz')) 至 $($finished.ToString('yyyy-MM-dd HH:mm:ss zzz'))。未移动或删除任何目录。"
    ''
    '| 分组 | 条目 | 逻辑字节 | GiB | 文件 | 跳过链接 | 读取错误 |'
    '|---|---:|---:|---:|---:|---:|---:|'
    Format-Row '旧备份' $backupRows
    Format-Row '临时目录中以 rtl- 开头的目录' $rtlRows
    Format-Row '其他临时目录，排除在本次清理范围外' $otherRows
    Format-Row '盘点合计' $rows
    ''
    '## 如何审阅'
    ''
    "完整清单见 [inventory.csv](inventory.csv)，共 $($rows.Count) 个一级条目。CSV 未按大小或数量截断，简报仅展示最大的十个 RTL 目录。"
    "- 备份目录为 $homeDir 下匹配 rtl-check-*backup* 的所有条目。Skill 和 MCP 分列。Fixed 是迁移后使用的单份回退备份，应保留。"
    "- 临时目录为 $tmpDir 下所有直接子目录。顶层散文件不在统计范围内。分组依据名称，无法据此确认历史用途、是否在用或能否删除。"
    "- RTL 组有 $($hints.Count) 个目录发现工具、依赖或验证环境标记，合计 $([math]::Round((Get-Total $hints LogicalBytes) / 1GB, 3)) GiB。请优先复查 EnvironmentHint 为 True 的目录。未发现标记也不能保证无依赖。"
    '- 按目录树累计普通文件逻辑长度，含隐藏文件，1 GiB 等于 1,073,741,824 字节。硬链接按路径计数，压缩或稀疏文件的实际占用可能不同。目录联接、符号链接和其他重解析点均不跟随。'
    "- 本次读取错误合计 $errorCount。遇到错误的条目按已读取部分统计，FirstError 记录首个异常。目录若在扫描期间变动，结果仅反映枚举时的状态。"
    '- 请确认具体路径后再考虑清理。此脚本没有删除功能。'
    ''
    '## 最大的十个 RTL 临时目录'
    ''
    '| 目录名 | GiB | 检出环境标记 |'
    '|---|---:|---|'
    foreach ($row in @($rtlRows | Select-Object -First 10)) {
        "| $([IO.Path]::GetFileName($row.Path)) | $($row.GiB) | $($row.EnvironmentHint) |"
    }
)
[IO.File]::WriteAllLines($report, [string[]]$summary)
$summary[6..9]
$report
if ($errorCount) { throw "Inventory incomplete. See $csv" }
