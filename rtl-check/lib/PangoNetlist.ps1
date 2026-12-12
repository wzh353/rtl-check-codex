function Initialize-RtlPangoNetlistSimulation($Synthesis) {
    $installation = Split-Path -Parent (Split-Path -Parent $Synthesis.executable)
    $settings = $Synthesis.netlistSimulation
    $settings.libraryFamily = $Synthesis.family
    $settings.modelDirectory = Join-Path $installation 'arch/vendor/pango/verilog/bsim'
    if (-not [IO.Directory]::Exists($settings.modelDirectory)) {
        throw "PDS functional simulation models were not found: $($settings.modelDirectory)"
    }
    foreach ($file in $settings.libraries) {
        if (-not [IO.File]::Exists((Join-Path $settings.modelDirectory $file))) {
            throw "PDS simulation model '$file' was not found in $($settings.modelDirectory)."
        }
    }
}

function Get-RtlPangoNetlistModels($Settings, [string]$Netlist) {
    $models = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::Ordinal)
    foreach ($file in Get-ChildItem -LiteralPath $Settings.modelDirectory -File) {
        if ($file.Extension -cin '.v', '.sv') { $models.Add($file.Name, $file.FullName) }
    }
    $pending = [Collections.Generic.Queue[string]]::new()
    $pending.Enqueue($Netlist)
    foreach ($file in $Settings.libraries) { $pending.Enqueue((Join-Path $Settings.modelDirectory $file)) }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $tokens = [regex]::new('(?s:/\*.*?\*/)|//[^\r\n]*|"(?:\\.|[^"\\])*"|\\\S+|(?<name>[A-Za-z_][A-Za-z0-9_$]*)')
    while ($pending.Count) {
        Assert-RtlCheckActive
        $path = $pending.Dequeue()
        if (-not $seen.Add($path)) { continue }
        if ($path -cne $Netlist) { $path }
        $match = $tokens.Match([IO.File]::ReadAllText($path))
        while ($match.Success) {
            $name = $match.Groups['name']
            if ($name.Success) {
                foreach ($extension in '.v', '.sv') {
                    $model = $null
                    if ($models.TryGetValue($name.Value + $extension, [ref]$model) -and -not $seen.Contains($model)) {
                        $pending.Enqueue($model)
                    }
                }
            }
            $match = $match.NextMatch()
        }
    }
}

function Read-RtlPangoModelSimInterface([string]$Path, [string]$Top) {
    $document = [Xml.XmlDocument]::new()
    $reader = [Xml.XmlReader]::Create($Path)
    try { $document.Load($reader) }
    finally { $reader.Dispose() }
    $module = $document.DocumentElement
    if ($module.LocalName -cne 'interfaceDefinition' -or $module.GetAttribute('kind') -cne 'module' -or $module.GetAttribute('name') -cne $Top) {
        throw "ModelSim did not export a Verilog module interface for '$Top'."
    }
    $ports = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($port in $module.SelectNodes('portList/port')) {
        $name = $port.GetAttribute('name')
        $direction = $port.GetAttribute('direction')
        if (-not $name -or $ports.Contains($name) -or $direction -cnotin 'input', 'output', 'inout') {
            throw "ModelSim reported an invalid port in '$Top'."
        }
        $ports.Add($name, $direction)
    }
    $parameters = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($macro in $module.SelectNodes('macroList/macro[@paramKind="parameter"]')) {
        $name = $macro.GetAttribute('name')
        if ($name -cnotmatch '\A[A-Za-z_][A-Za-z0-9_$]*\z' -or $parameters.Contains($name)) {
            throw "ModelSim reported an invalid parameter in '$Top'."
        }
        $parameters.Add($name, $macro.GetAttribute('type'))
    }
    return @{ ports = $ports; parameters = $parameters }
}

function Get-RtlPangoReplayDeclaration([string]$Name, $Value, [string]$DeclaredType) {
    $description = $Value.description
    $signed = $true
    if ($DeclaredType -cmatch '^(?<type>integer|int|longint|shortint|byte|time|logic|bit)(?: (?<sign>signed|unsigned))?$') {
        # describe labels int and byte values without their unsigned qualifier.
        $type = $DeclaredType
        $signed = $Matches['sign'] -ceq 'signed' -or (-not $Matches['sign'] -and $Matches.type -cnotin 'time', 'logic', 'bit')
    } elseif ($description -cmatch '^(Integer|int|long|shortint|byte)$') {
        $type = if ($description -ceq 'long') { 'longint' } else { $description.ToLowerInvariant() }
    } elseif ($description -cmatch '^(?<signed>Signed )?(?<storage>Register|bit)(?: (?<range>\[-?\d+:-?\d+\]))?$') {
        $signed = [bool]$Matches['signed']
        $storage = if ($Matches.storage -ceq 'bit') { 'bit ' } else { '' }
        $type = $storage + $(if ($signed) { 'signed ' }) + $Matches['range']
    } else {
        throw "ModelSim reported an unsupported parameter shape for '$Name'. $description"
    }
    $base = if ($signed) { 'sb' } else { 'b' }
    $words = 'parameter', ([string]$type).Trim(), "$Name = $($Value.bits.Length)'$base$($Value.bits)"
    return ($words | Where-Object { $_ }) -join ' '
}

