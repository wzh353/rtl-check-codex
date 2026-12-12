function ConvertTo-RtlParameterLiteral([long]$Value) {
    # Yosys assigns 33 bits to the unsigned magnitude in -2147483648.
    if ($Value -eq [int]::MinValue) { return "32'sh80000000" }
    if ($Value -ge [int]::MinValue -and $Value -le [int]::MaxValue) {
        return $Value.ToString([Globalization.CultureInfo]::InvariantCulture)
    }
    # Simulators can choose different widths for the same unsized decimal.
    return "64'sh" + $Value.ToString('x16')
}

function Get-RtlVerilogParameterOverride($Parameters) {
    if (!$Parameters -or !$Parameters.psbase.Count) { return '' }
    $items = foreach ($name in $Parameters.psbase.Keys) {
        $literal = ConvertTo-RtlParameterLiteral $Parameters[$name]
        ".\$name ($literal)"
    }
    return " #($($items -join ', '))"
}

function New-RtlYosysTop([string]$Top, $Parameters, [string]$Work) {
    $override = Get-RtlVerilogParameterOverride $Parameters
    if (!$override) { return @{top=$Top; commands=@()} }
    # A real HDL instance preserves signedness. The command-line -chparam
    # decoder can reject a minus sign or erase the sign of a sized constant.
    $wrapper = 'rtlcheck_config_' + [guid]::NewGuid().ToString('N')
    $model = $wrapper + '_model'
    $file = "$wrapper.sv"
    [IO.File]::WriteAllLines((Join-Path $Work $file), @("module $wrapper;", "  \$Top $override configured ();", 'endmodule'))
    # uniquify gives the derived module a known name without inferring parameter
    # widths or parsing a Yosys-generated module name. Discard the unconnected parent.
    return @{top=$model; commands=@("read_verilog -sv $file", "hierarchy -check -top $wrapper",
        "uniquify $wrapper/c:configured", "rename $wrapper.configured $model", "hierarchy -check -top $model")}
}

function Get-RtlFormalElaboration($Project, [string]$InputSha256) {
    $settings = $Project.Formal
    $parameters = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    $names = [string[]]@($settings.parameters.psbase.Keys)
    [Array]::Sort($names, [StringComparer]::Ordinal)
    foreach ($name in $names) {
        $parameters.Add($name, $settings.parameters[$name].ToString([Globalization.CultureInfo]::InvariantCulture))
    }
    # Arrays retain frontend order. Decimal strings round-trip through JSON
    # clients even for integers outside the JavaScript safe-integer range.
    $binding = [ordered]@{version=1; inputSha256=$InputSha256; top=$settings.top; parameters=$parameters;
        sources=@($Project.Sources + $settings.sources); includeDirs=@($Project.IncludeDirs); defines=@($Project.Defines)}
    $json = ConvertTo-Json -InputObject $binding -Compress -Depth 5
    $binding.sha256 = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($json)))
    return $binding
}
