function Read-RtlQuartusFitterPanels([string]$Path, [string[]]$Names) {
    $panels = @{}
    $panel = $null
    $lineNo = 0
    $reader = [IO.File]::OpenText($Path)
    try {
        while ($null -ne ($line = $reader.ReadLine())) {
            $lineNo++
            $text = $line.Trim()
            if ($text -cmatch '^;\s*([^;]+?)\s*;$' -and $Matches[1] -cin $Names) {
                $name = $Matches[1]
                if ($panel -or $panels.ContainsKey($name)) { throw [FormatException]::new("Overlapping or duplicate Fitter panel at line $lineNo.") }
                $panel = @{line=$lineNo; rows=[Collections.Generic.List[object]]::new()}
                $panels[$name] = $panel
                $border = $false
            } elseif ($panel) {
                if ($text -cmatch '^\+(?:-+\+)+$') { $border = $true }
                elseif ($text -cmatch '^;(.*);$') {
                    $panel.rows.Add(@{line=$lineNo; text=$text; cells=@($Matches[1].Split(';').Trim())})
                    $border = $false
                } elseif ($border -and $panel.rows.Count -and (-not $text -or $text -cmatch '^(?:\*\s|Note:)')) {
                    $panel = $null
                }
                else { throw [FormatException]::new("Incomplete Fitter table at line $lineNo.") }
            }
        }
    } finally { $reader.Dispose() }
    if ($panel) { throw [FormatException]::new('Fitter report ended inside an evidence panel.') }
    return $panels
}
