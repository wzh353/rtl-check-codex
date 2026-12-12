#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Report,
    [string]$Domain,
    [string]$AddressChannel = 'address',
    [string]$DataChannel = 'data',
    [string]$ResponseChannel = 'response',
    [string]$PinMap,
    [switch]$StartsIdle
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib/Check.ps1')

. (Join-Path $PSScriptRoot 'lib/AxiLedger.ps1')

function Add-AxiBeat($Burst, $Transfer, [int]$BusBytes, $Issues) {
    $index = $Burst.dataBeats.Count
    $beatAddress = $Burst.alignedAddress + $index*$Burst.bytesPerBeat
    $lowAddress = if ($index -eq 0) { $Burst.addressValue } else { $beatAddress }
    $endAddress = $beatAddress + $Burst.bytesPerBeat - 1
    $busBase = $beatAddress - ($beatAddress % $BusBytes)
    $last = [string][int]($index -eq $Burst.beats-1)
    if ($Transfer.last -cnotin '0','1') {
        $Issues.Add([ordered]@{severity='inconclusive';kind='unknown_wlast';tick=$Transfer.tick;burst=$Burst.sequence;beat=$index})
    } elseif ($Transfer.last -cne $last) {
        $Issues.Add([ordered]@{severity='violation';kind='wlast_mismatch';tick=$Transfer.tick;burst=$Burst.sequence;beat=$index;expected=$last;observed=$Transfer.last})
    }
    $written = [Collections.Generic.List[object]]::new()
    $unknown = [Collections.Generic.List[int]]::new()
    for ($lane=0; $lane -lt $BusBytes; $lane++) {
        $strobe = $Transfer.strobe[$BusBytes-1-$lane]
        if ($strobe -cin 'X','Z') { $unknown.Add($lane); continue }
        if ($strobe -cne '1') { continue }
        $address = $busBase+$lane
        $included = $address -ge $lowAddress -and $address -le $endAddress
        if (!$included) {
            $Issues.Add([ordered]@{severity='violation';kind='strobe_outside_transfer';tick=$Transfer.tick;
                burst=$Burst.sequence;beat=$index;lane=$lane;address=Format-RtlAxiAddress $address})
        }
        $bits = $Transfer.data.Substring(8*($BusBytes-1-$lane),8)
        $hex = if ($bits -cmatch '\A[01]+\z') { '0x{0:X2}' -f [Convert]::ToByte($bits,2) }
        $written.Add([ordered]@{lane=$lane;address=Format-RtlAxiAddress $address;bits=$bits;hex=$hex;withinTransfer=$included})
    }
    if ($unknown.Count) {
        $Issues.Add([ordered]@{severity='inconclusive';kind='unknown_strobe';tick=$Transfer.tick;burst=$Burst.sequence;beat=$index;lanes=$unknown.ToArray()})
    }
    $Burst.dataBeats.Add([ordered]@{tick=$Transfer.tick;index=$index;last=$Transfer.last;strobe=$Transfer.strobe;
        data=$Transfer.data;enabledBytes=$written.ToArray();indeterminateLanes=$unknown.ToArray()})
}

$addressFields = 'awaddr','awlen','awsize','awburst'
$roles = @(
    @{name=$AddressChannel;fields=$addressFields+@('awid')},
    @{name=$DataChannel;fields=@('wdata','wstrb','wlast')},
    @{name=$ResponseChannel;fields=@('bresp','bid')}
)
$trace = Open-RtlAxiTrace $Report $Domain $roles @('awid','bid') $PinMap
$fields = $trace.fields
$channels = $trace.channels
$groups = $roles.name
$hasIds = $trace.idWidth -gt 0
$header = $trace.header
$busBytes = [int]$header.variables[$fields.wstrb].width
$addressWidth = [int]$header.variables[$fields.awaddr].width
if ($busBytes -lt 1 -or $busBytes -gt 128 -or ($busBytes -band ($busBytes-1)) -ne 0 -or
    $header.variables[$fields.wdata].width -ne 8*$busBytes -or $addressWidth -lt 1 -or $addressWidth -gt 64 -or
    $header.variables[$fields.awlen].width -ne 8 -or $header.variables[$fields.awsize].width -ne 3 -or
    $header.variables[$fields.awburst].width -ne 2 -or $header.variables[$fields.wlast].width -ne 1 -or
    $header.variables[$fields.bresp].width -ne 2) {
    throw 'The captured fields do not have supported AXI4 write widths.'
}

