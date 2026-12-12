#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Report,
    [string]$Domain,
    [string]$AddressChannel = 'address',
    [string]$ResponseChannel = 'response',
    [string]$PinMap,
    [switch]$StartsIdle
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib/Check.ps1')
. (Join-Path $PSScriptRoot 'lib/AxiLedger.ps1')

function Add-AxiReadBeat($Burst, $Offer, [decimal]$Tick, [int]$BusBytes, $Issues, [bool]$HasIds) {
    $index = $Burst.dataBeats.Count
    $expectedLast = [string][int]($index -eq $Burst.beats-1)
    $pins = $Offer.payload
    if ($pins.rlast -cnotin '0','1') {
        $Issues.Add([ordered]@{severity='inconclusive';kind='unknown_rlast';tick=$Tick;burst=$Burst.sequence;beat=$index;bits=$pins.rlast})
    } elseif ($pins.rlast -cne $expectedLast) {
        $Issues.Add([ordered]@{severity='violation';kind='rlast_mismatch';tick=$Tick;burst=$Burst.sequence;beat=$index;
            expected=$expectedLast;observed=$pins.rlast})
    }
    if ($pins.rresp -cnotmatch '\A[01]+\z') {
        $Issues.Add([ordered]@{severity='inconclusive';kind='unknown_rresp';tick=$Tick;burst=$Burst.sequence;beat=$index;bits=$pins.rresp})
    }

    $extent = $Burst.extent
    $aligned = $extent.alignedAddress + $index*$extent.bytesPerBeat
    $address = if ($index -eq 0) { $extent.addressValue } else { $aligned }
    $bytes = @(if ($extent.valid) {
        $busBase = $aligned - ($aligned % $BusBytes)
        $lastAddress = $aligned+$extent.bytesPerBeat-1
        for ($position=$address; $position -le $lastAddress; $position++) {
            $lane = [int]($position-$busBase)
            $bits = $pins.rdata.Substring(8*($BusBytes-1-$lane),8)
            $hex = if ($bits -cmatch '\A[01]+\z') { '0x{0:X2}' -f [Convert]::ToByte($bits,2) }
            [ordered]@{lane=$lane;address=Format-RtlAxiAddress $position;bits=$bits;hex=$hex}
        }
    })
    $beat = [ordered]@{index=$index;firstValidTick=$Offer.tick;tick=$Tick;address=Format-RtlAxiAddress $address;
        last=$pins.rlast;expectedLast=$expectedLast;response=$pins.rresp;data=$pins.rdata;readBytes=$bytes}
    if ($HasIds) { $beat.idBits = $pins.rid }
    $Burst.dataBeats.Add($beat)
}

