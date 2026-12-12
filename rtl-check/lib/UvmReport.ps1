function Close-RtlUvmSummary($Result, $Block) {
    if (-not $Block) { return }
    if ($Block.invalid -or $Block.counts.Count -ne 4) {
        $Result.incompleteCount++
        if (-not $Result.firstIncomplete) {
            $Result.firstIncomplete = @{log = $Block.log; logLine = $Block.line}
        }
    } else {
        $Result.counts = $Block.counts
    }
}

function Get-RtlUvmEvent([Text.RegularExpressions.Match]$Match, [string]$Text, [string]$Log,
                         [long]$LogLine, [string]$WorkDirectory) {
    $g = $Match.Groups
    $file = if ($g['file'].Success) { $g['file'].Value.Trim('"') }
    $lineNumber = 0
    $line = if ([int]::TryParse($g['line'].Value, [ref]$lineNumber)) { $lineNumber }
    $stamp = $g['time'].Value.Trim()
    $explicit = [regex]::Match($stamp, '^(\d+(?:\.\d+)?)\s*(fs|ps|ns|us|ms|sec|s)$')
    $value = [decimal]0
    $time = if ($explicit.Success -and [decimal]::TryParse($explicit.Groups[1].Value,
        [Globalization.NumberStyles]::AllowDecimalPoint, [cultureinfo]::InvariantCulture, [ref]$value)) { $value }
    $message = $g['message'].Value
    return [ordered]@{
        file = $file; inputFile = Get-RtlDiagnosticInputFile $file $WorkDirectory; line = $line
        severity = $g['severity'].Value; id = $g['id'].Value; scope = $g['scope'].Value.Trim()
        timeText = $stamp; simulationTime = $time; simulationTimeUnit = if ($null -ne $time) { $explicit.Groups[2].Value }
        message = $message.Substring(0, [Math]::Min(2000, $message.Length))
        text = $Text.Substring(0, [Math]::Min(2400, $Text.Length))
        textHash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Text)))
        log = $Log; logLine = $LogLine
    }
}

function Add-RtlUvmReport($Report, [string]$WorkDirectory, [switch]$Required) {
    $process = $Report.simulate
    if (-not $process) { return }
    $banner = '--- UVM Report Summary ---'
    $prefix = '^\s*(?:#\s*)?'
    $event = [regex]('^(?<severity>UVM_ERROR|UVM_FATAL)(?:\([^)]+\))?\s+(?:(?<file>.+?)\((?<line>\d+)\)\s+)?' +
        '@\s*(?<time>[^:]+):\s*(?:(?<scope>.+?)\s+)?\[(?<id>[^\]]*)\]\s*(?<message>.*)$')
    $indicator = $prefix + '(?:--- UVM Report Summary ---\s*$|UVM_(?:ERROR|FATAL)(?:\([^)]+\))?\s+(?:@|.+\(\d+\)\s+@))'
    $result = [ordered]@{
        required = [bool]$Required; summaryCount = 0; incompleteCount = 0; counts = $null
        firstNonzero = $null; firstIncomplete = $null; firstEvent = $null
    }
    foreach ($log in @($process.stdout, $process.stderr)) {
        if (-not (Select-String -LiteralPath $log -Pattern $indicator -CaseSensitive -Quiet)) { continue }
        $block = $null
        $number = [long]0
        foreach ($raw in [IO.File]::ReadLines($log)) {
            $number++
            $text = [regex]::Replace($raw, $prefix, '').TrimEnd()
            if ($text -ceq $banner) {
                Close-RtlUvmSummary $result $block
                $result.summaryCount++
                $block = @{state = 'header'; counts = [ordered]@{}; invalid = $false; log = $log; line = $number}
                continue
            }
            if (-not $result.firstEvent) {
                $match = $event.Match($text)
                if ($match.Success) { $result.firstEvent = Get-RtlUvmEvent $match $raw $log $number $WorkDirectory }
            }
            if (-not $block) { continue }
            if ($text -ceq '** Report counts by severity' -and $block.state -eq 'header') {
                $block.state = 'counts'
                continue
            }
            if ($block.state -eq 'header' -and ($text -eq '' -or $text -cmatch '^Quit count (?:reached!|:)')) { continue }
            if ($block.state -eq 'counts' -and $text -cmatch '^(UVM_(?:INFO|WARNING|ERROR|FATAL))\s*:\s*(.*)$') {
                $severity = $Matches[1]
                $count = [long]0
                $valid = [long]::TryParse($Matches[2], [Globalization.NumberStyles]::None, [cultureinfo]::InvariantCulture, [ref]$count)
                if (-not $valid -or $block.counts.Contains($severity)) {
                    $block.invalid = $true
                } else {
                    $block.counts[$severity] = $count
                }
                if (-not $result.firstNonzero -and $count -gt 0 -and $severity -cin @('UVM_ERROR','UVM_FATAL')) {
                    $result.firstNonzero = @{severity = $severity; value = $count; log = $log; logLine = $number}
                }
                continue
            }
            Close-RtlUvmSummary $result $block
            $block = $null
        }
        Close-RtlUvmSummary $result $block
    }
    if (-not $Required -and -not $result.summaryCount -and -not $result.firstEvent) { return }
    $Report.uvmReport = $result
    # A native tool failure, timeout or assertion keeps its original classification.
    if ($Report.status -ne 'passed' -and -not ($Report.status -eq 'failed' -and -not $Report.timedOut -and
        -not $Report.firstError -and $process.exitCode -eq 0 -and $Report.diagnostic -like 'Simulation ended without the success line:*')) { return }
    if ($result.firstEvent -or $result.firstNonzero) {
        $Report.status = 'failed'
        $Report.firstError = $result.firstEvent
        $message = if ($result.firstNonzero) {
            "UVM reported $($result.firstNonzero.severity) count $($result.firstNonzero.value)."
        } else { "UVM reported $($result.firstEvent.severity) [$($result.firstEvent.id)]." }
        $Report.diagnostic = Get-RtlDiagnostics $process $message $Report.firstError
    } elseif ($result.incompleteCount -or -not $result.summaryCount) {
        $Report.status = 'error'
        $Report.diagnostic = Get-RtlDiagnostics $process 'Missing or incomplete UVM Report Summary. Check the testbench report server and the simulator transcript.' $null
    }
}