$addresses = [Collections.Generic.Queue[object]]::new()
$data = [Collections.Generic.Queue[object]]::new()
$responses = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
$bursts = [Collections.Generic.List[object]]::new()
$issues = [Collections.Generic.List[object]]::new()
$resets = [Collections.Generic.List[object]]::new()
$trusted = [bool]$StartsIdle
$reportedUnanchored = $false
$wasInReset = $false
$offer = $null

foreach ($row in $trace.window.samples) {
    $state = Get-RtlAxiResetState $row $trace.reset
    if ($state -ceq 'active') {
        if (!$wasInReset) {
            $event = [ordered]@{tick=$row.tick;waitingForW=$addresses.Count;unpairedW=$data.Count;waitingForB=Get-RtlAxiQueueCount $responses}
            $unresolved = !$trusted -and ($addresses.Count -or $data.Count -or $responses.Count)
            if ($unresolved) { $event.attributionKnown = $false }
            $resets.Add($event)
            $endState = if ($unresolved) { 'unresolved_at_reset' } else { 'reset_aborted' }
            foreach ($burst in $addresses) { $burst.status = $endState }
            foreach ($queue in $responses.Values) {
                foreach ($burst in $queue) { $burst.status = $endState }
            }

            $addresses.Clear()
            $data.Clear()
            $responses.Clear()
            $offer = $null
            $trusted = $true
        }
        $wasInReset = $true
        continue
    }
    $wasInReset = $false
    if (!$trusted) {
        if (!$reportedUnanchored) {
            $issues.Add([ordered]@{severity='inconclusive';kind='window_without_known_idle';tick=$row.tick})
            $reportedUnanchored = $true
        }
        continue
    }
    $bValid = $row.pins[$channels[$ResponseChannel].valid]
    if ($state -ceq 'unknown' -or $bValid -cnotin '0','1' -or @($groups | Where-Object { $row.channels[$_] -ceq 'indeterminate' }).Count) {
        $issues.Add([ordered]@{severity='inconclusive';kind='unknown_transfer_or_reset';tick=$row.tick})
        $trusted = $false
        $reportedUnanchored = $true
        continue
    }

    # Inspect the B offer before pairing any AW or W accepted on this same edge.
    if ($bValid -ceq '1') {
        $responseId = if ($hasIds) { $row.pins[$fields.bid] } else { '' }
        $code = $row.pins[$fields.bresp]
        $knownId = !$hasIds -or $responseId -cmatch '\A[01]+\z'
        $ready = $null
        $matching = $responses.TryGetValue($responseId, [ref]$ready)
        if (!$offer) {
            $offer = @{tick=$row.tick; id=$responseId; bits=$code; stable=$true}
            if (!$knownId) {
                $issues.Add([ordered]@{severity='inconclusive';kind='unknown_bid';tick=$row.tick;idBits=$responseId})
            } elseif (!$matching) {
                $issue = [ordered]@{severity='violation';kind='bvalid_before_completed_aw_and_w';tick=$row.tick}
                if ($hasIds) {
                    $issue.idBits = $responseId
                    $issue.eligibleIds = @($responses.Keys | Sort-Object)
                }
                $issues.Add($issue)
            }
        } elseif ($offer.stable -and ($responseId -cne $offer.id -or $code -cne $offer.bits)) {
            $issue = [ordered]@{severity='violation';kind='b_payload_changed_before_handshake';tick=$row.tick;
                firstValidTick=$offer.tick;expectedResponse=$offer.bits;observedResponse=$code}
            if ($hasIds) {
                $issue.expectedIdBits = $offer.id
                $issue.observedIdBits = $responseId
            }
            $issues.Add($issue)
            $offer.stable = $false
        }
        if ($row.channels[$ResponseChannel] -ceq 'transfer') {
            if ($code -cnotmatch '\A[01]+\z') {
                $issues.Add([ordered]@{severity='inconclusive';kind='unknown_bresp';tick=$row.tick})
            }
            if ($knownId -and $offer.stable -and $matching) {
                $burst = $ready.Dequeue()
                if (!$ready.Count) { $null = $responses.Remove($responseId) }
                $burst.response = [ordered]@{firstValidTick=$offer.tick;tick=$row.tick;bits=$code}
                if ($hasIds) { $burst.response.idBits = $responseId }
                $burst.status = 'responded'
            } else {
                if ($knownId -and $offer.stable) {
                    $issue = [ordered]@{severity='violation';kind='unmatched_b_handshake';tick=$row.tick;response=$code}
                    if ($hasIds) { $issue.idBits = $responseId }
                    $issues.Add($issue)
                }
                $trusted = $false
                $reportedUnanchored = $true
            }
            $offer = $null
            if (!$trusted) { continue }
        }
    } elseif ($offer) {
        $issues.Add([ordered]@{severity='violation';kind='bvalid_dropped_before_handshake';tick=$row.tick;firstValidTick=$offer.tick})
        $offer = $null
    }

    if ($row.channels[$AddressChannel] -ceq 'transfer') {
        $type = $row.pins[$fields.awburst]
        if ($type -cne '01' -or @($addressFields | Where-Object { $row.pins[$fields[$_]] -cnotmatch '\A[01]+\z' }).Count) {
            $issues.Add([ordered]@{severity='inconclusive';kind='unsupported_or_unknown_address';tick=$row.tick;burstType=$type})
            $trusted = $false
            $reportedUnanchored = $true
            continue
        }
        if ($hasIds -and $row.pins[$fields.awid] -cnotmatch '\A[01]+\z') {
            $issues.Add([ordered]@{severity='inconclusive';kind='unknown_awid';tick=$row.tick;idBits=$row.pins[$fields.awid]})
            $trusted = $false
            $reportedUnanchored = $true
            continue
        }
        $extent = Get-RtlAxiIncrGeometry $row.pins[$fields.awaddr] $row.pins[$fields.awlen] $row.pins[$fields.awsize] $addressWidth $busBytes
        $sequence = $bursts.Count+1
        if (!$extent.valid) {
            $issues.Add([ordered]@{severity='violation';kind='invalid_incr_extent';tick=$row.tick;burst=$sequence;
                address=Format-RtlAxiAddress $extent.addressValue;endAddress=Format-RtlAxiAddress $extent.endAddress;bytesPerBeat=$extent.bytesPerBeat})
        }
        $burst = [ordered]@{sequence=$sequence;address=Format-RtlAxiAddress $extent.addressValue;
            addressValue=$extent.addressValue;alignedAddress=$extent.alignedAddress;awTick=$row.tick;
            beats=$extent.beats;bytesPerBeat=$extent.bytesPerBeat;status='waiting_for_w';response=$null;
            dataBeats=[Collections.Generic.List[object]]::new()}
        if ($hasIds) { $burst.idBits = $row.pins[$fields.awid] }
        $bursts.Add($burst)
        $addresses.Enqueue($burst)
    }
    if ($row.channels[$DataChannel] -ceq 'transfer') {
        $data.Enqueue(@{tick=$row.tick;data=$row.pins[$fields.wdata];strobe=$row.pins[$fields.wstrb];last=$row.pins[$fields.wlast]})
    }
    while ($addresses.Count -and $data.Count) {
        $burst = $addresses.Peek()
        Add-AxiBeat $burst ($data.Dequeue()) $busBytes $issues
        if ($burst.dataBeats.Count -eq $burst.beats) {
            $burst.status = 'waiting_for_b'
            $key = if ($hasIds) { $burst.idBits } else { '' }
            if (!$responses.ContainsKey($key)) {
                $responses.Add($key, [Collections.Generic.Queue[object]]::new())
            }
            $responses[$key].Enqueue($addresses.Dequeue())
        }
    }
}
foreach ($entry in $bursts) {
    $entry.Remove('addressValue')
    $entry.Remove('alignedAddress')
    if ($entry.dataBeats.Count) {
        $entry.firstWTick = $entry.dataBeats[0].tick
        $entry.lastWTick = $entry.dataBeats[-1].tick
    }
}
$status = if ($issues | Where-Object severity -CEQ 'violation') { 'violation' }
    elseif ($issues.Count) { 'inconclusive' }
    elseif ($addresses.Count -or $data.Count -or $responses.Count) { 'pending' }
    else { 'verified' }
$audit = New-RtlAxiLedger $trace $status $Domain ([bool]$StartsIdle)
$audit.resets = $resets.ToArray()
$audit.bursts = $bursts.ToArray()
$audit.issues = $issues.ToArray()
$audit.pending = [ordered]@{waitingForW=$addresses.Count;unpairedW=$data.Count;waitingForB=Get-RtlAxiQueueCount $responses}
if ($hasIds) { $audit.idWidth = $trace.idWidth }
$audit | ConvertTo-Json -Depth 15