$addressFields = 'araddr','arlen','arsize','arburst'
$responseFields = 'rid','rdata','rresp','rlast'
$roles = @(
    @{name=$AddressChannel;fields=$addressFields+@('arid')},
    @{name=$ResponseChannel;fields=$responseFields}
)
$trace = Open-RtlAxiTrace $Report $Domain $roles @('arid','rid') $PinMap
$fields = $trace.fields
$hasIds = $trace.idWidth -gt 0
$header = $trace.header
$dataWidth = [int]$header.variables[$fields.rdata].width
$busBytes = [int]($dataWidth/8)
$addressWidth = [int]$header.variables[$fields.araddr].width
if ($dataWidth -ne 8*$busBytes -or $busBytes -lt 1 -or $busBytes -gt 128 -or ($busBytes -band ($busBytes-1)) -ne 0 -or
    $addressWidth -lt 1 -or $addressWidth -gt 64 -or $header.variables[$fields.arlen].width -ne 8 -or
    $header.variables[$fields.arsize].width -ne 3 -or $header.variables[$fields.arburst].width -ne 2 -or
    $header.variables[$fields.rlast].width -ne 1 -or $header.variables[$fields.rresp].width -ne 2) {
    throw 'The captured fields do not have supported AXI4 read widths.'
}
if (!$hasIds) { $responseFields = 'rdata','rresp','rlast' }
$validPin = $trace.channels[$ResponseChannel].valid
$requests = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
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
            $event = [ordered]@{tick=$row.tick;waitingForR=Get-RtlAxiQueueCount $requests}
            $unresolved = !$trusted -and $requests.Count
            if ($unresolved) { $event.attributionKnown = $false }
            $resets.Add($event)
            $endState = if ($unresolved) { 'unresolved_at_reset' } else { 'reset_aborted' }
            foreach ($queue in $requests.Values) {
                foreach ($burst in $queue) { $burst.status = $endState }
            }
            $requests.Clear()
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
    $rvalid = $row.pins[$validPin]
    if ($state -ceq 'unknown' -or $rvalid -cnotin '0','1' -or
        $row.channels[$AddressChannel] -ceq 'indeterminate' -or $row.channels[$ResponseChannel] -ceq 'indeterminate') {
        $issues.Add([ordered]@{severity='inconclusive';kind='unknown_transfer_or_reset';tick=$row.tick})
        $trusted = $false
        $reportedUnanchored = $true
        continue
    }

    # A new AR on this edge cannot justify an R that was already visible before the edge.
    if ($rvalid -ceq '1') {
        $payload = [ordered]@{}
        foreach ($field in $responseFields) { $payload[$field] = $row.pins[$fields[$field]] }
        $id = if ($hasIds) { $payload.rid } else { '' }
        $knownId = !$hasIds -or $id -cmatch '\A[01]+\z'
        $queue = $null
        $matching = $requests.TryGetValue($id,[ref]$queue)
        if (!$offer) {
            $offer = @{tick=$row.tick;payload=$payload;stable=$true}
            if (!$knownId) {
                $issues.Add([ordered]@{severity='inconclusive';kind='unknown_rid';tick=$row.tick;idBits=$id})
            } elseif (!$matching) {
                $issue = [ordered]@{severity='violation';kind='rvalid_before_matching_ar';tick=$row.tick}
                if ($hasIds) {
                    $issue.idBits = $id
                    $issue.eligibleIds = @($requests.Keys | Sort-Object)
                }
                $issues.Add($issue)
            }
        } elseif ($offer.stable) {
            $changed = [ordered]@{}
            foreach ($field in $responseFields) {
                if ($offer.payload[$field] -cne $payload[$field]) {
                    $changed[$field] = @{before=$offer.payload[$field];after=$payload[$field]}
                }
            }
            if ($changed.Count) {
                $issues.Add([ordered]@{severity='violation';kind='r_payload_changed_before_handshake';tick=$row.tick;
                    firstValidTick=$offer.tick;changes=$changed})
                $offer.stable = $false
            }
        }
        if ($row.channels[$ResponseChannel] -ceq 'transfer') {
            if ($knownId -and $offer.stable -and $matching) {
                $burst = $queue.Peek()
                Add-AxiReadBeat $burst $offer $row.tick $busBytes $issues $hasIds
                if ($burst.dataBeats.Count -eq $burst.beats) {
                    $null = $queue.Dequeue()
                    if (!$queue.Count) { $null = $requests.Remove($id) }
                    $burst.status = 'completed'
                }
            } else {
                if ($knownId -and $offer.stable) {
                    $issue = [ordered]@{severity='violation';kind='unmatched_r_handshake';tick=$row.tick}
                    if ($hasIds) { $issue.idBits = $id }
                    $issues.Add($issue)
                }
                $trusted = $false
                $reportedUnanchored = $true
            }
            $offer = $null
            if (!$trusted) { continue }
        }
    } elseif ($offer) {
        $issues.Add([ordered]@{severity='violation';kind='rvalid_dropped_before_handshake';tick=$row.tick;firstValidTick=$offer.tick})
        $offer = $null
    }

    if ($row.channels[$AddressChannel] -ceq 'transfer') {
        $type = $row.pins[$fields.arburst]
        if ($type -cne '01' -or @($addressFields | Where-Object { $row.pins[$fields[$_]] -cnotmatch '\A[01]+\z' }).Count) {
            $issues.Add([ordered]@{severity='inconclusive';kind='unsupported_or_unknown_address';tick=$row.tick;burstType=$type})
            $trusted = $false
            $reportedUnanchored = $true
            continue
        }
        $id = if ($hasIds) { $row.pins[$fields.arid] } else { '' }
        if ($hasIds -and $id -cnotmatch '\A[01]+\z') {
            $issues.Add([ordered]@{severity='inconclusive';kind='unknown_arid';tick=$row.tick;idBits=$id})
            $trusted = $false
            $reportedUnanchored = $true
            continue
        }
        $extent = Get-RtlAxiIncrGeometry $row.pins[$fields.araddr] $row.pins[$fields.arlen] $row.pins[$fields.arsize] $addressWidth $busBytes
        $sequence = $bursts.Count+1
        if (!$extent.valid) {
            $issues.Add([ordered]@{severity='violation';kind='invalid_incr_extent';tick=$row.tick;burst=$sequence;
                address=Format-RtlAxiAddress $extent.addressValue;endAddress=Format-RtlAxiAddress $extent.endAddress;bytesPerBeat=$extent.bytesPerBeat})
        }
        $burst = [ordered]@{sequence=$sequence;address=Format-RtlAxiAddress $extent.addressValue;arTick=$row.tick;
            beats=$extent.beats;bytesPerBeat=$extent.bytesPerBeat;status='waiting_for_r';dataBeats=[Collections.Generic.List[object]]::new();
            extent=$extent}
        if ($hasIds) { $burst.idBits = $id }
        $bursts.Add($burst)
        if (!$requests.ContainsKey($id)) { $requests.Add($id,[Collections.Generic.Queue[object]]::new()) }
        $requests[$id].Enqueue($burst)
    }
}
foreach ($burst in $bursts) { $burst.Remove('extent') }
$status = if ($issues | Where-Object severity -CEQ 'violation') { 'violation' }
    elseif ($issues.Count) { 'inconclusive' }
    elseif ($requests.Count) { 'pending' }
    else { 'verified' }
$audit = New-RtlAxiLedger $trace $status $Domain ([bool]$StartsIdle)
$audit.resets = $resets.ToArray()
$audit.bursts = $bursts.ToArray()
$audit.issues = $issues.ToArray()
$audit.pending = [ordered]@{waitingForR=Get-RtlAxiQueueCount $requests}
if ($hasIds) { $audit.idWidth = $trace.idWidth }
$audit | ConvertTo-Json -Depth 15
