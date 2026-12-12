function Get-RtlFormalAsyncReset($Module, [string]$Work) {
    $banks = @($Module.cells.GetEnumerator() | Where-Object { $_.Value.type -cin '$adff','$adffe' })
    if (!$banks.Count) { return }

    $reset = [ordered]@{status='unsupported'; sampling='held_input_level'; registers=$banks.Count; inputs=@()}
    $ports = [Collections.Generic.Dictionary[long,string]]::new()
    foreach ($entry in $Module.ports.GetEnumerator()) {
        $p = $entry.Value
        if ($p.direction -ceq 'input' -and $p.bits.Count -eq 1 -and $p.bits[0] -isnot [string]) {
            $null = $ports.TryAdd($p.bits[0], $entry.Key)
        }
    }
    $inputs = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
    foreach ($bank in $banks) {
        $cell = $bank.Value
        $pin = $cell.connections.ARST
        $polarity = [string]$cell.parameters.ARST_POLARITY
        $value = [string]$cell.parameters.ARST_VALUE
        if ($pin.Count -ne 1 -or $pin[0] -is [string] -or !$ports.ContainsKey($pin[0]) -or
            $polarity -cnotmatch '\A(?:0+|0*1)\z' -or $value -cnotmatch '\A[01]+\z' -or $value.Length -ne $cell.connections.Q.Count) {
            $reset.site = [ordered]@{id=$bank.Key; file=$null; line=$null}
            Set-RtlFormalSourceLocation $reset.site $cell $Work
            return $reset
        }
        $port = $ports[$pin[0]]
        $level = [int]$polarity.EndsWith('1')
        $key = "$port/$level"
        if (!$inputs.Contains($key)) { $inputs[$key] = [ordered]@{port=$port; activeLevel=$level; registers=0; bits=0} }
        $inputs[$key].registers++
        $inputs[$key].bits += $value.Length
    }
    $reset.inputs = @($inputs.Values)
    $reset.status = 'qualified'
    return $reset
}

function Get-RtlSampledResetPasses {
    'async2sync -nolower t:$adff t:$adffe %u'
    'dffunmap'
    'check -assert'
}

function Convert-RtlFormalAsyncReset($Settings, $Result, $Module, [string]$Work, [string]$Logs, [int]$TimeoutSeconds) {
    $reset = Get-RtlFormalAsyncReset $Module $Work
    if (!$reset) { return }
    $Result.asyncReset = $reset
    if ($reset.status -ceq 'unsupported') {
        Set-RtlHardwareGateFailure $Result 'error' 'unsupported_async_reset' 'Sampled async-reset proof needs a one-bit top-level input and a defined binary reset value.'
        return
    }
    $reset.status = 'error'
    $reset.sampledModel = Join-Path $Work 'sampled-reset.json'
    [IO.File]::WriteAllLines((Join-Path $Work 'sample-reset.ys'),
        (@('read_json prepared.json') + @(Get-RtlSampledResetPasses) + @('write_json sampled-reset.json')))
    $reset.process = Invoke-RtlFormalScript $Settings.executable 'sample-reset.ys' $Work (Join-Path $Logs 'sample-reset') $TimeoutSeconds
    if ($reset.process.timedOut -or $reset.process.exitCode -ne 0 -or ![IO.File]::Exists($reset.sampledModel)) {
        $Result.process = $reset.process
        $reason = if ($reset.process.timedOut) { 'async_reset_preparation_timeout' } else { 'async_reset_preparation_error' }
        Set-RtlHardwareGateFailure $Result 'error' $reason 'Yosys could not prepare the sampled model for the asynchronous reset.'
        return
    }
    try {
        $model = [IO.File]::ReadAllText($reset.sampledModel) | ConvertFrom-Json -AsHashtable
        $sampled = $model.modules[$Result.modelTop]
        if (!$sampled -or !(Test-RtlFormalClock $sampled $Settings.clock)) { throw 'The sampled model does not have the verified clock.' }
    } catch {
        $Result.process = $reset.process
        Set-RtlHardwareGateFailure $Result 'error' 'async_reset_preparation_error' $_.Exception.Message
        return
    }
    $reset.status = 'modeled'
    return $model
}