function Set-RtlPangoReplayParameters($Result, $Interfaces, $Elaboration, $RtlCheck, $Suite, [string]$ProbeWork, [string]$Top, [string]$Instance) {
    $names = @($Interfaces.rtl.parameters.psbase.Keys)
    $exported = @($Interfaces.exported.parameters.psbase.Keys)
    $Result.parameterBinding = [ordered]@{ status='checking'; method='modelsim_examine'; instance=$Instance; values=@() }
    $binding = $Result.parameterBinding
    if ($exported.Count -and (Compare-Object $names $exported -CaseSensitive)) {
        throw 'The PDS netlist exposes a different set of overridable parameters.'
    }
    foreach ($name in $names) {
        if (-not $Elaboration.values.Contains($name)) { throw "PDS did not report an elaborated value for '$Name'." }
    }
    $source = Find-RtlModelSimInstanceSource $RtlCheck $Top
    if (-not $source -or -not ($Suite.Sources | Where-Object { Test-RtlNetlistSource $source (Join-Path $ProbeWork $_) $RtlCheck.compile })) {
        throw "ModelSim did not resolve '$($binding.instance)' to the original RTL '$Top'."
    }
    $rtlValues = Read-RtlModelSimParameters $RtlCheck
    $binding.values = @(foreach ($name in $names) {
        [ordered]@{ name=$name; synthesized=$Elaboration.values[[string]$name]; rtl=$rtlValues[[string]$name]; replay=$null }
    })
    foreach ($value in $binding.values) {
        if (-not $value.synthesized -or -not $value.synthesized.bits -or -not $value.rtl) {
            throw "PDS and ModelSim did not both report a packed value for '$($value.name)'."
        }
        if ($value.synthesized.bits -cne $value.rtl.bits) {
            $binding.status = 'mismatch'
            Set-RtlHardwareGateFailure $Result 'error' 'netlist_parameter_mismatch' `
                "Parameter '$($value.name)' is $($value.synthesized.literal) in PDS and $($value.rtl.bits.Length)'b$($value.rtl.bits) in the public RTL instance."
            return
        }
    }
    $binding.status = 'rtl_matched'
    if (-not $exported.Count) {
        foreach ($value in $binding.values) { Get-RtlPangoReplayDeclaration $value.name $value.rtl $Interfaces.rtl.parameters[$value.name] }
    }
}

function Set-RtlPangoSimulationNetlist($Result, $Suite, $Synthesis, [string]$Build, [string]$Work, [string]$Logs,
                                      [int]$TimeoutSeconds, $Elaboration, [string]$Instance) {
    $Result.interface = [ordered]@{ method = 'modelsim_vlog_gen_xml'; reordered = $false; rtl = $null; exported = $null }
    $interfaces = @{}
    $rtlCheck = $null
    $rtlWork = $null
    foreach ($kind in 'rtl', 'exported') {
        $directory = Join-Path $Logs "interface-$kind"
        $probeWork = Join-Path $directory 'work'
        $probe = @{} + $Suite
        if ($kind -ceq 'rtl') {
            Copy-RtlInputs $Suite $Work $probeWork -Files $Result.testInputs
            Copy-RtlInputs $Suite $Build $probeWork -Files $Suite.Sources
            if ($Elaboration) {
                $probe.ElaborateOnly = $true
                $probe.InspectInstance = $Instance
                $probe.InspectParameters = @($Elaboration.values.psbase.Keys)
            }
        } else {
            $null = [IO.Directory]::CreateDirectory($probeWork)
            $probe.Sources = @('../../functional.vo')
            $probe.SimulationSources = @()
            $probe.Testbenches = @()
            $probe.IncludeDirs = @()
            $probe.Defines = @()
        }
        $check = Invoke-RtlModelSimCheck $probe $probeWork $directory $TimeoutSeconds -InterfaceTop $Synthesis.top
        $Result.interface[$kind] = [ordered]@{ compile = $check.compile; export = $check['interfaceExport']; path = $check['interfacePath']; ports = @() }
        if ($check.status -cne 'passed') {
            $Result.firstError = $check.firstError
            Set-RtlHardwareGateFailure $Result 'error' 'netlist_interface_error' "Could not read the $kind interface for '$($Synthesis.top)'. $($check.diagnostic)" $check.firstError
            return
        }
        try { $interfaces[$kind] = Read-RtlPangoModelSimInterface $check.interfacePath $Synthesis.top }
        catch {
            Set-RtlHardwareGateFailure $Result 'error' 'netlist_interface_error' $_.Exception.Message
            return
        }
        $Result.interface[$kind].sha256 = (Get-FileHash -LiteralPath $check.interfacePath).Hash
        $ports = $interfaces[$kind].ports
        $Result.interface[$kind].ports = @(foreach ($name in $ports.psbase.Keys) { [ordered]@{ name = $name; direction = $ports[$name] } })
        if ($kind -ceq 'rtl') {
            $rtlCheck = $check
            $rtlWork = $probeWork
            if ($check.elaborate) { $Result.interface.rtl.elaborate = $check.elaborate }
        }
    }

    $original = $interfaces.rtl.ports
    $exported = $interfaces.exported.ports
    $originalNames = @($original.psbase.Keys)
    $exportedNames = @($exported.psbase.Keys)
    if ($originalNames.Count -ne $exportedNames.Count -or @($originalNames | Where-Object { $original[$_] -cne $exported[[string]$_] }).Count) {
        Set-RtlHardwareGateFailure $Result 'error' 'netlist_interface_mismatch' 'The PDS netlist and RTL have different port names or directions.'
        return
    }
    $sourceOrder = $originalNames -join ','
    $exportOrder = $exportedNames -join ','
    $declarations = @()
    if ($Elaboration) {
        try {
            foreach ($name in $Elaboration.configured.psbase.Keys) {
                if (-not $interfaces.rtl.parameters.Contains($name)) { throw "The overridable parameters of '$($Synthesis.top)' omit '$name'." }
            }
            if ($interfaces.rtl.parameters.psbase.Count) {
                $declarations = @(Set-RtlPangoReplayParameters $Result $interfaces $Elaboration $rtlCheck $Suite $rtlWork $Synthesis.top $Instance)
            }
        } catch {
            if ($Result['parameterBinding']) { $Result.parameterBinding.status = 'unverified' }
            Set-RtlHardwareGateFailure $Result 'error' 'netlist_parameter_evidence' $_.Exception.Message
            return
        }
        if ($Result.status -cne 'passed') { return }
    }
    $reorder = $sourceOrder -cne $exportOrder
    if (-not ($reorder -or $declarations.Count -or $Result['sdf'])) { return }

    $text = [IO.File]::ReadAllText($Result.netlistPath)
    if ($reorder -or $declarations.Count) {
        # Adapt the interface without changing the routed cells or connections.
        $name = [regex]::Escape($Synthesis.top)
        $identifier = '[A-Za-z_][A-Za-z0-9_$]*'
        $pattern = "(?m)^[ \t]*module\s+$name\s*\((?<ports>\s*$identifier(?:\s*,\s*$identifier)*\s*)\)\s*;"
        $header = [regex]::Match($text, $pattern)
        $list = $header.Groups['ports']
        if (-not $header.Success -or ($list.Value -creplace '\s+', '') -cne $exportOrder) {
            Set-RtlHardwareGateFailure $Result 'error' 'netlist_interface_mismatch' 'Could not adapt the PDS module header to the original RTL interface.'
            return
        }
        $parameterList = if ($declarations.Count) { '#(' + ($declarations -join ', ') + ') ' } else { '' }
        $portList = if ($reorder) { "`n    " + ($originalNames -join ",`n    ") + "`n" } else { $list.Value }
        $open = $list.Index - 1
        $text = $text.Substring(0, $open) + $parameterList + '(' + $portList + $text.Substring($list.Index + $list.Length)
    }
    $file = 'functional-bound.vo'
    if ($Result['sdf']) {
        try { $text = Remove-RtlEmbeddedSdf $text $Result.exportedSdfPath 'PDS' }
        catch {
            $Result.sdf.status = 'invalid'
            Set-RtlHardwareGateFailure $Result 'error' 'netlist_sdf_reference' $_.Exception.Message
            return
        }
        $file = 'timing-bound.vo'
    }
    $bound = Join-Path $Logs $file
    [IO.File]::WriteAllText($bound, $text)
    $Result.netlistPath = $bound
    $Result.netlistSha256 = (Get-FileHash -LiteralPath $bound).Hash
    $Result.interface.reordered = $reorder
}

function Confirm-RtlPangoReplayParameters($Result, $Check) {
    $binding = $Result.parameterBinding
    try { $actual = Read-RtlModelSimParameters $Check }
    catch {
        $binding.status = 'unverified'
        Set-RtlHardwareGateFailure $Result 'error' 'netlist_parameter_evidence' $_.Exception.Message
        return
    }
    foreach ($value in $binding.values) {
        $value.replay = $actual[[string]$value.name]
        if (-not $value.replay) {
            $binding.status = 'unverified'
            Set-RtlHardwareGateFailure $Result 'error' 'netlist_parameter_evidence' "ModelSim did not report '$($value.name)' from the loaded functional netlist."
            return
        }
        if ($value.replay.bits -cne $value.rtl.bits -or $value.replay.description -cne $value.rtl.description) {
            $binding.status = 'mismatch'
            $message = "ModelSim loaded '$($value.name)' as $($value.replay.bits) ($($value.replay.description)). The public RTL uses $($value.rtl.bits) ($($value.rtl.description))."
            Set-RtlHardwareGateFailure $Result 'error' 'netlist_parameter_mismatch' $message
            return
        }
    }
    $binding.status = 'matched'
}
